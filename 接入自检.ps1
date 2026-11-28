# ============================================================
#  灵枢 · 外部接入自检
#  双击本文件即可（或在 PowerShell 里:  .\接入自检.ps1）
#  没填令牌会自动申请一个；申请完要主人在他那台机器上批准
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
$who     = [string]$cfg.name

if (-not $port) { $port = 54505 }
if (-not $who)  { $who = '外部电脑' }

Line ""
Line "=========================================="
Line "  灵枢 · 外部接入自检"
Line "=========================================="

if (-not $srvHost) {
    NG "地址没填：打开同目录的 接入配置.json，把 host 改成主人电脑的 IP"
    Line "     同一局域网一般是 192.168.x.x；就在主人这台机器上跑填 127.0.0.1"
    if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
    exit 2
}

$base = "http://${srvHost}:${port}"
Line ("  目标地址 : " + $base)
Line ("  本机身份 : " + $who)

# ---------- ① 没有令牌就先申请 ----------
if (-not $token) {
    Line ""
    Line "① 没有令牌，自动向主人申请一个"
    try {
        $jb = [System.Text.Encoding]::UTF8.GetBytes((@{ nickname = $who } | ConvertTo-Json -Compress))
        $jr = Invoke-RestMethod -Uri "$base/access/join" -Method Post -Body $jb `
              -ContentType 'application/json; charset=utf-8' -TimeoutSec 20 -ErrorAction Stop
    } catch {
        NG ("连不上 " + $base + " —— " + $_.Exception.Message)
        Line ""
        Line "  逐项排查："
        Line "    1) 主人那台机器的服务在不在：浏览器打开 $base/health 看是不是 {ok:true}"
        Line "    2) 两台机器是否同一网段（先 ping 主人 IP）"
        Line "    3) 主人服务是否用 --host 0.0.0.0 启动"
        Line "    4) Windows 防火墙是否放行端口 $port"
        Line ""
        if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
        exit 2
    }
    $token = [string]$jr.token
    $cfg.token = $token
    try { ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $cfgPath -Encoding UTF8 } catch { }
    OK ("拿到随机令牌 " + $token + "（已写回 接入配置.json）")
    Line ("  当前状态 : " + $jr.status + " ／ 等级 " + $jr.level)
    Line ""
    WARN ("现在还是 " + $jr.level + "，什么都读不了。这是设计：不允许自己点一下就拿到权限。")
    WARN ("把这个令牌发给主人，让他在自己机器上跑：接入管理.bat a " + $token)
    WARN "他批准之后，你再双击一次本脚本，才会变成 L3。"
    Line "=========================================="
    if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
    exit 0
}

$hdr  = @{ 'x-dsh-token' = $token }
$fail = 0
Line ("  令牌     : " + $token.Substring(0, [Math]::Min(4, $token.Length)) + "****" + $token.Substring([Math]::Max(0, $token.Length - 2)))

# ---------- ② 连线与等级 ----------
Line ""
Line "② 连线与等级"
$cap = $null
try {
    $cap = Invoke-RestMethod -Uri "$base/capability" -Headers $hdr -TimeoutSec 20 -ErrorAction Stop
    OK "连通，服务活着"
} catch {
    NG ("连不上 " + $base + "  —— " + $_.Exception.Message)
    if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
    exit 2
}

Line ("  我的等级 = " + $cap.actor.level + "   （" + $cap.actor.name + "）")
if ($cap.actor.level -eq 'L0') {
    WARN "还是 L0：主人没批准。让主人跑 接入管理.bat a $token"
    $fail++
} elseif ($cap.actor.level -eq 'L3') {
    OK "L3 —— 可以读主人放行的普通资料"
} elseif ($cap.actor.level -eq 'L2') {
    OK "L2 —— 权限比普通外机更高，主人手动给的"
} else {
    OK ("等级 " + $cap.actor.level)
}
Line ""
Line "  各项能力："
foreach ($p in $cap.abilities.PSObject.Properties) {
    Line ("    " + $p.Name.PadRight(12) + " = " + $p.Value)
}

# ---------- ③ 读资料库 ----------
Line ""
Line "③ 读资料库（清单 + 读一份原文）"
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

# ---------- ④ 写入（没开就不算失败） ----------
Line ""
Line "④ 写入测试（主人默认不开，403 是正常的）"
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
        WARN "写入 403 —— 主人没开写入权（默认关）。要投料让主人跑：接入管理.bat w on"
    } else {
        WARN ("写入没通过（" + $code + "），不影响只读使用")
    }
}

# ---------- 总结 ----------
Line ""
Line "=========================================="
if ($fail -eq 0) {
    Write-Host "  通了 —— 你可以读主人的普通资料了" -ForegroundColor Green
} else {
    Write-Host ("  有 $fail 项没通过，看上面 [失败] 那几行") -ForegroundColor Red
}
Line "=========================================="
Line ""
if (-not $静默) { try { Read-Host "按回车退出" | Out-Null } catch { } }
