# TORCS-Odin Windows build (PowerShell). Usage: .\build.ps1 [release|client|test] [-Yes]
#
# Pinned toolchain (see README "Windows" section):
#   Odin  dev-2026-12-nightly  https://odin-lang.org/docs/nightly/
#         (monthly dev-2026-12 zip from github.com/odin-lang/Odin/releases
#          is the closest stable; other versions may break vendor:sdl3)
#         Odin on Windows also needs MSVC + Windows SDK
#         ("Desktop development with C++" / VS Build Tools).
#   SDL3  3.2.28 VC devel package, expected at third_party\sdl3
#         (lib\x64\SDL3.lib + SDL3.dll). Override with $env:SDL3_DIR.
#   ODIN  env var overrides the odin executable (default: odin on PATH).
# -Yes answers the SDL3 download prompt with yes (for unattended runs).
# Keep the repo path free of spaces: linker flags pass it unquoted.
param(
    [ValidateSet('release', 'client', 'test')]
    [string]$Mode = 'release',
    [switch]$Yes
)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Sdl3Version = '3.2.28'
$Sdl3Url = "https://github.com/libsdl-org/SDL/releases/download/release-$Sdl3Version/SDL3-devel-$Sdl3Version-VC.zip"
$Sdl3Dir = if ($env:SDL3_DIR) { $env:SDL3_DIR } else { Join-Path $Root 'third_party\sdl3' }
$Odin = if ($env:ODIN) { $env:ODIN } else { 'odin' }

# --- Odin present? version pinned? ---------------------------------------
if (-not (Get-Command $Odin -ErrorAction SilentlyContinue) -and
    -not (Test-Path $Odin)) {
    Write-Host "[build] Odin not found (looked for '$Odin')."
    Write-Host '[build] Download the dev-2026-12 nightly for Windows:'
    Write-Host '[build]   https://odin-lang.org/docs/nightly/'
    Write-Host '[build]   file: odin-windows-amd64-nightly+2026-12-DD.zip'
    Write-Host '[build] Unzip e.g. to C:\Odin, add it to PATH, or set $env:ODIN.'
    exit 1
}
$OdinVer = (& $Odin version) -join ' '
Write-Host "[build] $OdinVer"
if ($OdinVer -notmatch 'dev-2026-12') {
    Write-Host '[build] WARNING: pinned version is dev-2026-12-nightly; other versions are untested.'
}

if ($Mode -eq 'test') {
    foreach ($pkg in 'game', 'params', 'track', 'vehicle', 'sim', 'race', 'assets', 'content') {
        Write-Host "== test $pkg"
        & $Odin test (Join-Path $Root $pkg)
        if ($LASTEXITCODE -ne 0) { exit 1 }
    }
    Write-Host '[build] all tests passed'
    exit 0
}

# --- SDL3 present? offer to download the pinned VC package ---------------
$Sdl3Lib = Join-Path $Sdl3Dir 'lib\x64\SDL3.lib'
if (-not (Test-Path $Sdl3Lib)) {
    Write-Host "[build] SDL3 not found at '$Sdl3Dir' (need lib\x64\SDL3.lib)."
    $defaultDir = Join-Path $Root 'third_party\sdl3'
    $answer = 'n'
    if ($Sdl3Dir -eq $defaultDir) {
        if ($Yes) { $answer = 'y' }
        else {
            $answer = Read-Host "[build] Download SDL3 $Sdl3Version VC package into third_party\sdl3 now? [y/N]"
        }
    }
    if ($answer -eq 'y') {
        $zip = Join-Path $env:TEMP "SDL3-devel-$Sdl3Version-VC.zip"
        Write-Host "[build] downloading $Sdl3Url"
        Invoke-WebRequest -Uri $Sdl3Url -OutFile $zip
        $thirdParty = Join-Path $Root 'third_party'
        New-Item -ItemType Directory -Force $thirdParty | Out-Null
        Expand-Archive -Path $zip -DestinationPath $thirdParty -Force
        $extracted = Join-Path $thirdParty "SDL3-$Sdl3Version"
        if (Test-Path $extracted) {
            Move-Item $extracted $Sdl3Dir
        }
    }
    if (-not (Test-Path $Sdl3Lib)) {
        Write-Host '[build] Get SDL3 (VC devel package) from:'
        Write-Host "[build]   $Sdl3Url"
        Write-Host "[build] Unzip and rename the SDL3-$Sdl3Version folder to:"
        Write-Host "[build]   $defaultDir"
        Write-Host '[build] so that third_party\sdl3\lib\x64\SDL3.lib exists,'
        Write-Host '[build] or set $env:SDL3_DIR to an existing SDL3 devel tree.'
        exit 1
    }
    Write-Host "[build] SDL3 $Sdl3Version installed to third_party\sdl3"
}

# --- Build client ---------------------------------------------------------
New-Item -ItemType Directory -Force (Join-Path $Root 'build') | Out-Null
$opt = @()
$out = 'client.exe'
if ($Mode -eq 'release') { $opt = @('-o:speed'); $out = 'torcs-odin.exe' }
Write-Host "[build] building client ($Mode) ..."
& $Odin build (Join-Path $Root 'client') @opt `
    "-out:$(Join-Path $Root "build\$out")" `
    "-extra-linker-flags:/LIBPATH:$(Join-Path $Sdl3Dir 'lib\x64')"
if ($LASTEXITCODE -ne 0) { exit 1 }
Copy-Item (Join-Path $Sdl3Dir 'lib\x64\SDL3.dll') (Join-Path $Root 'build\SDL3.dll') -Force
Write-Host "[build] build\$out (+ SDL3.dll beside it)"
Write-Host '[build] run from the repo root, e.g.:'
Write-Host '[build]   build\torcs-odin.exe --res 1920x1080 --backend gl --shadows low'
