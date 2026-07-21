// ============================================================
// test-ui-other.js
// 一键触发 AskUserQuestion 测试卡片（含 Other 自定义输入场景）
// ------------------------------------------------------------
// 这个脚本模拟 ZCode 调用 hook 的方式：
//   1. spawn PowerShell 执行 hook-dispatch.ps1
//   2. 通过 stdin 喂入 PermissionRequest + AskUserQuestion 事件
//   3. hook 会向 bus 请求决策，bus 推给 UI，UI 渲染卡片
//   4. 用户在浏览器（http://127.0.0.1:7777/）操作卡片并提交
//   5. bus 把 answers 回传给 hook，hook 用 updatedInput 包装后返回 stdout
//   6. 这个脚本捕获 stdout，解析并校验 answers
//
// 用法： node test-ui-other.js
// 前置： bus/server.js 必须在运行，浏览器要打开 http://127.0.0.1:7777/
// ============================================================

const { spawn } = require('child_process');
const path = require('path');

const PS_EXE = 'C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
const SCRIPT = path.join(__dirname, 'hook-dispatch.ps1');
const requestId = `perm_uitest_${Date.now()}`;

const input = {
  hookEventName: 'PermissionRequest',
  sessionId: 'sess_uitest',
  turnId: 'turn_uitest',
  toolCallId: 'call_uitest',
  requestId,
  toolName: 'AskUserQuestion',
  toolInput: {
    questions: [
      // Q1: 单选 + Other —— 测试 Other 选中后改选普通项，应只提交普通项
      { question: 'Q1-单选-Other替换语义?', header: 't1',
        options: [{value:'a',label:'选项A'},{value:'b',label:'选项B'}] },
      // Q2: 单选 + Other —— 测试 Other 输入文本作为 answer
      { question: 'Q2-单选-Other输入?', header: 't2',
        options: [{value:'opt1',label:'预定义1'},{value:'opt2',label:'预定义2'}] },
      // Q3: 多选 + Other —— 测试 Other 与 X 共存，answer 用 ', ' 拼接
      { question: 'Q3-多选-Other共存?', header: 't3', multiSelect: true,
        options: [{value:'x',label:'X'},{value:'y',label:'Y'}] },
      // Q4: 多选 + Other —— 测试 Other 校验（选 Other 但不输入应被 alert 阻止）
      { question: 'Q4-多选-Other校验?', header: 't4', multiSelect: true,
        options: [{value:'p',label:'P'},{value:'q',label:'Q'}] }
    ]
  },
  mode: 'build',
  riskLevel: 'low',
  sideEffectScope: 'userInteraction',
  reason: 'UI Other 测试',
  cwd: __dirname,
  timestamp: new Date().toISOString(),
  traceId: 'trace_uitest'
};

console.log('=== AskUserQuestion Other 测试 ===');
console.log('requestId:', requestId);
console.log('');
console.log('测试用例（请在浏览器中操作 http://127.0.0.1:7777/）：');
console.log('  Q1 (单选): 先勾「其他」输入任意文字，再改勾「选项A」 → 期望最终 answer = "a"');
console.log('  Q2 (单选): 勾「其他」并输入 "我的自定义" → 期望 answer = "我的自定义"');
console.log('  Q3 (多选): 勾「X」+ 勾「其他」输入 "另一项" → 期望 answer = "x, 另一项"');
console.log('  Q4 (多选): 勾「其他」但不输入 → 期望 alert 阻止；然后输入文本 + 勾 P 才能提交');
console.log('');
console.log('等待 UI 操作...（hook 阻塞中）');
console.log('');

const child = spawn(PS_EXE, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', SCRIPT], {
  stdio: ['pipe', 'pipe', 'pipe']
});

let stdout = '';
let stderr = '';
child.stdout.on('data', d => { stdout += d; });
child.stderr.on('data', d => { stderr += d; process.stderr.write('[hook stderr] ' + d); });

child.stdin.write(JSON.stringify(input));
child.stdin.end();

child.on('close', code => {
  console.log('');
  console.log('=== hook 进程退出，exit code:', code, '===');

  if (stderr) {
    console.log('⚠️ hook stderr 有内容（可能不影响结果）：');
    console.log(stderr.toString());
  }

  if (!stdout.trim()) {
    console.log('❌ hook 没有输出 stdout —— 检查 .hook-trace.log');
    return;
  }

  console.log('=== hook stdout（这就是 ZCode 会收到的 JSON） ===');
  console.log(stdout.trim());

  // 解析并提取 answers
  try {
    const out = JSON.parse(stdout);
    const decision = out.hookSpecificOutput?.decision;
    if (!decision || decision.behavior !== 'allow') {
      console.log('❌ 异常：decision.behavior 不是 allow');
      return;
    }
    const answers = decision.updatedInput?.answers;
    if (!answers) {
      console.log('❌ 异常：updatedInput.answers 缺失');
      return;
    }

    console.log('');
    console.log('=== 提取的 answers ===');
    for (const [q, a] of Object.entries(answers)) {
      console.log(`  ${q} => "${a}"`);
    }

    console.log('');
    console.log('=== 校验提示（请人工核对） ===');
    console.log(`  Q1: 期望不包含 __OTHER__（实际: "${answers['Q1-单选-Other替换语义?'] ?? '<未提交>'}")`);
    console.log(`  Q2: 期望是用户在 Other 输入框里填的文本（实际: "${answers['Q2-单选-Other输入?'] ?? '<未提交>'}")`);
    console.log(`  Q3: 期望形如 "x, <Other文本>"（实际: "${answers['Q3-多选-Other共存?'] ?? '<未提交>'}")`);
    console.log(`  Q4: 看 Other 是否有文本（实际: "${answers['Q4-多选-Other校验?'] ?? '<未提交>'}")`);
  } catch (e) {
    console.log('❌ 解析 hook stdout 失败:', e.message);
  }
});

child.on('error', e => {
  console.error('❌ spawn 失败:', e);
});
