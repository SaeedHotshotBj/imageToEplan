@echo off
setlocal
cd /d "%~dp0"
echo ==================================================
echo EPLAN Electric P8 2022 - Bridge configuration
echo ==================================================
echo NOTE: Integrated setup is normally performed by the root RUN.bat.
echo.
echo Enter the EPLAN Platform 2022 BIN folder.
echo The folder must contain Eplan.EplApi.RemoteClientu.dll.
echo Example only: C:\Program Files\EPLAN\Platform\2.9.4\Bin
echo.
set /p "EPLAN_BIN=EPLAN BIN path: "
if not exist "%EPLAN_BIN%\Eplan.EplApi.RemoteClientu.dll" (
  echo.
  echo ERROR: Eplan.EplApi.RemoteClientu.dll was not found in that folder.
  echo Check the folder and try again.
  pause
  exit /b 1
)
if not exist "Configure.ps1" (
  echo ERROR: Configure.ps1 was not found next to this file.
  pause
  exit /b 1
)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Configure.ps1" -EplanBinPath "%EPLAN_BIN%"
if errorlevel 1 (
  echo.
  echo Configuration failed. Read the PowerShell error above.
  pause
  exit /b 1
)
echo.
echo Configuration saved. The API token is stored locally and was not displayed.
echo Action execution remains DISABLED for the first connection test.
pause
