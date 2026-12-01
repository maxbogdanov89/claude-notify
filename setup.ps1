<#
.SYNOPSIS
  claude-notify - one-command setup, run ON YOUR WINDOWS LAPTOP.

.DESCRIPTION
  Sets up both machines for the browser-extension transport:
    1. checks that the dev host is reachable
    2. copies this project to the dev host
    3. runs the remote installer: config with a fresh access token, Claude Code hooks, server
    4. registers a scheduled task that keeps the SSH port forward up at logon
    5. hands the port and token to the extension and tells you where to load it from -
       this very folder, no copying

  Requires the built-in OpenSSH client (Windows 10 1809+): `ssh` and `scp` on PATH.

  This file is kept pure ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less script
  in the ANSI code page, where the bytes of a UTF-8 dash include a curly quote character
  that PowerShell treats as a string delimiter.

.PARAMETER DevHost
  Anything ssh already reaches - a Host alias from %USERPROFILE%\.ssh\config, or user@host.

.PARAMETER Plugin
  The hooks come from the remote-notify Claude Code plugin: install the server only.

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
    [switch] $Plugin,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$TaskName = 'claude-notify-tunnel'

function Write-Step([string] $Text)   { Write-Host ''; Write-Host $Text -ForegroundColor Cyan }
function Write-Detail([string] $Text) { Write-Host "  $Text" }
function Exit-WithError([string] $Text) { Write-Host "error: $Text" -ForegroundColor Red; exit 1 }
function Invoke-Step([scriptblock] $Block, [string] $Description) {
    if ($DryRun) { Write-Detail "[dry-run] $Description"; return }
    & $Block
}
# Windows PowerShell 5.1 turns each stderr line of a redirected native program into an error
# record, and under 'Stop' the first one - an ssh warning about a new host key, say - ends the
# script. Native tools run under 'Continue' and are judged by their exit code instead.
function Invoke-Native([string] $What, [scriptblock] $Block) {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & $Block } finally { $ErrorActionPreference = $saved }
    if ($LASTEXITCODE -ne 0) { Exit-WithError "$What failed (exit code $LASTEXITCODE)" }
    return $out
}

foreach ($tool in 'ssh', 'scp') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Exit-WithError "$tool not found. Install the OpenSSH client: Settings -> Apps -> Optional features."
    }
}

Write-Step 'claude-notify setup'
Write-Detail "dev host:   $DevHost"
Write-Detail "remote dir: $RemoteDir"
Write-Detail "port:       $LocalPort"
if ($DryRun) { Write-Detail 'DRY RUN - nothing will be changed' }

