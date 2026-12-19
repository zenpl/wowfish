@echo off
setlocal
cd /d "%~dp0"
if not exist ".venv\Scripts\python.exe" (
  echo Windows runtime is not installed. Run first:
  echo   powershell -ExecutionPolicy Bypass -File .\install.ps1
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0agent.ps1" %*
exit /b %errorlevel%
