@echo off
setlocal
cd /d "%~dp0"
title imageToEplan - Restore verified complete source
set "BUNDLE=%~dp0imageToEplan_source_bundle.zip"
if not exist "%BUNDLE%" (
  echo ERROR: imageToEplan_source_bundle.zip was not found.
  echo Download the verified source bundle from the ChatGPT conversation.
  echo Save it in this repository root, then run RESTORE_SOURCE.bat again.
  pause
  exit /b 1
)
echo Verifying SHA-256 and restoring the complete source tree...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $root=[IO.Path]::GetFullPath('%~dp0'); $zip=Join-Path $root 'imageToEplan_source_bundle.zip'; $expected='013d0a5b3862a7fd6b78bfcd22fca8007a1842943d71049ba443bb49f4d6bbd1'; $actual=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant(); if($actual -ne $expected){ throw ('SHA256 mismatch. Expected '+$expected+' but got '+$actual) }; $temp=Join-Path $env:TEMP ('imageToEplan_restore_'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $temp | Out-Null; try { Expand-Archive -LiteralPath $zip -DestinationPath $temp -Force; $required=@('RUN.bat','GET_FROM_GIT.bat','SEND_TO_GIT.bat','Run-All.ps1','api\app\main.py','Bridge\src\Program.cs','AddIn\src\EplanImageProjectAddin.cs','web\index.html','tests\test_model_validation.py'); foreach($item in $required){if(!(Test-Path -LiteralPath (Join-Path $temp $item) -PathType Leaf)){throw ('Required source file is missing from bundle: '+$item)}}; Get-ChildItem -LiteralPath $temp -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $root -Recurse -Force }; } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }; Remove-Item -LiteralPath $zip -Force; Write-Host ''; Write-Host 'SOURCE RESTORED AND VERIFIED.' -ForegroundColor Green; Write-Host 'The temporary ZIP was removed after successful extraction to keep it out of Git.' -ForegroundColor Green; Write-Host 'Next: run SEND_TO_GIT.bat to commit and push extracted source files.' -ForegroundColor Yellow; git -C $root status --short"
if errorlevel 1 (
  echo RESTORE FAILED. The source bundle was not intentionally modified.
  pause
  exit /b 1
)
echo.
echo Restore completed.
pause
endlocal
