# Hook Schema 完整参考

> 全部 schema 来自 `C:\Tools\ZCode\resources\glm\zcode.cjs` 反编译。
> ZCode 用 [Zod](https://zod.dev) 做 schema 校验，`.strict()` 模式：**多余字段直接失败**。
> 所有 schema 以 TypeScript 形式重写，便于阅读。

> ⚠️ **版本说明**：本文档的 schema 定义（§1~§6）在 v2.1.0 上验证仍有效（仅新增了一个 `updatedPermissions` 别名字段，见 §3.4）。但 §7 的**源码 offset 索引是 v1.x 的，已在 v2.1.0 全部失效**——v2.1.0 的新 offset 见 §8。

## 1. 配置 Schema（写入 config.json 的部分）

### 1.1 顶层 `KYo` Schema

```typescript
type HookConfig = {
  enabled?: boolean;                    // ⭐ 必须为 true 才执行
  timeoutMs?: number;                   // 全局默认超时（毫秒）
  maxOutputBytes?: number;              // stdout 最大字节
  events?: {
    SessionStart?:       EventEntry[];
    UserPromptSubmit?:   EventEntry[];
    PreToolUse?:         EventEntry[];
    PermissionRequest?:  EventEntry[];
    PostToolUse?:        EventEntry[];
    PostToolUseFailure?: EventEntry[];
    Stop?:               EventEntry[];
  };
};
```

### 1.2 `EventEntry` (代码中叫 `z_`)

```typescript
type EventEntry = {
  matcher?: string;        // 正则字符串，大小写敏感
  hooks: HookDefinition[]; // 至少 1 个
};
```

### 1.3 `HookDefinition` (代码中叫 `qan`)

`process` 类型：
```typescript
type ProcessHook = {
  type: "process";
  command: string;                    // 可执行文件路径
  args?: string[];                    // ⭐ 参数向量（推荐用法）
  timeoutMs?: number;                 // 毫秒
  statusMessage?: string;
};
```

`command` 类型：
```typescript
type CommandHook = {
  type: "command";
  command: string;                    // shell 字符串
  async?: boolean;                    // ⚠️ 文档明确说无运行时效果
  shell?: true | string;              // 自定义 shell
  timeout?: number;                   // 秒（注意单位！）
  timeoutMs?: number;                 // 毫秒（优先于 timeout）
  statusMessage?: string;
};
```

> ⚠️ **Windows 注意**：`command` 类型通过 cmd.exe 执行，路径里的双引号会被吞掉。详见 [02-踩坑记录.md](./02-踩坑记录.md) 坑 4。

### 1.4 完整配置示例

```json
{
  "hooks": {
    "enabled": true,
    "timeoutMs": 60000,
    "events": {
      "PermissionRequest": [
        {
          "matcher": "Write|Edit",
          "hooks": [
            {
              "type": "process",
              "command": "C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\powershell.exe",
              "args": ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "C:\\hook.ps1"],
              "timeoutMs": 600000
            }
          ]
        }
      ]
    }
  }
}
```

---

## 2. Hook 输入 Schema（ZCode → hook 脚本的 stdin）

```typescript
type HookInput = {
  hookEventName: HookEventName;
  sessionId: string;
  turnId?: string;
  toolCallId: string;
  toolName: string;
  toolInput: unknown;                  // 工具输入（如 {file_path, command}）
  cwd: string;
  mode: "yolo" | "build" | "plan" | "default";
  timestamp: string;                   // ISO 8601
  traceId: string;

  // 仅 PreToolUse/PostToolUse/PermissionRequest：
  riskLevel?: "low" | "medium" | "high";
  sideEffectScope?: "none" | "workspace" | "system" | "userInteraction";

  // 仅 PermissionRequest：
  requestId?: string;                  // perm_xxx
  reason?: string;

  // 仅 PostToolUse：
  toolResultPreview?: string;

  // 仅 PostToolUseFailure：
  error?: { message: string; type: string };
};
```

---

## 3. Hook 输出 Schema（hook 脚本 → ZCode 的 stdout）

### 3.1 顶层 `CCt` Schema

```typescript
type HookOutput = {
  // 通用字段（所有事件都可用）
  additionalContext?: string;          // ⭐ 注入到 AI 模型上下文
  additional_context?: string;         // 兼容字段
  continue?: boolean;                  // 控制是否继续
  decision?: string;                   // 兼容旧格式
  systemMessage?: string;              // 系统消息（不影响决策）
  reason?: string;
  stopReason?: string;
  suppressOutput?: boolean;            // 静默 stdout

  // 精细控制（推荐）
  hookSpecificOutput?: HookSpecificOutput;
};
```

### 3.2 `hookSpecificOutput` (代码中叫 `Uan`)

**discriminatedUnion**——根据 `hookEventName` 区分子 schema：

```typescript
type HookSpecificOutput =
  | PreToolUseOutput
  | UserPromptSubmitOutput
  | SessionStartOutput
  | PostToolUseOutput
  | PostToolUseFailureOutput
  | PermissionRequestOutput   // ⭐ PoC 核心
  | StopOutput;
```

### 3.3 PreToolUseOutput ⭐

```typescript
type PreToolUseOutput = {
  hookEventName: "PreToolUse";
  additionalContext?: string;
  permissionDecision?: "allow" | "ask" | "deny";
  permissionDecisionReason?: string;
  updatedInput?: unknown;              // ⭐ 可改写工具输入
};
```

### 3.4 PermissionRequestOutput ⭐⭐（PoC 核心）

```typescript
type PermissionRequestOutput = {
  hookEventName: "PermissionRequest";
  decision?: PermissionDecision;
};

type PermissionDecision = AllowDecision | DenyDecision;

type AllowDecision = {
  behavior: "allow";
  permissionUpdates?: PermissionUpdate[];   // v1.x 字段，v2.1.0 仍支持
  updatedPermissions?: PermissionUpdate[];  // 🆕 v2.1.0 新增别名（与 permissionUpdates 等效，二选一即可）
  updatedInput?: unknown;                    // ⭐ 可改写工具输入（方案 A 的关键字段）
};

type DenyDecision = {
  behavior: "deny";
  interrupt?: boolean;
  message?: string;
};

type PermissionUpdate = {
  type: "addRules";
  behavior: "allow" | "deny" | "ask";
  rules: {
    toolName: string;
    ruleContent?: string;
  }[];
};
```

> 💡 **`updatedPermissions` vs `permissionUpdates`**：v2.1.0 的源码（`LOt` 函数）里写的是 `c.permissionUpdates ?? c.updatedPermissions`——两个字段都接受，优先用 `permissionUpdates`。新写 hook 建议用 `permissionUpdates`（向前兼容 v1.x）。

### 3.5 StopOutput（特殊）

```typescript
type StopOutput = {
  hookEventName: "Stop";
  additionalContext?: string;
  // 顶层 decision: "block" 可请求继续（最多 3 次）
};
```

### 3.6 其他事件

`UserPromptSubmit` / `SessionStart` / `PostToolUse` / `PostToolUseFailure` 只支持 `additionalContext`，没有决策能力。

---

## 4. AskUserQuestion 的独立 Schema（仅供参考，不能被 hook 接管）

虽然 AskUserQuestion **不走 hook**，但它的 schema 值得记录（用于浏览器 UI 渲染）：

### 4.1 工具输入 `C5`（AI 调用时）

```typescript
type AskUserQuestionInput = {
  questions: Question[];                // 1-4 个问题
  answers?: Record<string, string>;     // ⭐ 答案（permission component 填入）
  annotations?: Record<string, Annotation>;
  metadata?: { source?: string };
};

type Question = {
  question: string;
  header: string;                       // max 12 字符
  options: Option[];                    // 2-4 个选项
  multiSelect?: boolean;                // ⭐ 多选开关
};

type Option = {
  value: string;
  label: string;
  description?: string;
  preview?: string;                     // ⭐ 支持代码/mockup 预览
};
```

### 4.2 关键洞察

**`answers` 字段就在工具输入里**，handler 原样返回它：

```javascript
// Dgn handler（offset 1038532）
async (e, t) => {
  let r = GTt.safeParse(e);
  return {
    questions: r.data.questions,
    answers: r.data.answers ?? {},      // ← 直接返回输入的 answers
    ...r.data.annotations ? { annotations: r.data.annotations } : {}
  };
}
```

**如果有办法在工具执行前注入 `answers`，就能完全接管**——但 ZCode 的权限规则让 AskUserQuestion 直接 `allowed: true`，不走 hook。详见 [04-AskUserQuestion接管分析.md](./04-AskUserQuestion接管分析.md)。

---

## 5. 内部事件 Schema（从日志观察到的）

### 5.1 PermissionRequested 事件 payload

```typescript
type PermissionRequestedPayload = {
  requestId: string;                    // perm_xxx
  toolCallId: string;
  toolName: string;
  riskLevel: "low" | "medium" | "high" | "critical";
  reason: string;
  input: unknown;                       // 工具输入
  origin?: SubagentOrigin;
  options: PermissionOption[];          // ⭐ 预定义选项（含 response）
};

type PermissionOption = {
  optionId: string;
  kind: string;
  name: string;
  description?: string;
  response: {
    decision: PermissionDecision;
    reason?: string;
    modifiedInput?: unknown;
    permissionUpdates?: PermissionUpdate[];
  };
};
```

### 5.2 PermissionResolved 事件 payload

```typescript
type PermissionResolvedPayload = {
  requestId: string;
  toolCallId: string;
  decision: "allow" | "deny" | "modify";
  reason?: string;
  modifiedInput?: unknown;              // modify 时的新输入
};
```

---

## 6. 重要字段速查表

### 6.1 事件 → 决策字段对照

| 事件 | 决策字段 | 取值 |
|---|---|---|
| PreToolUse | `permissionDecision` | `"allow"` / `"ask"` / `"deny"` |
| PermissionRequest | `decision.behavior` | `"allow"` / `"deny"` |
| Stop | `decision`（顶层） | `"block"`（请求继续） |
| 其他 | 无决策能力 | 只有 `additionalContext` |

### 6.2 修改工具输入的字段

| 场景 | 字段 |
|---|---|
| PreToolUse 改写 | `hookSpecificOutput.updatedInput` |
| PermissionRequest 改写 | `hookSpecificOutput.decision.updatedInput` |

### 6.3 退出码语义

| exit code | 含义 |
|---|---|
| 0 | 通过/成功 |
| 2 | 显式阻断（PreToolUse/PermissionRequest 等于 deny） |
| 其他非零 | 报错（hook 标记 failed，但不阻断工具） |

---

## 7. 源码定位索引（⚠️ v1.x，offset 已在 v2.1.0 失效）

> ⚠️ **以下 offset 对应 v1.x 的 `zcode.cjs`（8.8MB）。v2.1.0（11.7MB）已全面重排，这些数字全部失效。**
> v2.1.0 的新 offset 见 §8。保留本节是为了让旧版分析（如 [04 号文档](./04-AskUserQuestion接管分析.md) §4 的旧版引用）仍可溯源。

所有 schema 都在 `C:\Tools\ZCode\resources\glm\zcode.cjs`（v1.x：8.8MB，混淆代码）：

| Schema 名 | 含义 | v1.x offset |
|---|---|---|
| `Wr` | HookEventName 枚举 | 575692 |
| `Ban` | PermissionDecision 联合类型 | 576165 |
| `Uan` | hookSpecificOutput discriminatedUnion | 576564 |
| `CCt` | 顶层 HookOutput | 576800 |
| `Fan` | process 类型 hook | 577900 |
| `Zan` | command 类型 hook | 578000 |
| `qan` | HookDefinition 联合 | 578178 |
| `z_` | EventEntry | 578200 |
| `KYo` | HookConfig 顶层 | 578415 |
| `C5` | AskUserQuestion 输入 | 622286 |
| `GTt` | AskUserQuestion 校验器 | 622967 |
| `Dgn` | AskUserQuestion handler | 1038532 |

### v1.x 查找方法（参考）

```bash
# 用 node 精确搜（grep 可能因编码失效）
# 注意：v1.x 的符号名（如 Ban=C.union）在 v2.1.0 已改名，下面命令仅适用于 v1.x
node -e "
const fs = require('fs');
const content = fs.readFileSync('C:/Tools/ZCode/resources/glm/zcode.cjs', 'utf8');
const idx = content.indexOf('Ban=C.union');
console.log(content.slice(idx, idx + 500));
"
```

---

## 8. v2.1.0 源码定位索引（当前版本）

v2.1.0 的符号名和 offset 变化较大，完整的 v2.1.0 索引（含符号映射、决策链关键函数、AskUserQuestion 相关）已收录在：

👉 **[04-AskUserQuestion接管分析.md §7 关键源码位置索引（v2.1.0）](./04-AskUserQuestion接管分析.md#7-关键源码位置索引v210)**

常用符号速查：

| 内容 | v2.1.0 符号名 | v1.x 对应 | v2.1.0 offset |
|---|---|---|---|
| HookEventName 枚举 | `Pr` | `Wr` | ~3047900 |
| PermissionDecision 联合类型 | `ubn` | `Ban` | ~3048050 |
| hookSpecificOutput discriminatedUnion | `lbn` | `Uan` | ~3048200 |
| HookConfig 顶层 schema | `ySi` | `KYo` | ~11239719 |
| `PermissionService.checkPermission` | （`Vg` 类方法） | （`q$t` 内联） | 3139519 |
| 工具执行主入口 | `Ljt` | — | 805309（`NOt` 调用点） |
| PreToolUse hook 处理 | `NOt` | `R$t` | ~790000 |
| PermissionRequest hook 处理 | `LOt` | `O$t` | ~790000 |
| AskUserQuestion handler | `RPn` | `Dgn` | 2985196 |

### v2.1.0 查找方法

```bash
node -e "
const fs = require('fs');
const c = fs.readFileSync('C:/Tools/ZCode/resources/glm/zcode.cjs', 'utf8');
// 注意 v2.1.0 的 PermissionDecision 改名为 ubn
const idx = c.indexOf('ubn=C.union');
console.log(c.slice(idx, idx + 500));
"
```
