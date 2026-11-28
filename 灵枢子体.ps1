# ============================================================
#  灵枢 · 子体
#  在对方这台机器上：同步主人的普通资料 → 本地资料库
#  再起一个本地小服务（默认 127.0.0.1:54599），打开就是
#  资料库 / 建议库 / 聊天室 三个页签。
#
#  用法：
#    灵枢子体.ps1 -只同步      只拉资料，不起服务
#    灵枢子体.ps1              同步 + 起服务（浏览器开 127.0.0.1:54599）
#    灵枢子体.ps1 -静默        同上，但不打印横幅（给 bat 后台调用）
#
#  只存对方自己的东西：主人的主记忆、本机对话一律不落进来。
# ============================================================

param([switch]$静默, [int]$Port = 54599, [switch]$只同步)

$ErrorActionPreference = 'Continue'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Sub  = Join-Path $Here '灵枢子体'
$Data = Join-Path $Sub 'data'
$Docs = Join-Path $Data 'docs'
$ChatFile = Join-Path $Sub '聊天记录.jsonl'
$SuggFile = Join-Path $Sub '我的建议.jsonl'
$CfgPath = Join-Path $Here '接入配置.json'

function Say($t) { if (-not $静默) { Write-Host $t } }

if (-not (Test-Path -LiteralPath $CfgPath)) {
    Say "找不到 接入配置.json，先把它和本脚本放一起"
    exit 1
}
$cfg = Get-Content -LiteralPath $CfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$srv  = [string]$cfg.host
$prt  = [int]$cfg.port
$tok  = [string]$cfg.token
$user = [string]$cfg.username
$pass = [string]$cfg.password
$who  = if ($cfg.name) { [string]$cfg.name } else { $env:COMPUTERNAME }
if (-not $prt) { $prt = 54505 }
if (-not $srv) { $srv = '127.0.0.1' }
$Base = "http://${srv}:${prt}"
$Hdr  = @{ 'x-dsh-token' = $tok }

# ---------- 账号密码登录：拿令牌；令牌失效时自动重登 ----------
function 保存配置 {
    try { ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $CfgPath -Encoding UTF8 } catch { }
}
function 登录 {
    if (-not $user -or -not $pass) {
        Say "配置里没有账号密码：先跑一次 接入自检.ps1 注册/登录"
        return $false
    }
    $bodyObj = @{ username = $user; password = $pass; nickname = $who }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($bodyObj | ConvertTo-Json -Compress))
    try {
        $req = [System.Net.HttpWebRequest]::Create("$Base/access/login")
        $req.Method = 'POST'
        $req.ContentType = 'application/json; charset=utf-8'
        $req.Timeout = 20000
        $rs = $req.GetRequestStream(); $rs.Write($bytes, 0, $bytes.Length); $rs.Close()
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $jr = ($sr.ReadToEnd() | ConvertFrom-Json); $sr.Close(); $resp.Close()
        if ($jr.ok -and $jr.token) {
        $script:tok = [string]$jr.token
            $script:Hdr = @{ 'x-dsh-token' = $script:tok }
            $cfg.token = $script:tok
            保存配置
            return $true
        }
        Say ("登录失败：" + $(if ($jr.err) { $jr.err } else { '无响应' }))
    } catch {
        Say ("登录连不上：" + $_.Exception.Message)
    }
    return $false
}
# 启动时若没令牌，先登录一次
if (-not $tok) { [void](登录) }

New-Item -ItemType Directory -Force -Path $Docs | Out-Null

function 写json($p, $o) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 6), $enc)
}

function 取($url) {
    # 主人那边有频控：失败就退避重试；令牌失效（401/403）重登一次再试
    for ($i = 0; $i -lt 4; $i++) {
        try {
            return Invoke-RestMethod -Uri $url -Headers $Hdr -TimeoutSec 40 -ErrorAction Stop
        } catch {
            $code = 0
            try { $code = [int]$_.Exception.Response.StatusCode.value__ } catch { }
            if (($code -eq 401 -or $code -eq 403) -and $i -eq 0) { [void](登录) }
            Start-Sleep -Milliseconds (600 * ($i + 1))
        }
    }
    return $null
}

