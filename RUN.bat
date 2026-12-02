@echo off
setlocal
cd /d "%~dp0"
title Image to EPLAN P8 2022 - RUN
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-All.ps1"
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (
  echo STARTUP FAILED. See RUN-ALL.log and api\logs\uvicorn.err.log.
) else (
  echo EPLAN Image-to-Project API is running at http://127.0.0.1:8787/
)
echo.
pause
exit /b %RC%
