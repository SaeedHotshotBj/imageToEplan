@echo off
setlocal EnableExtensions
cd /d "%~dp0"
title Image to EPLAN - Send to GitHub
where git >nul 2>nul
if errorlevel 1 (echo ERROR: Git is not installed or not in PATH.& pause& exit /b 1)
if not exist ".git\" (echo ERROR: This folder is not a Git clone.& pause& exit /b 1)
for /f "delims=" %%B in ('git branch --show-current') do set "BRANCH=%%B"
if not "%BRANCH%"=="main" (echo ERROR: Current branch is "%BRANCH%". Switch to main before sending.& pause& exit /b 1)
echo Checking files to be sent. Local secrets/runtime files are excluded by .gitignore.
git status --short
echo.
set /p "MSG=Commit message (English recommended): "
if "%MSG%"=="" (echo ERROR: Commit message cannot be empty.& pause& exit /b 1)
git add -A
if errorlevel 1 (echo ERROR: git add failed.& pause& exit /b 1)
git diff --cached --name-only | findstr /I /X /C:"API_ACCESS.txt" /C:"api/api-token.txt" /C:"api/api_config.json" /C:"Bridge/bin/bridge.config.json" >nul
if not errorlevel 1 (echo SAFETY STOP: A secret/runtime file is staged. Unstage it before sending.& git status --short& pause& exit /b 1)
set "UNSAFE_FILE="
for /f "delims=" %%F in ('git diff --cached --name-only') do (
  if /I "%%~xF"==".jpg" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".jpeg" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".png" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".tif" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".tiff" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".bmp" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".zip" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".elk" set "UNSAFE_FILE=%%F"
  if /I "%%~xF"==".edb" set "UNSAFE_FILE=%%F"
)
if defined UNSAFE_FILE (echo SAFETY STOP: Image/archive/EPLAN project file staged: "%UNSAFE_FILE%".& echo Remove it from the index before pushing.& git status --short& pause& exit /b 1)
git diff --cached --quiet
if not errorlevel 1 (
  echo No file changes to commit. Checking whether local commits need pushing...
) else (
  git commit -m "%MSG%"
  if errorlevel 1 (echo ERROR: git commit failed.& pause& exit /b 1)
)
echo Pushing main to GitHub...
git push origin main
if errorlevel 1 (echo SEND FAILED. No force push was attempted. Review the Git error above.& pause& exit /b 1)
echo.
echo SEND COMPLETED SUCCESSFULLY.
git status --short
pause
endlocal
