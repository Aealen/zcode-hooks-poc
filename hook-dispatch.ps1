# ============================================================
# hook-dispatch.ps1
# ZCode hook probe -> forward events to local bus
#
# 处理两类事件：
#   1. PermissionRequest -> 阻塞等 UI 决策
#      a) AskUserQuestion：走"方案 A"——用 decision.updatedInput 注入 answers
#      b) 其他工具（Write/Edit/Bash）：走 allow/deny
#   2. 非 PermissionRequest（PreToolUse/PostToolUse/Stop）：fire-and-forget
#
# 详细日志写入 .hook-trace.log（每次 hook 触发都记录，便于排查）
# ============================================================

$ErrorActionPreference = 'Continue'
$BUS = 'http://127.0.0.1:7777'

# 定位脚本所在目录：$PSScriptRoot 在某些调用方式下（如 stdin 重定向 + -Command）为空
# 优先用 $PSScriptRoot（-File 模式下正常），兜底用 $MyInvocation.MyCommand.Path
$ScriptDir = $PSScriptRoot
if (-not $ScriptDir) {
    try {
        $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    } catch {
        # $MyInvocation.MyCommand.Path 在 stdin 重定向模式下可能为空，忽略错误
    }
}
if (-not $ScriptDir) { $ScriptDir = 'C:\Projects\zcode-hooks-poc' }  # 最终兜底
$TraceLog = Join-Path $ScriptDir '.hook-trace.log'

# ---------- 日志函数 ----------
# 每行一个 JSON，便于后续 node/jq 解析
# 用 .NET API 直接写文件，避免 Add-Content 在 stdin 重定向环境下的"流不可读"问题
# 关键：$TraceLog 作为参数显式传入，彻底绕开 PowerShell 函数作用域问题
function Write-Trace {
    param(
        [string]$Event,
        [string]$Tool,
        [string]$ToolCallId,
        [string]$Stage,           # enter / branch / response / error
        [string]$Message,
        [hashtable]$Extra = @{}
    )
    try {
        if ([string]::IsNullOrEmpty($TraceLog)) { return }
        $entry = @{
            ts          = (Get-Date).ToString('o')
            pid         = $PID
            event       = $Event
            tool        = $Tool
            toolCallId  = $ToolCallId
            stage       = $Stage
            message     = $Message
            extra       = $Extra
        }
        $line = $entry | ConvertTo-Json -Compress -Depth 5
        [System.IO.File]::AppendAllText($TraceLog, $line + "`n", [System.Text.UTF8Encoding]::new($false))
    } catch {
        # 日志是诊断辅助，不是关键路径——静默失败，绝不能影响 hook 主流程
        # 如果日志写不出来，可从 ZCode 日志（~/.zcode/cli/log/）的 hook.run.failed 事件排查
    }
}

# ---------- HTTP 调用 ----------
# ⭐ 关键：PowerShell 5.1 的 Invoke-RestMethod / HttpWebRequest 默认用系统编码（GBK）解码响应，
# 但 bus 返回的是 UTF-8。必须用底层控制：DownloadData 拿原始字节，再用 UTF-8 显式解码。
# 测试验证：bus 返回 "黄色" 的字节是 e9 bb 84 e8 89 b2（正确 UTF-8），
#   Invoke-RestMethod → 乱码 ef bf bd ef bf bd c9 ab（被 GBK 错读后重新编码）
#   WebClient.DownloadData + UTF8.GetString → 正确 "黄色"
function Send-Event {
    param([string]$Body)
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Encoding = [System.Text.UTF8Encoding]::new($false)
        $wc.Headers.Add('Content-Type', 'application/json; charset=utf-8')
        $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $wc.UploadData("$BUS/event", 'POST', $utf8Body) | Out-Null
    } catch {}
}

function Ask-Permission {
    param([string]$Body)
    # 用 WebClient.DownloadData 拿原始字节，再用 UTF-8 显式解码
    # 这是绕过 PowerShell 5.1 HTTP 栈默认编码的最可靠方式
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('Content-Type', 'application/json; charset=utf-8')
    $utf8Body = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $rawBytes = $wc.UploadData("$BUS/perm/ask", 'POST', $utf8Body)
    $rawResp = [System.Text.Encoding]::UTF8.GetString($rawBytes)
    return ($rawResp | ConvertFrom-Json)
}

# ============================================================
# 入口：读 stdin
# ============================================================
Write-Trace -Event '?' -Tool '?' -ToolCallId '?' -Stage 'enter' -Message 'hook process started'

# ⭐ 关键：PowerShell 5.1 默认 stdin/stdout 编码是 GBK（中文 Windows），
# 但 ZCode 用 UTF-8 写入 stdin，也期望 UTF-8 输出 stdout。
# 必须同时设置 InputEncoding 和 OutputEncoding 为 UTF-8，否则：
#   - 输入：中文 toolInput 会乱码，破坏 JSON 结构（v1.x "hook 不触发" 误判的根因）
#   - 输出：含中文的 decision.updatedInput.answers 会被 GBK 重新编码后变成乱码
try {
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [Console]::InputEncoding = $utf8NoBom
    [Console]::OutputEncoding = $utf8NoBom
    $OutputEncoding = $utf8NoBom  # PowerShell 自己的 $OutputEncoding 变量
} catch {}

