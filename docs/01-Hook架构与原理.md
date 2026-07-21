# ZCode Hook 架构与原理

> 本文档记录 ZCode Hook 接入 PoC 中关于 ZCode Hook 机制的所有技术发现。
> 所有结论均来自：① 官方 skill 文档；② ZCode 客户端源码反编译（`C:\Tools\ZCode\resources\glm\zcode.cjs`）；③ 实测验证。

> ⚠️ **版本说明**：
> - §1~§5（配置/协议/返回 schema）：v1.x 和 v2.1.0 **基本一致**，v2.1.0 仅新增 `updatedPermissions` 别名字段（详见 [03-Schema完整参考.md §3.4](./03-Schema完整参考.md)）。
> - §6（执行生命周期）：**v2.1.0 的源码符号和 offset 已全面重排**，本节的旧 offset（`R$t`/`O$t`/`q$t` 等）在 v2.1.0 已失效。v2.1.0 的对应符号见 §6.3 的版本对照表。
> - §7（实测验证的能力）：AskUserQuestion 接管的结论在 v2.1.0 **已反转**，详见 [04-AskUserQuestion接管分析.md](./04-AskUserQuestion接管分析.md)。

## 1. Hook 配置位置

| 作用域 | 路径 | 说明 |
|---|---|---|
| 用户全局 | `~/.zcode/cli/config.json` → `hooks` 字段 | 对所有工作区生效 |
| 工作区 | `<repo>/.zcode/config.json` → `hooks` 字段 | 仅对该项目生效 |

**关键开关**：`hooks.enabled: true`（默认 false，不显式开启不执行）

## 2. 配置 Schema

```json
{
  "hooks": {
    "enabled": true,
    "timeoutMs": 60000,           // 可选：全局超时（毫秒）
    "maxOutputBytes": 10240,      // 可选：stdout 最大字节数
    "events": {
      "<EventName>": [
        {
          "matcher": "正则",      // 可选：工具名/会话类型等匹配
          "hooks": [
            {
              "type": "command" | "process",
              "command": "...",
              "args": ["..."],     // 仅 process 类型
              "timeout": 10,       // command 类型：秒
              "timeoutMs": 10000   // 通用：毫秒（优先于 timeout）
            }
          ]
        }
      ]
    }
  }
}
```

### 2.1 七个支持的事件

| 事件名 | matcher 匹配值 | 用途 |
|---|---|---|
| `SessionStart` | `startup` / `resume` / `clear` / `compact` | 会话开始 |
| `UserPromptSubmit` | 用户输入的 prompt 文本 | 用户提交消息 |
| `PreToolUse` | 工具名（`Bash` / `Write` / `Edit`...） | 工具调用前 ⭐ |
| `PermissionRequest` | 工具名 | 权限询问 ⭐ |
| `PostToolUse` | 工具名 | 工具执行后 |
| `PostToolUseFailure` | 工具名 | 工具执行失败 |
| `Stop` | AI 回复预览 | 一轮对话结束 |

> ⚠️ **不支持**的事件名：`Notification` / `SubagentStop` / `PreCompact` / `SessionEnd` 等（与 CC 不完全一致）

### 2.2 matcher 注意事项

- **大小写敏感的正则**：`"bash"` 不会匹配 `Bash`
- 工具名别名：`Task` ↔ `Agent`；`Write`/`Edit` ← `ApplyPatch`
- 不写 `matcher` 表示匹配所有

## 3. Hook 类型对比

### 3.1 `command` 类型（shell 执行）

```json
{
  "type": "command",
  "command": "powershell -File script.ps1",
  "timeout": 10
}
```

- 通过 shell 执行（Windows 上是 cmd.exe）
- ⚠️ **Windows 下 cmd 会吞掉路径里的双引号**（详见 [02-踩坑记录.md](./02-踩坑记录.md) 第 4 条）
- `timeout` 单位是**秒**

### 3.2 `process` 类型（参数向量，推荐）

