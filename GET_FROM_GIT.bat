@echo off
setlocal EnableExtensions
cd /d "%~dp0"
title Image to EPLAN - Get from GitHub
where git >nul 2>nul
if errorlevel 1 (echo ERROR: Git is not installed or not in PATH.& pause& exit /b 1)
if not exist ".git\" (echo ERROR: This folder is not a Git clone.& pause& exit /b 1)
for /f "delims=" %%B in ('git branch --show-current') do set "BRANCH=%%B"
if not "%BRANCH%"=="main" (echo ERROR: Current branch is "%BRANCH%". Switch to main before pulling.& pause& exit /b 1)
git diff --quiet
if errorlevel 1 (echo ERROR: Local tracked changes exist. Commit or stash them before GET.& git status --short& pause& exit /b 1)
git diff --cached --quiet
if errorlevel 1 (echo ERROR: Staged changes exist. Commit them before GET.& git status --short& pause& exit /b 1)
git status --porcelain | findstr . >nul
if not errorlevel 1 (echo ERROR: Untracked files exist. Review them before GET.& git status --short& pause& exit /b 1)
echo Fetching latest main from GitHub...
git pull --ff-only origin main
if errorlevel 1 (echo GET FAILED. Resolve the Git state manually; no forced reset was performed.& pause& exit /b 1)
echo.
echo GET COMPLETED.
git status --short
pause
endlocal
