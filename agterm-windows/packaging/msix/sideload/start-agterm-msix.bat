@echo off
setlocal
cd /d "%~dp0"
set "LOG=%~dp0start-agterm-msix.log"
echo [%date% %time%] start>>"%LOG%"

if not exist "%~dp0agterm.exe" (
  echo ERROR: missing agterm.exe in layout.
  pause
  exit /b 1
)

start "" /D "%~dp0" "%~dp0agterm.exe"
timeout /t 3 /nobreak >nul
tasklist /FI "IMAGENAME eq agterm.exe" 2>nul | find /I "agterm.exe" >nul
if errorlevel 1 (
  echo WARN: process not seen; try Start menu ^(agterm^).
  exit /b 2
)
echo Started agterm-win.
exit /b 0