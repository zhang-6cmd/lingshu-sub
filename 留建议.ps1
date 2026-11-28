# ============================================================
#  灵枢 · 留建议
#  把一条建议送进主人的「建议魔方」盒，主人会看到。
#
#  用法：
#    .\留建议.ps1 -文本 "建议把快照保留期从 7 份改成 10 份"
#    .\留建议.ps1 -文本 "..." -标题 "关于快照"
#
#  说明：只进「建议魔方」盒，不写主人的主记忆库，也进不了别的盒。
# ============================================================

param(
    [Parameter(Mandatory = $true)][string]$文本,
    [string]$标题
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
$port = if ($cfg.port) { [int]$cfg.port } else { 54505 }
$token = [string]$cfg.token
$user  = [string]$cfg.username
$pass  = [string]$cfg.password
$who = [string]$cfg.name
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

if (-not $标题) { $标题 = '外机建议-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
if ($文本.Trim().Length -eq 0) {
    Write-Host "建议内容为空" -ForegroundColor Red
    exit 1
}

$payload = @{
    text   = $文本
    title  = $标题
    source = "$who · 外部建议"
} | ConvertTo-Json -Depth 4

Write-Host ""
Write-Host "  提交建议中……" -ForegroundColor Cyan
Write-Host ("  目标 : " + $base)
Write-Host ("  标题 : " + $标题)
Write-Host ("  字数 : " + $文本.Length)

try {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $r = Invoke-RestMethod -Uri "$base/suggest" -Method Post -Headers @{ 'x-dsh-token' = $token } `
         -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 60 -ErrorAction Stop
} catch {
    Write-Host ""
    Write-Host ("  失败：" + $_.Exception.Message) -ForegroundColor Red
    Write-Host "  先跑 .\接入自检.ps1 看是连线还是权限问题" -ForegroundColor Yellow
    exit 2
}

Write-Host ""
if ($r.ok) {
    Write-Host "  建议已送到「建议魔方」" -ForegroundColor Green
    Write-Host ("    落点 = " + $r.rel)
    Write-Host ""
    Write-Host "  主人刷新星图的「魔方」页，在「建议魔方」盒里能看到" -ForegroundColor DarkGray
} else {
    Write-Host ("  没送成：" + ($r | ConvertTo-Json -Compress)) -ForegroundColor Red
    exit 3
}
Write-Host ""
