@echo off
setlocal
cd /d "%~dp0"
if not exist "bin\Eplan2022Bridge.exe" (
  echo bin\Eplan2022Bridge.exe not found. Run Build.bat first.
  pause
  exit /b 1
)
if not exist "bin\bridge.config.json" (
  echo bin\bridge.config.json not found. Run Configure.bat first.
  pause
  exit /b 1
)
start "EPLAN 2022 Bridge" /min "bin\Eplan2022Bridge.exe"
echo Bridge launch requested. Check the bridge process and bridge.log.
timeout /t 2 >nul