try {
    $rawInput = [Console]::In.ReadToEnd()
} catch {
    Write-Trace -Event '?' -Tool '?' -ToolCallId '?' -Stage 'error' -Message "stdin read failed: $_"
    exit 0
}

if ([string]::IsNullOrWhiteSpace($rawInput)) {
    Write-Trace -Event '?' -Tool '?' -ToolCallId '?' -Stage 'error' -Message 'stdin empty'
    exit 0
}

# dump 原始 stdin 前 500 字节到独立文件，便于诊断编码/格式问题
try {
    $preview = if ($rawInput.Length -gt 500) { $rawInput.Substring(0, 500) } else { $rawInput }
    [System.IO.File]::AppendAllText($TraceLog + '.raw', "=== $(Get-Date -Format 'o') pid=$PID len=$($rawInput.Length) ===`n$preview`n---`n", [System.Text.UTF8Encoding]::new($false))
} catch {}

try {
    $event = $rawInput | ConvertFrom-Json
} catch {
    Write-Trace -Event '?' -Tool '?' -ToolCallId '?' -Stage 'error' -Message "JSON parse failed: $_"
    exit 0
}

$eventName   = $event.hookEventName
$toolName    = $event.toolName
$toolCallId  = $event.toolCallId
$requestId   = $event.requestId

Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'parsed' -Message "requestId=$requestId" -Extra @{
    mode       = $event.mode
    riskLevel  = $event.riskLevel
    requestId  = $requestId
}

if (-not $eventName) {
    Write-Trace -Event '?' -Tool $toolName -ToolCallId $toolCallId -Stage 'error' -Message 'missing hookEventName'
    exit 0
}

# ============================================================
# 非 PermissionRequest：fire-and-forget（PreToolUse/PostToolUse/Stop）
# ============================================================
if ($eventName -ne 'PermissionRequest') {
    Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'branch' -Message 'non-blocking event, fire-and-forget'
    Send-Event -Body $rawInput
    exit 0
}

# ============================================================
# PermissionRequest：阻塞等 UI 决策
# ============================================================
Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'branch' -Message 'PermissionRequest, asking bus'

try {
    $resp = Ask-Permission -Body $rawInput
    Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'bus-response' -Message 'got response from bus' -Extra @{
        hasAnswers          = ($null -ne $resp.answers)
        hasPermissionDecision = ($null -ne $resp.permissionDecision)
        keys                = ($resp.PSObject.Properties.Name -join ',')
    }

    # ---------- 分支 A：AskUserQuestion（方案 A：updatedInput 注入 answers）----------
    if ($toolName -eq 'AskUserQuestion') {
        Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'branch' -Message 'AskUserQuestion path (方案 A)'

        if ($null -eq $resp.answers) {
            # UI 没回传 answers（可能 UI 未渲染卡片、用户未提交、或总线异常）
            # fail-open：返回 allow 不改写输入，让 ZCode 走原生 UI
            Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'response' -Message 'no answers from bus, fail-open (allow without updatedInput)'
            $output = @{
                hookSpecificOutput = @{
                    hookEventName = 'PermissionRequest'
                }
            } | ConvertTo-Json -Compress -Depth 5
            [Console]::Out.Write($output)
            [Console]::Out.Flush()
            exit 0
        }

        # 构造 updatedInput = 原始 questions + UI 填入的 answers
        $questions = $event.toolInput.questions
        $updatedInput = @{
            questions = $questions
            answers   = $resp.answers
        }

        # PermissionRequest 返回 schema（v2.1.0 验证，见 docs/03 §3.4）：
        # {hookSpecificOutput:{hookEventName:"PermissionRequest",decision:{behavior:"allow",updatedInput:{...}}}}
        $output = @{
            hookSpecificOutput = @{
                hookEventName = 'PermissionRequest'
                decision      = @{
                    behavior     = 'allow'
                    updatedInput = $updatedInput
                }
            }
        } | ConvertTo-Json -Compress -Depth 10

        Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'response' -Message '方案 A: returning allow + updatedInput with answers' -Extra @{
            answerKeys = ($resp.answers.PSObject.Properties.Name -join ',')
            outputLen  = $output.Length
        }

        [Console]::Out.Write($output)
        [Console]::Out.Flush()
        exit 0
    }

    # ---------- 分支 B：普通工具（Write/Edit/Bash）走 allow/deny ----------
    $userDecision = $resp.permissionDecision
    Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'branch' -Message "normal tool path, decision=$userDecision"

    $decisionObj = if ($userDecision -eq 'deny') {
        @{ behavior = 'deny'; message = 'Denied by ZCode Hook PoC' }
    } else {
        @{ behavior = 'allow' }
    }

    $output = @{
        hookSpecificOutput = @{
            hookEventName = 'PermissionRequest'
            decision      = $decisionObj
        }
    } | ConvertTo-Json -Compress -Depth 5

    [Console]::Out.Write($output)
    [Console]::Out.Flush()

    Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'response' -Message "returned decision=$userDecision"

    if ($userDecision -eq 'deny') { exit 2 }
    exit 0
} catch {
    Write-Trace -Event $eventName -Tool $toolName -ToolCallId $toolCallId -Stage 'error' -Message "exception in PermissionRequest flow: $_"
    # fail-open：总线挂了不阻断用户工具
    exit 0
}