```json
{
  "type": "process",
  "command": "C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\powershell.exe",
  "args": ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "C:\\path\\to\\script.ps1"],
  "timeoutMs": 600000
}
```

- 直接 spawn 进程，不经过 shell
- ✅ **路径里的引号不会被吞**（Windows 推荐）
- `timeoutMs` 单位是**毫秒**

### 3.3 timeout 解析优先级

`hook 配置的 timeoutMs` > `timeout × 1000` > `全局 timeoutMs` > 默认 60000ms

## 4. Hook 调用协议

### 4.1 输入（ZCode → hook 脚本）

通过 **stdin** 传入 JSON：

```json
{
  "hookEventName": "PermissionRequest",
  "sessionId": "sess_xxx",
  "turnId": "turn_xxx",
  "toolCallId": "call_xxx",
  "requestId": "perm_xxx",           // 仅 PermissionRequest
  "toolName": "Write",
  "toolInput": { "file_path": "..." },
  "mode": "yolo" | "build" | "plan",
  "riskLevel": "low" | "medium" | "high",
  "sideEffectScope": "none" | "workspace" | "system",
  "reason": "Tool has side effects...", // 仅 PermissionRequest
  "cwd": "C:\\Users\\...\\project",
  "timestamp": "2026-07-21T11:40:00.724Z",
  "traceId": "..."
}
```

### 4.2 输出（hook 脚本 → ZCode）

两种方式：

**方式 1：退出码**（简单场景）
- `exit 0` → 通过
- `exit 2` → 显式阻断（对 PreToolUse/PermissionRequest 等于 deny）
- 其他非零 → 报错（标记 hook failed，但不阻断）

**方式 2：stdout 返回 JSON**（精细控制）

JSON schema **极其严格**（多余字段直接校验失败）。详见 [03-Schema完整参考.md](./03-Schema完整参考.md)。

## 5. ⭐ 不同事件的返回 Schema（核心）

### 5.1 PreToolUse 返回格式

```json
{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "allow" | "deny" | "ask",
    "permissionDecisionReason": "可选的解释",
    "updatedInput": { ... }          // ⭐ 可修改工具输入
  },
  "additionalContext": "可选的附加上下文",
  "systemMessage": "可选的系统消息"
}
```

### 5.2 PermissionRequest 返回格式 ⭐（PoC 验证成功）

**关键：与 PreToolUse 不同！用 `decision.behavior`，不是 `permissionDecision`**

```json
// 允许
{
  "hookSpecificOutput": {
    "hookEventName": "PermissionRequest",
    "decision": { "behavior": "allow" }
  }
}

// 拒绝
{
  "hookSpecificOutput": {
    "hookEventName": "PermissionRequest",
    "decision": {
      "behavior": "deny",
      "message": "用户拒绝",
      "interrupt": false
    }
  }
}

// 修改工具输入后允许（隐藏能力）
{
  "hookSpecificOutput": {
    "hookEventName": "PermissionRequest",
    "decision": {
      "behavior": "allow",
      "updatedInput": { "command": "rm foo.log.bak" }  // 改写后的工具输入
    }
  }
}
```

### 5.3 PostToolUse 返回格式

```json
{
  "hookSpecificOutput": {
    "hookEventName": "PostToolUse",
    "additionalContext": "可选"
  }
}
```

### 5.4 Stop 返回格式

```json
{
  "hookSpecificOutput": {
    "hookEventName": "Stop",
    "additionalContext": "可选"
  },
  "decision": "block",              // 可请求继续对话（最多 3 次）
  "reason": "继续的理由"
}
```

## 6. Hook 执行生命周期（源码分析）

### 6.1 工具调用完整流程（来自 `zcode.cjs` 反编译）

> 框架在 v1.x 和 v2.1.0 一致；图中符号名是 v1.x 的，v2.1.0 对应符号见 §6.3。

