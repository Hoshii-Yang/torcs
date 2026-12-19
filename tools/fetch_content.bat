@echo off
setlocal
rem Windows wrapper for fetch_content.py (the .py itself is cross-platform:
rem stdlib only, os.path throughout). Downloads the full Speed Dreams
rem content set (~3.4 GB, extracts ~5.1 GB) into ..\data relative to this
rem script, i.e. <repo-or-dist-root>\data. Needs Python 3 on PATH
rem (python.org installer, tick "py launcher" / "Add to PATH").
where py >nul 2>nul
if not errorlevel 1 goto :py
where python >nul 2>nul
if not errorlevel 1 goto :python
echo [fetch] Python 3 not found. Install it from https://www.python.org/downloads/
exit /b 1
:py
py -3 "%~dp0fetch_content.py" %*
exit /b %ERRORLEVEL%
:python
python "%~dp0fetch_content.py" %*
exit /b %ERRORLEVEL%
