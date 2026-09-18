<#
.SYNOPSIS
  claude-notify — one-command setup, run ON YOUR WINDOWS LAPTOP.

.DESCRIPTION
  Sets up both machines for the browser-extension transport:
    1. copies this project to the dev host
    2. runs the remote installer (Claude Code hooks)
    3. writes the remote config
    4. starts the notify server there
    5. registers a scheduled task that keeps the SSH tunnel up at logon
    6. tells you where to load the browser extension from — this very folder, no copying

  Requires the built-in OpenSSH client (Windows 10 1809+): `ssh` and `scp` on PATH.

.PARAMETER DevHost
  Anything ssh already reaches — a Host alias from %USERPROFILE%\.ssh\config, or user@host.

.EXAMPLE
  .\setup.ps1 dev-box
  .\setup.ps1 user@10.0.0.17 -LocalPort 22323
  .\setup.ps1 dev-box -DryRun
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)] [string] $DevHost,
    [string] $RemoteDir    = '~/claude-notify',
    [int]    $LocalPort    = 22323,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$TaskName = 'claude-notify-tunnel'

function Say($text)  { Write-Host ''; Write-Host $text -ForegroundColor Cyan }
function Note($text) { Write-Host "  $text" }
function Fail($text) { Write-Host "error: $text" -ForegroundColor Red; exit 1 }
function Run($block, $description) {
    if ($DryRun) { Note "[dry-run] $description"; return }
    & $block
}

foreach ($tool in 'ssh', 'scp') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Fail "$tool not found. Install the OpenSSH client: Settings -> Apps -> Optional features."
    }
}

Say 'claude-notify setup'
Note "dev host:   $DevHost"
Note "remote dir: $RemoteDir"
if ($DryRun) { Note 'DRY RUN — nothing will be changed' }

# ── 1. reachability ─────────────────────────────────────────────────────────
Say "1/6  checking that '$DevHost' is reachable"
if (-not $DryRun) {
    & ssh -o BatchMode=yes -o ConnectTimeout=10 $DevHost 'true' 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ''
        Write-Host "'ssh $DevHost true' did not succeed." -ForegroundColor Red
        Write-Host ''
        Write-Host '<DevHost> must be something ssh can already reach on its own:'
        Write-Host '  a Host alias from your ssh config   e.g.  .\setup.ps1 my-dev-box'
        Write-Host '  or user@host                        e.g.  .\setup.ps1 you@10.0.0.17'
        Write-Host '  It is not the remote username on its own.'
        Write-Host ''
        Write-Host "Run 'ssh $DevHost true' by hand to see what ssh says."
        exit 1
    }
}
Note 'ok'

# ── 2. copy the project over ────────────────────────────────────────────────
Say "2/6  copying the project to ${DevHost}:$RemoteDir"
Run {
    # Stage a copy without local-only files, then push it in one go.
    $stage = Join-Path $env:TEMP ("claude-notify-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Copy-Item -Path (Join-Path $Root '*') -Destination $stage -Recurse -Force `
        -Exclude @('.git', 'config.env')
    & ssh $DevHost "mkdir -p $RemoteDir"
    & scp -qr "$stage\*" "${DevHost}:$RemoteDir/"
    Remove-Item -Recurse -Force $stage
    & ssh $DevHost "chmod +x $RemoteDir/*.sh $RemoteDir/bin/*.sh $RemoteDir/tunnel/*.sh $RemoteDir/server/*.py"
} "would stage the project and scp it to ${DevHost}:$RemoteDir"
Note 'copied'

# ── 3. remote install ───────────────────────────────────────────────────────
Say '3/6  installing hooks on the dev host'
Run { & ssh $DevHost "$RemoteDir/install.sh" | Out-Null } "would run $RemoteDir/install.sh"
Note 'hooks registered in ~/.claude/settings.json'

# ── 4. remote config ────────────────────────────────────────────────────────
Say '4/6  writing the remote config'
$sed = "sed -i.bak 's|^WS_PORT=.*|WS_PORT=\""$LocalPort\""|' $RemoteDir/config.env"
Run { & ssh $DevHost $sed } "would set WS_PORT=$LocalPort"
Note "ws port=$LocalPort"

# ── 5. tunnel as a scheduled task ───────────────────────────────────────────
Say '5/6  registering the tunnel to start at logon'
$sshExe = (Get-Command ssh).Source
$sshArgs = "-N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 " +
           "-L ${LocalPort}:127.0.0.1:${LocalPort} $DevHost"
Run {
    $action  = New-ScheduledTaskAction -Execute $sshExe -Argument $sshArgs
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    # Restart if the tunnel drops (dev host rebooted, laptop changed network).
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
                    -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
                    -ExecutionTimeLimit ([TimeSpan]::Zero) -Hidden
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Settings $settings -Description 'claude-notify SSH tunnel' | Out-Null
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 3
} "would register and start the scheduled task '$TaskName' running: ssh $sshArgs"
Note "task '$TaskName' registered"

# ── 6. server + extension ───────────────────────────────────────────────────
Say '6/6  notify server and browser extension'
Run { & ssh $DevHost "$RemoteDir/bin/serverctl.sh start" | Out-Null } 'would start the notify server'
# No copying: this folder is already on the machine with the browser.
$ExtensionDir = Join-Path $Root 'extension'
Note "load it from $ExtensionDir"

if (-not $DryRun) {
    Say 'checking the tunnel'
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$LocalPort/health" -TimeoutSec 5
        Note "the dev host answered: clients = $($health.clients)"
    } catch {
        Note 'no answer yet — give the task a few seconds, then re-check:'
        Note "  curl http://127.0.0.1:$LocalPort/health"
    }
}

Say 'Done.'
@"
Load the extension:
  chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  $ExtensionDir
  (works in Chrome, Edge, Brave, Vivaldi)

  Point the browser at this folder directly — it is already on this machine. After you pull
  changes to the project, press Reload on the extension's card and you are up to date.

Manage the tunnel:
  Start-ScheduledTask  -TaskName $TaskName
  Stop-ScheduledTask   -TaskName $TaskName
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:`$false

Check everything on the dev host:
  ssh $DevHost "$RemoteDir/selftest.sh"
"@ | Write-Host
