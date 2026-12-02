#Requires -Version 5.1
<#
.SYNOPSIS
    Windows settings tweaker - fully standalone, no other files needed.

.DESCRIPTION
    Edit the $Config block below, then run it. Nothing here depends on any other script.

.EXAMPLE
    .\Settings.ps1                      # interactive menu
    .\Settings.ps1 -All                 # apply everything turned on in $Config, no prompts
    .\Settings.ps1 -List                # show what each switch does, then exit
    .\Settings.ps1 -BatteryPercent      # apply just one setting
    .\Settings.ps1 -All -NoRestartExplorer
#>
[CmdletBinding()]
param(
    [switch]$All,
    [switch]$Theme,
    [switch]$DesktopIcons,
    [switch]$TaskbarSearchIcon,
    [switch]$ExplorerThisPC,
    [switch]$HideQuickAccessHistory,
    [switch]$TimeZone,
    [switch]$TimeFormat12h,
    [switch]$DisableEncryption,
    [switch]$EndTask,
    [switch]$LongPaths,
    [switch]$BatteryPercent,
    [switch]$RemoteExtras,
    [switch]$SmartAppControl,
    [switch]$TaskbarCombine,
    [switch]$List,
    [switch]$NoElevate,
    [switch]$NoRestartExplorer,
    [switch]$ConfirmEncryption      # skip the "type YES" prompt before BitLocker is turned off
)

# ================================= CONFIG ==================================
# Only used by -All (and the interactive menu's "Apply all enabled" option).
# Flip anything to $false to leave it alone; the per-setting switches above work regardless of this.
$Config = @{
    Theme                   = @{ Enabled = $true;  LightTheme = $true }
    DesktopIcons            = @{ Enabled = $true }
    TaskbarSearchIcon       = @{ Enabled = $true }
    ExplorerThisPC          = @{ Enabled = $true }
    HideQuickAccessHistory  = @{ Enabled = $true }
    TimeZone                = @{ Enabled = $true;  Value = 'India Standard Time' }
    TimeFormat12h           = @{ Enabled = $true }
    DisableEncryption       = @{ Enabled = $false }  # OFF by default: decrypts every BitLocker volume. Turn on deliberately.
    EndTask                 = @{ Enabled = $true }   # Windows 11 only
    LongPaths               = @{ Enabled = $true }   # Windows 11 only (by request; also works on Win10 1607+)
    BatteryPercent          = @{ Enabled = $true }   # Windows 11 only, needs 23H2 or newer to have any effect
    SmartAppControl         = @{ Enabled = $true }   # only works while SAC is still in Evaluation mode - see the function
    TaskbarCombine          = @{ Enabled = $true;  Mode = 'Full' }   # Mode: Always | Full | Never
    RemoteExtras            = @{ Enabled = $false; Url = 'https://github.com/BlueStreak79/Setup/raw/refs/heads/main/Settings.ps1' }   # runs remote code - asks for confirmation unless Enabled
}
# ============================================================================

