<#
.SYNOPSIS
    Re-computes the "Sha256" for every tools.json entry whose file sits next to this script.

.DESCRIPTION
    Run this after you edit any script or swap an EXE, then commit tools.json together with the files.
    Entries are matched by the file name at the end of their Url (e.g. .../Settings.ps1 -> .\Settings.ps1).
    Entries with no matching local file (third-party URLs) are left untouched.

.EXAMPLE
    .\Update-ToolHashes.ps1
#>
[CmdletBinding()]
param([string]$Json = (Join-Path $PSScriptRoot 'tools.json'))

$data = Get-Content -LiteralPath $Json -Raw | ConvertFrom-Json
foreach ($p in $data.PSObject.Properties) {
    $t = $p.Value
    if (-not $t.Url) { continue }
    $leaf  = [IO.Path]::GetFileName(([uri]$t.Url).AbsolutePath)
    $local = Join-Path $PSScriptRoot $leaf
    if (-not (Test-Path -LiteralPath $local)) { Write-Host "skip   [$($p.Name)] $($t.Name) (no local $leaf)"; continue }

    $hash = (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash.ToLower()
    if ($t.PSObject.Properties['Sha256']) { $t.Sha256 = $hash }
    else { $t | Add-Member -NotePropertyName Sha256 -NotePropertyValue $hash }
    Write-Host "hashed [$($p.Name)] $($t.Name)  $hash"
}
$data | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Json -Encoding UTF8
Write-Host "`nUpdated $Json" -ForegroundColor Green
