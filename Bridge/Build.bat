@echo off
setlocal
cd /d "%~dp0"
set "PAUSE_AT_END=1"
if /I "%~1"=="/nopause" set "PAUSE_AT_END=0"
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
  echo .NET Framework C# compiler was not found.
  set "RC=1"
  goto :done
)
if not exist "bin" mkdir "bin"
"%CSC%" /nologo /target:exe /platform:x64 /optimize+ /out:"bin\Eplan2022Bridge.exe" /r:System.dll /r:System.Core.dll /r:System.Web.Extensions.dll /r:System.ServiceModel.dll "src\Program.cs"
if errorlevel 1 (
  echo Bridge build failed.
  set "RC=1"
  goto :done
)
copy /y "App.config" "bin\Eplan2022Bridge.exe.config" >nul
copy /y "bridge.config.template.json" "bin\bridge.config.template.json" >nul
if not exist "bin\bridge.config.json" copy /y "bridge.config.template.json" "bin\bridge.config.json" >nul
echo Bridge build completed: bin\Eplan2022Bridge.exe
set "RC=0"
:done
if not defined RC set "RC=0"
if "%PAUSE_AT_END%"=="1" pause
exit /b %RC%
