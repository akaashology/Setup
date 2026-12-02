Add-Type -AssemblyName System.Windows.Forms

function Show-SystemInfo {
    $sys   = Get-CimInstance Win32_ComputerSystem
    $bios  = Get-CimInstance Win32_BIOS
    $cpu   = (Get-CimInstance Win32_Processor | Select-Object -ExpandProperty Name) -join ', '
    $ramGB = [math]::Round($sys.TotalPhysicalMemory / 1GB, 2)
    $gpu   = (Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name) -join ', '
    $os    = Get-CimInstance Win32_OperatingSystem
    $mb    = Get-CimInstance Win32_BaseBoard
    $disk  = try {
        (Get-PhysicalDisk | ForEach-Object { "$($_.FriendlyName) $([math]::Round($_.Size / 1GB))GB" }) -join ', '
    } catch { 'n/a' }

    $info = @"
System Information
------------------------------
Computer    : $env:COMPUTERNAME
Model       : $($sys.Model)
Serial No   : $($bios.SerialNumber)
Motherboard : $($mb.Manufacturer) - $($mb.Product)
Processor   : $cpu
Memory      : $ramGB GB
GPU         : $gpu
Disk(s)     : $disk
OS          : $($os.Caption) ($($os.Version))
"@

    [System.Windows.Forms.MessageBox]::Show($info, 'System Info', 'OK', 'Information') | Out-Null
}

Show-SystemInfo
