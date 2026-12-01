# Builds the Microsoft Store package (MSIX) from the Compose app image (gradlew :desktopApp:createReleaseDistributable).
#   pwsh desktopApp/packaging/build-msix.ps1 -AppImage desktopApp/build/compose/binaries/main-release/app/StePlayer -Version 1.1.0 -Out StePlayer-1.1.0.msix
# Unsigned on purpose: the Store signs packages itself. makeappx.exe comes with the Windows 10/11 SDK.
param(
  [Parameter(Mandatory = $true)][string]$AppImage,
  [Parameter(Mandatory = $true)][string]$Version,
  [Parameter(Mandatory = $true)][string]$Out
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$layout = Join-Path ([System.IO.Path]::GetTempPath()) ("steplayer-msix-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $layout | Out-Null
Copy-Item -Path (Join-Path $AppImage '*') -Destination $layout -Recurse
New-Item -ItemType Directory -Path (Join-Path $layout 'Assets') | Out-Null
Copy-Item -Path (Join-Path $here 'appx\*.png') -Destination (Join-Path $layout 'Assets')
$v = ($Version.Split('.') + @('0', '0', '0'))[0..2] -join '.'
(Get-Content (Join-Path $here 'AppxManifest.xml') -Raw).Replace('$VERSION$', "$v.0") | Set-Content -Encoding UTF8 (Join-Path $layout 'AppxManifest.xml')

$makeappx = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\makeappx.exe" | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $makeappx) { throw 'makeappx.exe non trovato: installa il Windows SDK' }
& $makeappx.FullName pack /o /d $layout /p $Out
if ($LASTEXITCODE -ne 0) { throw "makeappx: errore $LASTEXITCODE" }
Remove-Item -Recurse -Force $layout
Write-Host "MSIX: $Out"
