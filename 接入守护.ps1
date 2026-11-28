# 灵枢 · 接入守护
# 开机自启，后台常驻，窗口隐藏。
#
# 干三件事：
#   1) 保持连通：每 $Interval 秒打一次 /health，断了记日志，恢复也记
#   2) 大模型客户端一启动就自动连：检测豆包 / ChatGPT / Claude / Cursor / Kimi / 通义 / DeepSeek / 文心 / 智谱 / Gemini ...
#      不管国内国外，只要进程起来就立刻连一次，拉资料库清单存到本地
#   3) 自动推送：往「待推送」文件夹里丢文件（md/txt/json/csv/log），会自动传给灵枢魔方
#
# 日志：本目录 守护.log
# 清单：本目录 资料清单.json

param(
    [int]$Interval = 60
)

$ErrorActionPreference = 'Continue'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$CfgPath = Join-Path $Here '接入配置.json'
$LogPath = Join-Path $Here '守护.log'
$CachePath = Join-Path $Here '资料清单.json'
$DropDir = Join-Path $Here '待推送'
$StatePath = Join-Path $Here '_守护状态.json'

# ---------- 日志 ----------
function 写日志($msg) {
    try {
        $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
        if ((Get-Item -LiteralPath $LogPath -ErrorAction SilentlyContinue).Length -gt 1MB) {
            Move-Item -LiteralPath $LogPath -Destination ($LogPath + '.1') -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

# ---------- 配置 ----------
if (-not (Test-Path -LiteralPath $CfgPath)) {
    写日志 "找不到 接入配置.json，守护退出"
    exit 1
}
$cfg = Get-Content -LiteralPath $CfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$Base = 'http://{0}:{1}' -f $cfg.host, $cfg.port
$Token = $cfg.token
$账号 = $cfg.username
$密码 = $cfg.password
$本机名 = if ($cfg.name) { $cfg.name } else { $env:COMPUTERNAME }

# 令牌不在时，用账号密码登录换新令牌
function 刷新令牌 {
    if ($Token) { return $true }
    if (-not $账号 -or -not $密码) { return $false }
    try {
        $lb = [System.Text.Encoding]::UTF8.GetBytes((@{ username=$账号; password=$密码; nickname=$本机名 } | ConvertTo-Json -Compress))
        $req = [System.Net.HttpWebRequest]::Create("$Base/access/login")
        $req.Method='POST'; $req.ContentType='application/json; charset=utf-8'; $req.Timeout=20000
        $rs=$req.GetRequestStream(); $rs.Write($lb,0,$lb.Length); $rs.Close()
        $rp=$req.GetResponse(); $sr=New-Object System.IO.StreamReader($rp.GetResponseStream(),[System.Text.Encoding]::UTF8)
        $jr=($sr.ReadToEnd()|ConvertFrom-Json); $sr.Close(); $rp.Close()
        if ($jr.ok -and $jr.token) { $script:Token=[string]$jr.token; $cfg.token=$script:Token; ($cfg|ConvertTo-Json -Depth 6)|Set-Content -LiteralPath $CfgPath -Encoding UTF8; return $true }
    } catch { }
    return $false
}

function 调接口($path, $method = 'GET', $body = $null) {
    if (-not $Token) { [void](刷新令牌) }
    $h = @{ 'x-dsh-token' = $Token }
    $p = @{ Uri = ($Base + $path); Method = $method; Headers = $h; TimeoutSec = 10; ErrorAction = 'Stop' }
    if ($body) { $p['Body'] = ([System.Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Compress))) }
    try { return Invoke-RestMethod @p } catch {
        # 401/403 令牌失效：重登一次再试
        try { $code = [int]$_.Exception.Response.StatusCode.value__ } catch { $code = 0 }
        if (($code -eq 401 -or $code -eq 403) -and (刷新令牌)) {
            $h = @{ 'x-dsh-token' = $Token }
            $p['Headers'] = $h
            try { return Invoke-RestMethod @p } catch { return $null }
        }
        return $null
    }
}

# ---------- 状态 ----------
$state = @{ 在线 = $false; 已见进程 = @(); 已推 = @() }
if (Test-Path -LiteralPath $StatePath) {
    try { $state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}

# ---------- 大模型客户端名单（国内 + 国外，只要是进程名就能命中）----------
$大模型进程 = @(
    # 国内
    'Doubao', 'doubao', '豆包',
    'Kimi', 'kimi',
    'Qwen', 'Tongyi', '通义',
    'Ernie', '文心',
    'Zhipu', 'ChatGLM', '智谱',
    'DeepSeek', 'deepseek',
    'Yuanbao', '腾讯元宝', '元宝',
    'Xinghuo', '讯飞星火',
    # 国外
    'ChatGPT', 'chatgpt',
    'Claude', 'claude',
    'Gemini', 'gemini',
    'Copilot', 'copilot',
    'Cursor', 'cursor',
    'Windsurf', 'windsurf',
    'Perplexity', 'perplexity',
    # 通用入口（IDE / 编辑器里开 AI）
    'Code', 'devenv', 'idea64'
)

if (-not (Test-Path -LiteralPath $DropDir)) { New-Item -ItemType Directory -Path $DropDir -Force | Out-Null }

写日志 ("守护启动  目标={0}  本机={1}  间隔={2}秒" -f $Base, $本机名, $Interval)

$首次在线 = $null

while ($true) {
    # ---------- 1. 连通 ----------
    $health = 调接口 '/health'
    $在线 = ($health -ne $null) -and ($health.ok -eq $true)
    if ($在线 -and -not $state.在线) {
        写日志 "已连上灵枢 $Base"
        $state.在线 = $true
        # 连上就先对一次身份
        $cap = 调接口 '/capability'
        if ($cap) { 写日志 ("身份确认：等级={0}  资料库文件={1}  盒子={2}" -f $cap.actor.level, $cap.cube.files, $cap.cube.boxes) }
    } elseif (-not $在线 -and $state.在线) {
        写日志 "与灵枢断开（$Base），继续重试"
        $state.在线 = $false
    }

    # ---------- 2. 大模型客户端启动即连 ----------
    $running = @()
    foreach ($n in $大模型进程) {
        $p = Get-Process -Name $n -ErrorAction SilentlyContinue
        if ($p) { $running += $n; break }
    }
    $当前 = ($running | Select-Object -First 1)
    if ($当前 -and ($当前 -ne $state.当前大模型)) {
        写日志 "检测到大模型客户端启动：$当前"
        $state.当前大模型 = $当前
        if ($在线) {
            $清单 = 调接口 '/cube/files?limit=100'
            if ($清单) {
                try {
                    $清单 | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $CachePath -Encoding UTF8
                    写日志 ("已同步资料清单：共 {0} 个文件 / {1} 个盒，存到 资料清单.json" -f $清单.total, $清单.boxes.Count)
                } catch { 写日志 "清单写盘失败" }
            }
        } else {
            写日志 "灵枢不在线，等恢复后再同步"
        }
    }
    if (-not $当前) { $state.当前大模型 = $null }

    # ---------- 3. 自动推送「待推送」里的新文件 ----------
    if ($在线) {
        $待推 = Get-ChildItem -LiteralPath $DropDir -File -ErrorAction SilentlyContinue |
                 Where-Object { $_.Extension -in '.md', '.txt', '.json', '.csv', '.log' }
        foreach ($f in $待推) {
            $key = $f.Name + '|' + $f.Length + '|' + $f.LastWriteTime.ToString('s')
            if ($state.已推 -contains $key) { continue }
            $text = ''
            try { $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 } catch { continue }
            if (-not $text -or $text.Trim().Length -eq 0) { continue }
            $r = 调接口 '/write' 'POST' @{ text = $text; title = $f.BaseName; box = '外部接入'; tags = @('自动推送', $本机名) }
            if ($r -and $r.ok) {
                写日志 ("自动推送 {0} -> {1}" -f $f.Name, $r.rel)
                $state.已推 += $key
                if ($state.已推.Count -gt 500) { $state.已推 = $state.已推[-200..-1] }
            } else {
                写日志 ("自动推送失败 {0}（可能等级不够或文件太大）" -f $f.Name)
            }
        }
    }

    # 存状态
    try { $state | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $StatePath -Encoding UTF8 } catch { }

    Start-Sleep -Seconds $Interval
}
