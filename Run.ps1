# ====================================
#   GARRY'S DIAGNOSTICS DASHBOARD
# ====================================
# Loads a tool list (tools.json), downloads the chosen tool, VERIFIES it, then launches it.
#
#   Integrity : entries with "Sha256" are hash-checked; a mismatch aborts and deletes the file.
#               Entries without a hash always ask for confirmation first.
#   Pinning   : set $Ref to a commit SHA (not 'main') so a later push can't change what runs.
#   Extras    : optional tools.local.json (same format as tools.json) is merged in. It is never
#               uploaded anywhere - see $LocalToolFiles below for where it is looked up.

$ErrorActionPreference = 'Stop'

# ---------------------------
# Config
# ---------------------------
$Repo = 'akaashology/Setup'
$Ref  = 'main'     # <-- replace with a full commit SHA once you are happy with the repo contents
$toolsJsonUrl = "https://github.com/$Repo/raw/$Ref/tools.json"

$LocalToolFiles = @(
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'tools.local.json' }),
    (Join-Path (Get-Location).Path 'tools.local.json'),
    (Join-Path $env:ProgramData 'GarryTools\tools.local.json')
) | Where-Object { $_ }

$AllowedTypes  = @('exe', 'ps1', 'cmd')
$ReservedKeys  = @('0', '9')            # Exit / System Information

try {
    $proto = [Net.SecurityProtocolType]::Tls12
    try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch { }
    [Net.ServicePointManager]::SecurityProtocol = $proto
} catch { [Net.ServicePointManager]::SecurityProtocol = 3072 }

# Private working folder for downloads (not a predictable shared path)
$WorkDir = Join-Path $env:TEMP ('GarryTools-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

# ---------------------------
# Helpers
# ---------------------------
function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function ConvertTo-ToolTable {
    <# JSON object -> ordered, upper-cased-key table so menu lookups are predictable. #>
    param($Json, [string]$Origin)
    $t = [ordered]@{}
    foreach ($p in $Json.PSObject.Properties) {
        $key = $p.Name.Trim().ToUpper()
        if ($ReservedKeys -contains $key) {
            Write-Host "⚠ ${Origin}: key '$key' is reserved - skipped." -ForegroundColor Yellow
            continue
        }
        $t[$key] = $p.Value
    }
    return $t
}

function Get-Tools {
    $json = Invoke-RestMethod -Uri $toolsJsonUrl -UseBasicParsing
    if (-not $json -or $json -is [string]) { throw 'Tools list is empty or not valid JSON.' }
    $tools = ConvertTo-ToolTable -Json $json -Origin 'tools.json'

    foreach ($f in $LocalToolFiles) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $local = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            $extra = ConvertTo-ToolTable -Json $local -Origin $f
            foreach ($k in $extra.Keys) { $tools[$k] = $extra[$k] }   # local entries add to / override
            Write-Host "ℹ Loaded $($extra.Count) local tool(s) from $f" -ForegroundColor DarkGray
        } catch {
            Write-Host "⚠ Could not read $f : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    return $tools
}

function Get-SafeFileName([string]$Text) {
    $bad = [IO.Path]::GetInvalidFileNameChars() -join ''
    $clean = ($Text -replace "[$([regex]::Escape($bad))\s]", '_')
    if ([string]::IsNullOrWhiteSpace($clean)) { 'tool' } else { $clean }
}

function Confirm-Run([string]$Prompt) {
    $a = ''
    try { $a = Read-Host $Prompt } catch { }
    return ($a -match '^(y|yes)$')
}

# ---------------------------
# Download, verify, run
# ---------------------------
function Download-And-Run($tool) {
    $file = $null
    $name = $null
    try {
        $name = [string]$tool.Name
        $url  = [string]$tool.Url
        $type = if ($tool.Type) { ([string]$tool.Type).ToLower() } else { 'exe' }

        if (-not $name -or -not $url) { throw 'Entry needs both Name and Url.' }
        if ($AllowedTypes -notcontains $type) { throw "Type '$type' is not allowed (use: $($AllowedTypes -join ', '))." }
        if ($url -notmatch '^https://') { throw 'Only https:// URLs are allowed.' }

        $file = Join-Path $WorkDir ("{0}.{1}" -f (Get-SafeFileName $name), $type)

        Write-Host "`n⏳ Downloading $name..."
        Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing
        if (-not (Test-Path -LiteralPath $file) -or (Get-Item -LiteralPath $file).Length -eq 0) {
            throw 'Download failed or file is empty.'
        }

        # ---- integrity
        $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        if ($tool.Sha256) {
            if ($actual -ine ([string]$tool.Sha256).Trim()) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                throw "SHA-256 MISMATCH - refusing to run.`n   expected: $($tool.Sha256)`n   actual  : $actual"
            }
            Write-Host "🔒 SHA-256 verified." -ForegroundColor Green
        } else {
            Write-Host "⚠ No SHA-256 pinned for '$name'. Source: $url" -ForegroundColor Yellow
            Write-Host "   Downloaded file SHA-256: $actual" -ForegroundColor DarkGray
            if (-not (Confirm-Run "Run it anyway? (y/N)")) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                Write-Host 'Cancelled.' -ForegroundColor Yellow
                return
            }
        }

        Write-Host "🚀 Launching $name..." -ForegroundColor Cyan
        switch ($type) {
            'exe' { Start-Process -FilePath $file }
            'ps1' { Start-Process powershell.exe -ArgumentList "-ExecutionPolicy Bypass -NoProfile -File `"$file`"" }
            'cmd' { Start-Process cmd.exe -ArgumentList "/c `"$file`"" }
        }
    }
    catch {
        $toolName = if ($name) { $name } else { '<unknown>' }
        Write-Host ("❌ Error while launching {0}: {1}" -f $toolName, $_.Exception.Message) -ForegroundColor Red
    }
}

