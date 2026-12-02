<#
.SYNOPSIS
    Hardened unattended software installer (winget) for Windows 10 and Windows 11.

.DESCRIPTION
    Fixes for the plain "winget install ...; winget install ..." chain:
      - Runs elevated (self-elevates; -NoElevate to fail instead)
      - Resolves winget.exe even when it is not on PATH (admin / SYSTEM / fresh Win11 profile)
      - Verifies winget is truly usable (version + live source query), repairs sources if not,
        and calls Install-Winget.ps1 (same folder) as a last resort
      - Uses --source winget so a broken/blocked msstore source cannot break installs
      - Accepts source + package agreements and disables interactivity (no hidden prompts)
      - Hard timeout per install, retries, known-exit-code handling, per-app summary
      - Log: C:\ProgramData\WingetSetup\Logs

    Exit codes: 0 all OK | 1 one or more failed | 2 winget unusable | 5 not admin | 6 not run from file
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$NoElevate,
    [int]$Retries = 3,
    [int]$InstallTimeoutSec = 1200,
    # Where to fetch the winget installer from if winget is broken and no local copy sits next to this script.
    [string]$WingetInstallerUrl = 'https://github.com/akaashology/Setup/raw/refs/heads/main/Winget.ps1'
)

# ---------------------------------------------------------------- app list
$Apps = @(
    @{ Name = 'Google Chrome';  Id = 'Google.Chrome' }
    @{ Name = 'Everything';     Id = 'voidtools.Everything' }
    @{ Name = 'MPC-BE';         Id = 'MPC-BE.MPC-BE' }
    @{ Name = 'Brave';          Id = 'Brave.Brave' }
    @{ Name = '7-Zip';          Id = '7zip.7zip' }
    @{ Name = 'WinRAR';         Id = 'RARLab.WinRAR' }
    @{ Name = 'UltraViewer';    Id = 'DucFabulous.UltraViewer' }
    @{ Name = 'qBittorrent';    Id = 'qBittorrent.qBittorrent' }
)

# ---------------------------------------------------------------- elevation / PS 5.1
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -or $PSVersionTable.PSEdition -eq 'Core') {
    if (-not $isAdmin -and $NoElevate) { Write-Error 'Administrator rights required.'; exit 5 }
    if (-not $PSCommandPath) { Write-Error 'Run this from a saved .ps1 file.'; exit 6 }
    $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
                 '-Retries', $Retries, '-InstallTimeoutSec', $InstallTimeoutSec)
    $sp = @{ FilePath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
             ArgumentList = $argList; Wait = $true; PassThru = $true }
    if (-not $isAdmin) { $sp['Verb'] = 'RunAs' } else { $sp['NoNewWindow'] = $true }
    try { $p = Start-Process @sp; exit $p.ExitCode }
    catch { Write-Error "Elevation failed/declined: $($_.Exception.Message)"; exit 5 }
}

# ---------------------------------------------------------------- environment
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
$ConfirmPreference     = 'None'
try {
    $proto = [Net.SecurityProtocolType]::Tls12
    try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch { }
    [Net.ServicePointManager]::SecurityProtocol = $proto
} catch { [Net.ServicePointManager]::SecurityProtocol = 3072 }

