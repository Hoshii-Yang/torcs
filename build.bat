@echo off
setlocal EnableExtensions
rem TORCS-Odin Windows build (cmd.exe). Usage: build.bat [release|client|test]
rem
rem Pinned toolchain (see README "Windows" section):
rem   Odin  dev-2026-12-nightly  https://odin-lang.org/docs/nightly/
rem         (monthly dev-2026-12 zip from github.com/odin-lang/Odin/releases
rem          is the closest stable; other versions may break vendor:sdl3)
rem         Odin on Windows also needs MSVC + Windows SDK
rem         ("Desktop development with C++" / VS Build Tools).
rem   SDL3  3.2.28 VC devel package, expected at third_party\sdl3
rem         (lib\x64\SDL3.lib + SDL3.dll). Override with SDL3_DIR.
rem   ODIN  env var overrides the odin executable (default: odin on PATH).
rem Keep the repo path free of spaces: linker flags pass it unquoted.

set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
set "MODE=%~1"
if "%MODE%"=="" set "MODE=release"
set "SDL3_VERSION=3.2.28"
set "SDL3_URL=https://github.com/libsdl-org/SDL/releases/download/release-%SDL3_VERSION%/SDL3-devel-%SDL3_VERSION%-VC.zip"
if not defined SDL3_DIR set "SDL3_DIR=%ROOT%\third_party\sdl3"
if not defined ODIN set "ODIN=odin"

rem --- Odin present? version pinned? -------------------------------------
where "%ODIN%" >nul 2>nul
if errorlevel 1 if not exist "%ODIN%" (
    echo [build] Odin not found ^(looked for "%ODIN%"^).
    echo [build] Download the dev-2026-12 nightly for Windows:
    echo [build]   https://odin-lang.org/docs/nightly/
    echo [build]   file: odin-windows-amd64-nightly+2026-12-DD.zip
    echo [build] Unzip e.g. to C:\Odin, add it to PATH, or set ODIN=C:\Odin\odin.exe
    exit /b 1
)
for /f "delims=" %%V in ('"%ODIN%" version 2^>nul') do set "ODIN_VER=%%V"
echo [build] %ODIN_VER%
echo %ODIN_VER% | findstr /c:"dev-2026-12" >nul
if errorlevel 1 echo [build] WARNING: pinned version is dev-2026-12-nightly; other versions are untested.

if /i "%MODE%"=="test" goto :test
if /i "%MODE%"=="release" goto :build
if /i "%MODE%"=="client" goto :build
echo usage: build.bat [release^|client^|test] 1>&2
exit /b 1

:test
for %%P in (game params track vehicle sim race assets content) do (
    echo == test %%P
    "%ODIN%" test "%ROOT%\%%P"
    if errorlevel 1 exit /b 1
)
echo [build] all tests passed
exit /b 0

:build
rem --- SDL3 present? offer to download the pinned VC package -------------
if exist "%SDL3_DIR%\lib\x64\SDL3.lib" goto :sdl_ok
echo [build] SDL3 not found at "%SDL3_DIR%" ^(need lib\x64\SDL3.lib^).
if /i not "%SDL3_DIR%"=="%ROOT%\third_party\sdl3" goto :sdl_manual
set /p "ANSWER=[build] Download SDL3 %SDL3_VERSION% VC package into third_party\sdl3 now? [y/N] "
if /i not "%ANSWER%"=="y" goto :sdl_manual
set "SDL3_ZIP=%TEMP%\SDL3-devel-%SDL3_VERSION%-VC.zip"
echo [build] downloading %SDL3_URL%
curl -L --fail -o "%SDL3_ZIP%" "%SDL3_URL%"
if errorlevel 1 (
    echo [build] download failed; get it manually, see below.
    goto :sdl_manual
)
if not exist "%ROOT%\third_party" mkdir "%ROOT%\third_party"
tar -xf "%SDL3_ZIP%" -C "%ROOT%\third_party"
if errorlevel 1 (
    echo [build] extract failed ^(needs Windows 10+ tar.exe^); extract manually, see below.
    goto :sdl_manual
)
if exist "%ROOT%\third_party\SDL3-%SDL3_VERSION%" (
    move "%ROOT%\third_party\SDL3-%SDL3_VERSION%" "%SDL3_DIR%" >nul
)
if not exist "%SDL3_DIR%\lib\x64\SDL3.lib" goto :sdl_manual
echo [build] SDL3 %SDL3_VERSION% installed to third_party\sdl3

:sdl_ok
if not exist "%ROOT%\build" mkdir "%ROOT%\build"
if /i "%MODE%"=="release" (
    set "OPT=-o:speed"
    set "OUT=torcs-odin.exe"
) else (
    set "OPT="
    set "OUT=client.exe"
)
echo [build] building client (%MODE%) ...
"%ODIN%" build "%ROOT%\client" %OPT% -out:"%ROOT%\build\%OUT%" -extra-linker-flags:"/LIBPATH:%SDL3_DIR%\lib\x64"
if errorlevel 1 exit /b 1
copy /y "%SDL3_DIR%\lib\x64\SDL3.dll" "%ROOT%\build\SDL3.dll" >nul
echo [build] build\%OUT% ^(+ SDL3.dll beside it^)
echo [build] run from the repo root, e.g.:
echo [build]   build\torcs-odin.exe --res 1920x1080 --backend gl --shadows low
exit /b 0

:sdl_manual
echo [build] Get SDL3 %SDL3_VERSION% (VC devel package) from:
echo [build]   %SDL3_URL%
echo [build] Unzip it and rename the SDL3-%SDL3_VERSION% folder to:
echo [build]   %ROOT%\third_party\sdl3
echo [build] so that third_party\sdl3\lib\x64\SDL3.lib exists,
echo [build] or set SDL3_DIR to an existing SDL3 devel tree.
exit /b 1
