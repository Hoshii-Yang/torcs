# Assemble dist\torcs-odin\ : exe + SDL3.dll + docs + content fetcher.
# The ~5 GB content set (data\) and base assets (reference\) are NOT
# copied by default; fetch data separately (see dist README.txt).
#   .\package.ps1 [-WithBase]   -WithBase also copies
#                               reference\speed-dreams-data (~400 MB)
param([switch]$WithBase)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Dist = Join-Path $Root 'dist\torcs-odin'

if (Test-Path $Dist) { Remove-Item $Dist -Recurse -Force }
New-Item -ItemType Directory -Force (Join-Path $Dist 'tools') | Out-Null

if (Test-Path (Join-Path $Root 'build\torcs-odin.exe')) {
    Copy-Item (Join-Path $Root 'build\torcs-odin.exe') $Dist
    $exeLine = 'torcs-odin.exe        present (copied from build\)'
} else {
    @'
torcs-odin.exe is not in this package yet.
Build it on Windows from the repo root:  build.bat release
(or .\build.ps1 release), then re-run the package script.
See README.md, "Windows" section, for the pinned toolchain.
'@ | Set-Content (Join-Path $Dist 'EXE_MISSING.txt') -Encoding ascii
    $exeLine = 'torcs-odin.exe        MISSING (see EXE_MISSING.txt)'
}

$sdlDll = Join-Path $Root 'third_party\sdl3\lib\x64\SDL3.dll'
if (Test-Path $sdlDll) {
    Copy-Item $sdlDll $Dist
    $sdlLine = 'SDL3.dll              present (from third_party/sdl3, must sit beside the exe)'
} else {
    $sdlLine = 'SDL3.dll              MISSING (copy third_party\sdl3\lib\x64\SDL3.dll beside the exe)'
}

Copy-Item (Join-Path $Root 'README.md') $Dist
Copy-Item (Join-Path $Root 'tools\fetch_content.py') (Join-Path $Dist 'tools')
Copy-Item (Join-Path $Root 'tools\fetch_content.bat') (Join-Path $Dist 'tools')

$baseSrc = Join-Path $Root 'reference\speed-dreams-data'
if ($WithBase -and (Test-Path $baseSrc)) {
    New-Item -ItemType Directory -Force (Join-Path $Dist 'reference') | Out-Null
    Copy-Item $baseSrc (Join-Path $Dist 'reference') -Recurse
    $baseLine = 'reference/speed-dreams-data  included (-WithBase)'
} else {
    $baseLine = 'reference/speed-dreams-data  NOT included (base Jarama/Cavallo + shared textures; copy from the repo or use -WithBase)'
}

@"
TORCS-Odin distribution contents / dependencies
================================================
$exeLine
$sdlLine
README.md             full docs (build, run, parameters)
tools/fetch_content.* downloads the content set into .\data (needs Python 3)
$baseLine
data/                 NOT included (~5.1 GB): in game SETTINGS -> CONTENT DOWNLOAD
                      once; it fetches 74 tracks + 92 cars with sha256
                      checks into .\data next to the exe.
Defaults              Launching torcs-odin.exe opens the main menu with SPA
                      (ardennen-spa) + fun-racer preselected and automatic
                      gearbox ON (E/Q manual shift pauses auto for 3 s).

Runtime requirements (Windows x64):
- SDL3.dll beside the exe (above); no installer, no registry.
- GPU driver with OpenGL 4.6 (default backend) or Vulkan 1.x
  (--backend vulkan loads vulkan-1.dll from the driver at runtime).
- Run the exe from this folder: content paths (data/, reference/)
  are resolved relative to the working directory.
- Build-time only (not needed to run): Odin dev-2026-12-nightly,
  MSVC + Windows SDK, SDL3 3.2.28 VC devel package. See README.md.
"@ | Set-Content (Join-Path $Dist 'DEPENDENCIES.txt') -Encoding ascii

@'
TORCS-Odin - quick start (Windows)
==================================
1. Get the content (once, ~3.4 GB download / ~5.1 GB on disk):
     run the game -> SETTINGS -> CONTENT DOWNLOAD (progress bar,
     sha256, resumable; needs Python 3 on PATH). Or tools\fetch_content.bat
   This fills .\data with 74 tracks + 92 cars. Default selection is SPA
   (ardennen-spa) + fun-racer; base reference\ assets (Jarama/Cavallo)
   still supply fallback road textures and engine sound.
2. Run from this folder (paths are relative to the working directory):
     torcs-odin.exe
   Starts in the main menu (SPA + fun-racer preselected; Enter starts).
   Automatic gearbox is ON by default: E/Q shifts manually and pauses
   auto shifting for 3 s (toggle in SETTINGS or --auto-gear on|off).
   Recommended for i7-4702MQ / GTX 950M 2GB / 8GB RAM:
     torcs-odin.exe --res 1920x1080 --backend gl --shadows low
   If frame rate is low: --res 1280x720, or --shadows off.
   F11 toggles fullscreen; B switches GL/Vulkan; see README.md.
'@ | Set-Content (Join-Path $Dist 'README.txt') -Encoding ascii

Write-Host "[package] $Dist"
Get-ChildItem $Dist -Recurse -File | ForEach-Object {
    '  ' + $_.FullName.Substring($Dist.Length + 1)
}