$LogDir  = Join-Path $env:ProgramData 'WingetSetup\Logs'
$null    = New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction SilentlyContinue
$LogFile = Join-Path $LogDir ("Softy-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

function Write-Log {
    param([string]$Message, [ValidateSet('INFO','OK','WARN','ERROR')][string]$Level = 'INFO')
    $line  = '[{0}] [{1,-5}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    $color = switch ($Level) { 'OK' {'Green'} 'WARN' {'Yellow'} 'ERROR' {'Red'} default {'Gray'} }
    Write-Host $line -ForegroundColor $color
    try { Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue } catch { }
}

# ---------------------------------------------------------------- winget helpers
function Update-SessionPath {
    $env:Path = "$([Environment]::GetEnvironmentVariable('Path','Machine'));$([Environment]::GetEnvironmentVariable('Path','User'))"
    $wa = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if (($env:Path -split ';') -notcontains $wa) { $env:Path += ";$wa" }
}

function Get-WingetPath {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $p = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    if (Test-Path $p) { return $p }
    try {
        $dirs = Get-ChildItem "$env:ProgramFiles\WindowsApps" -Directory `
                  -Filter 'Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe' -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending
        foreach ($d in $dirs) { $e = Join-Path $d.FullName 'winget.exe'; if (Test-Path $e) { return $e } }
    } catch { }
    return $null
}

function Invoke-Winget {
    param([string]$Exe, [string[]]$Arguments, [int]$TimeoutSec = 180)
    $tmp = Join-Path $env:TEMP ('wg_' + [guid]::NewGuid().ToString('N'))
    $o = "$tmp.out"; $e = "$tmp.err"; $msg = ''
    $res = [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $false }
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -PassThru `
                -RedirectStandardOutput $o -RedirectStandardError $e -ErrorAction Stop
        $null = $p.Handle
        if ($p.WaitForExit($TimeoutSec * 1000)) { $p.WaitForExit(); $res.ExitCode = $p.ExitCode }
        else {
            $res.TimedOut = $true
            try {
                Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" -ErrorAction SilentlyContinue |
                    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            } catch { }
        }
    } catch { $msg = $_.Exception.Message }
    finally {
        $txt = ''
        foreach ($f in @($o, $e)) {
            if (Test-Path $f) {
                $c = Get-Content $f -Raw -ErrorAction SilentlyContinue
                if ($c) { $txt += $c }
                Remove-Item $f -Force -ErrorAction SilentlyContinue
            }
        }
        $res.Output = ($msg + "`n" + $txt).Trim()
    }
    return $res
}

function Write-WingetOutput {
    param([string]$Text)
    foreach ($l in ($Text -split "`r?`n")) {
        if ($l.Trim() -and $l -notmatch '^[\s\-\\|/]+$' -and $l -notmatch '^\s*[\u2588\u2592\u2591]') { Write-Log "    $($l.Trim())" }
    }
}

function Test-WingetReady {
    param([string]$Exe)
    if (-not $Exe -or -not (Test-Path $Exe)) { return $false }
    $v = Invoke-Winget -Exe $Exe -Arguments @('--version') -TimeoutSec 60
    if ($v.ExitCode -ne 0 -or $v.Output -notmatch 'v?\d+\.\d+') { return $false }
    $r = Invoke-Winget -Exe $Exe -TimeoutSec 150 -Arguments @(
        'search', '--id', '7zip.7zip', '--exact', '--source', 'winget',
        '--accept-source-agreements', '--disable-interactivity')
    return (-not $r.TimedOut -and $r.ExitCode -eq 0)
}

function Repair-Sources {
    param([string]$Exe)
    Write-Log 'Resetting winget sources...' 'WARN'
    foreach ($d in @("$env:LOCALAPPDATA\Temp\WinGet", "$env:TEMP\WinGet")) {
        if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $null = Invoke-Winget -Exe $Exe -TimeoutSec 120 -Arguments @('source', 'reset', '--force', '--disable-interactivity')
    $null = Invoke-Winget -Exe $Exe -TimeoutSec 180 -Arguments @('source', 'update', '--accept-source-agreements', '--disable-interactivity')
    if (Test-WingetReady $Exe) { return $true }
    try { Get-AppxPackage -Name 'Microsoft.Winget.Source' -ErrorAction SilentlyContinue | Remove-AppxPackage -ErrorAction SilentlyContinue } catch { }
    $null = Invoke-Winget -Exe $Exe -TimeoutSec 180 -Arguments @('source', 'update', '--accept-source-agreements', '--disable-interactivity')
    return (Test-WingetReady $Exe)
}

function Confirm-Winget {
    <# Returns the path of a verified-working winget.exe, or $null. #>
    Update-SessionPath
    $wg = Get-WingetPath
    if (Test-WingetReady $wg) { return $wg }

    if ($wg -and (Test-Path $wg)) {
        Write-Log 'winget found but not usable - repairing sources.' 'WARN'
        if (Repair-Sources $wg) { return $wg }
    }

    # Last resort: run the winget installer - a copy next to this script if there is one,
    # otherwise download it (Run.ps1 saves this script on its own in %TEMP%, so there is no sibling file).
    $installer = $null
    if ($PSScriptRoot) {
        foreach ($n in 'Winget.ps1', 'Install-Winget.ps1') {
            $c = Join-Path $PSScriptRoot $n
            if (Test-Path $c) { $installer = $c; break }
        }
    }
    if (-not $installer -and $WingetInstallerUrl -match '^https://') {
        try {
            $dl = Join-Path $env:TEMP 'Winget-Installer.ps1'
            Write-Log "Downloading winget installer: $WingetInstallerUrl" 'WARN'
            Invoke-WebRequest -Uri $WingetInstallerUrl -OutFile $dl -UseBasicParsing -ErrorAction Stop
            if ((Get-Item $dl).Length -gt 1000) { $installer = $dl }
        } catch { Write-Log "Could not download winget installer: $($_.Exception.Message)" 'ERROR' }
    }
    if ($installer -and (Test-Path $installer)) {
        Write-Log "Running $(Split-Path $installer -Leaf) -Force to repair/update winget..." 'WARN'
        $p = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
                -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$installer`"", '-Force') `
                -Wait -PassThru -NoNewWindow
        Write-Log "Winget installer exit code: $($p.ExitCode)"
        Update-SessionPath
        $wg = Get-WingetPath
        if (Test-WingetReady $wg) { return $wg }
    } else {
        Write-Log 'No winget installer available (not next to this script, download failed) - cannot auto-repair further.' 'ERROR'
    }
    return $null
}

# ---------------------------------------------------------------- main
Write-Log "=== Softy installer started | $((Get-CimInstance Win32_OperatingSystem).Caption) ==="
$wg = Confirm-Winget
if (-not $wg) {
    Write-Log 'winget is not usable. Aborting. Send the log file for diagnosis.' 'ERROR'
    Write-Log "Log: $LogFile"
    exit 2
}
Write-Log "Using winget: $wg" 'OK'

# exit codes treated as success
$okCodes = @(0, 0x8A150061, 0x8A15002B, 3010, 1641)   # ok, already installed, nothing to do, reboot needed

$results = @()
foreach ($app in $Apps) {
    Write-Log "--- $($app.Name) ($($app.Id)) ---"
    $status = 'FAILED'; $code = $null
    for ($try = 1; $try -le $Retries; $try++) {
        $r = Invoke-Winget -Exe $wg -TimeoutSec $InstallTimeoutSec -Arguments @(
            'install', '--id', $app.Id, '--exact', '--source', 'winget', '--silent',
            '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        $code = $r.ExitCode
        Write-WingetOutput $r.Output

        if ($r.TimedOut) { Write-Log "Attempt $try/$Retries timed out." 'WARN' }
        elseif ($okCodes -contains $code) {
            $status = if ($code -eq 0x8A150061 -or $code -eq 0x8A15002B) { 'ALREADY' }
                      elseif ($code -eq 3010 -or $code -eq 1641) { 'OK (reboot needed)' }
                      else { 'OK' }
            Write-Log "$($app.Name): $status" 'OK'
            break
        }
        else {
            Write-Log ("Attempt {0}/{1} failed, exit 0x{2:X8}" -f $try, $Retries, $code) 'WARN'
            if ($code -eq 0x8A15000F -or $r.Output -match 'Failed when opening source|source reset|certificate|0x8a15005e|0x8a15003b') {
                [void](Repair-Sources $wg)
            }
            if ($code -eq 0x8A150010) { Write-Log "Package id '$($app.Id)' not found in the winget source." 'ERROR'; break }
        }
        if ($try -lt $Retries) { Start-Sleep -Seconds (5 * $try) }
    }
    $results += [pscustomobject]@{ App = $app.Name; Status = $status; ExitCode = ('0x{0:X8}' -f [int]$code) }
}

Write-Log '=== SUMMARY ==='
foreach ($x in $results) {
    $lvl = if ($x.Status -eq 'FAILED') { 'ERROR' } else { 'OK' }
    Write-Log ("{0,-14} {1,-20} {2}" -f $x.App, $x.Status, $x.ExitCode) $lvl
}
$failed = @($results | Where-Object { $_.Status -eq 'FAILED' }).Count
Write-Log "Done. Failed: $failed / $($results.Count). Log: $LogFile"
if ($failed -gt 0) { exit 1 } else { exit 0 }