```
AI 调用工具
   │
   ▼
┌─────────────────────────────────────┐
│ R$t / NOt: PreToolUse hook          │  ← 一定执行（v2.1.0 实测：对所有工具无过滤）
│   ├─ 返回 deny → 阻断               │
│   ├─ 返回 updatedInput → 覆盖输入   │  ⭐ 可改写工具输入（方案 B 入口）
│   └─ 返回 allow → 继续              │
└─────────────────────────────────────┘
   │
   ▼
┌─────────────────────────────────────┐
│ q$t / JOt: UOt 合并 + checkPermission │
│   ├─ UOt: PreToolUse allow+check ask │  ⭐ v2.1.0 新发现：allow 可把 ask 升级为 allow
│   │        → 升级为 allow（跳过 PermRequest）│
│   ├─ allowed=true → 直接放行         │  ⚠️ 不走 PermissionRequest hook
│   ├─ decision=deny → 直接拒绝        │  ⚠️ 不走 hook
│   └─ decision=ask → 继续             │
└─────────────────────────────────────┘
   │ (仅 ask 路径)
   ▼
┌─────────────────────────────────────┐
│ $$t / MOt: emit PermissionRequested │
└─────────────────────────────────────┘
   │
   ▼
┌─────────────────────────────────────┐
│ O$t / LOt: PermissionRequest hook   │  ← PoC 接管入口（方案 A 入口）
│   ├─ 返回 decision → 使用 hook 决策 │
│   ├─ 返回 decision.updatedInput     │  ⭐ v2.1.0：modifiedInput 注入（方案 A）
│   └─ 无返回 → fallback 到原生 UI    │
└─────────────────────────────────────┘
   │
   ▼ (如果 hook 没决策)
┌─────────────────────────────────────┐
│ permissionBroker.requestPermission  │  ← ZCode 原生 UI
└─────────────────────────────────────┘
   │
   ▼
工具执行
```

### 6.2 ⭐ v2.1.0 新发现：`checkPermission` 的决策优先级链

v2.1.0 源码分析发现，`checkPermission`（`PermissionService` 类方法，offset 3139519）的决策优先级链**远比 v1.x 文档描述的复杂**。完整链条（从高到低）：

1. `w7t(t)` —— 只处理 `EnterPlanMode`（allow）/ `ExitPlanMode`（非 plan 模式下 deny）
2. **`requiresUserInteraction` → ask** ⭐ AskUserQuestion 命中这里（`sideEffectScope === "userInteraction"`）
3. `mode === "yolo"` → allow
4. `mode === "auto"` → deny（未实现）
5. `disallowedTools` → deny
6. `matchesProjectRules(deny)` → deny
7. `matchesProjectRules(ask)` → ask
8. `mode === "plan"` → `checkPlanMode`
9. `matchesProjectRules(allow)` → allow
10. `isPreapprovedWebFetchRequest` → allow
11. `allowedTools` → allow
12. `mode === "edit"` → `checkEditMode`
13. fallback → `checkBuildMode`

**关键纠正**（v1.x 文档的误解）：
- `alwaysAllowPatternSources` 这个工具元数据字段**不在 `checkPermission` 内使用**，它是给 `permissionBroker`（原生 UI 层）用的。
- AskUserQuestion 走的是第 2 条 `requiresUserInteraction → ask`，**不是**被 `alwaysAllowPatternSources` 放行。
- 因此 AskUserQuestion 的 `checkPermission` 决策是 `ask`（`allowed: false`），**会走到 PermissionRequest hook**。

