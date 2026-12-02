$work = {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference    = 'SilentlyContinue'

    $url      = 'https://github.com/akaashology/Setup/raw/refs/heads/main/rarreg.key'
    $destDir  = 'C:\Program Files\WinRAR'
    $destFile = Join-Path $destDir 'rarreg.key'
    $tmpFile  = Join-Path $env:TEMP 'rarreg.key'

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        if (-not (Test-Path $destDir)) { return }   # WinRAR not installed

        Invoke-WebRequest -Uri $url -OutFile $tmpFile -UseBasicParsing
        Copy-Item -Path $tmpFile -Destination $destFile -Force
    }
    catch { }
    finally {
        Remove-Item $tmpFile -Force -ErrorAction SilentlyContinue
    }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($isAdmin) {
    & $work
}
else {
    # Relaunch the same block elevated and hidden (no script file needed)
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($work.ToString()))
    Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList `
        "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $enc"
}
