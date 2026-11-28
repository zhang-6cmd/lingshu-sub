# ============================================================
#  灵枢 · 推送资料
#  把一段文字或一个本地文件送进主人的魔方资料库
#
#  用法：
#    .\推送资料.ps1 -文本 "要送的内容"
#    .\推送资料.ps1 -文件 "D:\我的笔记\电源设计.md"
#    .\推送资料.ps1 -文件 ".\a.md" -标题 "TPS54540 补偿网络" -盒子 "电源"
#    .\推送资料.ps1 -文件 ".\a.md" -标签 "开关电源","环路"
#
#  说明：走 /write，只进魔方「外部接入」盒（或用 -盒子 指定），不写主人主记忆库。
# ============================================================

param(
    [string]$文本,
    [string]$文件,
    [string]$标题,
    [string]$盒子 = '外部接入',
    [string[]]$标签 = @(),
    [string]$来源
)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgPath = Join-Path $here '接入配置.json'
if (-not (Test-Path -LiteralPath $cfgPath)) {
    Write-Host "找不到 接入配置.json —— 必须和本脚本在同一文件夹" -ForegroundColor Red
    exit 1
}
$cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$srvHost = if ($cfg.host) { [string]$cfg.host } else { '127.0.0.1' }
$port    = if ($cfg.port) { [int]$cfg.port } else { 54505 }
$token   = [string]$cfg.token
$user    = [string]$cfg.username
$pass    = [string]$cfg.password
$who     = [string]$cfg.name
if (-not $who) { $who = '外部电脑' }
$base = "http://${srvHost}:${port}"

# 令牌不在或失效时，用账号密码登录换新令牌
if (-not $token -and $user -and $pass) {
    try {
        $lb = [System.Text.Encoding]::UTF8.GetBytes((@{ username=$user; password=$pass; nickname=$who } | ConvertTo-Json -Compress))
        $req = [System.Net.HttpWebRequest]::Create("$base/access/login")
        $req.Method='POST'; $req.ContentType='application/json; charset=utf-8'; $req.Timeout=20000
        $rs=$req.GetRequestStream(); $rs.Write($lb,0,$lb.Length); $rs.Close()
        $rp=$req.GetResponse(); $sr=New-Object System.IO.StreamReader($rp.GetResponseStream(),[System.Text.Encoding]::UTF8)
        $jr=($sr.ReadToEnd()|ConvertFrom-Json); $sr.Close(); $rp.Close()
        if ($jr.ok -and $jr.token) { $token=[string]$jr.token; $cfg.token=$token; ($cfg|ConvertTo-Json -Depth 6)|Set-Content -LiteralPath $cfgPath -Encoding UTF8 }
    } catch { }
}
if (-not $token) {
    Write-Host "没有有效令牌：先跑一次 接入自检.ps1 登录" -ForegroundColor Red
    exit 2
}

# ---------- 取内容 ----------
$text = $文本
if (-not $text -and $文件) {
    if (-not (Test-Path -LiteralPath $文件)) {
        Write-Host "文件不存在：$文件" -ForegroundColor Red
        exit 1
    }
    $ext = [System.IO.Path]::GetExtension($文件).ToLower()
    $textExt = @('.md', '.txt', '.json', '.csv', '.log', '.ini', '.yml', '.yaml', '.py', '.ps1', '.js', '.ts', '.html', '.css', '.xml')
    if ($textExt -contains $ext) {
        $text = Get-Content -LiteralPath $文件 -Raw -Encoding UTF8
    } else {
        Write-Host "不支持的文件类型：$ext" -ForegroundColor Red
        Write-Host "  目前只收文本类：$($textExt -join ' ')" -ForegroundColor Yellow
        Write-Host "  其他格式先自己转成文本，或贴成 -文本 送过来" -ForegroundColor Yellow
        exit 1
    }
    if (-not $标题) { $标题 = [System.IO.Path]::GetFileNameWithoutExtension($文件) }
}

if (-not $text -or $text.Trim().Length -eq 0) {
    Write-Host "没有内容可送。用 -文本 或 -文件 指定" -ForegroundColor Red
    Write-Host '  例：.\推送资料.ps1 -文件 "D:\笔记\a.md"' -ForegroundColor Yellow
    exit 1
}

if (-not $标题) { $标题 = '外部推送-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
if (-not $来源) { $来源 = "$who · 外部接入" }

Write-Host ""
Write-Host "  推送中……" -ForegroundColor Cyan
Write-Host ("  目标 : " + $base)
Write-Host ("  标题 : " + $标题)
Write-Host ("  盒子 : " + $盒子)
Write-Host ("  字数 : " + $text.Length)

# ---------- 送 ----------
$payload = @{
    text   = $text
    title  = $标题
    box    = $盒子
    source = $来源
    note   = '外部接入自动送魔方'
    tags   = @($标签)
} | ConvertTo-Json -Depth 6

$hdr = @{ 'x-dsh-token' = $token }
try {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $r = Invoke-RestMethod -Uri "$base/write" -Method Post -Headers $hdr `
         -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 60 -ErrorAction Stop
} catch {
    Write-Host ""
    Write-Host ("  失败：" + $_.Exception.Message) -ForegroundColor Red
    Write-Host "  先跑一次 .\接入自检.ps1 看是连线问题还是权限问题" -ForegroundColor Yellow
    exit 2
}

Write-Host ""
if ($r.ok) {
    Write-Host "  已送进魔方" -ForegroundColor Green
    Write-Host ("    落点     = " + $r.rel)
    Write-Host ("    盒子     = " + $r.box)
    if ($r.mem) { Write-Host ("    魔方编号 = " + $r.mem) }
    Write-Host ("    只进魔方 = " + $r.cube_only)
    Write-Host ""
    Write-Host "  主人那边刷新星图的「魔方」页就能看到" -ForegroundColor DarkGray
} else {
    Write-Host ("  没送成：" + ($r | ConvertTo-Json -Compress)) -ForegroundColor Red
    exit 3
}
Write-Host ""
