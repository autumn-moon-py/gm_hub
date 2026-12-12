# GM Hub AI 调试冒烟脚本
#
# 用途：用 CLI 把主链路串一遍，确认 Gateway 与 MCP 所依赖的能力可用。
# 依赖：应用已启动（Gateway 监听回环端口），fvm 在 PATH 中。
# 说明：本机 Dart 进程退出码不可靠（0xC0000005），因此以 stdout 的 ok 字段判定成败。

param(
    [string]$Base = 'http://127.0.0.1:45873',
    [int]$TimeoutSeconds = 60,
    [switch]$KeepTempProject
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$script:step = 0
$script:startedAt = Get-Date

function Test-Gateway {
    try {
        $client = New-Object Net.Sockets.TcpClient
        $client.Connect('127.0.0.1', ([Uri]$Base).Port)
        $client.Close()
        return $true
    }
    catch {
        return $false
    }
}

function Wait-Gateway {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Gateway) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return (Test-Gateway)
}

function Invoke-Gmhub {
    param([string[]]$CliArgs)
    $all = @('dart', 'tool/gmhub_cli.dart') + $CliArgs + @('--base', $Base)
    $script:lastRaw = & fvm @all 2>&1 | Out-String
    $json = ($script:lastRaw -split "`r?`n" | Where-Object { $_.Trim().StartsWith('{') } | Select-Object -Last 1)
    if ([string]::IsNullOrWhiteSpace($json)) { return '' }
    return $json.Trim()
}

function Step {
    param(
        [string]$Name,
        [string[]]$CliArgs
    )
    $script:step++
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $raw = Invoke-Gmhub $CliArgs
    $sw.Stop()

    $parsed = $null
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try { $parsed = $raw | ConvertFrom-Json } catch { $parsed = $null }
    }

    if ($null -eq $parsed -or $parsed.ok -ne $true) {
        Write-Host ("[{0}] FAIL  {1}  ({2} ms)" -f $script:step, $Name, $sw.ElapsedMilliseconds) -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($script:lastRaw)) {
            Write-Host ("     output: " + $script:lastRaw.Trim()) -ForegroundColor DarkGray
        }
        throw "断点: $Name"
    }

    Write-Host ("[{0}] ok    {1}  ({2} ms)" -f $script:step, $Name, $sw.ElapsedMilliseconds) -ForegroundColor Green
    return $parsed.data
}

$tempProject = Join-Path $env:TEMP ("gmhub-smoke-" + (Get-Date -Format 'yyyyMMddHHmmss') + ".gmh")

try {
    Write-Host "== GM Hub AI 调试冒烟 ==" -ForegroundColor Cyan
    Write-Host "网关: $Base"

    if (-not (Wait-Gateway)) {
        Write-Host "网关无响应，请先启动应用：fvm flutter run -d windows --debug" -ForegroundColor Yellow
        exit 1
    }

    $health = Step 'health' @('health')
    Write-Host ("     pid={0} version={1} stage={2}" -f $health.pid, $health.version, $health.stage)

    $caps = Step 'capabilities' @('capabilities')
    Write-Host ("     routes={0} shotTargets={1}" -f $caps.gateway.routes.Count, ($caps.limits.screenshotTargets -join ','))

    $state = Step 'state' @('state')
    Write-Host ("     project={0} layers={1} room={2}" -f $state.project.name, $state.layers.Count, $state.room.status)

    $group = Step 'layer.addGroup' @('call', 'layer.addGroup', '--name', '冒烟分组')
    $groupId = $group.id

    $text = Step 'layer.addText' @('call', 'layer.addText', '--parentId', $groupId, '--text', '冒烟文字')
    $textId = $text.id

    $moved = Step 'transform.set' @('call', 'transform.set', '--id', $textId, '--x', '320', '--y', '240', '--rotationDegrees', '10')
    Write-Host ("     x={0} y={1} rotationDegrees={2}" -f $moved.x, $moved.y, [math]::Round($moved.rotationDegrees, 2))

    Step 'transform.alignToCanvas' @('call', 'transform.alignToCanvas', '--id', $textId, '--mode', 'hCenter') | Out-Null
    Step 'history.undo' @('call', 'history.undo') | Out-Null

    $saved = Step 'project.save' @('call', 'project.save', '--path', $tempProject, '--backup', 'true')
    Write-Host ("     path={0} bytes={1}" -f $saved.path, $saved.bytes)

    $shot = Step 'shot.stage' @('shot', 'stage', '--timeout', '20000')
    Write-Host ("     png={0} ({1}x{2})" -f $shot.path, $shot.width, $shot.height)

    $events = Step 'events' @('events', '--limit', '5')
    Write-Host ("     recent={0}" -f $events.items.Count)

    Write-Host ""
    Write-Host ("全部通过，总耗时 {0:N1}s" -f ((Get-Date) - $script:startedAt).TotalSeconds) -ForegroundColor Green
    exit 0
}
catch {
    Write-Host ""
    Write-Host ("冒烟失败: {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host "提示：应用需已启动，且当前项目可写。" -ForegroundColor Yellow
    exit 1
}
finally {
    if (-not $KeepTempProject -and (Test-Path -LiteralPath $tempProject)) {
        Remove-Item -LiteralPath $tempProject -Force -ErrorAction SilentlyContinue
        $backup = Get-ChildItem -LiteralPath (Split-Path -Parent $tempProject) -Filter ((Split-Path -Leaf $tempProject) + '.bak-*') -ErrorAction SilentlyContinue
        foreach ($item in $backup) {
            Remove-Item -LiteralPath $item.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}
