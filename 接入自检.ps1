# ============================================================
#  灵枢 · 外部接入自检（账号密码版）
#  双击本文件即可（或在 PowerShell 里:  .\接入自检.ps1）
#  流程：账号密码登录 → 拿令牌 → 自检连线/等级/读资料
#  配置里没账号时，会现场提示输入用户名密码并自动注册
# ============================================================

param([switch]$静默)

$ErrorActionPreference = 'Continue'

function OK($t)   { Write-Host ("  [通过] " + $t) -ForegroundColor Green }
function NG($t)   { Write-Host ("  [失败] " + $t) -ForegroundColor Red }
function WARN($t) { Write-Host ("  [注意] " + $t) -ForegroundColor Yellow }
function Line($t) { Write-Host $t }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgPath = Join-Path $here '接入配置.json'

if (-not (Test-Path -LiteralPath $cfgPath)) {
    NG "找不到 接入配置.json —— 它必须和本脚本在同一个文件夹"
    if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
    exit 1
}

$cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$srvHost = [string]$cfg.host
$port    = [int]$cfg.port
$token   = [string]$cfg.token
$user    = [string]$cfg.username
$pass    = [string]$cfg.password
$who     = [string]$cfg.name

if (-not $port) { $port = 54505 }
if (-not $who)  { $who = '外部电脑' }

Line ""
Line "=========================================="
Line "  灵枢 · 外部接入自检（账号密码）"
Line "=========================================="

if (-not $srvHost) {
    NG "地址没填：打开同目录的 接入配置.json，把 host 改成灵枢服务端的 IP"
    Line "     同一局域网一般是 192.168.x.x；就在本机跑填 127.0.0.1"
    if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
    exit 2
}

$base = "http://${srvHost}:${port}"
Line ("  目标地址 : " + $base)
Line ("  本机身份 : " + $who)

function 写回配置 {
    try { ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $cfgPath -Encoding UTF8 } catch { }
}

# ---------- ① 没账号就现场输入并注册 ----------
if (-not $user -or -not $pass) {
    Line ""
    Line "① 配置里还没有账号"
    if (-not $静默) {
        $u = Read-Host "  输入用户名（3-16 位字母/数字/_/-）"
        $p = Read-Host "  输入密码（至少 6 位）" -AsSecureString
        $pPlain = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p))
        $user = $u.Trim()
        $pass = $pPlain
    } else {
        NG "静默模式下缺少账号密码，请先在 接入配置.json 填好 username/password"
        exit 2
    }
}

# ---------- ② 登录（401 且账号不存在则自动注册一次） ----------
Line ""
Line "② 账号登录"

function Invoke-Json($method, $url, $bodyObj, $hdr) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($bodyObj | ConvertTo-Json -Compress))
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Method = $method
    $req.ContentType = 'application/json; charset=utf-8'
    $req.Timeout = 20000
    if ($hdr) { foreach ($k in $hdr.Keys) { $req.Headers.Add($k, [string]$hdr[$k]) } }
    $rs = $req.GetRequestStream(); $rs.Write($bytes, 0, $bytes.Length); $rs.Close()
    $resp = $req.GetResponse()
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    $txt = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
    return ($txt | ConvertFrom-Json)
}

$loginBody = @{ username = $user; password = $pass; nickname = $who }
$jr = $null
try {
    $jr = Invoke-Json 'POST' "$base/access/login" $loginBody $null
} catch {
    $code = 0
    try { $code = [int]$_.Exception.Response.StatusCode.value__ } catch { }
    if ($code -eq 401) {
        # 账号不存在 → 注册一次再登录
        Line "  账号未注册，尝试自动注册…"
        try {
            $reg = Invoke-Json 'POST' "$base/access/register" $loginBody $null
            if ($reg.ok) {
                OK "注册成功：$($reg.username)"
                $jr = Invoke-Json 'POST' "$base/access/login" $loginBody $null
            } else {
                NG ("注册失败：" + $reg.err)
                if (-not $静默) { Read-Host "按回车退出" | Out-Null }
                exit 2
            }
        } catch {
            NG ("注册/登录连不上 —— " + $_.Exception.Message)
            if (-not $静默) { Read-Host "按回车退出" | Out-Null }
            exit 2
        }
    } else {
        NG ("连不上 " + $base + " —— " + $_.Exception.Message)
        Line ""
        Line "  逐项排查："
        Line "    1) 服务端在不在：浏览器打开 $base/health 看是不是 {ok:true}"
        Line "    2) 两台机器是否同一网段（先 ping 服务端 IP）"
        Line "    3) 服务端是否用 --host 0.0.0.0 启动"
        Line "    4) Windows 防火墙是否放行端口 $port"
        if (-not $静默) { Read-Host "按回车退出" | Out-Null }
        exit 2
    }
}