详见 [04-AskUserQuestion接管分析.md §5](./04-AskUserQuestion接管分析.md#5-新版分析v210当前结论)。

### 6.3 关键源码位置对照（v1.x → v2.1.0）

> v1.x 的 offset 在 v2.1.0（11.7MB）已全部失效。完整 v2.1.0 索引见 [04 号文档 §7](./04-AskUserQuestion接管分析.md#7-关键源码位置索引v210)。

| 内容 | v1.x 符号 | v1.x offset | v2.1.0 符号 | v2.1.0 offset |
|---|---|---|---|---|
| 事件枚举 | `Wr` | ~575692 | `Pr` | ~3047900 |
| decision schema | `Ban` | ~576165 | `ubn` | ~3048050 |
| hookSpecificOutput 联合 | `Uan` | ~576564 | `lbn` | ~3048200 |
| hooks 配置 schema | `KYo` | ~578415 | `ySi` | ~11239719 |
| emit PermissionRequested | `$$t` | ~735823 | `MOt` | （靠近 JOt） |
| **PermissionRequest hook 处理** | `O$t` | ~739649 | `LOt` | ~790000 |
| **权限决策入口** | `q$t` | ~746531 | `JOt`（+`checkPermission`） | ~772888 / 3139519 |
| **PreToolUse hook 处理** | `R$t` | ~779286 | `NOt` | ~790000 |
| PreToolUse → updatedInput 注入 | — | ~779400 | （`Ljt` 内） | 805309 |
| PermissionRequest → modifiedInput 注入 | — | ~740231 | （`LOt` 返回值） | ~790000 |
| 🆕 PreToolUse 决策合并 `UOt` | — | — | `UOt` | （`JOt` 内） |
| 🆕 PlanMode 工具特殊规则 `w7t` | — | — | `w7t` | ~3139400 |

## 7. 实测验证的能力

| 能力 | 验证状态 | 说明 |
|---|---|---|
| PreToolUse 拦截 | ✅ 已验证 | Bash/Read/Write 均能拦截 |
| PostToolUse 通知 | ✅ 已验证 | 含 toolResultPreview |
| PermissionRequest 接管 | ✅ 已验证 | **PoC 核心能力** |
| PermissionRequest deny | ✅ 已验证 | exit code 2 |
| PermissionRequest modify | ⏳ 未验证 | updatedInput 改写工具输入 |
| AskUserQuestion 接管 | 🔄 **待实测**（v2.1.0 推翻旧结论） | 详见 [04-AskUserQuestion接管分析.md](./04-AskUserQuestion接管分析.md) |

## 8. ZCode 日志（诊断必备）

### 8.1 日志位置

```
~/.zcode/cli/log/zcode-YYYY-MM-DD.jsonl
```

按天分文件，实时追加。每行一个 JSON。

### 8.2 关键事件类型

| event | 含义 |
|---|---|
| `bootstrap.app.startup.completed` | ZCode 启动完成（含 hookCount） |
| `bootstrap.app.startup.plugins.completed` | 插件加载完成 |
| `hook.run.failed` | hook 执行失败（⚠️ 注意：含 durationMs） |
| `hook.run.completed` | hook 执行成功（但本 PoC 中未观测到） |
| `tool.call.started` | 工具开始执行 |
| `tool.call.completed` | 工具执行完成 |
| `tool.permission.resolved` | 权限决策完成（含 decision/mode/toolName） |

### 8.3 排查 hook 是否执行

```bash
# 1. 看最近 hook 执行结果
grep "hook.run" ~/.zcode/cli/log/zcode-$(date +%Y-%m-%d).jsonl | tail -10

# 2. 看 durationMs 判断失败原因
#    durationMs=0      → 进程根本没启动（路径错误/拒绝执行）
#    durationMs>0 但 failed → 进程跑了但输出格式错误
```

## 9. 参考资源

- 官方 skill：`zcode-guide:diagnosing-hooks`（已封装为本地文件 `~/.zcode/cli/plugins/cache/zcode-plugins-official/zcode-guide/0.1.0/skills/diagnosing-hooks/SKILL.md`）
- 官方 skill：`zcode-guide:zcode-configuration-guide`
- 插件 hook 示例：`~/.zcode/cli/plugins/marketplaces/claude-plugins-official/plugins/plugin-dev/skills/hook-development/`
- 真实插件实现：`~/.zcode/cli/plugins/marketplaces/claude-plugins-official/plugins/hookify/`
- ZCode 客户端源码：`C:\Tools\ZCode\resources\glm\zcode.cjs`（8.8MB，混淆但可读）