function Write-Log {
    param([Parameter(Mandatory)][string]$Message, [ValidateSet('INFO', 'OK', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $color = @{ INFO = 'Cyan'; OK = 'Green'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    Write-Host ("[{0}] {1}" -f $Level, $Message) -ForegroundColor $color
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-IsWindows11 {
    # Build 22000 is the first Windows 11 build.
    [Environment]::OSVersion.Version.Build -ge 22000
}

function Invoke-SelfElevate {
    param([string[]]$ArgList = @())
    if (-not $PSCommandPath) {
        Write-Log 'Not running as administrator, and this was not run from a saved .ps1 file, so it cannot relaunch itself. Open PowerShell as Administrator and run it again.' 'ERROR'
        return $false
    }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath)) + $ArgList
    Start-Process -FilePath powershell.exe -ArgumentList $a -Verb RunAs
    return $true
}

function Set-RegValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Value,
        [string]$Type = 'DWord'
    )
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Send-SettingChangeBroadcast {
    <# Tells running apps (Explorer, taskbar, clock) to re-read settings without signing out. #>
    param([string[]]$Areas = @('Environment', 'Policy', 'intl'))
    try {
        if (-not ('Native.SettingsBroadcast' -as [type])) {
            Add-Type -Namespace Native -Name SettingsBroadcast -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
        }
        $result = [UIntPtr]::Zero
        foreach ($area in $Areas) {
            [Native.SettingsBroadcast]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, $area, 2, 5000, [ref]$result) | Out-Null
        }
    } catch { }
}

# ---------------------------------------------------------------------------
# Individual settings
# ---------------------------------------------------------------------------

function Set-Theme {
    param([bool]$Light = $true)
    $p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    Set-RegValue $p 'SystemUsesLightTheme' ([int]$Light)
    Set-RegValue $p 'AppsUseLightTheme' ([int]$Light)
    Write-Log ("Theme set to {0}" -f ($(if ($Light) { 'light' } else { 'dark' }))) 'OK'
}

function Enable-DesktopIcons {
    $p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel'
    foreach ($g in @(
        '{20D04FE0-3AEA-1069-A2D8-08002B30309D}',   # This PC
        '{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}',   # Network
        '{59031a47-3f72-44a7-89c5-5595fe6b30ee}',   # User files
        '{645FF040-5081-101B-9F08-00AA002F954E}'    # Recycle Bin
    )) { Set-RegValue $p $g 0 }
    Write-Log 'Desktop icons enabled (This PC, Network, User files, Recycle Bin)' 'OK'
}

function Set-TaskbarSearchIconOnly {
    Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 1
    Write-Log 'Taskbar search set to icon only' 'OK'
}

function Set-ExplorerOpensThisPC {
    Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 1
    Write-Log 'File Explorer now opens to This PC' 'OK'
}

function Hide-QuickAccessHistory {
    $p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-RegValue $p 'ShowFrequent' 0
    Set-RegValue $p 'ShowRecent' 0
    Write-Log 'Quick Access history hidden' 'OK'
}

function Set-SystemTimeZone {
    param([Parameter(Mandatory)][string]$Id)
    try {
        & tzutil.exe /s "$Id"
        if ($LASTEXITCODE -eq 0) { Write-Log "Time zone set to $Id" 'OK' }
        else { Write-Log "tzutil rejected time zone '$Id' (exit $LASTEXITCODE). List valid IDs with: tzutil /l" 'ERROR' }
    } catch {
        Write-Log "Could not set time zone '$Id': $($_.Exception.Message)" 'ERROR'
    }
}

function Set-TimeFormat12Hour {
    $p = 'HKCU:\Control Panel\International'
    Set-ItemProperty -Path $p -Name 'sTimeFormat' -Value 'h:mm:ss tt'
    Set-ItemProperty -Path $p -Name 'sShortTime' -Value 'h:mm tt'
    Send-SettingChangeBroadcast
    Write-Log 'Clock set to 12-hour format (taskbar clock updates now; some apps need a sign-out)' 'OK'
}

function Disable-ActiveEncryption {
    <# Turns off BitLocker / Device Encryption on every volume that is not already fully decrypted.
       Judges by VolumeStatus (actually encrypted), not just ProtectionStatus (protectors active) - a
       drive can be fully/partly encrypted with protection suspended, and the old check missed that.
       Decryption runs in the background after this starts - it is not instant. #>
    if (-not (Test-IsAdmin)) { Write-Log 'Administrator rights required to change encryption.' 'ERROR'; return }
    if (-not $ConfirmEncryption) {
        Write-Host 'This will start DECRYPTING every encrypted volume on this PC.' -ForegroundColor Yellow
        $answer = ''
        try { $answer = Read-Host 'Type YES to continue (or run with -ConfirmEncryption)' } catch { }
        if ($answer -cne 'YES') { Write-Log 'Encryption left unchanged (not confirmed).' 'WARN'; return }
    }
    $touched = 0
    $failed  = @()
    try {
        if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
            $vols = Get-BitLockerVolume | Where-Object { $_.VolumeStatus -ne 'FullyDecrypted' }
            if (-not $vols) { Write-Log 'No encrypted volumes found.' 'OK'; return }
            foreach ($v in $vols) {
                try {
                    Write-Log "Disabling encryption on $($v.MountPoint) (status: $($v.VolumeStatus), protection: $($v.ProtectionStatus))..."
                    Disable-BitLocker -MountPoint $v.MountPoint -ErrorAction Stop | Out-Null
                    $touched++
                } catch {
                    $failed += $v.MountPoint
                    Write-Log "Could not disable encryption on $($v.MountPoint): $($_.Exception.Message)" 'ERROR'
                }
            }
        } else {
            Write-Log 'Get-BitLockerVolume is not available here - falling back to manage-bde.' 'WARN'
            $drives = (Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3').DeviceID
            foreach ($d in $drives) {
                $raw = (& manage-bde.exe -status $d 2>&1) -join "`n"
                if ($raw -match 'Conversion Status:\s*(Fully Encrypted|Encryption In Progress|Used Space Only Encrypted)') {
                    Write-Log "Disabling encryption on $d via manage-bde..."
                    $off = (& manage-bde.exe -off $d 2>&1) -join "`n"
                    if ($LASTEXITCODE -eq 0) { $touched++ }
                    else { $failed += $d; Write-Log "manage-bde -off $d failed (exit $LASTEXITCODE): $off" 'ERROR' }
                }
            }
        }
        if ($touched -gt 0) { Write-Log "Decryption started on $touched volume(s) - runs in the background. Check progress with: manage-bde -status" 'OK' }
        if ($failed.Count -eq 0 -and $touched -eq 0) { Write-Log 'No encrypted volumes found.' 'OK' }
        if ($failed.Count -gt 0) { Write-Log ("Failed on: " + ($failed -join ', ')) 'ERROR' }
    } catch {
        Write-Log "Failed to disable encryption: $($_.Exception.Message)" 'ERROR'
    }
}

function Enable-TaskbarEndTask {
    <# Windows 11 only: adds "End task" to the right-click menu on taskbar apps. #>
    if (-not (Test-IsWindows11)) { Write-Log 'Skipped "End task": Windows 11 only.' 'WARN'; return }
    Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask' 1
    Write-Log 'Taskbar "End task" enabled (right-click an app in the taskbar). Sign out or restart Explorer to see it.' 'OK'
}

function Enable-LongPaths {
    <# Windows 11 only, per request (the registry key also works on Windows 10 1607+). #>
    if (-not (Test-IsWindows11)) { Write-Log 'Skipped long paths: Windows 11 only (by request).' 'WARN'; return }
    if (-not (Test-IsAdmin)) { Write-Log 'Administrator rights required for long paths.' 'ERROR'; return }
    Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled' 1
    Write-Log 'Long path support enabled (apps that declare support can now use paths over 260 characters).' 'OK'
}

function Enable-BatteryPercentage {
    <# Windows 11 only; the setting itself only has an effect on 23H2 (Moment 4) and newer, and only on
       devices with a battery. On older Windows 11 builds this sets the value but nothing visibly changes. #>
    if (-not (Test-IsWindows11)) { Write-Log 'Skipped battery percentage: Windows 11 only.' 'WARN'; return }
    Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowBatteryPercentage' 1
    Write-Log 'Battery percentage enabled in the taskbar (laptops only; needs Windows 11 23H2+ to show up).' 'OK'
}

function Disable-SmartAppControl {
    <# Smart App Control states: Off (0), On/enforced (1), Evaluation (2).
       This flips the policy value to 0 and then READS IT BACK, so the log reflects what actually happened
       instead of assuming success. A restart is needed for it to take effect.
       Heads-up: Microsoft's documentation says that once SAC is off it generally cannot be turned back on
       without resetting/reinstalling Windows - treat this as a one-way switch. Behaviour may differ on
       newer builds, so verify in Windows Security > App & browser control > Smart App Control. #>
    if (-not (Test-IsAdmin)) { Write-Log 'Administrator rights required.' 'ERROR'; return }
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy'
    $name = 'VerifiedAndReputablePolicyState'
    $current = (Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue).$name

    if ($null -eq $current) { Write-Log 'Smart App Control policy key not found - not present on this system/edition.' 'OK'; return }
    if ($current -eq 0)     { Write-Log 'Smart App Control is already off.' 'OK'; return }
    if ($current -ne 1 -and $current -ne 2) { Write-Log "Unrecognized Smart App Control state ($current) - leaving it alone." 'WARN'; return }

    $label = if ($current -eq 2) { 'Evaluation' } else { 'On (enforced)' }
    try {
        Set-RegValue $path $name 0
    } catch {
        Write-Log "Could not write the Smart App Control policy ($label): $($_.Exception.Message)" 'ERROR'
        return
    }
    $after = (Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue).$name
    if ($after -eq 0) {
        Write-Log "Smart App Control was $label - policy set to Off. Restart required; it generally cannot be re-enabled without a Windows reset." 'OK'
    } else {
        Write-Log "Smart App Control was $label and the value did not change (now: $after). Turn it off in Windows Security instead." 'ERROR'
    }
}

function Set-TaskbarCombine {
    <# Mode: 'Always' = always combine + hide labels (Windows default), 'Full' = combine only once
       the taskbar is full, 'Never' = never combine. Applies to both the main and other monitors. #>
    param([ValidateSet('Always', 'Full', 'Never')][string]$Mode = 'Full')
    $value = @{ Always = 0; Full = 1; Never = 2 }[$Mode]
    $p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-RegValue $p 'TaskbarGlomLevel' $value
    Set-RegValue $p 'MMTaskbarGlomLevel' $value
    Write-Log "Taskbar button combining set to '$Mode'" 'OK'
}

function Invoke-RemoteSettingsJob {
    <# Runs another script straight from a URL, as a background job, with -All so it never
       hits an interactive prompt (a job has no console - Read-Host there just breaks). #>
    param([Parameter(Mandatory)][string]$Url)
    if ($Url -notmatch '^https://') { Write-Log 'Remote URL must be https - refusing.' 'ERROR'; return }
    if (-not $Config.RemoteExtras.Enabled) {
        Write-Host "This will download and RUN code from: $Url" -ForegroundColor Yellow
        $answer = ''
        try { $answer = Read-Host 'Type YES to continue' } catch { }
        if ($answer -cne 'YES') { Write-Log 'Remote job cancelled.' 'WARN'; return }
    }
    Write-Log "Starting remote job: $Url"
    $job = Start-Job -ScriptBlock {
        param($u)
        $code = Invoke-RestMethod -Uri $u -UseBasicParsing
        & ([ScriptBlock]::Create($code)) -All -NoElevate -NoRestartExplorer
    } -ArgumentList $Url
    $job | Wait-Job | Out-Null
    $out = Receive-Job -Job $job -ErrorAction SilentlyContinue
    $errs = $job.ChildJobs[0].Error
    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    if ($out)  { $out | ForEach-Object { Write-Host $_ } }
    if ($errs) { Write-Log ("Remote job reported errors: {0}" -f ($errs -join '; ')) 'WARN' }
    else       { Write-Log 'Remote job finished.' 'OK' }
}

# ---------------------------------------------------------------------------
# Menu / dispatch
# ---------------------------------------------------------------------------

$Catalog = [ordered]@{
    '1'  = @{ Name = 'Theme (light/dark)';                Switch = 'Theme';                  Action = { Set-Theme -Light $Config.Theme.LightTheme } }
    '2'  = @{ Name = 'Show desktop icons';                Switch = 'DesktopIcons';            Action = { Enable-DesktopIcons } }
    '3'  = @{ Name = 'Taskbar search: icon only';         Switch = 'TaskbarSearchIcon';       Action = { Set-TaskbarSearchIconOnly } }
    '4'  = @{ Name = 'Explorer opens to This PC';         Switch = 'ExplorerThisPC';          Action = { Set-ExplorerOpensThisPC } }
    '5'  = @{ Name = 'Hide Quick Access history';         Switch = 'HideQuickAccessHistory';  Action = { Hide-QuickAccessHistory } }
    '6'  = @{ Name = 'Set time zone';                     Switch = 'TimeZone';                Action = { Set-SystemTimeZone -Id $Config.TimeZone.Value } }
    '7'  = @{ Name = 'Clock: 12-hour format';             Switch = 'TimeFormat12h';           Action = { Set-TimeFormat12Hour } }
    '8'  = @{ Name = 'Disable active disk encryption';    Switch = 'DisableEncryption';       Action = { Disable-ActiveEncryption } }
    '9'  = @{ Name = 'Enable "End task" in taskbar (Win11 only)';    Switch = 'EndTask';        Action = { Enable-TaskbarEndTask } }
    '10' = @{ Name = 'Enable long paths (Win11 only)';               Switch = 'LongPaths';      Action = { Enable-LongPaths } }
    '11' = @{ Name = 'Show battery percentage in taskbar (Win11 only)'; Switch = 'BatteryPercent'; Action = { Enable-BatteryPercentage } }
    '12' = @{ Name = 'Run remote extras script (RemoteExtras.Url)'; Switch = 'RemoteExtras'; Action = { Invoke-RemoteSettingsJob -Url $Config.RemoteExtras.Url } }
    '13' = @{ Name = 'Turn off Smart App Control (only works in Evaluation mode)'; Switch = 'SmartAppControl'; Action = { Disable-SmartAppControl } }
    '14' = @{ Name = 'Taskbar: combine buttons (Config: TaskbarCombine.Mode)'; Switch = 'TaskbarCombine'; Action = { Set-TaskbarCombine -Mode $Config.TaskbarCombine.Mode } }
}

function Invoke-SelectedSettings {
    param([string[]]$Keys, [switch]$RestartExplorer)
    foreach ($k in $Keys) { & $Catalog[$k].Action }
    if ($RestartExplorer) {
        Write-Log 'Restarting Explorer so taskbar/desktop changes show up...'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Process explorer.exe
    }
}

function Show-SettingsMenu {
    while ($true) {
        Clear-Host
        Write-Host '=== Windows Settings ===' -ForegroundColor Cyan
        foreach ($k in $Catalog.Keys) { Write-Host ("{0,3}  {1}" -f $k, $Catalog[$k].Name) }
        Write-Host '  A  Apply everything enabled in the Config block'
        Write-Host '  0  Exit'
        $c = Read-Host 'Select'
        if ($c -eq '0') { return }
        elseif ($c -ieq 'A') {
            $enabled = $Catalog.Keys | Where-Object { $Config[$Catalog[$_].Switch].Enabled }
            Invoke-SelectedSettings -Keys $enabled -RestartExplorer
        }
        elseif ($Catalog.Contains($c)) {
            Invoke-SelectedSettings -Keys @($c) -RestartExplorer
        }
        else { Write-Log 'Invalid selection' 'WARN' }
        Read-Host 'Press ENTER to continue' | Out-Null
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

if ($List) {
    $Catalog.Values | ForEach-Object { $_.Name }
    return
}

if (-not $NoElevate -and -not (Test-IsAdmin)) {
    $pass = @()
    foreach ($p in $PSBoundParameters.Keys) {
        if ($p -eq 'NoElevate') { continue }
        $v = $PSBoundParameters[$p]
        if ($v -is [switch] -or $v -is [bool]) { if ($v) { $pass += "-$p" } } else { $pass += @("-$p", "$v") }
    }
    if (Invoke-SelfElevate -ArgList $pass) { return }
}

function Test-DifferentProfileWarning {
    <# Per-user (HKCU) tweaks land in the profile of whoever is running this elevated process.
       If a standard user approved UAC with an admin account's credentials, that is the admin's profile,
       not the signed-in user's. #>
    try {
        $ex = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop | Select-Object -First 1
        if ($ex) {
            $o = Invoke-CimMethod -InputObject $ex -MethodName GetOwner -ErrorAction Stop
            if ($o.User -and ($o.User -ine $env:USERNAME)) {
                Write-Log ("Running as '{0}' but the desktop belongs to '{1}'. Per-user settings (theme, taskbar, Explorer, clock) will apply to '{0}', not '{1}'." -f $env:USERNAME, $o.User) 'WARN'
            }
        }
    } catch { }
}
Test-DifferentProfileWarning

$explicitSwitches = @('Theme', 'DesktopIcons', 'TaskbarSearchIcon', 'ExplorerThisPC', 'HideQuickAccessHistory',
                       'TimeZone', 'TimeFormat12h', 'DisableEncryption', 'EndTask', 'LongPaths', 'BatteryPercent',
                       'SmartAppControl', 'TaskbarCombine', 'RemoteExtras') |
                    Where-Object { $PSBoundParameters.ContainsKey($_) }

if ($All) {
    $keys = $Catalog.Keys | Where-Object { $Config[$Catalog[$_].Switch].Enabled }
    Invoke-SelectedSettings -Keys $keys -RestartExplorer:(-not $NoRestartExplorer)
}
elseif ($explicitSwitches.Count -gt 0) {
    $keys = $Catalog.Keys | Where-Object { $explicitSwitches -contains $Catalog[$_].Switch }
    Invoke-SelectedSettings -Keys $keys -RestartExplorer:(-not $NoRestartExplorer)
}
else {
    Show-SettingsMenu
}