@echo off
setlocal
cd /d "%~dp0"
title imageToEplan - Restore full source bundle
set "BUNDLE=%~dp0imageToEplan_source_bundle.zip"
if not exist "%BUNDLE%" (
  echo ERROR: imageToEplan_source_bundle.zip was not found.
  echo Download the source bundle from the ChatGPT conversation and copy it to:
  echo %~dp0
  echo Then run RESTORE_SOURCE.bat again.
  pause
  exit /b 1
)
echo Verifying source bundle integrity and restoring files...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $root=[IO.Path]::GetFullPath('%~dp0'); $zip=Join-Path $root 'imageToEplan_source_bundle.zip'; $expected='0e283f5dc79a3d596b33e704a6609ee117c40365fd7634ac7a0423c85f106c45'; $actual=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant(); if($actual -ne $expected){ throw ('SHA256 mismatch. Expected '+$expected+' but got '+$actual) }; $temp=Join-Path $env:TEMP ('imageToEplan_restore_'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $temp | Out-Null; try { Expand-Archive -LiteralPath $zip -DestinationPath $temp -Force; $required=@('RUN.bat','GET_FROM_GIT.bat','SEND_TO_GIT.bat','Run-All.ps1','api\app\main.py','Bridge\src\Program.cs','AddIn\src\EplanImageProjectAddin.cs','web\index.html'); foreach($item in $required){if(!(Test-Path -LiteralPath (Join-Path $temp $item) -PathType Leaf)){throw ('Required source file is missing from bundle: '+$item)}}; Get-ChildItem -LiteralPath $temp -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $root -Recurse -Force }; } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }; Remove-Item -LiteralPath $zip -Force; if(Test-Path -LiteralPath (Join-Path $root 'payload')){Remove-Item -LiteralPath (Join-Path $root 'payload') -Recurse -Force}; Write-Host ''; Write-Host 'SOURCE RESTORED AND VERIFIED.' -ForegroundColor Green; Write-Host 'Run SEND_TO_GIT.bat once to commit and push the complete source tree.' -ForegroundColor Yellow; git -C $root status --short"
if errorlevel 1 (
  echo RESTORE FAILED. The original source bundle was not intentionally modified.
  pause
  exit /b 1
)
echo.
echo Restore completed.
pause
endlocal