if (-not $jr -or -not $jr.ok) {
    NG ("登录失败：" + ($(if ($jr) { $jr.err } else { '无响应' })))
    if (-not $静默) { Read-Host "按回车退出" | Out-Null }
    exit 2
}

$token = [string]$jr.token
$cfg.username = $user
$cfg.password = $pass
$cfg.token = $token
写回配置
OK ("登录成功，等级 " + $jr.level + "（" + $jr.nickname + "）")
Line ("  令牌     : " + $token.Substring(0, [Math]::Min(4, $token.Length)) + "****" + $token.Substring([Math]::Max(0, $token.Length - 2)))

$hdr = @{ 'x-dsh-token' = $token }
$fail = 0

# ---------- ③ 连线与等级 ----------
Line ""
Line "③ 连线与等级"
$cap = $null
try {
    $cap = Invoke-RestMethod -Uri "$base/capability" -Headers $hdr -TimeoutSec 20 -ErrorAction Stop
    OK "连通，服务活着"
} catch {
    NG ("连不上 " + $base + "  —— " + $_.Exception.Message)
    if (-not $静默) { Read-Host "按回车退出" | Out-Null }
    exit 2
}

Line ("  我的等级 = " + $cap.actor.level + "   （" + $cap.actor.name + "）")
if ($cap.actor.level -eq 'L0') {
    WARN "还是 L0：服务端没给权限。让主人在接入管理里把这个账号提到 L3"
} elseif ($cap.actor.level -eq 'L3') {
    OK "L3 —— 可以读服务端放行的普通资料"
} else {
    OK ("等级 " + $cap.actor.level)
}
Line ""
Line "  各项能力："
foreach ($p in $cap.abilities.PSObject.Properties) {
    Line ("    " + $p.Name.PadRight(12) + " = " + $p.Value)
}

# ---------- ④ 读资料库 ----------
Line ""
Line "④ 读资料库（清单 + 读一份原文）"
try {
    $cf = Invoke-RestMethod -Uri "$base/cube/files?limit=8" -Headers $hdr -TimeoutSec 40 -ErrorAction Stop
    OK ("清单可读：放行给我 " + $cf.total + " 个文件，盒子 " + @($cf.boxes).Count + " 个")
    if ($cf.core_hidden -and [int]$cf.core_hidden -gt 0) {
        Line ("    另有 " + $cf.core_hidden + " 份核心资料被挡住（这是对的，不是我坏了）")
    }
    $one = @($cf.files)[0]
    if ($one -and $one.rel) {
        $relEnc = [uri]::EscapeDataString($one.rel)
        $rd = Invoke-RestMethod -Uri "$base/cube/read?rel=$relEnc" -Headers $hdr -TimeoutSec 40 -ErrorAction Stop
        OK ("能读原文：" + $one.rel + "（" + $rd.size + " 字节）")
    }
} catch {
    NG ("读资料库失败 —— " + $_.Exception.Message)
    $fail++
}

# ---------- ⑤ 写入（没开就不算失败） ----------
Line ""
Line "⑤ 写入测试（服务端默认不开，403 是正常的）"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
try {
    $body = [System.Text.Encoding]::UTF8.GetBytes((@{
        text  = "接入自检标记 $stamp —— 来自 $who。"
        title = "接入自检-$who-$stamp"
        tags  = @('接入自检')
        box   = '外部接入'
    } | ConvertTo-Json -Depth 5))
    $w = Invoke-RestMethod -Uri "$base/write" -Method Post -Headers $hdr -Body $body `
         -ContentType 'application/json; charset=utf-8' -TimeoutSec 40 -ErrorAction Stop
    if ($w.ok) {
        OK ("写入成功，落在 " + $w.rel)
    } else {
        WARN ("写入被拒：" + ($w | ConvertTo-Json -Compress))
    }
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    if ($code -eq 403) {
        WARN "写入 403 —— 服务端没开写入权（默认关）"
    } else {
        WARN ("写入没通过（" + $code + "），不影响只读使用")
    }
}

# ---------- 总结 ----------
Line ""
Line "=========================================="
if ($fail -eq 0) {
    Write-Host "  通了 —— 你可以读服务端的普通资料了" -ForegroundColor Green
} else {
    Write-Host ("  有 $fail 项没通过，看上面 [失败] 那几行") -ForegroundColor Red
}
Line "=========================================="
Line ""
if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