# ---------- 同步：只拉普通资料里的文本 ----------
function 同步 {
    if (-not $tok) {
        Say "还没有登录：先跑一次 接入自检.ps1 注册/登录"
        return 0
    }
    $items = @()
    $list = 取 "$Base/cube/files?limit=1000"
    if (-not $list) {
        Say "同步失败（拉不到清单）"
        return 0
    }
    # 一次 500 条装不完，按盒再各拉一遍，凑全
    $all = @{}
    foreach ($f in @($list.files)) { $all[[string]$f.rel] = $f }
    foreach ($b in @($list.boxes)) {
        $sub = 取 ("$Base/cube/files?limit=1000&box=" + [uri]::EscapeDataString([string]$b))
        if ($sub) { foreach ($f in @($sub.files)) { $all[[string]$f.rel] = $f } }
    }
    $ok = 0
    $fail = 0
    foreach ($f in @($all.Values)) {
        $name = [string]$f.name
        if ($name -notmatch '\.(md|txt|json|csv|log|yml|yaml|ini|html)$') { continue }
        $rel = [string]$f.rel
        $safe = [System.BitConverter]::ToString(
            [System.Security.Cryptography.MD5]::Create().ComputeHash(
                [System.Text.Encoding]::UTF8.GetBytes($rel))).Replace('-', '').ToLower().Substring(0, 16)
        $p = Join-Path $Docs ($safe + '.txt')
        if (-not (Test-Path -LiteralPath $p)) {
            $r = 取 ("$Base/cube/read?rel=" + [uri]::EscapeDataString($rel))
            if ($r) {
                Set-Content -LiteralPath $p -Value ([string]$r.text) -Encoding UTF8
            } else {
                $fail++
                continue
            }
        }
        $ok++
        $items += [pscustomobject]@{
            box = [string]$f.box; name = $name; size = $f.size
            rel = $rel; file = $safe; added = [string]$f.added
        }
    }
    写json (Join-Path $Data 'index.json') @{ items = @($items); at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') }
    $meta = [pscustomobject]@{
        synced_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        docs = $items.Count; boxes = (@($list.boxes) | Measure-Object).Count
        core_hidden = [int]$list.core_hidden; failed = $fail; from = $Base
    }
    写json (Join-Path $Data 'meta.json') $meta
    if ($fail -gt 0) { Say ("有 $fail 篇这次没拉下来（多半是频控），再跑一次会补上") }
    return $items.Count
}

$n = 同步
Say ("已同步 $n 篇资料 → " + $Docs)
if ($只同步) { exit 0 }

# ---------- 本地界面 ----------
$Html = @'
<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>灵枢 · 子体</title>
<style>
:root{--bg:#070c14;--pnl:#0e1723;--line:#1d2c3d;--fg:#d8e6f2;--dim:#7f94a8;--acc:#57d2c8;--acc2:#8ea9ff}
*{box-sizing:border-box}
body{margin:0;background:radial-gradient(1200px 700px at 15% -10%,#10243a 0%,#070c14 55%,#05080e 100%);
color:var(--fg);font:14px/1.6 "Microsoft YaHei",system-ui,sans-serif;height:100vh;display:flex;flex-direction:column}
header{padding:14px 22px;border-bottom:1px solid var(--line);display:flex;align-items:center;gap:14px;flex-wrap:wrap}
h1{margin:0;font-size:19px;letter-spacing:2px;color:#eaf4ff}
.tag{font-size:12px;color:var(--dim)}
.tabs{display:flex;gap:6px;margin-left:auto}
.tab{padding:6px 14px;border:1px solid var(--line);border-radius:8px;background:#0b1522;color:var(--dim);cursor:pointer}
.tab.on{border-color:var(--acc);color:var(--acc)}
main{flex:1;display:flex;overflow:hidden}
.side{width:34%;min-width:300px;border-right:1px solid var(--line);display:flex;flex-direction:column}
.pane{flex:1;display:flex;flex-direction:column}
.bar{padding:10px 12px;display:flex;gap:8px;border-bottom:1px solid var(--line)}
input,textarea,button{font:inherit;color:var(--fg);background:#0b1522;border:1px solid var(--line);border-radius:8px;padding:7px 10px;outline:none}
input:focus,textarea:focus{border-color:var(--acc)}
button{background:var(--acc);color:#04121a;font-weight:700;cursor:pointer;border:none;padding:7px 14px}
button.ghost{background:#0b1522;color:var(--dim);border:1px solid var(--line);font-weight:400}
.list{overflow:auto;flex:1}
.item{padding:9px 12px;border-bottom:1px solid #131f2c;cursor:pointer}
.item:hover{background:#0d1a28}
.item b{color:#cfe3f5;font-weight:600}
.item small{color:var(--dim);display:block}
.doc{flex:1;overflow:auto;padding:16px 20px;white-space:pre-wrap;font-size:13.5px;color:#c8dcee}
.chat{flex:1;overflow:auto;padding:14px 18px;display:flex;flex-direction:column;gap:10px}
.msg{max-width:78%;padding:9px 13px;border-radius:10px;border:1px solid var(--line);background:#0d1a28}
.msg.me{margin-left:auto;background:#132b3a;border-color:#1f4a55}
.msg small{display:block;color:var(--dim);font-size:11.5px;margin-bottom:3px}
.foot{padding:10px 14px;border-top:1px solid var(--line);display:flex;gap:8px}
.foot textarea{flex:1;height:44px;resize:none}
.hint{color:var(--dim);font-size:12px;padding:8px 14px}
</style></head><body>
<header>
  <h1>灵枢 · 子体</h1>
  <span class="tag" id="meta">正在读本地资料库…</span>
  <div class="tabs">
    <div class="tab on" data-t="docs">资料库</div>
    <div class="tab" data-t="chat">聊天室</div>
    <div class="tab" data-t="sugg">建议库</div>
    <div class="tab" data-t="room">AI 聊天室</div>
    <div class="tab" data-t="pay">充值</div>
  </div>
</header>
<main>
  <div class="side" id="side1">
    <div class="bar"><input id="q" placeholder="筛：快照 / 未至 / 电路" style="flex:1"><button id="btnSync" class="ghost">同步</button></div>
    <div class="list" id="list"></div>
  </div>
  <div class="pane" id="side2">
    <div class="doc" id="doc">左边点一份看正文。这里只放主人放行的普通资料，核心资料你看不到。</div>
  </div>
  <iframe id="roomFrame" src="about:blank" style="display:none;flex:1;border:0;width:100%;height:100%"></iframe>
</main>
<div class="foot" id="chatFoot" style="display:none">
  <textarea id="msg" placeholder="跟未至说一句…（回车发送）"></textarea>
  <button id="send">发送</button>
</div>
<div class="hint" id="hint">聊天室借未至的性格，但不带主人的记忆；你的话只记在你自己这台机器上。</div>
<script>
var cur = 'docs';
var IDX = [], META = {};
function el(id){return document.getElementById(id)}
function esc(s){return String(s==null?'':s).replace(/[&<>]/g,function(c){return({'&':'&amp;','<':'&lt;','>':'&gt;'})[c]})}
function fmtSize(n){n=Number(n||0); if(n>=1048576) return (n/1048576).toFixed(1)+' MB'; if(n>=1024) return Math.round(n/1024)+' KB'; return n+' B'}
function get(u,cb){fetch(u).then(function(r){return r.json()}).then(cb).catch(function(e){cb({ok:false,error:String(e)})})}
function post(u,body,cb){fetch(u,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(body)}).then(function(r){return r.json()}).then(cb).catch(function(e){cb({ok:false,error:String(e)})})}

function loadMeta(){
  get('/api/meta', function(m){
    META = m || {};
    el('meta').textContent = '同步于 ' + (META.synced_at||'—') + ' ｜ 资料 ' + (META.docs||0) + ' 篇 ／ ' +
      (META.boxes||0) + ' 盒 ｜ 核心 ' + (META.core_hidden||0) + ' 份未放行 ｜ ' + (META.from||'');
  });
  get('/api/index', function(j){ IDX = (j && j.items) ? j.items : []; renderList(); });
}
function renderList(){
  var q = el('q').value.trim();
  var rows = IDX.filter(function(f){
    if(!q) return true;
    return ((f.name||'')+(f.box||'')+(f.rel||'')).indexOf(q) >= 0;
  });
  var h = '';
  rows.slice(0, 400).forEach(function(f){
    h += '<div class="item" data-f="'+esc(f.file)+'" data-n="'+esc(f.name)+'"><b>'+esc(f.name)+'</b>'+
         '<small>'+esc(f.box)+' · '+fmtSize(f.size)+'</small></div>';
  });
  el('list').innerHTML = h || '<div class="item"><small>没有匹配的资料</small></div>';
}
el('list').addEventListener('click', function(e){
  var it = e.target.closest('.item'); if(!it) return;
  var f = it.getAttribute('data-f'); if(!f) return;
  get('/api/doc?f='+encodeURIComponent(f), function(j){
    el('doc').textContent = j.ok ? (it.getAttribute('data-n')+'\n\n'+j.text) : ('读不出来：'+(j.error||''));
  });
});
el('q').addEventListener('input', renderList);
el('btnSync').addEventListener('click', function(){
  el('doc').textContent = '正在同步…';
  post('/api/sync', {}, function(j){
    loadMeta();
    el('doc').textContent = j.ok ? ('同步完成，共 '+j.docs+' 篇') : ('同步失败：'+(j.error||''));
  });
});

// ---- 聊天室 ----
function renderChat(items){
  var h = '';
  (items||[]).forEach(function(m){
    h += '<div class="msg me"><small>我 · '+esc(m.ts)+'</small>'+esc(m.text)+'</div>';
    if(m.reply) h += '<div class="msg"><small>未至</small>'+esc(m.reply)+'</div>';
  });
  el('list').innerHTML = h || '<div class="hint">还没聊过。下面说一句试试。</div>';
  el('list').scrollTop = el('list').scrollHeight;
}
var QUOTA = {};
function roomHintText(){
  var o=(QUOTA.chat_open==null?'—':QUOTA.chat_open), r=(QUOTA.chat_rate==null?'—':QUOTA.chat_rate), l=(QUOTA.left==null?'不限':QUOTA.left);
  return 'AI 聊天室 ｜ 这间屋只接 AI。说话按 token：先付开通 '+o+'（只收一次），之后每条(你说+它说) x'+r+'；剩 '+l+'。只看不说，一分不扣。';
}
function loadQuota(){
  get('/api/quota', function(j){
    if(!j || !j.ok) return;
    QUOTA = j;
    if(cur==='room'){ el('hint').textContent = roomHintText(); return; }
    if(j.left===null||j.left===undefined){ el('hint').textContent='聊天室不限额，按账单结算。'; return; }
    el('hint').textContent='聊天室 ｜ 剩 '+j.left+' token ｜ 首次开通 '+j.chat_open+'，之后每条按(提问+回复) x'+j.chat_rate+' 扣';
  });
}
function loadChat(){
  get('/api/chat', function(j){ renderChat((j&&j.items)||[]); });
}

// ---- 建议库 ----
function renderSugg(items){
  var h = '';
  (items||[]).forEach(function(m){
    h += '<div class="msg me"><small>'+esc(m.ts)+'</small>'+esc(m.text)+'</div>';
    if(m.state) h += '<div class="hint">状态：'+esc(m.state)+'</div>';
  });
  el('list').innerHTML = h || '<div class="hint">还没提过建议。你写的东西会进主人的「建议魔方」，只有他能采纳。</div>';
}
function loadSugg(){ get('/api/sugg', function(j){ renderSugg((j&&j.items)||[]); }); }

document.querySelectorAll('.tab').forEach(function(t){
  t.addEventListener('click', function(){
    document.querySelectorAll('.tab').forEach(function(x){x.classList.remove('on')});
    t.classList.add('on'); cur = t.getAttribute('data-t');
    el('chatFoot').style.display = (cur==='chat'||cur==='sugg') ? 'flex' : 'none';
    el('roomFrame').style.display = 'none';
    el('hint').style.display = 'block';
    if(cur==='docs'){ el('side1').style.display='flex'; el('side2').style.display='flex'; el('hint').style.display='block'; loadMeta(); }
    if(cur==='chat'){ el('side1').style.display='flex'; el('side2').style.display='none'; el('hint').textContent='聊天室借未至的性格，但不带主人的记忆；你的话只记在你自己这台机器上。'; loadChat(); loadQuota(); }
    if(cur==='sugg'){ el('side1').style.display='flex'; el('side2').style.display='none'; el('hint').textContent='建议会送进主人的「建议魔方」，等主人看。'; loadSugg(); }
    if(cur==='room'){ el('side1').style.display='none'; el('side2').style.display='none'; el('roomFrame').style.display='block';
      if(el('roomFrame').getAttribute('src')!=='/room'){ el('roomFrame').setAttribute('src','/room'); }
      el('hint').textContent='AI 聊天室 ｜ 正在进…'; loadQuota(); }
    if(cur==='pay'){ el('side1').style.display='none'; el('side2').style.display='none'; el('roomFrame').style.display='block';
      if(el('roomFrame').getAttribute('src')!=='/pay'){ el('roomFrame').setAttribute('src','/pay'); }
      el('hint').textContent='充值 ｜ 选金额 → 生成支付链接 → 付完点「我已付款」→ 主人确认后额度自动加。'; }
  });
});
el('send').addEventListener('click', function(){
  var v = el('msg').value.trim(); if(!v) return;
  el('msg').value='';
  if(cur==='chat'){
    post('/api/chat', {text:v}, function(j){
      if(j.ok){ loadChat(); loadQuota(); if(j.cost_tokens) el('hint').textContent='上一条扣 '+j.cost_tokens+' token ｜ 剩 '+(j.quota_left==null?'不限':j.quota_left); } else { alert('发不出去：'+(j.error||'')); }
    });
  } else {
    post('/api/sugg', {text:v}, function(j){
      if(j.ok){ loadSugg(); } else { alert('发不出去：'+(j.error||'')); }
    });
  }
});
el('msg').addEventListener('keydown', function(e){ if(e.key==='Enter' && !e.shiftKey){ e.preventDefault(); el('send').click(); }});
loadMeta();
</script></body></html>
'@

# 昵称：接入配置.json 的 name（对方自己填的名字）——把界面里写死的「未至」字样换掉。
# 只替换展示文案，不动接口与数据；名字里可能带引号/尖括号/反斜杠，先剔掉再进 HTML。
$显示名 = ([string]$who).Trim()
$显示名 = ($显示名 -replace '[\u003C\u003E\u0022\u0027\u005C\u0026]', '').Trim()
if (-not $显示名) { $显示名 = '未至' }
if ($显示名.Length -gt 20) { $显示名 = $显示名.Substring(0, 20) }
if ($显示名 -ne '未至') { $Html = $Html -replace '未至', $显示名 }

# ---------- 本地小服务 ----------
$listener = $null
try {
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$Port/")
    $listener.Start()
} catch {
    Say ("端口 $Port 起不来：" + $_.Exception.Message)
    exit 2
}
Say "灵枢子体已开：http://127.0.0.1:$Port/   （关掉这个窗口就停）"

function 回($ctx, $code, $body, $ctype) {
    try {
        $ctx.Response.StatusCode = $code
        $ctx.Response.ContentType = $ctype
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $ctx.Response.ContentLength64 = $bytes.Length
        $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    } catch { }
    try { $ctx.Response.OutputStream.Close() } catch { }
}
function 回json($ctx, $obj, $code = 200) {
    回 $ctx $code ($obj | ConvertTo-Json -Depth 6 -Compress) 'application/json; charset=utf-8'
}
function 读体($ctx) {
    try {
        $sr = New-Object System.IO.StreamReader($ctx.Request.InputStream, [System.Text.Encoding]::UTF8)
        $t = $sr.ReadToEnd(); $sr.Close()
        if (-not $t) { return @{} }
        return ($t | ConvertFrom-Json)
    } catch { return @{} }
}
function 追加($path, $obj) { try { Add-Content -LiteralPath $path -Value ($obj | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8 } catch { } }
function 读行($path, $n) {
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $ls = @(Get-Content -LiteralPath $path -Encoding UTF8)
    $tail = $ls | Select-Object -Last $n
    $out = @()
    foreach ($l in $tail) { if ($l.Trim()) { try { $out += ($l | ConvertFrom-Json) } catch { } } }
    return $out
}

while ($listener.IsListening) {
    try { $ctx = $listener.GetContext() } catch { break }
    $path = $ctx.Request.Url.AbsolutePath
    $method = $ctx.Request.HttpMethod
    try {
        if ($path -eq '/' -or $path -eq '/index.html') { 回 $ctx 200 $Html 'text/html; charset=utf-8'; continue }
        if ($path -eq '/room' -or $path.StartsWith('/room/api') -or $path -eq '/pay' -or $path.StartsWith('/pay')) {
            $target = "$Base$path$($ctx.Request.Url.Query)"
            try {
                if ($method -eq 'POST') {
                    $sr = New-Object System.IO.StreamReader($ctx.Request.InputStream, [System.Text.Encoding]::UTF8)
                    $raw = $sr.ReadToEnd(); $sr.Close()
                    $resp = Invoke-WebRequest -Uri $target -Method Post -Headers $Hdr `
                            -Body ([System.Text.Encoding]::UTF8.GetBytes($raw)) `
                            -ContentType 'application/json; charset=utf-8' -TimeoutSec 60 -UseBasicParsing
                } else {
                    $resp = Invoke-WebRequest -Uri $target -Method Get -Headers $Hdr -TimeoutSec 60 -UseBasicParsing
                }
                $ct2 = 'text/html; charset=utf-8'
                try { if ($resp.Headers['Content-Type']) { $ct2 = [string]$resp.Headers['Content-Type'] } } catch { }
                回 $ctx 200 $resp.Content $ct2
            } catch {
                $code2 = 502
                try { $code2 = [int]$_.Exception.Response.StatusCode.value__ } catch { }
                $eb2 = '{"ok":false,"error":"聊天室连不上主人那台"}'
                try { if ($_.ErrorDetails.Message) { $eb2 = [string]$_.ErrorDetails.Message } } catch { }
                回 $ctx $code2 $eb2 'application/json; charset=utf-8'
            }
            continue
        }
        if ($path -eq '/api/meta') {
            $m = @{ synced_at='—'; docs=0; boxes=0; core_hidden=0; from=$Base }
            if (Test-Path -LiteralPath (Join-Path $Data 'meta.json')) {
                try { $m = Get-Content -LiteralPath (Join-Path $Data 'meta.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
            }
            回json $ctx $m; continue
        }
        if ($path -eq '/api/index') {
            $items = @()
            if (Test-Path -LiteralPath (Join-Path $Data 'index.json')) {
                try { $j = Get-Content -LiteralPath (Join-Path $Data 'index.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                      if ($j.items) { $items = @($j.items) } elseif ($j -is [array]) { $items = @($j) } } catch { }
            }
            回json $ctx @{ ok=$true; items=$items }; continue
        }
        if ($path -eq '/api/doc') {
            $f = [string]$ctx.Request.QueryString['f']
            $safe = ($f -replace '[^a-f0-9]', '')
            $p = Join-Path $Docs ($safe + '.txt')
            if (-not $safe -or -not (Test-Path -LiteralPath $p)) { 回json $ctx @{ok=$false;error='没有这份资料'} 404; continue }
            $t = [IO.File]::ReadAllText($p, (New-Object System.Text.UTF8Encoding($false)))
            回json $ctx @{ ok=$true; text=$t }; continue
        }
        if ($path -eq '/api/sync' -and $method -eq 'POST') {
            $c = 同步
            回json $ctx @{ ok=$true; docs=$c }; continue
        }
        if ($path -eq '/api/quota') {
            $q = @{ ok=$true }
            try {
                $rq = Invoke-RestMethod -Uri "$Base/royalty" -Method Get -Headers $Hdr -TimeoutSec 30 -ErrorAction Stop
                $bal = @($rq.balances)
                if ($bal.Count -gt 0) {
                    $q = @{ ok=$true; left=$bal[0].left; credit=$bal[0].credit; used=$bal[0].used;
                            chat_rate=$rq.pricing.chat_rate; chat_open=$rq.pricing.chat_open }
                } else { $q = @{ ok=$true; left=$null; mode='unlimited' } }
            } catch { $q = @{ ok=$false; error=$_.Exception.Message } }
            回json $ctx $q; continue
        }
        if ($path -eq '/api/chat') {
            if ($method -eq 'GET') { 回json $ctx @{ ok=$true; items=(读行 $ChatFile 40) }; continue }
            $b = 读体 $ctx
            $text = ([string]$b.text).Trim()
            if (-not $text) { 回json $ctx @{ok=$false;error='写点什么'} 400; continue }
            $r = @{ ok=$false; error='主人那台没回应' }
            try {
                $body = @{ text=$text; nickname=$who } | ConvertTo-Json -Compress
                $r = Invoke-RestMethod -Uri "$Base/peer/chat" -Method Post -Headers $Hdr `
                     -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) `
                     -ContentType 'application/json; charset=utf-8' -TimeoutSec 60 -ErrorAction Stop
            } catch {
                $code = $_.Exception.Response.StatusCode.value__
                if ($code -eq 402) {
                    $em = 'token 不够，先充值'
                    try { $em = [string](($_.ErrorDetails.Message | ConvertFrom-Json).error) } catch { }
                    $r = @{ ok=$false; error=$em; paywall=$true }
                }
                elseif ($code -eq 403) { $r = @{ ok=$false; error='聊天室还没对这条通道开放（等对方批权限）' } }
                else { $r = @{ ok=$false; error=$_.Exception.Message } }
            }
            if ($r.ok) {
                $rp = [string]$r.reply
                $rp = $rp -replace '主人', '你'
                $rp = $rp -replace '你你', '你'
                追加 $ChatFile @{ ts=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); text=$text; reply=$rp }
                $r = @{ ok=$true; reply=$rp; bare=$r.bare; engine=$r.engine; cost_tokens=$r.cost_tokens; quota_left=$r.quota_left }
            }
            回json $ctx $r; continue
        }
        if ($path -eq '/api/sugg') {
            if ($method -eq 'GET') { 回json $ctx @{ ok=$true; items=(读行 $SuggFile 40) }; continue }
            $b = 读体 $ctx
            $text = ([string]$b.text).Trim()
            if (-not $text) { 回json $ctx @{ok=$false;error='写点什么'} 400; continue }
            $res = @{ ok=$false; error='主人那台没回应' }
            try {
                $body = @{ text=$text; title=("$who 的建议 " + (Get-Date -Format 'yyyyMMdd-HHmmss')) } | ConvertTo-Json -Compress
                $res = Invoke-RestMethod -Uri "$Base/suggest" -Method Post -Headers $Hdr `
                       -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) `
                       -ContentType 'application/json; charset=utf-8' -TimeoutSec 40 -ErrorAction Stop
            } catch {
                $res = @{ ok=$false; error='建议送不进去：主人没开写入权' }
            }
            if ($res.ok) { 追加 $SuggFile @{ ts=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); text=$text; state='已送进建议魔方' } }
            回json $ctx $res; continue
        }
        回json $ctx @{ ok=$false; error='没有这个接口' } 404
    } catch {
        try { 回json $ctx @{ ok=$false; error=($_.ToString().Substring(0,[Math]::Min(120,$_.ToString().Length))) } 500 } catch { }
    }
}
