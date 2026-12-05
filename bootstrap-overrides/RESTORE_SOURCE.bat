@echo off
setlocal
cd /d "%~dp0"
title imageToEplan - Restore verified complete source
set "BUNDLE=%~dp0imageToEplan_source_bundle.zip"
if not exist "%BUNDLE%" (
  echo ERROR: imageToEplan_source_bundle.zip was not found.
  echo The verified source bundle is included in this repository.
  echo Run GET_FROM_GIT.bat first if the archive is missing, then retry.
  pause
  exit /b 1
)
echo Verifying SHA-256 and restoring the complete source tree...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $root=[IO.Path]::GetFullPath('%~dp0'); $zip=Join-Path $root 'imageToEplan_source_bundle.zip'; $expected='67f8e2c874d51a0ec714f729f9e063f7547eb5db97b1c6a79129752432ed3039'; $actual=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant(); if($actual -ne $expected){ throw ('SHA256 mismatch. Expected '+$expected+' but got '+$actual) }; $temp=Join-Path $env:TEMP ('imageToEplan_restore_'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $temp | Out-Null; try { Expand-Archive -LiteralPath $zip -DestinationPath $temp -Force; $required=@('RUN.bat','GET_FROM_GIT.bat','SEND_TO_GIT.bat','Run-All.ps1','api\app\main.py','Bridge\src\Program.cs','AddIn\src\EplanImageProjectAddin.cs','web\index.html','tests\test_model_validation.py'); foreach($item in $required){if(!(Test-Path -LiteralPath (Join-Path $temp $item) -PathType Leaf)){throw ('Required source file is missing from bundle: '+$item)}}; Get-ChildItem -LiteralPath $temp -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $root -Recurse -Force }; $req=Join-Path $root 'api\requirements-dev.txt','api\requirements.txt','api\requirements.txt'; $dev=Get-Content -LiteralPath $req; if($dev -notcontains 'jsonschema>=4.22,<5'){ Add-Content -LiteralPath $req -Value 'jsonschema>=4.22,<5' -Encoding UTF8 }; $overrides=Join-Path $root 'bootstrap-overrides'; foreach($name in @('Run-All.ps1','RESTORE_SOURCE.bat','README.md','README_FA.md','README_EN.md','api\requirements-dev.txt','.github\\workflows\\python-tests.yml','docs\START_HERE_FA.md','docs\INSTALL_FA.md','docs\ENGINEERING_MODEL_GUIDE_FA.md','docs\EPLAN_API_NOTES.md','docs\IMAGE_TO_ELK_WORKFLOW_FA.md','docs\LOCAL_IMAGE_ANALYSIS_FA.md','docs\RELEASE_NOTES_FA.md','Bridge\README_FA.md','Bridge\START_HERE_FA.txt','Bridge\bridge.config.template.json','Bridge\src\Program.cs','AddIn\src\EplanImageProjectAddin.cs','api\app\main.py','api\app\local_vision.py','api\requirements.txt','api\samples\model.schema.json','web\index.html')){ $override=Join-Path $overrides $name; if(Test-Path -LiteralPath $override -PathType Leaf){ Copy-Item -LiteralPath $override -Destination (Join-Path $root $name) -Force } }; $testOverride=Join-Path $overrides 'tests\test_model_validation.py.overlay'; if(Test-Path -LiteralPath $testOverride -PathType Leaf){ Copy-Item -LiteralPath $testOverride -Destination (Join-Path $root 'tests\test_model_validation.py') -Force }; } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }; Write-Host ''; Write-Host 'SOURCE RESTORED AND VERIFIED.' -ForegroundColor Green; Write-Host 'The verified bootstrap ZIP is tracked in GitHub and was kept unchanged.' -ForegroundColor Green; Write-Host 'Next: run SEND_TO_GIT.bat once to commit and push the extracted source tree.' -ForegroundColor Yellow; git -C $root status --short"
if errorlevel 1 (
  echo RESTORE FAILED. The source bundle was not intentionally modified.
  pause
  exit /b 1
)
echo.
echo Restore completed.
pause
endlocal