# ---------------------------
# System Info Popup
# ---------------------------
function Show-SystemInfo {
    try {
        Add-Type -AssemblyName PresentationFramework

        $os    = Get-CimInstance Win32_OperatingSystem
        $cs    = Get-CimInstance Win32_ComputerSystem
        $cpu   = (Get-CimInstance Win32_Processor | Select-Object -First 1)
        $board = Get-CimInstance Win32_BaseBoard
        $gpu   = (Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name) -join ', '
        $bios  = Get-CimInstance Win32_BIOS
        $disks = try {
            (Get-PhysicalDisk | ForEach-Object { "$($_.FriendlyName) ($([math]::Round($_.Size/1GB)) GB)" }) -join ', '
        } catch { 'n/a' }

        $info = @"
💻 SYSTEM INFORMATION
────────────────────────────
Computer Name: $env:COMPUTERNAME
Model: $($cs.Model)
Serial Number: $($bios.SerialNumber)
Motherboard: $($board.Manufacturer) - $($board.Product)
CPU: $($cpu.Name)
RAM: $([math]::Round($cs.TotalPhysicalMemory / 1GB)) GB
Storage: $disks
GPU: $gpu
OS: $($os.Caption)
Version: $($os.Version)
Architecture: $env:PROCESSOR_ARCHITECTURE
"@
        [System.Windows.MessageBox]::Show($info, 'System Information', 'OK', 'Information') | Out-Null
    } catch {
        Write-Host "❌ Could not read system info: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ---------------------------
# Menu
# ---------------------------
function Get-MenuKeys($tools) {
    # letters first (A-Z), then numbers in numeric order
    @($tools.Keys | Sort-Object `
        @{ Expression = { $_ -match '^\d+$' } }, `
        @{ Expression = { if ($_ -match '^\d+$') { [int]$_ } else { 0 } } }, `
        @{ Expression = { $_ } })
}

function Show-Menu($tools) {
    Clear-Host
    Write-Host '====================================' -ForegroundColor Cyan
    Write-Host '   GARRY''S DIAGNOSTICS DASHBOARD'
    Write-Host '====================================' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'These diagnostics are created by Blue For Big Bro Garry'
    Write-Host 'Unlocking system secrets with just one click...Thank Me Later!'
    if (-not (Test-IsAdmin)) {
        Write-Host '(not running as Administrator - tools that need it will ask via UAC)' -ForegroundColor DarkGray
    }
    Write-Host ''

    foreach ($k in (Get-MenuKeys $tools)) {
        $t = $tools[$k]
        $flag = if ($t.Sha256) { '' } else { ' *' }
        Write-Host "[$k] $($t.Name)$flag"
    }
    Write-Host '[9] System Information'
    Write-Host '[0] Exit'
    Write-Host ''
    Write-Host '* = no pinned hash, will ask before running' -ForegroundColor DarkGray
    Write-Host ''
}

# ---------------------------
# Main loop
# ---------------------------
try {
    try {
        $tools = Get-Tools
    } catch {
        Write-Host "❌ Failed to load tools list: $($_.Exception.Message)" -ForegroundColor Red
        return
    }

    while ($true) {
        Show-Menu $tools
        $choice = (Read-Host 'Press a key (0 to Exit, 9 for System Info)').Trim().ToUpper()

        switch ($choice) {
            '0' { Write-Host "`n✅ Bye!" -ForegroundColor Green; Start-Sleep 1; return }
            '9' { Show-SystemInfo }
            default {
                if ($choice -and $tools.Contains($choice)) {
                    Download-And-Run $tools[$choice]
                } else {
                    Write-Host '❌ Invalid choice, try again.' -ForegroundColor Red
                }
            }
        }

        Write-Host "`nPress ENTER to return to menu..."
        Read-Host | Out-Null
    }
}
finally {
    # Remove anything we downloaded that isn't still running/locked
    Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
}
