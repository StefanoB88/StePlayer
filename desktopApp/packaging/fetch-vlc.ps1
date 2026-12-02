# Puts libVLC for Windows into desktopApp/resources/windows-x64/vlc: libvlc.dll, libvlccore.dll and the plugins
# StePlayer needs. Interface, scripting and other modules the app never loads are left out.
#   -From <dir>: the LGPL-only build made by build-libvlc-lgpl.sh (what the Store package uses).
#   without -From: the official VideoLAN build (checksum verified; contains GPL code: development only).
#   pwsh desktopApp/packaging/fetch-vlc.ps1 [-From libvlc-lgpl] [-Version 3.0.24]
param([string]$Version = '3.0.24', [string]$From = '')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue' # the progress bar makes Invoke-WebRequest very slow
try {
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$dest = Join-Path $here '..\resources\windows-x64\vlc'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("vlc-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
if ($From) {
  # LGPL build from CI: already without GPL modules, stripped.
  $src = (Resolve-Path $From).Path
  if (-not (Test-Path (Join-Path $src 'libvlc.dll'))) { throw "libvlc.dll non trovato in $src" }
} else {
$base = "https://download.videolan.org/pub/videolan/vlc/$Version/win64/vlc-$Version-win64.zip"
$zip = Join-Path $work 'vlc.zip'
Invoke-WebRequest -Uri $base -OutFile $zip -UseBasicParsing
$shaFile = Join-Path $work 'vlc.zip.sha256'
Invoke-WebRequest -Uri "$base.sha256" -OutFile $shaFile -UseBasicParsing
$expected = ((Get-Content $shaFile -Raw).Trim() -split '\s+')[0].ToLower()
$actual = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
if ($expected -ne $actual) { throw "Checksum VLC non valido: atteso $expected, ottenuto $actual" }
Expand-Archive -Path $zip -DestinationPath $work
$src = Join-Path $work "vlc-$Version"
}

if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
New-Item -ItemType Directory -Path $dest | Out-Null
Copy-Item (Join-Path $src 'libvlc.dll'), (Join-Path $src 'libvlccore.dll') $dest
Copy-Item (Join-Path $src 'plugins') $dest -Recurse
foreach ($doc in 'COPYING.txt', 'COPYING.LIB.txt', 'AUTHORS.txt', 'README.txt', 'BUILD-INFO.txt') { if (Test-Path (Join-Path $src $doc)) { Copy-Item (Join-Path $src $doc) $dest } }

# Modules the app never uses (VLC's own windows and skins, Lua scripts, visualisations, streaming out, remote control,
# DVD/VNC access, encoders) and decoders that are GPL-only (FFmpeg's decoders cover AAC, AC-3, DTS and MPEG-2).
$plugins = Join-Path $dest 'plugins'
foreach ($dir in 'gui', 'lua', 'visualization', 'stream_out', 'control', 'services_discovery', 'video_splitter', 'mux') {
  $p = Join-Path $plugins $dir; if (Test-Path $p) { Remove-Item -Recurse -Force $p }
}
foreach ($f in 'access\libdvdnav_plugin.dll', 'access\libdvdread_plugin.dll', 'access\libvnc_plugin.dll',
               'audio_filter\libdolby_surround_decoder_plugin.dll', 'codec\liba52_plugin.dll', 'codec\libdca_plugin.dll',
               'codec\libfaad_plugin.dll', 'codec\liblibmpeg2_plugin.dll', 'codec\libx264_plugin.dll', 'codec\libx265_plugin.dll',
               'codec\libx26410b_plugin.dll', 'video_filter\libpostproc_plugin.dll',
               # Teletext through libzvbi (parts of it are GPL): VLC's own LGPL decoder (telx) reads teletext subtitles.
               'codec\libzvbi_plugin.dll') {
  $p = Join-Path $plugins $f; if (Test-Path $p) { Remove-Item -Force $p }
}
# Plugin cache: libVLC starts without scanning every DLL.
$gen = Join-Path $src 'vlc-cache-gen.exe'
if (Test-Path $gen) {
  & $gen $plugins
  if ($LASTEXITCODE -ne 0) { Write-Host "vlc-cache-gen: codice $LASTEXITCODE (libVLC analizzerà i plugin all'avvio)" }
  $global:LASTEXITCODE = 0
}
Remove-Item -Recurse -Force $work
$size = (Get-ChildItem $dest -Recurse | Measure-Object -Property Length -Sum).Sum / 1MB
Write-Host ("libVLC $Version in $dest ({0:N0} MB)" -f $size)
} catch {
  # Shown as an annotation of the GitHub run.
  Write-Host "::error title=libVLC::$($_.Exception.Message) ($($_.InvocationInfo.PositionMessage -replace '\r?\n', ' '))"
  exit 1
}
exit 0
