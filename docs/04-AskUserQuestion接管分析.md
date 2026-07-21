# AskUserQuestion 接管可行性分析

> ✅ **结论**：AskUserQuestion **可以完全用 hook 接管**（v2.1.0 端到端实测通过，2026-07-22）。
>
> 本文经历过重大结论反转：
> - **旧结论（v1.x，已过时）**：AskUserQuestion 无法用 hook 接管，因为 `alwaysAllowPatternSources:["toolName"]` 让它在 `checkPermission` 阶段被直接放行。
> - **新结论（v2.1.0，2026-07-21 源码分析）**：✅ 理论可行。源码显示 AskUserQuestion 走 `requiresUserInteraction → ask` 分支（不是 allow），必然触发 PermissionRequest hook。
> - **实测结论（v2.1.0，2026-07-22）**：✅ **完全接管成功**。详见 §6。
>
> 旧版"不可行"结论的真正根因不是源码不支持 hook，而是 **PowerShell 5.1 在中文 Windows 上的 4 层编码陷阱**（详见 [02-踩坑记录.md 坑 9](./02-踩坑记录.md#坑-9powershell-51-在中文-windows-上的4-层编码地狱--)）让 hook 静默失败，bus 收不到事件看起来像"hook 没被调用"。

---

## 1. 背景与目标

### 1.1 问题
本 PoC 探索 ZCode hook 机制能否接管 AskUserQuestion 弹窗——AI 提问时，让用户在外部 UI（PoC 用浏览器）上回答（支持单选、多选、preview 预览），而不是切回 ZCode 原生窗口。这是对 hook 能力边界的极限测试。

> 注：接管能力的实际应用场景不在本 PoC 范围内。本文档聚焦于"接管在技术上是否可行、如何实现"。

### 1.2 期望能力
- 拦截 AskUserQuestion 调用
- 在外部 UI（PoC 用浏览器）渲染问题、选项、preview
- 用户作答后，把答案传回 ZCode
- ZCode 原生弹窗不出现（完全接管）

### 1.3 handler 的关键特性（两版一致）

AskUserQuestion 的 handler 会**原样返回输入里的 `answers` 字段**：

```javascript
// 新版 RPn（旧版 Dgn），逻辑完全一致
async (e, t) => {
  let r = QDt.safeParse(e);   // 旧版叫 GTt
  if (!r.success) throw Te(...);
  return {
    questions: r.data.questions,
    answers: r.data.answers ?? {},   // ⭐ 直接返回输入的 answers
    ...r.data.annotations ? { annotations: r.data.annotations } : {}
  };
}
```

**推论**：只要有办法在工具执行前注入 `toolInput.answers`，就能完全接管——AI 拿到的"用户答案"就是 hook 填进去的值，原生 UI 不会出现。

---

## 2. 三层接管路径（源码层面的三种方案）

| 方案 | hook 事件 | 返回字段 | 工作原理 |
|---|---|---|---|
| **A（推荐）** | `PermissionRequest` | `decision.updatedInput` | 拦截权限询问，返回 allow + 改写后的 answers |
| B | `PreToolUse` | `updatedInput` + `permissionDecision:"allow"` | 在权限检查前改写输入，跳过原生 UI |
| C | `PermissionRequest` | `decision.behavior:"deny"` + message | 不能注入答案，但能阻断并提示用户切窗口 |

> 方案 A 和 B 都依赖"hook 实际被触发"这一前提，这正是新旧版结论分歧的关键点（见 §4、§5）。

---

## 3. 备选的非 hook 方案（PoC 阶段不推荐）

| 方案 | 思路 | 可行性 | 推荐度 |
|---|---|---|---|
| 模拟键盘/鼠标 | 读 ZCode 日志拿 questions，UI 显示后用 Win32 API 点 ZCode 原生弹窗 | ✅ 100% 可行 | ⭐⭐⭐⭐ |
| 只做通知展示 | 外部 UI 只显示"AI 正在询问"，用户切回 ZCode 回答 | ✅ 100% 可行 | ⭐⭐⭐⭐⭐ |
| 改 ZCode 源码 | patch `zcode.cjs` 让 AskUserQuestion 走 hook | ✅ 理论可行 | ⭐（升级即失效）|
| 提官方需求 | 在 [zai-org/feedback](https://github.com/zai-org/feedback) 提 issue | 取决于官方 | ⭐⭐⭐ |

---

## 4. 旧版分析（v1.x，**结论已过时，仅作历史记录**）

> ⚠️ 本节记录的是 2026-07-21 早期在旧版 ZCode 上的分析。**结论"不可行"已被 v2.1.0 重新验证推翻**（见 §5）。保留本节是为了：
> - 追溯旧版"实测不触发"的根因（是当时真有 bug，还是实验方法问题，待实测确认）
> - 对比两版源码差异
> - 给后续 ZCode 升级提供排查思路

### 4.1 旧版假设：用 PreToolUse hook 拦截

旧版源码（`zcode.cjs` 8.8MB）的 `q$t` 函数（offset 746531）：

```javascript
async function q$t(e, t, r, o, n, i, s, u) {
  let l = { toolName: t.name, input: o, ... };
  let c = pdn(e);                                       // 加载项目权限规则
  let d = e.permissionService.checkPermission(l, ...);  // 1. 规则匹配
  if (d.allowed) return { allowed: true };              // ⭐ 旧版认为 AskUserQuestion 命中这里
  if (d.decision === "deny") return ...;

  // 只有 decision === "ask" 才走下面的 hook 路径
  let p = `perm_${...}`;
  await $$t(...);                                        // emit PermissionRequested
  f = await O$t(...) ?? await e.permissionBroker.requestPermission(...);
  //     ↑ hook                ↑ 原生 UI fallback
}
```

旧版文档的推断：AskUserQuestion 工具注册有 `alwaysAllowPatternSources:["toolName"]`，会让 `checkPermission` 直接返回 `allowed:true`，**走不到 hook**。

### 4.2 旧版实测数据

| 时间（UTC） | 事件 | 总线 events 变化 | hook 触发 |
|---|---|---|---|
| 14:18:46 | AskUserQuestion #1 | +0 | ❌ |
| 14:25:18 | AskUserQuestion #2 | +0 | ❌ |
| 14:09:00 | Write（对比组） | +2 | ✅ |

### 4.3 旧版结论（已过时）

> ~~AskUserQuestion 无法用 hook 接管。`alwaysAllowPatternSources:["toolName"]` 让它在 `checkPermission` 阶段被直接放行，PreToolUse 和 PermissionRequest 两层防线都绕过 hook。~~

### 4.4 旧版结论为何可能错误

重新审视旧版推断，存在两个未经验证的跳跃：

1. **未直接验证 `checkPermission` 的返回值**：旧版只看到 `alwaysAllowPatternSources` 字段就推断"放行"，但没看 `checkPermission` 内部如何使用这个字段。v2.1.0 的源码显示（见 §5.3），`checkPermission` 的决策优先级链中，`requiresUserInteraction` 分支**先于**任何 `alwaysAllowPatternSources` 相关逻辑——而且实际上 `checkPermission` 内部根本没有直接读取 `alwaysAllowPatternSources`（这个字段是给 `permissionBroker` 的原生 UI 用的）。

2. **"PreToolUse 不触发"的实测可能存在干扰**：
   - 当时 matcher 是否正确？（matcher 大小写敏感，`"askuserquestion"` 不会匹配 `AskUserQuestion`）
   - 当时 hook 配置是否真的覆盖了 PreToolUse？（install.ps1 的 events 块配置）
   - 总线进程是否在运行？
   - 日志判断标准是否可靠（"events +0"可能是因为脚本本身报错没发出事件）

**v2.1.0 的源码重新分析（§5）推翻了这两个推断，但最终结论仍需实测确认。**

---

## 5. 新版分析（v2.1.0，**当前结论**）

### 5.1 版本信息

- **ZCode 版本**：v2.1.0（来源：`zcode.cjs` 内 `version:"2.1.0"`）
- **源码大小**：11.7MB（旧版 8.8MB，+33%）
- **源码路径**：`C:\Tools\ZCode\resources\glm\zcode.cjs`

### 5.2 HookEventName 枚举（无变化）

新版 `Pr`（旧版 `Wr`）枚举**完全一致**，7 个事件，**没有新增 AskUserQuestion 相关事件**：

```javascript
Pr = {
  SessionStart: "SessionStart",
  UserPromptSubmit: "UserPromptSubmit",
  PreToolUse: "PreToolUse",
  PermissionRequest: "PermissionRequest",
  PostToolUse: "PostToolUse",
  PostToolUseFailure: "PostToolUseFailure",
  Stop: "Stop"
}
```

> 结论：接管 AskUserQuestion **不依赖**新增 hook 事件，而是靠现有 PermissionRequest/PreToolUse hook 被正确触发。

### 5.3 ⭐ 决定性证据：`checkPermission` 的决策优先级链

新版 `PermissionService.checkPermission`（offset 3139519）的完整决策链：

```javascript
checkPermission(t, r, o, n) {
  let i = this.resolveCapability(t, r);   // 解析工具能力元数据
  let s = w7t(t);                          // ① 只管 EnterPlanMode/ExitPlanMode

  // ===== 决策优先级链 =====
  if (s)                          return s.behavior === "allow" ? this.allow(...) : this.deny(...);
  if (i.requiresUserInteraction)  return this.ask(t, i, "tool.userInteraction", 
                                            `Tool ${t.toolName} requires user interaction`);  // ⭐ AskUserQuestion 命中！
  if (t.mode === "yolo")          return this.allow(...);
  if (t.mode === "auto")          return this.deny(...);
  if (this.config.disallowedTools.has(t.toolName)) return this.deny(...);
  if (this.matchesProjectRules(o, "deny", t, n))   return this.deny(...);
  if (this.matchesProjectRules(o, "ask", t, n))    return this.ask(...);
  if (t.mode === "plan")          return this.checkPlanMode(t, i);
  if (this.matchesProjectRules(o, "allow", t, n))  return this.allow(...);
  if (this.isPreapprovedWebFetchRequest(t))        return this.allow(...);
  if (this.config.allowedTools.has(t.toolName))    return this.allow(...);
  if (t.mode === "edit")          return this.checkEditMode(t, i);
  return this.checkBuildMode(t, i);
}
```

**关键点**：

1. **`w7t`（offset 靠近 3139519）只处理两个工具**：

   ```javascript
   function w7t(e) {
     if (e.toolName === AS)  // AS = "EnterPlanMode"
       return { behavior: "allow", reason: "...", ruleId: "tool.plan.enter" };
     if (e.toolName === xs && e.mode !== "plan")  // xs = "ExitPlanMode"
       return { behavior: "deny", reason: "...", ruleId: "mode.plan.exitOnly" };
   }
   ```

   AskUserQuestion **不在此列**，不会在第一优先级被拦截。

2. **`requiresUserInteraction` 来自 `resolveCapability`**：

   ```javascript
   resolveCapability(t, r) {
     return {
       // ...
       requiresUserInteraction: r?.requiresUserInteraction 
         ?? (r?.permission?.sideEffectScope ?? r?.sideEffectScope) === "userInteraction",
       // ...
     };
   }
   ```

   AskUserQuestion 的工具元数据 `sideEffectScope: "userInteraction"` → `requiresUserInteraction = true` → 命中第 ② 条分支。

3. **`ask` 方法返回 `allowed: false`**：

   ```javascript
   allow(t, r, o, n) { return this.result("allow", t, r, o, n); }
   ask(t, r, o, n)  { return this.result("ask", t, r, o, n); }
   result(t, r, o, n, i) {
     return {
       decision: t,
       allowed: t === "allow",     // ⭐ ask 时 allowed=false
       escalated: t === "ask",
       // ...
     };
   }
   ```

4. **`alwaysAllowPatternSources` 不在 `checkPermission` 内使用**：它是工具元数据的一个字段，给 `permissionBroker`（原生 UI 层）用的，**不影响 hook 触发**。旧版文档的推断"它会让 checkPermission 直接放行"是错误的。

### 5.4 ⭐ 工具执行主流程：`ask` 决策必然走 PermissionRequest hook

工具执行主流程 `JOt`（offset ~772888，旧版 `q$t`）：

```javascript
let m = e.permissionService.checkPermission(l, ...);
m = UOt(m, n, i);   // 应用 PreToolUse hook 的决策（如果有）

if (m.allowed)  return { allowed: true, executionInput: o };  // allow 短路
if (m.decision === "deny") return await ... { allowed: false, ... };

// ⭐ 走到这里说明 decision === "ask"
let h = `perm_${crypto.randomUUID()}`;
await MOt(e, t, o, h, m.riskLevel, m.reason, p, s);   // emit PermissionRequested 事件

let g;
try {
  g = await LOt(e, t, o, h, m, i, s, u)              // ⭐⭐ PermissionRequest hook！
      ?? await e.permissionBroker.requestPermission(...);  // 原生 UI fallback
} catch (b) { ... }
```

**结论**：AskUserQuestion 在 v2.1.0 的决策是 `ask`，必然走到 `LOt`（PermissionRequest hook 处理函数）。

### 5.5 PermissionRequest hook 处理函数 `LOt`

`LOt`（旧版 `O$t`，offset 靠近 772888）：

```javascript
async function LOt(e, t, r, o, n, i, s, u) {
  if (!e.hookRunner) return;
  let l = await e.hookRunner.run({
    cwd: e.getWorkingDirectory(),
    hookEventName: Pr.PermissionRequest,
    mode: i,
    reason: n.reason ?? `Tool ${t.name} requires approval`,
    requestId: o,
    riskLevel: n.riskLevel,
    sessionId: e.sessionId,
    sideEffectScope: n.sideEffectScope,
    timestamp: new Date().toISOString(),
    toolCallId: t.id,
    toolInput: r,
    toolName: t.name,
    traceId: s.traceId,
    turnId: s.turnId ?? e.turnId
  }, { matchValue: t.name, matchValues: aj(t.name), signal: u });

  let c = l.permissionRequestResult;
  if (l.preventContinuation) return { decision: "deny", reason: ... };
  if (!c) {
    // hook 没返回 decision，看 hookRunner 的 permissionBehavior
    return l.permissionBehavior === "deny" ? { decision: "deny", ... }
         : l.permissionBehavior === "allow" ? { decision: "allow", ... }
         : void 0;   // 返回 undefined → 走原生 UI fallback
  }
  if (c.behavior === "deny") return { decision: "deny", reason: c.message ?? ... };

  // allow 路径
  let d = c.permissionUpdates ?? c.updatedPermissions;
  return c.updatedInput === void 0
    ? { decision: "allow", permissionUpdates: d, reason: "Allowed by PermissionRequest hook" }
    : { decision: "modify", modifiedInput: c.updatedInput, permissionUpdates: d, 
        reason: "Allowed with modified input by PermissionRequest hook" };  // ⭐ 方案 A 的入口
}
```

**方案 A 的完整路径**：hook 返回 `decision.behavior:"allow"` + `decision.updatedInput:{...answers}` → `LOt` 返回 `{decision:"modify", modifiedInput:...}` → 主流程用 `modifiedInput` 替换工具输入 → handler 拿到填好的 answers。

### 5.6 PreToolUse hook 也会被触发（方案 B 的入口）

PreToolUse hook 处理函数 `NOt`（旧版 `R$t`）：

```javascript
function NOt(e, t, r, o, n, i, s) {
  return e.hookRunner
    ? e.hookRunner.run({ hookEventName: Pr.PreToolUse, ... }, 
                       { matchValue: t.name, matchValues: aj(t.name), signal: s })
    : { additionalContexts: [] };
}
```

调用点（offset 805309，工具执行主入口 `Ljt`）：

```javascript
async function Ljt(e, t, r, o) {
  // ...
  let m = await NOt(e, s, p, i, d, u, o?.signal);   // ⭐ 无条件调用，无工具过滤
  if (m.permissionBehavior === "deny" || m.preventContinuation) return ...;
  if (m.updatedInput !== void 0) {
    p = mj({ entry: i, input: m.updatedInput, ... });  // ⭐ 方案 B 的入口：用 hook 的 updatedInput 覆盖
  }
  let h = await JOt(e, s, i, p, m, d, u, o?.signal);   // 进入权限检查
  // ...
}
```

**方案 B 的完整路径**：PreToolUse hook 返回 `permissionDecision:"allow"` + `updatedInput:{...answers}` → `Ljt` 用 updatedInput 覆盖 `p` → 进入 `JOt` → `UOt` 把 `ask` 决策转换成 `allow`（见 §5.7）→ 跳过 PermissionRequest。

**关键证据**：`NOt` 调用点（offset 805309）**没有任何工具名过滤**，对所有工具都会触发（只要 matcher 匹配）。`hookRunner.run` 内部只按 `event + matcher` 过滤，matcher 为空时匹配所有工具。

### 5.7 `UOt`：PreToolUse 决策与 checkPermission 决策的合并

`UOt`（offset 靠近 772888）：

```javascript
function UOt(e, t, r) {  // e: checkPermission 结果, t: PreToolUse hook 结果, r: mode
  if (e.decision === "deny") return e;   // deny 优先

  // PreToolUse allow + checkPermission ask → 升级为 allow
  if (t.permissionBehavior === "allow" && e.decision === "ask")
    return { ...e, allowed: true, decision: "allow", escalated: false, mode: r,
             reason: t.hookPermissionDecisionReason ?? "Tool was allowed by PreToolUse hook",
             ruleId: "hook.PreToolUse.allow" };

  // PreToolUse ask + checkPermission allow → 降级为 ask
  if (t.permissionBehavior === "ask" && e.decision === "allow")
    return { ...e, allowed: false, decision: "ask", escalated: true, mode: r, ... };

  return e;
}
```

**方案 B 的关键**：PreToolUse 返回 allow 时，会把 checkPermission 的 `ask` 升级为 `allow`，从而**跳过 PermissionRequest hook**。这就是方案 B 能工作的原因。

### 5.8 新版结论

| 问题 | 答案 |
|---|---|
| AskUserQuestion 在 v2.1.0 会触发 PermissionRequest hook 吗？ | ✅ **理论上会**（decision=ask 必然走 `LOt`） |
| AskUserQuestion 会触发 PreToolUse hook 吗？ | ✅ **理论上会**（`NOt` 调用点无工具过滤）|
| 能用 hook 注入 answers 完全接管吗？ | ✅ **理论上能**（方案 A 或 B 均可）|
| 能用 hook 阻断吗？ | ✅ 能（PermissionRequest deny 或 PreToolUse deny）|
| 旧版文档"不可行"结论是否有效？ | ❌ **已推翻**（基于对 `alwaysAllowPatternSources` 作用的错误推断）|

**⚠️ 注意**：以上都是源码层面的理论结论，**必须实测验证**（见 §6）。源码再确凿，也比不上一次真实触发有说服力。

---

## 6. 实测结果（2026-07-22 完成）✅ 全面接管成功

### 6.1 实测环境

- **ZCode 版本**：v2.1.0（11.7MB `zcode.cjs`）
- **会话模式**：yolo（实测发现 yolo 不影响 AskUserQuestion 走 hook，因为 `requiresUserInteraction` 分支优先于 `mode === yolo`）
- **操作系统**：Windows + 中文系统编码（GBK）
- **PowerShell**：5.1（`System32\WindowsPowerShell\v1.0\powershell.exe`）

### 6.2 实测过程与踩坑

实测过程中暴露了 **PowerShell 5.1 在中文 Windows 上的 4 层编码陷阱**（详见 [02-踩坑记录.md 坑 9](./02-踩坑记录.md#坑-9powershell-51-在中文-windows-上的4-层编码地狱--)）：

1. ps1 文件无 BOM → 中文注释乱码破坏语法
2. stdin 用 GBK 解码 UTF-8 → JSON 解析失败
3. Invoke-RestMethod 用 GBK 解码 HTTP 响应 → answers 中文乱码
4. OutputEncoding 仍是 GBK → hook stdout 输出中文又乱码

每层都修了之后，实测字节级验证：

| 层 | 字节 | 状态 |
|---|---|---|
| 浏览器提交 "黄色" | `e9 bb 84 e8 89 b2` | ✅ 正确 UTF-8 |
| bus 转发给 hook | `e9 bb 84 e8 89 b2` | ✅ |
| hook `$rawBytes` | `e9 bb 84 e8 89 b2` | ✅ |
| hook `$resp.answers` 字符串 | `黄色` | ✅ |
| hook stdout 字节 | `e9 bb 84 e8 89 b2` | ✅ |

### 6.3 实测验证的能力矩阵

| 能力 | 状态 | 证据 |
|---|---|---|
| AskUserQuestion 触发 PreToolUse hook | ✅ | trace log 中可见（PreToolUse 事件 toolName=AskUserQuestion）|
| AskUserQuestion 触发 PermissionRequest hook | ✅ | trace log 中可见（PermissionRequest 事件含 requestId）|
| yolo 模式下 AskUserQuestion 仍走 hook | ✅ | 实测会话 mode=yolo，但 hook 仍触发（`requiresUserInteraction` 优先）|
| UI 渲染卡片（含 Other 自定义输入） | ✅ | 用户在浏览器看到卡片并操作 |
| 单选 Other 替换语义 | ✅ | 用户测试通过（用户操作：先 Other 再改选 A，提交为 a）|
| 单选 Other 输入文本 | ✅ | 用户操作：输入"我的自定义"，answer 为输入文本 |
| 多选 Other 与预定义共存 | ✅ | 用户测试通过（勾 X + Other 输入文本，answer 为 "x, 文本"）|
| 多选 Other 空输入校验 | ✅ | 用户测试通过（选 Other 不输入被 alert 阻止）|
| 中文 answers 完整传输 | ✅ | 字节级验证（e9 bb 84 e8 89 b2 = 黄色）|
| hook 注入 `decision.updatedInput.answers` | ✅ | schema 完整，符合 v2.1.0 schema |
| **ZCode 原生 UI 不弹出**（完全接管） | ✅ | 用户全程在浏览器操作，没看到 ZCode 原生弹窗 |

### 6.4 旧版 v1.x "AskUserQuestion 不可行" 结论的真正根因

实测推翻了旧版 v1.x 文档 §4 的结论。**根因不是源码不支持 hook，而是 PowerShell 5.1 编码 bug 让 hook 静默失败**：

```
ZCode 调用 hook (UTF-8 stdin)
   ↓
PowerShell 5.1 用 GBK 解码 stdin
   ↓
中文 toolInput（questions/options）字节被破坏
   ↓
ConvertFrom-Json 报"应为 : 或 }"
   ↓
hook 走 catch 分支，静默 exit 0（没向 bus 发事件）
   ↓
bus 收不到事件 → UI 不显示卡片
   ↓
hook 没返回 decision → ZCode fallback 到原生 UI
   ↓
看起来"hook 没被调用"
```

旧版文档基于这个表象得出"AskUserQuestion 不走 hook"的错误结论。

### 6.5 最终结论

> ✅ **AskUserQuestion 完全可以用 hook 接管**。v2.1.0 端到端验证：hook 触发、UI 渲染、用户作答（含中文 Other 输入）、answers 注入、原生 UI 不弹，**全部跑通**。

后续工作：
1. 已完成产品化决策（Tauri 框架，见 [README](../README.md)）
2. 进入 Tauri 壳包装阶段（前端代码 `ui/index.html` 零迁移）
3. 增加系统集成：托盘 / 置顶 / 开机自启
4. 增加规则引擎 + SQLite 历史持久化

### 6.6 回滚方案（备用）

实测失败不影响 PoC 现有能力（PermissionRequest 接管 Write/Edit/Bash 已验证）。
- `.last-backup` 记录了原 config 路径，`uninstall.ps1` 一键恢复
- hook 脚本失败时 fail-open（`exit 0` 不阻断工具执行）

---

## 7. 关键源码位置索引（v2.1.0）

> 旧版的 offset（见 §8）在新版 11.7MB 的 `zcode.cjs` 中**已全部失效**。下表是 v2.1.0 的新 offset，供后续查询。

| 内容 | 符号名（新版） | 旧版符号名 | v2.1.0 offset |
|---|---|---|---|
| HookEventName 枚举 | `Pr` | `Wr` | ~3047900（`Pr={SessionStart:...}`) |
| PermissionDecision 联合类型 | `ubn` | `Ban` | ~3048050 |
| hookSpecificOutput discriminatedUnion | `lbn` | `Uan` | ~3048200 |
| 顶层 HookOutput schema | （`ySi`/`SMt` 附近）| `CCt` | ~3048800 |
| HookConfig 顶层 schema | `ySi` | `KYo` | ~11239719 |
| PermissionService.checkPermission | （Vg 类方法）| （q$t 内联调用）| 3139519 |
| `w7t`（PlanMode 工具特殊规则）| `w7t` | —（新版新增？）| ~3139400 |
| resolveCapability | （Vg 类方法）| — | ~3139700 |
| 工具执行主入口 `Ljt` | `Ljt` | （旧版无对应名）| 805309（NOt 调用点）|
| PreToolUse hook 处理 `NOt` | `NOt` | `R$t` | ~790000 |
| PermissionRequest hook 处理 `LOt` | `LOt` | `O$t` | ~790000（紧邻 NOt）|
| PostToolUse hook 处理 `BOt` | `BOt` | — | ~790000 |
| `UOt`（PreToolUse 决策合并） | `UOt` | —（旧版内联）| ~772888（JOt 内） |
| AskUserQuestion 工具注册 | `tUt` | `SDt` | ~2985400 |
| AskUserQuestion handler | `RPn` | `Dgn` | 2985196 |
| AskUserQuestion 输入 schema | `XDt`/`QDt` | `C5`/`GTt` | ~2985000 |
| hookRunner.run 实现 | （HookRunner 类方法）| — | 3018357 |
| matcher 匹配函数 `w6n` | `w6n` | — | ~3018000 |

### 查找方法

```bash
# 用 node 精确搜（grep 可能因编码失效）
node -e "
const fs = require('fs');
const c = fs.readFileSync('C:/Tools/ZCode/resources/glm/zcode.cjs', 'utf8');
const idx = c.indexOf('checkPermission(t,r,o,n)');
console.log(c.slice(idx, idx + 1500));
"
```

---

## 8. 旧版源码位置索引（v1.x，**已失效，仅作历史参考**）

> 这些 offset 对应的是旧版 8.8MB 的 `zcode.cjs`，新版已全部移位。保留是为了让旧版文档的引用还能溯源。

| 内容 | 旧版符号名 | v1.x offset |
|---|---|---|
| 事件枚举 `Wr` | `Wr` | ~575692 |
| Ban schema（decision 类型）| `Ban` | ~576165 |
| Uan schema（hookSpecificOutput 联合类型）| `Uan` | ~576564 |
| KYo schema（hooks 配置 schema）| `KYo` | ~578415 |
| `$$t` (emit PermissionRequested) | `$$t` | ~735823 |
| `dke` (emit PermissionResolved) | `dke` | ~736766 |
| `O$t` (PermissionRequest hook 处理) | `O$t` | ~739649 |
| `q$t` (权限决策入口) | `q$t` | ~746531 |
| `R$t` (PreToolUse hook 处理) | `R$t` | ~779286 |
| PreToolUse → updatedInput 注入逻辑 | — | ~779400 |
| PermissionRequest → modifiedInput 注入 | — | ~740231 |

---

## 9. 教训与方法论

这次结论反转暴露的几个问题，值得记录：

### 9.1 "字段存在 ≠ 字段被使用"

旧版看到 `alwaysAllowPatternSources:["toolName"]` 就推断"会让 checkPermission 放行"，但实际上：
- `checkPermission` 内部**根本没有读取这个字段**
- 这个字段是给 `permissionBroker`（原生 UI 层）用的，决定 UI 上是否显示"始终允许"按钮

**教训**：看到元数据字段不要臆测用途，必须找到字段的**实际读取点**。

### 9.2 "实测 +0"可能有多重原因

旧版实测"总线 events +0"就下结论"hook 不触发"，但可能的原因还包括：
- hook 脚本本身语法错误没执行到发送事件那步
- matcher 配置错误导致 hook 没匹配
- 总线进程没运行
- 网络问题

**教训**：实测要在 hook 脚本入口加文件日志（最贴近"hook 进程是否启动"的事实），不能只看下游总线。

### 9.3 源码分析必须覆盖完整决策链

旧版只看了 `q$t` 函数和工具注册元数据，没深入 `checkPermission` 的内部优先级链。新版分析补上了这一环，才发现 `requiresUserInteraction` 分支才是 AskUserQuestion 的实际决策点。

**教训**：分析权限决策要完整追踪 `checkPermission` 内部的每一条分支，不能停在调用点。

---

## 10. 后续工作

§6 实测已完成（2026-07-22），AskUserQuestion 接管能力已端到端验证通过。当前 PoC 阶段告一段落，后续可能的方向：

1. **PermissionRequest modify 能力验证**（见 README 能力矩阵 "⏳ 待验证" 项）—— `updatedInput` 改写普通工具的命令，schema 已挖到但未实测
2. **基于本 PoC 的产品化**（非当前范围，单独规划）：
   - 桌面壳包装现有 UI（前端代码可零迁移）+ 系统集成（托盘/置顶/开机自启）+ 规则引擎 + SQLite 持久化
   - hook 探针本身已经稳定，产品化主要工作在桌面壳和周边能力
3. **多会话区分**——当前 PoC 所有 sessionId 混在一起，产品化时需按 sessionId 隔离卡片流