# -- 1. reachability ---------------------------------------------------------
Write-Step "1/5  checking that '$DevHost' is reachable"
if (-not $DryRun) {
    $ErrorActionPreference = 'Continue'
    & ssh -o BatchMode=yes -o ConnectTimeout=10 $DevHost 'true' 2>$null
    $ErrorActionPreference = 'Stop'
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
Write-Detail 'ok'

# -- 2. copy the project over ------------------------------------------------
Write-Step "2/5  copying the project to ${DevHost}:$RemoteDir"
Invoke-Step {
    # Stage a copy without local-only files, then push it in one go.
    $stage = Join-Path $env:TEMP ('claude-notify-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Copy-Item -Path (Join-Path $Root '*') -Destination $stage -Recurse -Force
    # Removed after the copy rather than with -Exclude, which only looks at top-level names:
    # extension\config.local.json holds this laptop's token and must not travel.
    foreach ($local in '.git', '.github', 'tests', 'docs', 'config.env',
                       'extension\config.local.json') {
        Remove-Item -Recurse -Force (Join-Path $stage $local) -ErrorAction SilentlyContinue
    }
    try {
        Invoke-Native 'creating the remote folder' { & ssh $DevHost "mkdir -p $RemoteDir" }
        Invoke-Native 'copying with scp' { & scp -qr "$stage\*" "${DevHost}:$RemoteDir/" }
    } finally {
        Remove-Item -Recurse -Force $stage
    }
    Invoke-Native 'chmod on the dev host' {
        & ssh $DevHost "chmod +x $RemoteDir/*.sh $RemoteDir/bin/*.sh $RemoteDir/bin/*.py $RemoteDir/tunnel/*.sh $RemoteDir/server/*.py"
    }
} "would stage the project and scp it to ${DevHost}:$RemoteDir"
Write-Detail 'copied'

# -- 3. remote install -------------------------------------------------------
Write-Step '3/5  installing on the dev host'
$installArgs = "--port $LocalPort"
if ($Plugin) { $installArgs += ' --no-hooks' }
$Token = ''
Invoke-Step {
    Invoke-Native "install.sh on $DevHost" { & ssh $DevHost "$RemoteDir/install.sh $installArgs" } | Out-Null
} "would run $RemoteDir/install.sh $installArgs"
if (-not $DryRun) {
    $Token = Invoke-Native 'reading the access token' {
        & ssh $DevHost "$RemoteDir/bin/serverctl.sh token" 2>$null
    } | Select-Object -First 1
    if (-not $Token) { Exit-WithError 'could not read the access token from the dev host' }
    $Token = $Token.Trim()
}
if ($Plugin) { Write-Detail "server listening on the dev host's 127.0.0.1:$LocalPort; hooks left to the plugin" }
else         { Write-Detail "hooks registered, server listening on the dev host's 127.0.0.1:$LocalPort" }

# -- 4. port forward as a scheduled task -------------------------------------
Write-Step '4/5  registering the port forward to start at logon'
$sshExe = (Get-Command ssh).Source
$sshArgs = "-N -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 " +
           "-o ServerAliveCountMax=3 -L ${LocalPort}:127.0.0.1:${LocalPort} $DevHost"
# Task Scheduler restarts a task only when it fails to start, not when ssh exits later (dev
# host rebooted, laptop changed network), and ssh run directly gets a console window. A small
# script run hidden fixes both: no window, and the forward comes back 15 seconds after it
# drops. It also keeps what ssh says - a refused host key or login fails silently otherwise.
$TunnelDir    = Join-Path $env:LOCALAPPDATA 'claude-notify'
$TunnelScript = Join-Path $TunnelDir 'tunnel.ps1'
$TunnelLog    = Join-Path $TunnelDir 'tunnel.log'
function ConvertTo-Quoted([string] $Text) { "'" + $Text.Replace("'", "''") + "'" }
$tunnelBody = @"
# Written by claude-notify setup.ps1: keeps the SSH port forward up. Re-run setup to change it.
`$log = $(ConvertTo-Quoted $TunnelLog)
while (`$true) {
    if ((Test-Path `$log) -and (Get-Item `$log).Length -gt 1MB) { Move-Item `$log (`$log + '.old') -Force }
    Add-Content -Path `$log -Value ("{0} starting: ssh $sshArgs" -f (Get-Date -Format s))
    & $(ConvertTo-Quoted $sshExe) $($sshArgs -split ' ' | ForEach-Object { ConvertTo-Quoted $_ }) 2>&1 |
        ForEach-Object { Add-Content -Path `$log -Value "  `$_" }
    Add-Content -Path `$log -Value ("{0} ssh exited with {1}, retrying in 15s" -f (Get-Date -Format s), `$LASTEXITCODE)
    Start-Sleep -Seconds 15
}
"@
# Checked on every run, dry runs included, so CI catches a quoting slip in the generated code.
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseInput($tunnelBody, [ref]$null, [ref]$parseErrors) | Out-Null
if ($parseErrors) { Exit-WithError "internal: the generated tunnel script does not parse: $($parseErrors[0].Message)" }
Invoke-Step {
    New-Item -ItemType Directory -Path $TunnelDir -Force | Out-Null
    # UTF-8 with a BOM: Windows PowerShell 5.1 misreads a BOM-less file, and the paths in it
    # contain the user name, which need not be ASCII.
    [System.IO.File]::WriteAllText($TunnelScript, $tunnelBody, (New-Object System.Text.UTF8Encoding $true))
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' `
                   -Argument ("-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass " +
                              "-File `"$TunnelScript`"")
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    # Covers the loop itself dying, e.g. PowerShell killed by hand.
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
                    -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
                    -ExecutionTimeLimit ([TimeSpan]::Zero) -Hidden
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Settings $settings -Description 'claude-notify SSH port forward' | Out-Null
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 3
} "would write $TunnelScript and register the scheduled task '$TaskName' running it: ssh $sshArgs"
Write-Detail "task '$TaskName' registered"

# -- 5. extension ------------------------------------------------------------
Write-Step '5/5  browser extension'
# No copying: this folder is already on the machine with the browser. The extension reads its
# port and token from config.local.json next to it (git-ignored).
$ExtensionDir = Join-Path $Root 'extension'
Invoke-Step {
    $json = @{ port = $LocalPort; token = $Token } | ConvertTo-Json -Compress
    [System.IO.File]::WriteAllText((Join-Path $ExtensionDir 'config.local.json'), $json)
} 'would write extension\config.local.json with the port and token'
Write-Detail "load it from $ExtensionDir"

if (-not $DryRun) {
    Write-Step 'checking the forward'
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$LocalPort/health" -TimeoutSec 5
        Write-Detail "the dev host ($($health.host)) answered - the forward is live"
    } catch {
        Write-Detail 'no answer yet - give the task a few seconds, then re-check:'
        Write-Detail "  curl http://127.0.0.1:$LocalPort/health"
    }
}

Write-Step 'Done.'
@"
Load the extension:
  chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  $ExtensionDir
  (works in Chrome, Edge, Brave, Vivaldi)

  Point the browser at this folder directly - it is already on this machine. After you pull
  changes to the project, press Reload on the extension's card and you are up to date.
  If the extension was already loaded, press Reload now so it picks up the token.

Manage the port forward (what ssh says is in $TunnelLog):
  Start-ScheduledTask  -TaskName $TaskName
  Stop-ScheduledTask   -TaskName $TaskName
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:`$false

Check everything on the dev host:
  ssh $DevHost "$RemoteDir/selftest.sh"
"@ | Write-Host
