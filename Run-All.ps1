$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$PackageRoot = $PSScriptRoot
$LogPath = Join-Path $PackageRoot 'RUN-ALL.log'
$BridgeRoot = Join-Path $PackageRoot 'Bridge'
$BridgeBin = Join-Path $BridgeRoot 'bin'
$BridgeConfigPath = Join-Path $BridgeBin 'bridge.config.json'
$BridgeSourcePath = Join-Path $BridgeRoot 'src\Program.cs'
$AddInSource = Join-Path $PackageRoot 'AddIn\src\EplanImageProjectAddin.cs'
$AddInOut = Join-Path $PackageRoot 'AddIn\bin'
$AddInDll = Join-Path $AddInOut 'Eplan.ImageProject.Addin.dll'
$ApiRoot = Join-Path $PackageRoot 'api'
$ApiTokenPath = Join-Path $ApiRoot 'api-token.txt'
$ApiConfigPath = Join-Path $ApiRoot 'api_config.json'
$ApiLogRoot = Join-Path $ApiRoot 'logs'
$ApiPort = 8787
$BridgePort = 8765
$transcript = $false

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host ('=' * 72) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ('=' * 72) -ForegroundColor DarkGray
}
function Read-JsonFile([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Required JSON file not found: $Path" }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Write-JsonFile([string]$Path, $Value) {
    $text = $Value | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($false)))
}
function New-Token {
    $bytes = New-Object byte[] 48
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
}
function Test-TcpPort([string]$HostName, [int]$Port) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        $ok = $async.AsyncWaitHandle.WaitOne(700, $false)
        if (!$ok) { return $false }
        $client.EndConnect($async)
        return $true
    } catch { return $false } finally { $client.Close() }
}
function Get-EplanProcessInventory {
    return @(Get-CimInstance Win32_Process -Filter "Name='W3u.exe' OR Name='Eplan.exe'" -ErrorAction SilentlyContinue)
}
function Get-EplanProcessesForBin([string]$EplanBin) {
    $expected = @(
        [IO.Path]::GetFullPath((Join-Path $EplanBin 'W3u.exe')),
        [IO.Path]::GetFullPath((Join-Path $EplanBin 'Eplan.exe'))
    )
    return @(Get-EplanProcessInventory | Where-Object {
        $_.ExecutablePath -and ($expected -contains [IO.Path]::GetFullPath([string]$_.ExecutablePath))
    })
}
function Get-EplanBin([string]$ExistingPath) {
    if (![string]::IsNullOrWhiteSpace($ExistingPath) -and (Test-Path -LiteralPath (Join-Path $ExistingPath 'Eplan.EplApi.RemoteClientu.dll'))) {
        return (Resolve-Path -LiteralPath $ExistingPath).Path
    }
    $candidates = @(
        (Join-Path $env:ProgramFiles 'EPLAN\Platform\2.9.4\Bin'),
        (Join-Path $env:ProgramFiles 'EPLAN\Platform\2.9.4.0\Bin'),
        (Join-Path $env:ProgramFiles 'EPLAN\Platform\2022.0\Bin'),
        (Join-Path $env:ProgramFiles 'EPLAN\Platform\2022.0.3\Bin'),
        (Join-Path $env:ProgramFiles 'EPLAN\Platform\2022\Bin')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'Eplan.EplApi.RemoteClientu.dll')) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'پوشه Bin نصب EPLAN Electric P8 2022 را انتخاب کن؛ باید Eplan.EplApi.RemoteClientu.dll داخل آن باشد.'
    $dialog.ShowNewFolderButton = $false
    $default = Join-Path $env:ProgramFiles 'EPLAN'
    if (Test-Path -LiteralPath $default) { $dialog.SelectedPath = $default }
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { throw 'انتخاب پوشه EPLAN لغو شد.' }
    $selected = $dialog.SelectedPath
    if (!(Test-Path -LiteralPath (Join-Path $selected 'Eplan.EplApi.RemoteClientu.dll'))) {
        throw "پوشه انتخاب‌شده پوشه Bin معتبر EPLAN نیست: $selected"
    }
    return (Resolve-Path -LiteralPath $selected).Path
}
function Get-EplanExecutablePath([string]$EplanPath) {
    # EPLAN may return a launch command containing an executable path plus arguments.
    # Extract the executable for path matching, but preserve the original command for StartEplan.
    if ([string]::IsNullOrWhiteSpace($EplanPath)) { return '' }
    $value = $EplanPath.Trim()
    $executable = ''
    if ($value.StartsWith([string][char]34)) {
        $closingQuote = $value.IndexOf([char]34, 1)
        if ($closingQuote -gt 1) { $executable = $value.Substring(1, $closingQuote - 1) }
    }
    else {
        $exeMarker = $value.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
        if ($exeMarker -ge 0) { $executable = $value.Substring(0, $exeMarker + 4).Trim() }
    }
    if ([string]::IsNullOrWhiteSpace($executable)) { return '' }
    try { return [IO.Path]::GetFullPath($executable) } catch { return '' }
}

function Get-ActiveEplanRemoteServer([string]$EplanBin) {
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }
    $expectedProcessIds = @(
        Get-EplanProcessesForBin $EplanBin | ForEach-Object { [int]$_.ProcessId }
    )
    if ($expectedProcessIds.Count -eq 0) { return $null }
    $client = $null
    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)
        $getActive = $clientType.GetMethod('GetActiveEplanServersOnLocalMachine')
        if ($null -eq $getActive) { throw 'EplanRemoteClient.GetActiveEplanServersOnLocalMachine was not found.' }
        $invokeArgs = New-Object object[] 1
        $invokeArgs[0] = $null
        [void]$getActive.Invoke($client, $invokeArgs)
        $servers = $invokeArgs[0]
        $matches = @()
        foreach ($server in $servers) {
            $serverProcessId = 0
            try { $serverProcessId = [int]$server.EplanProcessID } catch { }
            if ($serverProcessId -le 0 -or $expectedProcessIds -notcontains $serverProcessId) { continue }
            $port = [int]$server.ServerPort
            if ($port -gt 0 -and $port -le 65535) {
                $matches += [pscustomobject]@{
                    EplanPath = [string]$server.EplanPath
                    ServerPort = $port
                    ServerName = [string]$server.ServerName
                    ProcessId = $serverProcessId
                }
            }
        }
        if ($matches.Count -gt 1) {
            throw "More than one active EPLAN Remote Server matches '$EplanBin'. Close duplicate EPLAN sessions so the target is unambiguous."
        }
        if ($matches.Count -eq 1) { return $matches[0] }
        return $null
    }
    finally {
        if ($null -ne $client) { try { $client.Dispose() } catch { } }
    }
}

function Start-EplanAsRemoteServer([string]$EplanBin) {
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }

    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)

        $getInstalled = $clientType.GetMethod('GetInstalledEplanVersionsOnLocalMachine')
        if ($null -eq $getInstalled) {
            throw 'EplanRemoteClient.GetInstalledEplanVersionsOnLocalMachine was not found.'
        }
        $installedArgs = New-Object object[] 1
        $installedArgs[0] = $null
        [void]$getInstalled.Invoke($client, $installedArgs)
        $installedVersions = $installedArgs[0]

        $expectedBin = [IO.Path]::GetFullPath($EplanBin).TrimEnd('\\')
        $selected = $null
        $foundPaths = @()
        foreach ($version in $installedVersions) {
            # EplanPath can contain the quoted executable plus launch arguments.
            # Compare the extracted executable's directory, not the full command line.
            $candidateLaunch = [string]$version.EplanPath
            if ([string]::IsNullOrWhiteSpace($candidateLaunch)) { continue }
            $foundPaths += $candidateLaunch
            $candidatePath = Get-EplanExecutablePath $candidateLaunch
            if ([string]::IsNullOrWhiteSpace($candidatePath)) { continue }
            if (!(Test-Path -LiteralPath $candidatePath -PathType Leaf)) { continue }
            $candidateBin = [IO.Path]::GetFullPath((Split-Path -Parent $candidatePath)).TrimEnd('\\')
            if ([string]::Equals($expectedBin, $candidateBin, [StringComparison]::OrdinalIgnoreCase)) {
                $selected = $version
                break
            }
        }
        if ($null -eq $selected) {
            $list = if ($foundPaths.Count -gt 0) { $foundPaths -join '; ' } else { '[no installed EPLAN versions returned by API]' }
            throw "The EPLAN API did not report an installed server executable inside '$EplanBin'. Detected paths: $list"
        }

        $startMethod = $clientType.GetMethod('StartEplan', [Type[]]@([string]))
        if ($null -eq $startMethod) {
            throw 'EplanRemoteClient.StartEplan(string) was not found in the installed EPLAN API.'
        }
        Write-Host "Starting EPLAN through the official Remote Client API: $($selected.EplanPath)" -ForegroundColor Yellow
        $serverInfo = $startMethod.Invoke($client, [object[]]@([string]$selected.EplanPath))
        if ($null -eq $serverInfo) {
            throw 'EplanRemoteClient.StartEplan returned no server information.'
        }

        # EPLAN assigns the actual remoting port and returns it in EplanServerData.
        # Do not assume the default port: use the ServerPort returned by this exact
        # StartEplan call so Bridge probes and Connects to the correct server.
        $portProperty = $serverInfo.GetType().GetProperty('ServerPort')
        if ($null -eq $portProperty) {
            throw 'EplanServerData.ServerPort was not found in the installed EPLAN API.'
        }
        $serverPort = [int]$portProperty.GetValue($serverInfo, $null)
        if ($serverPort -lt 1 -or $serverPort -gt 65535) {
            throw "EplanRemoteClient.StartEplan returned an invalid remoting port: $serverPort"
        }

        # Keep the starter client alive for the lifetime of this launcher process.
        $script:EplanStarterClient = $client
        return [pscustomobject]@{
            EplanPath = [string]$selected.EplanPath
            ServerPort = $serverPort
            ServerName = [string]$serverInfo.ServerName
            ProcessId = [int]$serverInfo.EplanProcessID
        }
    }
    catch {
        $root = $_.Exception.GetBaseException()
        throw "EPLAN Remote Client could not start the selected EPLAN installation as a remoting server. $($root.Message)"
    }
}

function Get-CSharpCompiler {
    $paths = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($path in $paths) { if (Test-Path -LiteralPath $path) { return $path } }
    throw '.NET Framework 4.x csc.exe was not found. Install the .NET Framework 4.8 Developer Pack or Visual Studio Build Tools.'
}
function Compile-Bridge([string]$Compiler) {
    New-Item -ItemType Directory -Path $BridgeBin -Force | Out-Null
    $exe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    & $Compiler /nologo /target:exe /platform:x64 /optimize+ (('/out:"' + $exe + '"')) /r:System.dll /r:System.Core.dll /r:System.Web.Extensions.dll /r:System.ServiceModel.dll $BridgeSourcePath
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $exe)) { throw "EPLAN Bridge compile failed (csc exit code $LASTEXITCODE)." }
    Copy-Item -LiteralPath (Join-Path $BridgeRoot 'App.config') -Destination ($exe + '.config') -Force
    if (!(Test-Path -LiteralPath $BridgeConfigPath)) {
        Copy-Item -LiteralPath (Join-Path $BridgeRoot 'bridge.config.template.json') -Destination $BridgeConfigPath -Force
    }
    return $exe
}
function Compile-AddIn([string]$Compiler, [string]$EplanBin) {
    $required = @('Eplan.EplApi.AFu.dll','Eplan.EplApi.Baseu.dll','Eplan.EplApi.DataModelu.dll','Eplan.EplApi.HEServicesu.dll')
    foreach ($name in $required) {
        if (!(Test-Path -LiteralPath (Join-Path $EplanBin $name) -PathType Leaf)) { throw "Required EPLAN API DLL missing: $(Join-Path $EplanBin $name)" }
    }
    $frameworkDir = Split-Path -Parent $Compiler
    $webExt = Join-Path $frameworkDir 'System.Web.Extensions.dll'
    if (!(Test-Path -LiteralPath $webExt)) { throw "System.Web.Extensions.dll not found: $webExt" }
    $pendingDir = Join-Path $AddInOut 'pending'
    New-Item -ItemType Directory -Path $AddInOut,$pendingDir -Force | Out-Null
    $pendingDll = Join-Path $pendingDir 'Eplan.ImageProject.Addin.dll'
    $rsp = Join-Path $AddInOut 'Eplan.ImageProject.Addin.rsp'
    $lines = @('/nologo','/target:library','/platform:x64','/optimize+',('/out:"' + $pendingDll + '"'),'/r:System.dll','/r:System.Core.dll',('/r:"' + $webExt + '"'))
    foreach ($name in $required) { $lines += '/r:"' + (Join-Path $EplanBin $name) + '"' }
    $lines += '"' + $AddInSource + '"'
    [IO.File]::WriteAllLines($rsp, [string[]]$lines, [Text.Encoding]::ASCII)
    & $Compiler ('@' + $rsp)
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $pendingDll -PathType Leaf)) { throw "EPLAN Add-in compile failed (csc exit code $LASTEXITCODE). See RUN-ALL.log." }
    return $pendingDll
}
function Invoke-Bridge([string]$Method, [string]$Path, $Body = $null, [int]$TimeoutSec = 30) {
    $headers = @{ Authorization = 'Bearer ' + $script:BridgeToken }
    $uri = 'http://127.0.0.1:' + $BridgePort + $Path
    if ($null -eq $Body) { return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -TimeoutSec $TimeoutSec }
    $json = $Body | ConvertTo-Json -Depth 10 -Compress
    return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -ContentType 'application/json' -Body $json -TimeoutSec $TimeoutSec
}
function Stop-ThisBridge([string]$ExePath) {
    $wanted = [IO.Path]::GetFullPath($ExePath)
    $processes = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue)
    foreach ($item in $processes) {
        if (![string]::IsNullOrWhiteSpace($item.ExecutablePath) -and [string]::Equals([IO.Path]::GetFullPath($item.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Process -Id $item.ProcessId -Force -ErrorAction Stop
        }
    }
    $deadline = (Get-Date).AddSeconds(10)
    do {
        $remaining = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and [string]::Equals([IO.Path]::GetFullPath($_.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase) })
        if ($remaining.Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    throw 'The package Bridge process did not exit after Stop-Process; refusing to overwrite its executable.'
}
function Wait-Bridge([int]$TimeoutSec = 35) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        try {
            $health = Invoke-Bridge 'GET' '/health' $null 4
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$health.packageRoot).TrimEnd('\')
            if ($health.ok -eq $true -and $health.service -eq 'EPLAN 2022 Bridge' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase) -and $health.remoteClientDllFound -eq $true) { return $health }
        } catch { Start-Sleep -Milliseconds 500 }
    } while ((Get-Date) -lt $deadline)
    throw "Bridge did not become healthy on http://127.0.0.1:$BridgePort. See Bridge\bin\bridge.log."
}

try {
    New-Item -ItemType Directory -Path $ApiRoot,$ApiLogRoot,$AddInOut,$BridgeBin -Force | Out-Null
    try { Start-Transcript -LiteralPath $LogPath -Force | Out-Null; $transcript = $true } catch { }

    Write-Host 'IMAGE TO EPLAN P8 2022 - ONE BUTTON STARTUP' -ForegroundColor White
    Write-Host "Package folder: $PackageRoot" -ForegroundColor Gray
    Write-Step '1/8 - Check EPLAN and source files'
    $eplanProcesses = @(Get-Process -Name 'Eplan','W3u' -ErrorAction SilentlyContinue)
    if ($eplanProcesses.Count -eq 0) { Write-Host 'EPLAN is not running yet; the launcher will start it through the EPLAN Remote Client API.' -ForegroundColor Yellow }
    foreach ($path in @($BridgeSourcePath,$AddInSource,(Join-Path $BridgeRoot 'App.config'),(Join-Path $BridgeRoot 'bridge.config.template.json'),(Join-Path $ApiRoot 'app\main.py'),(Join-Path $PackageRoot 'web\index.html'))) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required package file not found: $path" }
    }
    $compiler = Get-CSharpCompiler
    Write-Host '.NET Framework C# compiler and required package source files found.' -ForegroundColor Green

    Write-Step '2/8 - Prepare the self-contained local Bridge configuration'
    $bridgeTemplate = Read-JsonFile (Join-Path $BridgeRoot 'bridge.config.template.json')
    if (Test-Path -LiteralPath $BridgeConfigPath -PathType Leaf) { $bridgeCfg = Read-JsonFile $BridgeConfigPath } else { $bridgeCfg = $bridgeTemplate }
    $eplanBin = Get-EplanBin ([string]$bridgeCfg.eplanBin)
    $allEplanProcesses = Get-EplanProcessInventory
    $eplanProcesses = Get-EplanProcessesForBin $eplanBin
    $listenPort = if ($bridgeCfg.listenPort) { [int]$bridgeCfg.listenPort } else { $BridgePort }
    $eplanPort = 49152
    if ($allEplanProcesses.Count -gt 0 -and $eplanProcesses.Count -eq 0) {
        $runningPaths = @($allEplanProcesses | ForEach-Object { if ($_.ExecutablePath) { [string]$_.ExecutablePath } else { '[path unavailable]' } }) -join '; '
        throw "Another EPLAN installation is already running. This package selected '$eplanBin' but found: $runningPaths. Close the other EPLAN instance or select its matching API Bin folder. The launcher will not connect to an ambiguous EPLAN process."
    }
    # Query EPLAN's own registry-backed Remote Client inventory first. The active
    # server port can be auto-selected from EPLAN's supported range, so never infer it from a guess.
    $activeRemoteServer = $null
    if ($eplanProcesses.Count -gt 0) {
        # Only query EPLAN's registry-backed Remote Client inventory when the
        # selected EPLAN installation is already running. A cold start has no
        # active server to discover, and some stale registry records can contain
        # malformed paths that make the vendor API throw "Illegal characters in path".
        $activeRemoteServer = Get-ActiveEplanRemoteServer $eplanBin
    }
    else {
        Write-Host 'No EPLAN process is running; skipping active-server discovery before a clean Remote Client startup.' -ForegroundColor Gray
    }
    if ($null -ne $activeRemoteServer) {
        $eplanPort = [int]$activeRemoteServer.ServerPort
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "Found existing EPLAN Remote Server on port $eplanPort (process: $($activeRemoteServer.ProcessId))." -ForegroundColor Green
    }

    $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
    if ($eplanProcesses.Count -gt 0 -and $null -eq $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN is already open from '$eplanBin', but EPLAN reports no active Remote Server and port $eplanPort is not listening. Save your work, close every EPLAN window completely, then run RUN.bat again. The launcher will not kill or restart an active EPLAN session automatically."
    }
    if ($eplanProcesses.Count -eq 0 -and $null -eq $activeRemoteServer) {
        $startedServer = Start-EplanAsRemoteServer $eplanBin
        $eplanPort = [int]$startedServer.ServerPort
        if ($eplanPort -lt 1 -or $eplanPort -gt 65535) {
            throw "EPLAN Remote Client returned an invalid server port: $eplanPort"
        }
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "EPLAN Remote Client assigned port $eplanPort (server: $($startedServer.ServerName), process: $($startedServer.ProcessId))." -ForegroundColor Green

        $startupDeadline = (Get-Date).AddSeconds(180)
        $nextInventoryCheck = (Get-Date).AddSeconds(2)
        do {
            Start-Sleep -Seconds 2
            $eplanProcesses = Get-EplanProcessesForBin $eplanBin

            # Confirm the port from EPLAN's live Remote Client inventory after
            # StartEplan. This is authoritative if the server auto-selected a
            # port different from the launcher-returned/default value.
            if ((Get-Date) -ge $nextInventoryCheck -and $eplanProcesses.Count -gt 0) {
                try {
                    $discoveredServer = Get-ActiveEplanRemoteServer $eplanBin
                    if ($null -ne $discoveredServer -and [int]$discoveredServer.ProcessId -eq [int]$startedServer.ProcessId) {
                        $discoveredPort = [int]$discoveredServer.ServerPort
                        if ($discoveredPort -gt 0 -and $discoveredPort -le 65535 -and $discoveredPort -ne $eplanPort) {
                            $eplanPort = $discoveredPort
                            $bridgeCfg.eplanPort = $eplanPort
                            Write-Host "EPLAN Remote Client inventory confirms actual port $eplanPort (process: $($discoveredServer.ProcessId))." -ForegroundColor Green
                        }
                    }
                }
                catch {
                    Write-Host "EPLAN Remote Client inventory is not ready yet: $($_.Exception.GetBaseException().Message)" -ForegroundColor DarkGray
                }
                $nextInventoryCheck = (Get-Date).AddSeconds(5)
            }

            $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
            if ($remotePortOpen) { break }
        } while ((Get-Date) -lt $startupDeadline)
        if (!$remotePortOpen) {
            throw "EPLAN was started through Remote Client API from '$($startedServer.EplanPath)' and returned port $eplanPort, but that port did not become available within 180 seconds. Inspect EPLAN startup dialogs and RUN-ALL.log."
        }
    }
    if ($null -ne $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN reports an active Remote Server on port $eplanPort, but the port is not accepting TCP connections. Inspect EPLAN state before continuing."
    }
    if ($remotePortOpen) {
        Write-Host "EPLAN Remote Client is listening on port $eplanPort." -ForegroundColor Green
    }
    $bridgeToken = [string]$bridgeCfg.token
    if ($bridgeToken.Length -lt 32) { $bridgeToken = New-Token }
    if ($listenPort -ne $BridgePort) { throw "This package expects Bridge listenPort=$BridgePort; current config says $listenPort. Change Bridge\bin\bridge.config.json only if you also change API config." }
    if ($null -eq $bridgeCfg.PSObject.Properties['imageProjectAddinPath']) {
        $bridgeCfg | Add-Member -NotePropertyName 'imageProjectAddinPath' -NotePropertyValue '' -Force
    }
    $bridgeCfg.eplanBin = $eplanBin
    $bridgeCfg.token = $bridgeToken
    $bridgeCfg.listenPort = $BridgePort
    $bridgeCfg.eplanPort = $eplanPort
    $bridgeCfg.imageProjectAddinPath = $AddInDll
    Write-JsonFile $BridgeConfigPath $bridgeCfg
    $script:BridgeToken = $bridgeToken
    Write-Host "EPLAN API DLL directory: $eplanBin" -ForegroundColor Green
    Write-Host 'Bridge token configured (secret kept hidden); generic action execution remains disabled.' -ForegroundColor Green

    Write-Step '3/8 - Stop this package Bridge and compile Bridge/Add-in against installed P8 2022 DLLs'
    $bridgeExe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    Stop-ThisBridge $bridgeExe
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is still used after stopping this package Bridge. No unrelated process will be terminated." }
    $bridgeExe = Compile-Bridge $compiler
    $pendingAddin = Compile-AddIn $compiler $eplanBin
    Write-Host "Bridge compiled: $bridgeExe" -ForegroundColor Green
    Write-Host "EPLAN Add-in compiled to a safe staging path: $pendingAddin" -ForegroundColor Green

    Write-Step '4/8 - Start Bridge and verify EPLAN Remote Client'
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is already used by another process. This launcher will not stop an unrelated service. Close the other Bridge or change the configured port and API URL together." }
    Start-Process -FilePath $bridgeExe -WorkingDirectory $BridgeBin -WindowStyle Hidden | Out-Null
    $health = Wait-Bridge 40
    if ($health.executeActionsEnabled -eq $true) { throw 'Safety stop: Bridge reports executeActions=true.' }
    $statusDeadline = (Get-Date).AddSeconds(180)
    do {
        $status = Invoke-Bridge 'GET' '/eplan/status' $null 10
        if ($status.eplanPortListening -eq $true) { break }
        Write-Host "Waiting for EPLAN Remote Client on port $eplanPort... (EPLAN processes: $($status.eplanProcessCount))" -ForegroundColor Yellow
        if ($status.hint) { Write-Host ([string]$status.hint) -ForegroundColor DarkYellow }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $statusDeadline)
    if ($status.eplanPortListening -ne $true) { throw "EPLAN Remote Client is not listening on port $eplanPort. Confirm EPLAN startup completed and Remote Client/Remoting is enabled (not /NoRemoting)." }
    $connect = Invoke-Bridge 'POST' '/eplan/connect' @{} 45
    if ($connect.connected -ne $true) { throw ('Bridge could not connect to EPLAN: ' + ($connect | ConvertTo-Json -Compress -Depth 5)) }
    Write-Host 'Bridge is connected to EPLAN.' -ForegroundColor Green

    Write-Step '5/8 - Register the package Add-in and test its capabilities action'
    $reg = Invoke-Bridge 'POST' '/image-project/register-addon' @{ dllPath = $AddInDll } 60
    if ($reg.ok -ne $true) { throw ('EPLAN Add-in registration failed: ' + ($reg | ConvertTo-Json -Compress -Depth 5)) }
    $caps = Invoke-Bridge 'GET' '/image-project/capabilities' $null 60
    if ($caps.ok -ne $true -or $caps.apiGeneration -ne '2.9') { throw ('Add-in capabilities action failed: ' + ($caps | ConvertTo-Json -Compress -Depth 6)) }
    $nativeObjects = @($caps.supportedNativeObjects)
    if ($nativeObjects -notcontains 'SourcePageImage') {
        throw 'The active EPLAN Add-in is an older build and does not support source-image reference pages. Close every EPLAN window completely, confirm Eplan.exe/W3u.exe have exited, then run RUN.bat again so the updated Add-in is loaded into a fresh EPLAN process.'
    }
    Write-Host "EPLAN Add-in is responding and SourcePageImage is supported. Templates found: $(@($caps.templates).Count)" -ForegroundColor Green
    if (@($caps.templates).Count -eq 0) { Write-Warning 'EPLAN reports no .ept templates. Install/configure a project template before building.' }

    Write-Step '6/8 - Create the authenticated local API configuration'
    if (!(Test-Path -LiteralPath $ApiTokenPath)) { [IO.File]::WriteAllText($ApiTokenPath,(New-Token),[Text.Encoding]::ASCII) }
    $apiToken = (Get-Content -LiteralPath $ApiTokenPath -Raw).Trim()
    if ($apiToken.Length -lt 40) { throw 'Local API token file is invalid. Remove api\api-token.txt and run again to regenerate it.' }
    $workspace = Join-Path $env:LOCALAPPDATA 'EPLAN_ImageToProject'
    New-Item -ItemType Directory -Path $workspace -Force | Out-Null
    $apiConfig = [ordered]@{
        api_token = $apiToken
        bridge_config_path = $BridgeConfigPath
        bridge_url = 'http://127.0.0.1:8765'
        workspace_root = $workspace
        max_images_per_job = 150
    }
    Write-JsonFile $ApiConfigPath $apiConfig
    $apiAccess = @(
        'EPLAN Image-to-Project API - LOCAL ACCESS',
        'Base URL: http://127.0.0.1:8787',
        'Control panel: http://127.0.0.1:8787/',
        'Swagger UI: http://127.0.0.1:8787/docs',
        '',
        'Bearer API token (keep private):',
        $apiToken,
        '',
        'This API token is different from the EPLAN Bridge token.'
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $PackageRoot 'API_ACCESS.txt'),$apiAccess,(New-Object System.Text.UTF8Encoding($false)))

    Write-Step '7/8 - Prepare Python 3.11+ and start FastAPI'
    $py = Get-Command 'py.exe' -ErrorAction SilentlyContinue
    if (!$py) { throw 'Python Launcher py.exe was not found. Install Python 3.11+ and enable the Python Launcher.' }
    & $py.Source -3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3,11) else 1)'
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.11 or newer is required. Install Python 3.11+ and re-run.' }
    $venv = Join-Path $ApiRoot '.venv'
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    if (!(Test-Path -LiteralPath $venvPython)) {
        & $py.Source -3 -m venv $venv
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $venvPython)) { throw 'Could not create api\.venv. Check the Python installation.' }
    }
    $requirementsFile = Join-Path $ApiRoot 'requirements.txt'
    $pipInstallSucceeded = $false
    $pipPrimaryArgs = @(
        '-m','pip','install','--disable-pip-version-check',
        '--retries','2','--timeout','45','--prefer-binary',
        '-r',$requirementsFile
    )
    Write-Host 'Installing API packages from the default Python package index...' -ForegroundColor Cyan
    & $venvPython @pipPrimaryArgs
    $pipInstallSucceeded = ($LASTEXITCODE -eq 0)

    if (!$pipInstallSucceeded) {
        # Some networks can reach the PyPI index but time out on files.pythonhosted.org.
        # Retry the same requirements using independent package mirrors.
        $pipMirrors = @(
            [pscustomobject]@{ Name = 'Tsinghua PyPI mirror'; Url = 'https://pypi.tuna.tsinghua.edu.cn/simple' },
            [pscustomobject]@{ Name = 'Aliyun PyPI mirror'; Url = 'https://mirrors.aliyun.com/pypi/simple/' }
        )
        foreach ($mirror in $pipMirrors) {
            Write-Host "Default package index failed. Retrying through $($mirror.Name)..." -ForegroundColor Yellow
            $pipMirrorArgs = @(
                '-m','pip','install','--disable-pip-version-check',
                '--retries','4','--timeout','90','--prefer-binary',
                '--index-url',$mirror.Url,
                '-r',$requirementsFile
            )
            & $venvPython @pipMirrorArgs
            if ($LASTEXITCODE -eq 0) {
                $pipInstallSucceeded = $true
                Write-Host "Python API dependencies installed through $($mirror.Name)." -ForegroundColor Green
                break
            }
        }
    }

    if (!$pipInstallSucceeded) {
        throw 'Installing Python API dependencies failed on the default index and the configured mirrors. Check internet/proxy access to Python package indexes, then re-run RUN.bat.'
    }

    if (Test-TcpPort '127.0.0.1' $ApiPort) {
        try {
            $existingApi = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
        } catch {
            throw "Port $ApiPort is in use but the existing service did not return a valid API health response. Close that process and retry. Details: $($_.Exception.Message)"
        }
        $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
        $reportedPackage = [string]$existingApi.packageRoot
        if ([string]::IsNullOrWhiteSpace($reportedPackage)) { throw "Port $ApiPort is occupied by a service without package identity; it was not stopped." }
        $reportedRoot = [IO.Path]::GetFullPath($reportedPackage).TrimEnd('\')
        if ($existingApi.service -ne 'EPLAN Image-to-Project API' -or -not [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Port $ApiPort is occupied by a different API process/package; it was not stopped."
        }

        # A matching package root does not mean the already-running Python process
        # has loaded the current source files. Restart only the exact venv/Uvicorn
        # process owned by this package so code updates are not silently ignored.
        $expectedPython = [IO.Path]::GetFullPath($venvPython)
        $ownedApiProcesses = @(
            Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $_.ExecutablePath -and $_.CommandLine -and
                [string]::Equals([IO.Path]::GetFullPath([string]$_.ExecutablePath), $expectedPython, [StringComparison]::OrdinalIgnoreCase) -and
                $_.CommandLine -match '(?i)(?:^|\s)-m\s+uvicorn(?:\s|$)' -and
                $_.CommandLine -match '(?i)app\.main:app' -and
                $_.CommandLine -match '(?i)--port\s+' + [string]$ApiPort
            }
        )
        if ($ownedApiProcesses.Count -eq 0) {
            throw "Port $ApiPort serves this package, but its process could not be matched safely to this package's exact virtual-environment interpreter. It was not stopped; close that API process manually before retrying."
        }
        foreach ($apiProcess in $ownedApiProcesses) {
            Stop-Process -Id ([int]$apiProcess.ProcessId) -Force -ErrorAction Stop
        }
        $apiStopDeadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $apiStopDeadline -and (Test-TcpPort '127.0.0.1' $ApiPort)) {
            Start-Sleep -Milliseconds 250
        }
        if (Test-TcpPort '127.0.0.1' $ApiPort) {
            throw "The previous package API process did not release port $ApiPort; no replacement was started."
        }
        Write-Host 'Stopped the previous API process owned by this package; the updated Python source will be loaded.' -ForegroundColor Green
    }

    $outLog = Join-Path $ApiLogRoot 'uvicorn.out.log'
    $errLog = Join-Path $ApiLogRoot 'uvicorn.err.log'
    Start-Process -FilePath $venvPython -ArgumentList @('-m','uvicorn','app.main:app','--host','127.0.0.1','--port',[string]$ApiPort,'--log-level','info') -WorkingDirectory $ApiRoot -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog | Out-Null
    $deadline = (Get-Date).AddSeconds(60)
    $apiHealthy = $false
    do {
        try {
            $apiHealth = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$apiHealth.packageRoot).TrimEnd('\')
            if ($apiHealth.service -eq 'EPLAN Image-to-Project API' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) { $apiHealthy = $true; break }
        } catch { Start-Sleep -Milliseconds 750 }
    } while ((Get-Date) -lt $deadline)
    if (!$apiHealthy) { throw 'Local API did not start. Inspect api\logs\uvicorn.err.log.' }

    Write-Step '8/8 - Open the image folder / camera selection panel'
    Write-Host 'LOCAL EPLAN IMAGE-TO-PROJECT API IS READY' -ForegroundColor Green
    Write-Host "Folder selection and camera UI: http://127.0.0.1:$ApiPort/" -ForegroundColor White
    Write-Host "API documentation:              http://127.0.0.1:$ApiPort/docs" -ForegroundColor White
    Write-Host 'Choose a folder of drawing photos in Edge/Chrome. It uploads the images to a new Job.' -ForegroundColor Green
    Write-Host 'The current writer needs a verified engineering JSON model and does not create electrical Pin-to-Pin connections.' -ForegroundColor Yellow
    Write-Host 'No existing EPLAN project is modified by startup.' -ForegroundColor Yellow
    Start-Process "http://127.0.0.1:$ApiPort/" | Out-Null
}
catch {
    Write-Host ''
    Write-Host ('STARTUP FAILED: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host "Details: $LogPath" -ForegroundColor Yellow
    Write-Host 'Check EPLAN, Bridge config, EPLAN API DLLs, and api\logs\uvicorn.err.log. No existing project was intentionally modified.' -ForegroundColor Yellow
    exit 1
}
finally {
    if ($transcript) { try { Stop-Transcript | Out-Null } catch { } }
}
) {
        $executable = $Matches['exe']
    }
    elseif ($value -match '^(?<exe>.*?\.exe)(?:\s+.*)?
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }

    # Match the Remote Client inventory to the actual Windows process ID.
    # EplanServerData.EplanPath / registry EplanFullPath may contain command-line
    # arguments (and quotes), so treating that whole value as a filesystem path
    # is unsafe and can produce "Illegal characters in path".
    $expectedProcessIds = @(
        Get-EplanProcessesForBin $EplanBin | ForEach-Object { [int]$_.ProcessId }
    )
    if ($expectedProcessIds.Count -eq 0) { return $null }

    $client = $null
    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)
        $getActive = $clientType.GetMethod('GetActiveEplanServersOnLocalMachine')
        if ($null -eq $getActive) {
            throw 'EplanRemoteClient.GetActiveEplanServersOnLocalMachine was not found.'
        }
        $invokeArgs = New-Object object[] 1
        $invokeArgs[0] = $null
        [void]$getActive.Invoke($client, $invokeArgs)
        $servers = $invokeArgs[0]

        $matches = @()
        foreach ($server in $servers) {
            $serverProcessId = 0
            try { $serverProcessId = [int]$server.EplanProcessID } catch { }
            if ($serverProcessId -le 0 -or $expectedProcessIds -notcontains $serverProcessId) { continue }

            $port = [int]$server.ServerPort
            if ($port -gt 0 -and $port -le 65535) {
                $matches += [pscustomobject]@{
                    EplanPath = [string]$server.EplanPath
                    ServerPort = $port
                    ServerName = [string]$server.ServerName
                    ProcessId = $serverProcessId
                }
            }
        }
        if ($matches.Count -gt 1) {
            throw "More than one active EPLAN Remote Server matches '$EplanBin'. Close duplicate EPLAN sessions so the target is unambiguous."
        }
        if ($matches.Count -eq 1) { return $matches[0] }
        return $null
    }
    finally {
        if ($null -ne $client) {
            try { $client.Dispose() } catch { }
        }
    }
}

function Start-EplanAsRemoteServer([string]$EplanBin) {
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }

    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)

        $getInstalled = $clientType.GetMethod('GetInstalledEplanVersionsOnLocalMachine')
        if ($null -eq $getInstalled) {
            throw 'EplanRemoteClient.GetInstalledEplanVersionsOnLocalMachine was not found.'
        }
        $installedArgs = New-Object object[] 1
        $installedArgs[0] = $null
        [void]$getInstalled.Invoke($client, $installedArgs)
        $installedVersions = $installedArgs[0]

        $expectedBin = [IO.Path]::GetFullPath($EplanBin).TrimEnd('\\')
        $selected = $null
        $foundPaths = @()
        foreach ($version in $installedVersions) {
            $candidatePath = [string]$version.EplanPath
            if ([string]::IsNullOrWhiteSpace($candidatePath)) { continue }
            $foundPaths += $candidatePath
            if (!(Test-Path -LiteralPath $candidatePath -PathType Leaf)) { continue }
            $candidateBin = [IO.Path]::GetFullPath((Split-Path -Parent $candidatePath)).TrimEnd('\\')
            if ([string]::Equals($expectedBin, $candidateBin, [StringComparison]::OrdinalIgnoreCase)) {
                $selected = $version
                break
            }
        }
        if ($null -eq $selected) {
            $list = if ($foundPaths.Count -gt 0) { $foundPaths -join '; ' } else { '[no installed EPLAN versions returned by API]' }
            throw "The EPLAN API did not report an installed server executable inside '$EplanBin'. Detected paths: $list"
        }

        $startMethod = $clientType.GetMethod('StartEplan', [Type[]]@([string]))
        if ($null -eq $startMethod) {
            throw 'EplanRemoteClient.StartEplan(string) was not found in the installed EPLAN API.'
        }
        Write-Host "Starting EPLAN through the official Remote Client API: $($selected.EplanPath)" -ForegroundColor Yellow
        $serverInfo = $startMethod.Invoke($client, [object[]]@([string]$selected.EplanPath))
        if ($null -eq $serverInfo) {
            throw 'EplanRemoteClient.StartEplan returned no server information.'
        }

        # EPLAN assigns the actual remoting port and returns it in EplanServerData.
        # Do not assume the default port: use the ServerPort returned by this exact
        # StartEplan call so Bridge probes and Connects to the correct server.
        $portProperty = $serverInfo.GetType().GetProperty('ServerPort')
        if ($null -eq $portProperty) {
            throw 'EplanServerData.ServerPort was not found in the installed EPLAN API.'
        }
        $serverPort = [int]$portProperty.GetValue($serverInfo, $null)
        if ($serverPort -lt 1 -or $serverPort -gt 65535) {
            throw "EplanRemoteClient.StartEplan returned an invalid remoting port: $serverPort"
        }

        # Keep the starter client alive for the lifetime of this launcher process.
        $script:EplanStarterClient = $client
        return [pscustomobject]@{
            EplanPath = [string]$selected.EplanPath
            ServerPort = $serverPort
            ServerName = [string]$serverInfo.ServerName
            ProcessId = [int]$serverInfo.EplanProcessID
        }
    }
    catch {
        $root = $_.Exception.GetBaseException()
        throw "EPLAN Remote Client could not start the selected EPLAN installation as a remoting server. $($root.Message)"
    }
}

function Get-CSharpCompiler {
    $paths = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($path in $paths) { if (Test-Path -LiteralPath $path) { return $path } }
    throw '.NET Framework 4.x csc.exe was not found. Install the .NET Framework 4.8 Developer Pack or Visual Studio Build Tools.'
}
function Compile-Bridge([string]$Compiler) {
    New-Item -ItemType Directory -Path $BridgeBin -Force | Out-Null
    $exe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    & $Compiler /nologo /target:exe /platform:x64 /optimize+ (('/out:"' + $exe + '"')) /r:System.dll /r:System.Core.dll /r:System.Web.Extensions.dll /r:System.ServiceModel.dll $BridgeSourcePath
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $exe)) { throw "EPLAN Bridge compile failed (csc exit code $LASTEXITCODE)." }
    Copy-Item -LiteralPath (Join-Path $BridgeRoot 'App.config') -Destination ($exe + '.config') -Force
    if (!(Test-Path -LiteralPath $BridgeConfigPath)) {
        Copy-Item -LiteralPath (Join-Path $BridgeRoot 'bridge.config.template.json') -Destination $BridgeConfigPath -Force
    }
    return $exe
}
function Compile-AddIn([string]$Compiler, [string]$EplanBin) {
    $required = @('Eplan.EplApi.AFu.dll','Eplan.EplApi.Baseu.dll','Eplan.EplApi.DataModelu.dll','Eplan.EplApi.HEServicesu.dll')
    foreach ($name in $required) {
        if (!(Test-Path -LiteralPath (Join-Path $EplanBin $name) -PathType Leaf)) { throw "Required EPLAN API DLL missing: $(Join-Path $EplanBin $name)" }
    }
    $frameworkDir = Split-Path -Parent $Compiler
    $webExt = Join-Path $frameworkDir 'System.Web.Extensions.dll'
    if (!(Test-Path -LiteralPath $webExt)) { throw "System.Web.Extensions.dll not found: $webExt" }
    $pendingDir = Join-Path $AddInOut 'pending'
    New-Item -ItemType Directory -Path $AddInOut,$pendingDir -Force | Out-Null
    $pendingDll = Join-Path $pendingDir 'Eplan.ImageProject.Addin.dll'
    $rsp = Join-Path $AddInOut 'Eplan.ImageProject.Addin.rsp'
    $lines = @('/nologo','/target:library','/platform:x64','/optimize+',('/out:"' + $pendingDll + '"'),'/r:System.dll','/r:System.Core.dll',('/r:"' + $webExt + '"'))
    foreach ($name in $required) { $lines += '/r:"' + (Join-Path $EplanBin $name) + '"' }
    $lines += '"' + $AddInSource + '"'
    [IO.File]::WriteAllLines($rsp, [string[]]$lines, [Text.Encoding]::ASCII)
    & $Compiler ('@' + $rsp)
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $pendingDll -PathType Leaf)) { throw "EPLAN Add-in compile failed (csc exit code $LASTEXITCODE). See RUN-ALL.log." }
    return $pendingDll
}
function Invoke-Bridge([string]$Method, [string]$Path, $Body = $null, [int]$TimeoutSec = 30) {
    $headers = @{ Authorization = 'Bearer ' + $script:BridgeToken }
    $uri = 'http://127.0.0.1:' + $BridgePort + $Path
    if ($null -eq $Body) { return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -TimeoutSec $TimeoutSec }
    $json = $Body | ConvertTo-Json -Depth 10 -Compress
    return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -ContentType 'application/json' -Body $json -TimeoutSec $TimeoutSec
}
function Stop-ThisBridge([string]$ExePath) {
    $wanted = [IO.Path]::GetFullPath($ExePath)
    $processes = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue)
    foreach ($item in $processes) {
        if (![string]::IsNullOrWhiteSpace($item.ExecutablePath) -and [string]::Equals([IO.Path]::GetFullPath($item.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Process -Id $item.ProcessId -Force -ErrorAction Stop
        }
    }
    $deadline = (Get-Date).AddSeconds(10)
    do {
        $remaining = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and [string]::Equals([IO.Path]::GetFullPath($_.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase) })
        if ($remaining.Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    throw 'The package Bridge process did not exit after Stop-Process; refusing to overwrite its executable.'
}
function Wait-Bridge([int]$TimeoutSec = 35) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        try {
            $health = Invoke-Bridge 'GET' '/health' $null 4
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$health.packageRoot).TrimEnd('\')
            if ($health.ok -eq $true -and $health.service -eq 'EPLAN 2022 Bridge' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase) -and $health.remoteClientDllFound -eq $true) { return $health }
        } catch { Start-Sleep -Milliseconds 500 }
    } while ((Get-Date) -lt $deadline)
    throw "Bridge did not become healthy on http://127.0.0.1:$BridgePort. See Bridge\bin\bridge.log."
}

try {
    New-Item -ItemType Directory -Path $ApiRoot,$ApiLogRoot,$AddInOut,$BridgeBin -Force | Out-Null
    try { Start-Transcript -LiteralPath $LogPath -Force | Out-Null; $transcript = $true } catch { }

    Write-Host 'IMAGE TO EPLAN P8 2022 - ONE BUTTON STARTUP' -ForegroundColor White
    Write-Host "Package folder: $PackageRoot" -ForegroundColor Gray
    Write-Step '1/8 - Check EPLAN and source files'
    $eplanProcesses = @(Get-Process -Name 'Eplan','W3u' -ErrorAction SilentlyContinue)
    if ($eplanProcesses.Count -eq 0) { Write-Host 'EPLAN is not running yet; the launcher will start it through the EPLAN Remote Client API.' -ForegroundColor Yellow }
    foreach ($path in @($BridgeSourcePath,$AddInSource,(Join-Path $BridgeRoot 'App.config'),(Join-Path $BridgeRoot 'bridge.config.template.json'),(Join-Path $ApiRoot 'app\main.py'),(Join-Path $PackageRoot 'web\index.html'))) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required package file not found: $path" }
    }
    $compiler = Get-CSharpCompiler
    Write-Host '.NET Framework C# compiler and required package source files found.' -ForegroundColor Green

    Write-Step '2/8 - Prepare the self-contained local Bridge configuration'
    $bridgeTemplate = Read-JsonFile (Join-Path $BridgeRoot 'bridge.config.template.json')
    if (Test-Path -LiteralPath $BridgeConfigPath -PathType Leaf) { $bridgeCfg = Read-JsonFile $BridgeConfigPath } else { $bridgeCfg = $bridgeTemplate }
    $eplanBin = Get-EplanBin ([string]$bridgeCfg.eplanBin)
    $allEplanProcesses = Get-EplanProcessInventory
    $eplanProcesses = Get-EplanProcessesForBin $eplanBin
    $listenPort = if ($bridgeCfg.listenPort) { [int]$bridgeCfg.listenPort } else { $BridgePort }
    $eplanPort = 49152
    if ($allEplanProcesses.Count -gt 0 -and $eplanProcesses.Count -eq 0) {
        $runningPaths = @($allEplanProcesses | ForEach-Object { if ($_.ExecutablePath) { [string]$_.ExecutablePath } else { '[path unavailable]' } }) -join '; '
        throw "Another EPLAN installation is already running. This package selected '$eplanBin' but found: $runningPaths. Close the other EPLAN instance or select its matching API Bin folder. The launcher will not connect to an ambiguous EPLAN process."
    }
    # Query EPLAN's own registry-backed Remote Client inventory first. The active
    # server port can be auto-selected from EPLAN's supported range, so never infer it from a guess.
    $activeRemoteServer = $null
    if ($eplanProcesses.Count -gt 0) {
        # Only query EPLAN's registry-backed Remote Client inventory when the
        # selected EPLAN installation is already running. A cold start has no
        # active server to discover, and some stale registry records can contain
        # malformed paths that make the vendor API throw "Illegal characters in path".
        $activeRemoteServer = Get-ActiveEplanRemoteServer $eplanBin
    }
    else {
        Write-Host 'No EPLAN process is running; skipping active-server discovery before a clean Remote Client startup.' -ForegroundColor Gray
    }
    if ($null -ne $activeRemoteServer) {
        $eplanPort = [int]$activeRemoteServer.ServerPort
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "Found existing EPLAN Remote Server on port $eplanPort (process: $($activeRemoteServer.ProcessId))." -ForegroundColor Green
    }

    $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
    if ($eplanProcesses.Count -gt 0 -and $null -eq $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN is already open from '$eplanBin', but EPLAN reports no active Remote Server and port $eplanPort is not listening. Save your work, close every EPLAN window completely, then run RUN.bat again. The launcher will not kill or restart an active EPLAN session automatically."
    }
    if ($eplanProcesses.Count -eq 0 -and $null -eq $activeRemoteServer) {
        $startedServer = Start-EplanAsRemoteServer $eplanBin
        $eplanPort = [int]$startedServer.ServerPort
        if ($eplanPort -lt 1 -or $eplanPort -gt 65535) {
            throw "EPLAN Remote Client returned an invalid server port: $eplanPort"
        }
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "EPLAN Remote Client assigned port $eplanPort (server: $($startedServer.ServerName), process: $($startedServer.ProcessId))." -ForegroundColor Green

        $startupDeadline = (Get-Date).AddSeconds(180)
        $nextInventoryCheck = (Get-Date).AddSeconds(2)
        do {
            Start-Sleep -Seconds 2
            $eplanProcesses = Get-EplanProcessesForBin $eplanBin

            # Confirm the port from EPLAN's live Remote Client inventory after
            # StartEplan. This is authoritative if the server auto-selected a
            # port different from the launcher-returned/default value.
            if ((Get-Date) -ge $nextInventoryCheck -and $eplanProcesses.Count -gt 0) {
                try {
                    $discoveredServer = Get-ActiveEplanRemoteServer $eplanBin
                    if ($null -ne $discoveredServer -and [int]$discoveredServer.ProcessId -eq [int]$startedServer.ProcessId) {
                        $discoveredPort = [int]$discoveredServer.ServerPort
                        if ($discoveredPort -gt 0 -and $discoveredPort -le 65535 -and $discoveredPort -ne $eplanPort) {
                            $eplanPort = $discoveredPort
                            $bridgeCfg.eplanPort = $eplanPort
                            Write-Host "EPLAN Remote Client inventory confirms actual port $eplanPort (process: $($discoveredServer.ProcessId))." -ForegroundColor Green
                        }
                    }
                }
                catch {
                    Write-Host "EPLAN Remote Client inventory is not ready yet: $($_.Exception.GetBaseException().Message)" -ForegroundColor DarkGray
                }
                $nextInventoryCheck = (Get-Date).AddSeconds(5)
            }

            $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
            if ($remotePortOpen) { break }
        } while ((Get-Date) -lt $startupDeadline)
        if (!$remotePortOpen) {
            throw "EPLAN was started through Remote Client API from '$($startedServer.EplanPath)' and returned port $eplanPort, but that port did not become available within 180 seconds. Inspect EPLAN startup dialogs and RUN-ALL.log."
        }
    }
    if ($null -ne $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN reports an active Remote Server on port $eplanPort, but the port is not accepting TCP connections. Inspect EPLAN state before continuing."
    }
    if ($remotePortOpen) {
        Write-Host "EPLAN Remote Client is listening on port $eplanPort." -ForegroundColor Green
    }
    $bridgeToken = [string]$bridgeCfg.token
    if ($bridgeToken.Length -lt 32) { $bridgeToken = New-Token }
    if ($listenPort -ne $BridgePort) { throw "This package expects Bridge listenPort=$BridgePort; current config says $listenPort. Change Bridge\bin\bridge.config.json only if you also change API config." }
    if ($null -eq $bridgeCfg.PSObject.Properties['imageProjectAddinPath']) {
        $bridgeCfg | Add-Member -NotePropertyName 'imageProjectAddinPath' -NotePropertyValue '' -Force
    }
    $bridgeCfg.eplanBin = $eplanBin
    $bridgeCfg.token = $bridgeToken
    $bridgeCfg.listenPort = $BridgePort
    $bridgeCfg.eplanPort = $eplanPort
    $bridgeCfg.imageProjectAddinPath = $AddInDll
    Write-JsonFile $BridgeConfigPath $bridgeCfg
    $script:BridgeToken = $bridgeToken
    Write-Host "EPLAN API DLL directory: $eplanBin" -ForegroundColor Green
    Write-Host 'Bridge token configured (secret kept hidden); generic action execution remains disabled.' -ForegroundColor Green

    Write-Step '3/8 - Stop this package Bridge and compile Bridge/Add-in against installed P8 2022 DLLs'
    $bridgeExe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    Stop-ThisBridge $bridgeExe
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is still used after stopping this package Bridge. No unrelated process will be terminated." }
    $bridgeExe = Compile-Bridge $compiler
    $pendingAddin = Compile-AddIn $compiler $eplanBin
    Write-Host "Bridge compiled: $bridgeExe" -ForegroundColor Green
    Write-Host "EPLAN Add-in compiled to a safe staging path: $pendingAddin" -ForegroundColor Green

    Write-Step '4/8 - Start Bridge and verify EPLAN Remote Client'
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is already used by another process. This launcher will not stop an unrelated service. Close the other Bridge or change the configured port and API URL together." }
    Start-Process -FilePath $bridgeExe -WorkingDirectory $BridgeBin -WindowStyle Hidden | Out-Null
    $health = Wait-Bridge 40
    if ($health.executeActionsEnabled -eq $true) { throw 'Safety stop: Bridge reports executeActions=true.' }
    $statusDeadline = (Get-Date).AddSeconds(180)
    do {
        $status = Invoke-Bridge 'GET' '/eplan/status' $null 10
        if ($status.eplanPortListening -eq $true) { break }
        Write-Host "Waiting for EPLAN Remote Client on port $eplanPort... (EPLAN processes: $($status.eplanProcessCount))" -ForegroundColor Yellow
        if ($status.hint) { Write-Host ([string]$status.hint) -ForegroundColor DarkYellow }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $statusDeadline)
    if ($status.eplanPortListening -ne $true) { throw "EPLAN Remote Client is not listening on port $eplanPort. Confirm EPLAN startup completed and Remote Client/Remoting is enabled (not /NoRemoting)." }
    $connect = Invoke-Bridge 'POST' '/eplan/connect' @{} 45
    if ($connect.connected -ne $true) { throw ('Bridge could not connect to EPLAN: ' + ($connect | ConvertTo-Json -Compress -Depth 5)) }
    Write-Host 'Bridge is connected to EPLAN.' -ForegroundColor Green

    Write-Step '5/8 - Register the package Add-in and test its capabilities action'
    $reg = Invoke-Bridge 'POST' '/image-project/register-addon' @{ dllPath = $AddInDll } 60
    if ($reg.ok -ne $true) { throw ('EPLAN Add-in registration failed: ' + ($reg | ConvertTo-Json -Compress -Depth 5)) }
    $caps = Invoke-Bridge 'GET' '/image-project/capabilities' $null 60
    if ($caps.ok -ne $true -or $caps.apiGeneration -ne '2.9') { throw ('Add-in capabilities action failed: ' + ($caps | ConvertTo-Json -Compress -Depth 6)) }
    $nativeObjects = @($caps.supportedNativeObjects)
    if ($nativeObjects -notcontains 'SourcePageImage') {
        throw 'The active EPLAN Add-in is an older build and does not support source-image reference pages. Close every EPLAN window completely, confirm Eplan.exe/W3u.exe have exited, then run RUN.bat again so the updated Add-in is loaded into a fresh EPLAN process.'
    }
    Write-Host "EPLAN Add-in is responding and SourcePageImage is supported. Templates found: $(@($caps.templates).Count)" -ForegroundColor Green
    if (@($caps.templates).Count -eq 0) { Write-Warning 'EPLAN reports no .ept templates. Install/configure a project template before building.' }

    Write-Step '6/8 - Create the authenticated local API configuration'
    if (!(Test-Path -LiteralPath $ApiTokenPath)) { [IO.File]::WriteAllText($ApiTokenPath,(New-Token),[Text.Encoding]::ASCII) }
    $apiToken = (Get-Content -LiteralPath $ApiTokenPath -Raw).Trim()
    if ($apiToken.Length -lt 40) { throw 'Local API token file is invalid. Remove api\api-token.txt and run again to regenerate it.' }
    $workspace = Join-Path $env:LOCALAPPDATA 'EPLAN_ImageToProject'
    New-Item -ItemType Directory -Path $workspace -Force | Out-Null
    $apiConfig = [ordered]@{
        api_token = $apiToken
        bridge_config_path = $BridgeConfigPath
        bridge_url = 'http://127.0.0.1:8765'
        workspace_root = $workspace
        max_images_per_job = 150
    }
    Write-JsonFile $ApiConfigPath $apiConfig
    $apiAccess = @(
        'EPLAN Image-to-Project API - LOCAL ACCESS',
        'Base URL: http://127.0.0.1:8787',
        'Control panel: http://127.0.0.1:8787/',
        'Swagger UI: http://127.0.0.1:8787/docs',
        '',
        'Bearer API token (keep private):',
        $apiToken,
        '',
        'This API token is different from the EPLAN Bridge token.'
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $PackageRoot 'API_ACCESS.txt'),$apiAccess,(New-Object System.Text.UTF8Encoding($false)))

    Write-Step '7/8 - Prepare Python 3.11+ and start FastAPI'
    $py = Get-Command 'py.exe' -ErrorAction SilentlyContinue
    if (!$py) { throw 'Python Launcher py.exe was not found. Install Python 3.11+ and enable the Python Launcher.' }
    & $py.Source -3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3,11) else 1)'
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.11 or newer is required. Install Python 3.11+ and re-run.' }
    $venv = Join-Path $ApiRoot '.venv'
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    if (!(Test-Path -LiteralPath $venvPython)) {
        & $py.Source -3 -m venv $venv
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $venvPython)) { throw 'Could not create api\.venv. Check the Python installation.' }
    }
    $requirementsFile = Join-Path $ApiRoot 'requirements.txt'
    $pipInstallSucceeded = $false
    $pipPrimaryArgs = @(
        '-m','pip','install','--disable-pip-version-check',
        '--retries','2','--timeout','45','--prefer-binary',
        '-r',$requirementsFile
    )
    Write-Host 'Installing API packages from the default Python package index...' -ForegroundColor Cyan
    & $venvPython @pipPrimaryArgs
    $pipInstallSucceeded = ($LASTEXITCODE -eq 0)

    if (!$pipInstallSucceeded) {
        # Some networks can reach the PyPI index but time out on files.pythonhosted.org.
        # Retry the same requirements using independent package mirrors.
        $pipMirrors = @(
            [pscustomobject]@{ Name = 'Tsinghua PyPI mirror'; Url = 'https://pypi.tuna.tsinghua.edu.cn/simple' },
            [pscustomobject]@{ Name = 'Aliyun PyPI mirror'; Url = 'https://mirrors.aliyun.com/pypi/simple/' }
        )
        foreach ($mirror in $pipMirrors) {
            Write-Host "Default package index failed. Retrying through $($mirror.Name)..." -ForegroundColor Yellow
            $pipMirrorArgs = @(
                '-m','pip','install','--disable-pip-version-check',
                '--retries','4','--timeout','90','--prefer-binary',
                '--index-url',$mirror.Url,
                '-r',$requirementsFile
            )
            & $venvPython @pipMirrorArgs
            if ($LASTEXITCODE -eq 0) {
                $pipInstallSucceeded = $true
                Write-Host "Python API dependencies installed through $($mirror.Name)." -ForegroundColor Green
                break
            }
        }
    }

    if (!$pipInstallSucceeded) {
        throw 'Installing Python API dependencies failed on the default index and the configured mirrors. Check internet/proxy access to Python package indexes, then re-run RUN.bat.'
    }

    if (Test-TcpPort '127.0.0.1' $ApiPort) {
        try {
            $existingApi = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
        } catch {
            throw "Port $ApiPort is in use but the existing service did not return a valid API health response. Close that process and retry. Details: $($_.Exception.Message)"
        }
        $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
        $reportedPackage = [string]$existingApi.packageRoot
        if ([string]::IsNullOrWhiteSpace($reportedPackage)) { throw "Port $ApiPort is occupied by a service without package identity; it was not stopped." }
        $reportedRoot = [IO.Path]::GetFullPath($reportedPackage).TrimEnd('\')
        if ($existingApi.service -ne 'EPLAN Image-to-Project API' -or -not [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Port $ApiPort is occupied by a different API process/package; it was not stopped."
        }

        # A matching package root does not mean the already-running Python process
        # has loaded the current source files. Restart only the exact venv/Uvicorn
        # process owned by this package so code updates are not silently ignored.
        $expectedPython = [IO.Path]::GetFullPath($venvPython)
        $ownedApiProcesses = @(
            Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $_.ExecutablePath -and $_.CommandLine -and
                [string]::Equals([IO.Path]::GetFullPath([string]$_.ExecutablePath), $expectedPython, [StringComparison]::OrdinalIgnoreCase) -and
                $_.CommandLine -match '(?i)(?:^|\s)-m\s+uvicorn(?:\s|$)' -and
                $_.CommandLine -match '(?i)app\.main:app' -and
                $_.CommandLine -match '(?i)--port\s+' + [string]$ApiPort
            }
        )
        if ($ownedApiProcesses.Count -eq 0) {
            throw "Port $ApiPort serves this package, but its process could not be matched safely to this package's exact virtual-environment interpreter. It was not stopped; close that API process manually before retrying."
        }
        foreach ($apiProcess in $ownedApiProcesses) {
            Stop-Process -Id ([int]$apiProcess.ProcessId) -Force -ErrorAction Stop
        }
        $apiStopDeadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $apiStopDeadline -and (Test-TcpPort '127.0.0.1' $ApiPort)) {
            Start-Sleep -Milliseconds 250
        }
        if (Test-TcpPort '127.0.0.1' $ApiPort) {
            throw "The previous package API process did not release port $ApiPort; no replacement was started."
        }
        Write-Host 'Stopped the previous API process owned by this package; the updated Python source will be loaded.' -ForegroundColor Green
    }

    $outLog = Join-Path $ApiLogRoot 'uvicorn.out.log'
    $errLog = Join-Path $ApiLogRoot 'uvicorn.err.log'
    Start-Process -FilePath $venvPython -ArgumentList @('-m','uvicorn','app.main:app','--host','127.0.0.1','--port',[string]$ApiPort,'--log-level','info') -WorkingDirectory $ApiRoot -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog | Out-Null
    $deadline = (Get-Date).AddSeconds(60)
    $apiHealthy = $false
    do {
        try {
            $apiHealth = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$apiHealth.packageRoot).TrimEnd('\')
            if ($apiHealth.service -eq 'EPLAN Image-to-Project API' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) { $apiHealthy = $true; break }
        } catch { Start-Sleep -Milliseconds 750 }
    } while ((Get-Date) -lt $deadline)
    if (!$apiHealthy) { throw 'Local API did not start. Inspect api\logs\uvicorn.err.log.' }

    Write-Step '8/8 - Open the image folder / camera selection panel'
    Write-Host 'LOCAL EPLAN IMAGE-TO-PROJECT API IS READY' -ForegroundColor Green
    Write-Host "Folder selection and camera UI: http://127.0.0.1:$ApiPort/" -ForegroundColor White
    Write-Host "API documentation:              http://127.0.0.1:$ApiPort/docs" -ForegroundColor White
    Write-Host 'Choose a folder of drawing photos in Edge/Chrome. It uploads the images to a new Job.' -ForegroundColor Green
    Write-Host 'The current writer needs a verified engineering JSON model and does not create electrical Pin-to-Pin connections.' -ForegroundColor Yellow
    Write-Host 'No existing EPLAN project is modified by startup.' -ForegroundColor Yellow
    Start-Process "http://127.0.0.1:$ApiPort/" | Out-Null
}
catch {
    Write-Host ''
    Write-Host ('STARTUP FAILED: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host "Details: $LogPath" -ForegroundColor Yellow
    Write-Host 'Check EPLAN, Bridge config, EPLAN API DLLs, and api\logs\uvicorn.err.log. No existing project was intentionally modified.' -ForegroundColor Yellow
    exit 1
}
finally {
    if ($transcript) { try { Stop-Transcript | Out-Null } catch { } }
}
) {
        $executable = $Matches['exe'].Trim().Trim('"')
    }
    if ([string]::IsNullOrWhiteSpace($executable)) { return '' }
    try { return [IO.Path]::GetFullPath($executable) } catch { return '' }
}

function Get-ActiveEplanRemoteServer([string]$EplanBin) {
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }

    # Match the Remote Client inventory to the actual Windows process ID.
    # EplanServerData.EplanPath / registry EplanFullPath may contain command-line
    # arguments (and quotes), so treating that whole value as a filesystem path
    # is unsafe and can produce "Illegal characters in path".
    $expectedProcessIds = @(
        Get-EplanProcessesForBin $EplanBin | ForEach-Object { [int]$_.ProcessId }
    )
    if ($expectedProcessIds.Count -eq 0) { return $null }

    $client = $null
    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)
        $getActive = $clientType.GetMethod('GetActiveEplanServersOnLocalMachine')
        if ($null -eq $getActive) {
            throw 'EplanRemoteClient.GetActiveEplanServersOnLocalMachine was not found.'
        }
        $invokeArgs = New-Object object[] 1
        $invokeArgs[0] = $null
        [void]$getActive.Invoke($client, $invokeArgs)
        $servers = $invokeArgs[0]

        $matches = @()
        foreach ($server in $servers) {
            $serverProcessId = 0
            try { $serverProcessId = [int]$server.EplanProcessID } catch { }
            if ($serverProcessId -le 0 -or $expectedProcessIds -notcontains $serverProcessId) { continue }

            $port = [int]$server.ServerPort
            if ($port -gt 0 -and $port -le 65535) {
                $matches += [pscustomobject]@{
                    EplanPath = [string]$server.EplanPath
                    ServerPort = $port
                    ServerName = [string]$server.ServerName
                    ProcessId = $serverProcessId
                }
            }
        }
        if ($matches.Count -gt 1) {
            throw "More than one active EPLAN Remote Server matches '$EplanBin'. Close duplicate EPLAN sessions so the target is unambiguous."
        }
        if ($matches.Count -eq 1) { return $matches[0] }
        return $null
    }
    finally {
        if ($null -ne $client) {
            try { $client.Dispose() } catch { }
        }
    }
}

function Start-EplanAsRemoteServer([string]$EplanBin) {
    $remoteClientDll = Join-Path $EplanBin 'Eplan.EplApi.RemoteClientu.dll'
    if (!(Test-Path -LiteralPath $remoteClientDll -PathType Leaf)) {
        throw "EPLAN Remote Client DLL not found: $remoteClientDll"
    }

    try {
        $remoteAssembly = [Reflection.Assembly]::LoadFrom($remoteClientDll)
        $clientType = $remoteAssembly.GetType('Eplan.EplApi.RemoteClient.EplanRemoteClient', $true)
        $client = [Activator]::CreateInstance($clientType)

        $getInstalled = $clientType.GetMethod('GetInstalledEplanVersionsOnLocalMachine')
        if ($null -eq $getInstalled) {
            throw 'EplanRemoteClient.GetInstalledEplanVersionsOnLocalMachine was not found.'
        }
        $installedArgs = New-Object object[] 1
        $installedArgs[0] = $null
        [void]$getInstalled.Invoke($client, $installedArgs)
        $installedVersions = $installedArgs[0]

        $expectedBin = [IO.Path]::GetFullPath($EplanBin).TrimEnd('\\')
        $selected = $null
        $foundPaths = @()
        foreach ($version in $installedVersions) {
            $candidatePath = [string]$version.EplanPath
            if ([string]::IsNullOrWhiteSpace($candidatePath)) { continue }
            $foundPaths += $candidatePath
            if (!(Test-Path -LiteralPath $candidatePath -PathType Leaf)) { continue }
            $candidateBin = [IO.Path]::GetFullPath((Split-Path -Parent $candidatePath)).TrimEnd('\\')
            if ([string]::Equals($expectedBin, $candidateBin, [StringComparison]::OrdinalIgnoreCase)) {
                $selected = $version
                break
            }
        }
        if ($null -eq $selected) {
            $list = if ($foundPaths.Count -gt 0) { $foundPaths -join '; ' } else { '[no installed EPLAN versions returned by API]' }
            throw "The EPLAN API did not report an installed server executable inside '$EplanBin'. Detected paths: $list"
        }

        $startMethod = $clientType.GetMethod('StartEplan', [Type[]]@([string]))
        if ($null -eq $startMethod) {
            throw 'EplanRemoteClient.StartEplan(string) was not found in the installed EPLAN API.'
        }
        Write-Host "Starting EPLAN through the official Remote Client API: $($selected.EplanPath)" -ForegroundColor Yellow
        $serverInfo = $startMethod.Invoke($client, [object[]]@([string]$selected.EplanPath))
        if ($null -eq $serverInfo) {
            throw 'EplanRemoteClient.StartEplan returned no server information.'
        }

        # EPLAN assigns the actual remoting port and returns it in EplanServerData.
        # Do not assume the default port: use the ServerPort returned by this exact
        # StartEplan call so Bridge probes and Connects to the correct server.
        $portProperty = $serverInfo.GetType().GetProperty('ServerPort')
        if ($null -eq $portProperty) {
            throw 'EplanServerData.ServerPort was not found in the installed EPLAN API.'
        }
        $serverPort = [int]$portProperty.GetValue($serverInfo, $null)
        if ($serverPort -lt 1 -or $serverPort -gt 65535) {
            throw "EplanRemoteClient.StartEplan returned an invalid remoting port: $serverPort"
        }

        # Keep the starter client alive for the lifetime of this launcher process.
        $script:EplanStarterClient = $client
        return [pscustomobject]@{
            EplanPath = [string]$selected.EplanPath
            ServerPort = $serverPort
            ServerName = [string]$serverInfo.ServerName
            ProcessId = [int]$serverInfo.EplanProcessID
        }
    }
    catch {
        $root = $_.Exception.GetBaseException()
        throw "EPLAN Remote Client could not start the selected EPLAN installation as a remoting server. $($root.Message)"
    }
}

function Get-CSharpCompiler {
    $paths = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($path in $paths) { if (Test-Path -LiteralPath $path) { return $path } }
    throw '.NET Framework 4.x csc.exe was not found. Install the .NET Framework 4.8 Developer Pack or Visual Studio Build Tools.'
}
function Compile-Bridge([string]$Compiler) {
    New-Item -ItemType Directory -Path $BridgeBin -Force | Out-Null
    $exe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    & $Compiler /nologo /target:exe /platform:x64 /optimize+ (('/out:"' + $exe + '"')) /r:System.dll /r:System.Core.dll /r:System.Web.Extensions.dll /r:System.ServiceModel.dll $BridgeSourcePath
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $exe)) { throw "EPLAN Bridge compile failed (csc exit code $LASTEXITCODE)." }
    Copy-Item -LiteralPath (Join-Path $BridgeRoot 'App.config') -Destination ($exe + '.config') -Force
    if (!(Test-Path -LiteralPath $BridgeConfigPath)) {
        Copy-Item -LiteralPath (Join-Path $BridgeRoot 'bridge.config.template.json') -Destination $BridgeConfigPath -Force
    }
    return $exe
}
function Compile-AddIn([string]$Compiler, [string]$EplanBin) {
    $required = @('Eplan.EplApi.AFu.dll','Eplan.EplApi.Baseu.dll','Eplan.EplApi.DataModelu.dll','Eplan.EplApi.HEServicesu.dll')
    foreach ($name in $required) {
        if (!(Test-Path -LiteralPath (Join-Path $EplanBin $name) -PathType Leaf)) { throw "Required EPLAN API DLL missing: $(Join-Path $EplanBin $name)" }
    }
    $frameworkDir = Split-Path -Parent $Compiler
    $webExt = Join-Path $frameworkDir 'System.Web.Extensions.dll'
    if (!(Test-Path -LiteralPath $webExt)) { throw "System.Web.Extensions.dll not found: $webExt" }
    $pendingDir = Join-Path $AddInOut 'pending'
    New-Item -ItemType Directory -Path $AddInOut,$pendingDir -Force | Out-Null
    $pendingDll = Join-Path $pendingDir 'Eplan.ImageProject.Addin.dll'
    $rsp = Join-Path $AddInOut 'Eplan.ImageProject.Addin.rsp'
    $lines = @('/nologo','/target:library','/platform:x64','/optimize+',('/out:"' + $pendingDll + '"'),'/r:System.dll','/r:System.Core.dll',('/r:"' + $webExt + '"'))
    foreach ($name in $required) { $lines += '/r:"' + (Join-Path $EplanBin $name) + '"' }
    $lines += '"' + $AddInSource + '"'
    [IO.File]::WriteAllLines($rsp, [string[]]$lines, [Text.Encoding]::ASCII)
    & $Compiler ('@' + $rsp)
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $pendingDll -PathType Leaf)) { throw "EPLAN Add-in compile failed (csc exit code $LASTEXITCODE). See RUN-ALL.log." }
    return $pendingDll
}
function Invoke-Bridge([string]$Method, [string]$Path, $Body = $null, [int]$TimeoutSec = 30) {
    $headers = @{ Authorization = 'Bearer ' + $script:BridgeToken }
    $uri = 'http://127.0.0.1:' + $BridgePort + $Path
    if ($null -eq $Body) { return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -TimeoutSec $TimeoutSec }
    $json = $Body | ConvertTo-Json -Depth 10 -Compress
    return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -ContentType 'application/json' -Body $json -TimeoutSec $TimeoutSec
}
function Stop-ThisBridge([string]$ExePath) {
    $wanted = [IO.Path]::GetFullPath($ExePath)
    $processes = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue)
    foreach ($item in $processes) {
        if (![string]::IsNullOrWhiteSpace($item.ExecutablePath) -and [string]::Equals([IO.Path]::GetFullPath($item.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Process -Id $item.ProcessId -Force -ErrorAction Stop
        }
    }
    $deadline = (Get-Date).AddSeconds(10)
    do {
        $remaining = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and [string]::Equals([IO.Path]::GetFullPath($_.ExecutablePath), $wanted, [StringComparison]::OrdinalIgnoreCase) })
        if ($remaining.Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    throw 'The package Bridge process did not exit after Stop-Process; refusing to overwrite its executable.'
}
function Wait-Bridge([int]$TimeoutSec = 35) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        try {
            $health = Invoke-Bridge 'GET' '/health' $null 4
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$health.packageRoot).TrimEnd('\')
            if ($health.ok -eq $true -and $health.service -eq 'EPLAN 2022 Bridge' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase) -and $health.remoteClientDllFound -eq $true) { return $health }
        } catch { Start-Sleep -Milliseconds 500 }
    } while ((Get-Date) -lt $deadline)
    throw "Bridge did not become healthy on http://127.0.0.1:$BridgePort. See Bridge\bin\bridge.log."
}

try {
    New-Item -ItemType Directory -Path $ApiRoot,$ApiLogRoot,$AddInOut,$BridgeBin -Force | Out-Null
    try { Start-Transcript -LiteralPath $LogPath -Force | Out-Null; $transcript = $true } catch { }

    Write-Host 'IMAGE TO EPLAN P8 2022 - ONE BUTTON STARTUP' -ForegroundColor White
    Write-Host "Package folder: $PackageRoot" -ForegroundColor Gray
    Write-Step '1/8 - Check EPLAN and source files'
    $eplanProcesses = @(Get-Process -Name 'Eplan','W3u' -ErrorAction SilentlyContinue)
    if ($eplanProcesses.Count -eq 0) { Write-Host 'EPLAN is not running yet; the launcher will start it through the EPLAN Remote Client API.' -ForegroundColor Yellow }
    foreach ($path in @($BridgeSourcePath,$AddInSource,(Join-Path $BridgeRoot 'App.config'),(Join-Path $BridgeRoot 'bridge.config.template.json'),(Join-Path $ApiRoot 'app\main.py'),(Join-Path $PackageRoot 'web\index.html'))) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required package file not found: $path" }
    }
    $compiler = Get-CSharpCompiler
    Write-Host '.NET Framework C# compiler and required package source files found.' -ForegroundColor Green

    Write-Step '2/8 - Prepare the self-contained local Bridge configuration'
    $bridgeTemplate = Read-JsonFile (Join-Path $BridgeRoot 'bridge.config.template.json')
    if (Test-Path -LiteralPath $BridgeConfigPath -PathType Leaf) { $bridgeCfg = Read-JsonFile $BridgeConfigPath } else { $bridgeCfg = $bridgeTemplate }
    $eplanBin = Get-EplanBin ([string]$bridgeCfg.eplanBin)
    $allEplanProcesses = Get-EplanProcessInventory
    $eplanProcesses = Get-EplanProcessesForBin $eplanBin
    $listenPort = if ($bridgeCfg.listenPort) { [int]$bridgeCfg.listenPort } else { $BridgePort }
    $eplanPort = 49152
    if ($allEplanProcesses.Count -gt 0 -and $eplanProcesses.Count -eq 0) {
        $runningPaths = @($allEplanProcesses | ForEach-Object { if ($_.ExecutablePath) { [string]$_.ExecutablePath } else { '[path unavailable]' } }) -join '; '
        throw "Another EPLAN installation is already running. This package selected '$eplanBin' but found: $runningPaths. Close the other EPLAN instance or select its matching API Bin folder. The launcher will not connect to an ambiguous EPLAN process."
    }
    # Query EPLAN's own registry-backed Remote Client inventory first. The active
    # server port can be auto-selected from EPLAN's supported range, so never infer it from a guess.
    $activeRemoteServer = $null
    if ($eplanProcesses.Count -gt 0) {
        # Only query EPLAN's registry-backed Remote Client inventory when the
        # selected EPLAN installation is already running. A cold start has no
        # active server to discover, and some stale registry records can contain
        # malformed paths that make the vendor API throw "Illegal characters in path".
        $activeRemoteServer = Get-ActiveEplanRemoteServer $eplanBin
    }
    else {
        Write-Host 'No EPLAN process is running; skipping active-server discovery before a clean Remote Client startup.' -ForegroundColor Gray
    }
    if ($null -ne $activeRemoteServer) {
        $eplanPort = [int]$activeRemoteServer.ServerPort
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "Found existing EPLAN Remote Server on port $eplanPort (process: $($activeRemoteServer.ProcessId))." -ForegroundColor Green
    }

    $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
    if ($eplanProcesses.Count -gt 0 -and $null -eq $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN is already open from '$eplanBin', but EPLAN reports no active Remote Server and port $eplanPort is not listening. Save your work, close every EPLAN window completely, then run RUN.bat again. The launcher will not kill or restart an active EPLAN session automatically."
    }
    if ($eplanProcesses.Count -eq 0 -and $null -eq $activeRemoteServer) {
        $startedServer = Start-EplanAsRemoteServer $eplanBin
        $eplanPort = [int]$startedServer.ServerPort
        if ($eplanPort -lt 1 -or $eplanPort -gt 65535) {
            throw "EPLAN Remote Client returned an invalid server port: $eplanPort"
        }
        $bridgeCfg.eplanPort = $eplanPort
        Write-Host "EPLAN Remote Client assigned port $eplanPort (server: $($startedServer.ServerName), process: $($startedServer.ProcessId))." -ForegroundColor Green

        $startupDeadline = (Get-Date).AddSeconds(180)
        $nextInventoryCheck = (Get-Date).AddSeconds(2)
        do {
            Start-Sleep -Seconds 2
            $eplanProcesses = Get-EplanProcessesForBin $eplanBin

            # Confirm the port from EPLAN's live Remote Client inventory after
            # StartEplan. This is authoritative if the server auto-selected a
            # port different from the launcher-returned/default value.
            if ((Get-Date) -ge $nextInventoryCheck -and $eplanProcesses.Count -gt 0) {
                try {
                    $discoveredServer = Get-ActiveEplanRemoteServer $eplanBin
                    if ($null -ne $discoveredServer -and [int]$discoveredServer.ProcessId -eq [int]$startedServer.ProcessId) {
                        $discoveredPort = [int]$discoveredServer.ServerPort
                        if ($discoveredPort -gt 0 -and $discoveredPort -le 65535 -and $discoveredPort -ne $eplanPort) {
                            $eplanPort = $discoveredPort
                            $bridgeCfg.eplanPort = $eplanPort
                            Write-Host "EPLAN Remote Client inventory confirms actual port $eplanPort (process: $($discoveredServer.ProcessId))." -ForegroundColor Green
                        }
                    }
                }
                catch {
                    Write-Host "EPLAN Remote Client inventory is not ready yet: $($_.Exception.GetBaseException().Message)" -ForegroundColor DarkGray
                }
                $nextInventoryCheck = (Get-Date).AddSeconds(5)
            }

            $remotePortOpen = Test-TcpPort '127.0.0.1' $eplanPort
            if ($remotePortOpen) { break }
        } while ((Get-Date) -lt $startupDeadline)
        if (!$remotePortOpen) {
            throw "EPLAN was started through Remote Client API from '$($startedServer.EplanPath)' and returned port $eplanPort, but that port did not become available within 180 seconds. Inspect EPLAN startup dialogs and RUN-ALL.log."
        }
    }
    if ($null -ne $activeRemoteServer -and !$remotePortOpen) {
        throw "EPLAN reports an active Remote Server on port $eplanPort, but the port is not accepting TCP connections. Inspect EPLAN state before continuing."
    }
    if ($remotePortOpen) {
        Write-Host "EPLAN Remote Client is listening on port $eplanPort." -ForegroundColor Green
    }
    $bridgeToken = [string]$bridgeCfg.token
    if ($bridgeToken.Length -lt 32) { $bridgeToken = New-Token }
    if ($listenPort -ne $BridgePort) { throw "This package expects Bridge listenPort=$BridgePort; current config says $listenPort. Change Bridge\bin\bridge.config.json only if you also change API config." }
    if ($null -eq $bridgeCfg.PSObject.Properties['imageProjectAddinPath']) {
        $bridgeCfg | Add-Member -NotePropertyName 'imageProjectAddinPath' -NotePropertyValue '' -Force
    }
    $bridgeCfg.eplanBin = $eplanBin
    $bridgeCfg.token = $bridgeToken
    $bridgeCfg.listenPort = $BridgePort
    $bridgeCfg.eplanPort = $eplanPort
    $bridgeCfg.imageProjectAddinPath = $AddInDll
    Write-JsonFile $BridgeConfigPath $bridgeCfg
    $script:BridgeToken = $bridgeToken
    Write-Host "EPLAN API DLL directory: $eplanBin" -ForegroundColor Green
    Write-Host 'Bridge token configured (secret kept hidden); generic action execution remains disabled.' -ForegroundColor Green

    Write-Step '3/8 - Stop this package Bridge and compile Bridge/Add-in against installed P8 2022 DLLs'
    $bridgeExe = Join-Path $BridgeBin 'Eplan2022Bridge.exe'
    Stop-ThisBridge $bridgeExe
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is still used after stopping this package Bridge. No unrelated process will be terminated." }
    $bridgeExe = Compile-Bridge $compiler
    $pendingAddin = Compile-AddIn $compiler $eplanBin
    Write-Host "Bridge compiled: $bridgeExe" -ForegroundColor Green
    Write-Host "EPLAN Add-in compiled to a safe staging path: $pendingAddin" -ForegroundColor Green

    Write-Step '4/8 - Start Bridge and verify EPLAN Remote Client'
    if (Test-TcpPort '127.0.0.1' $BridgePort) { throw "Port $BridgePort is already used by another process. This launcher will not stop an unrelated service. Close the other Bridge or change the configured port and API URL together." }
    Start-Process -FilePath $bridgeExe -WorkingDirectory $BridgeBin -WindowStyle Hidden | Out-Null
    $health = Wait-Bridge 40
    if ($health.executeActionsEnabled -eq $true) { throw 'Safety stop: Bridge reports executeActions=true.' }
    $statusDeadline = (Get-Date).AddSeconds(180)
    do {
        $status = Invoke-Bridge 'GET' '/eplan/status' $null 10
        if ($status.eplanPortListening -eq $true) { break }
        Write-Host "Waiting for EPLAN Remote Client on port $eplanPort... (EPLAN processes: $($status.eplanProcessCount))" -ForegroundColor Yellow
        if ($status.hint) { Write-Host ([string]$status.hint) -ForegroundColor DarkYellow }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $statusDeadline)
    if ($status.eplanPortListening -ne $true) { throw "EPLAN Remote Client is not listening on port $eplanPort. Confirm EPLAN startup completed and Remote Client/Remoting is enabled (not /NoRemoting)." }
    $connect = Invoke-Bridge 'POST' '/eplan/connect' @{} 45
    if ($connect.connected -ne $true) { throw ('Bridge could not connect to EPLAN: ' + ($connect | ConvertTo-Json -Compress -Depth 5)) }
    Write-Host 'Bridge is connected to EPLAN.' -ForegroundColor Green

    Write-Step '5/8 - Register the package Add-in and test its capabilities action'
    $reg = Invoke-Bridge 'POST' '/image-project/register-addon' @{ dllPath = $AddInDll } 60
    if ($reg.ok -ne $true) { throw ('EPLAN Add-in registration failed: ' + ($reg | ConvertTo-Json -Compress -Depth 5)) }
    $caps = Invoke-Bridge 'GET' '/image-project/capabilities' $null 60
    if ($caps.ok -ne $true -or $caps.apiGeneration -ne '2.9') { throw ('Add-in capabilities action failed: ' + ($caps | ConvertTo-Json -Compress -Depth 6)) }
    $nativeObjects = @($caps.supportedNativeObjects)
    if ($nativeObjects -notcontains 'SourcePageImage') {
        throw 'The active EPLAN Add-in is an older build and does not support source-image reference pages. Close every EPLAN window completely, confirm Eplan.exe/W3u.exe have exited, then run RUN.bat again so the updated Add-in is loaded into a fresh EPLAN process.'
    }
    Write-Host "EPLAN Add-in is responding and SourcePageImage is supported. Templates found: $(@($caps.templates).Count)" -ForegroundColor Green
    if (@($caps.templates).Count -eq 0) { Write-Warning 'EPLAN reports no .ept templates. Install/configure a project template before building.' }

    Write-Step '6/8 - Create the authenticated local API configuration'
    if (!(Test-Path -LiteralPath $ApiTokenPath)) { [IO.File]::WriteAllText($ApiTokenPath,(New-Token),[Text.Encoding]::ASCII) }
    $apiToken = (Get-Content -LiteralPath $ApiTokenPath -Raw).Trim()
    if ($apiToken.Length -lt 40) { throw 'Local API token file is invalid. Remove api\api-token.txt and run again to regenerate it.' }
    $workspace = Join-Path $env:LOCALAPPDATA 'EPLAN_ImageToProject'
    New-Item -ItemType Directory -Path $workspace -Force | Out-Null
    $apiConfig = [ordered]@{
        api_token = $apiToken
        bridge_config_path = $BridgeConfigPath
        bridge_url = 'http://127.0.0.1:8765'
        workspace_root = $workspace
        max_images_per_job = 150
    }
    Write-JsonFile $ApiConfigPath $apiConfig
    $apiAccess = @(
        'EPLAN Image-to-Project API - LOCAL ACCESS',
        'Base URL: http://127.0.0.1:8787',
        'Control panel: http://127.0.0.1:8787/',
        'Swagger UI: http://127.0.0.1:8787/docs',
        '',
        'Bearer API token (keep private):',
        $apiToken,
        '',
        'This API token is different from the EPLAN Bridge token.'
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $PackageRoot 'API_ACCESS.txt'),$apiAccess,(New-Object System.Text.UTF8Encoding($false)))

    Write-Step '7/8 - Prepare Python 3.11+ and start FastAPI'
    $py = Get-Command 'py.exe' -ErrorAction SilentlyContinue
    if (!$py) { throw 'Python Launcher py.exe was not found. Install Python 3.11+ and enable the Python Launcher.' }
    & $py.Source -3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3,11) else 1)'
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.11 or newer is required. Install Python 3.11+ and re-run.' }
    $venv = Join-Path $ApiRoot '.venv'
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    if (!(Test-Path -LiteralPath $venvPython)) {
        & $py.Source -3 -m venv $venv
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $venvPython)) { throw 'Could not create api\.venv. Check the Python installation.' }
    }
    $requirementsFile = Join-Path $ApiRoot 'requirements.txt'
    $pipInstallSucceeded = $false
    $pipPrimaryArgs = @(
        '-m','pip','install','--disable-pip-version-check',
        '--retries','2','--timeout','45','--prefer-binary',
        '-r',$requirementsFile
    )
    Write-Host 'Installing API packages from the default Python package index...' -ForegroundColor Cyan
    & $venvPython @pipPrimaryArgs
    $pipInstallSucceeded = ($LASTEXITCODE -eq 0)

    if (!$pipInstallSucceeded) {
        # Some networks can reach the PyPI index but time out on files.pythonhosted.org.
        # Retry the same requirements using independent package mirrors.
        $pipMirrors = @(
            [pscustomobject]@{ Name = 'Tsinghua PyPI mirror'; Url = 'https://pypi.tuna.tsinghua.edu.cn/simple' },
            [pscustomobject]@{ Name = 'Aliyun PyPI mirror'; Url = 'https://mirrors.aliyun.com/pypi/simple/' }
        )
        foreach ($mirror in $pipMirrors) {
            Write-Host "Default package index failed. Retrying through $($mirror.Name)..." -ForegroundColor Yellow
            $pipMirrorArgs = @(
                '-m','pip','install','--disable-pip-version-check',
                '--retries','4','--timeout','90','--prefer-binary',
                '--index-url',$mirror.Url,
                '-r',$requirementsFile
            )
            & $venvPython @pipMirrorArgs
            if ($LASTEXITCODE -eq 0) {
                $pipInstallSucceeded = $true
                Write-Host "Python API dependencies installed through $($mirror.Name)." -ForegroundColor Green
                break
            }
        }
    }

    if (!$pipInstallSucceeded) {
        throw 'Installing Python API dependencies failed on the default index and the configured mirrors. Check internet/proxy access to Python package indexes, then re-run RUN.bat.'
    }

    if (Test-TcpPort '127.0.0.1' $ApiPort) {
        try {
            $existingApi = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
        } catch {
            throw "Port $ApiPort is in use but the existing service did not return a valid API health response. Close that process and retry. Details: $($_.Exception.Message)"
        }
        $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
        $reportedPackage = [string]$existingApi.packageRoot
        if ([string]::IsNullOrWhiteSpace($reportedPackage)) { throw "Port $ApiPort is occupied by a service without package identity; it was not stopped." }
        $reportedRoot = [IO.Path]::GetFullPath($reportedPackage).TrimEnd('\')
        if ($existingApi.service -ne 'EPLAN Image-to-Project API' -or -not [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Port $ApiPort is occupied by a different API process/package; it was not stopped."
        }

        # A matching package root does not mean the already-running Python process
        # has loaded the current source files. Restart only the exact venv/Uvicorn
        # process owned by this package so code updates are not silently ignored.
        $expectedPython = [IO.Path]::GetFullPath($venvPython)
        $ownedApiProcesses = @(
            Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $_.ExecutablePath -and $_.CommandLine -and
                [string]::Equals([IO.Path]::GetFullPath([string]$_.ExecutablePath), $expectedPython, [StringComparison]::OrdinalIgnoreCase) -and
                $_.CommandLine -match '(?i)(?:^|\s)-m\s+uvicorn(?:\s|$)' -and
                $_.CommandLine -match '(?i)app\.main:app' -and
                $_.CommandLine -match '(?i)--port\s+' + [string]$ApiPort
            }
        )
        if ($ownedApiProcesses.Count -eq 0) {
            throw "Port $ApiPort serves this package, but its process could not be matched safely to this package's exact virtual-environment interpreter. It was not stopped; close that API process manually before retrying."
        }
        foreach ($apiProcess in $ownedApiProcesses) {
            Stop-Process -Id ([int]$apiProcess.ProcessId) -Force -ErrorAction Stop
        }
        $apiStopDeadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $apiStopDeadline -and (Test-TcpPort '127.0.0.1' $ApiPort)) {
            Start-Sleep -Milliseconds 250
        }
        if (Test-TcpPort '127.0.0.1' $ApiPort) {
            throw "The previous package API process did not release port $ApiPort; no replacement was started."
        }
        Write-Host 'Stopped the previous API process owned by this package; the updated Python source will be loaded.' -ForegroundColor Green
    }

    $outLog = Join-Path $ApiLogRoot 'uvicorn.out.log'
    $errLog = Join-Path $ApiLogRoot 'uvicorn.err.log'
    Start-Process -FilePath $venvPython -ArgumentList @('-m','uvicorn','app.main:app','--host','127.0.0.1','--port',[string]$ApiPort,'--log-level','info') -WorkingDirectory $ApiRoot -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog | Out-Null
    $deadline = (Get-Date).AddSeconds(60)
    $apiHealthy = $false
    do {
        try {
            $apiHealth = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/health" -TimeoutSec 3
            $expectedRoot = [IO.Path]::GetFullPath($PackageRoot).TrimEnd('\')
            $reportedRoot = [IO.Path]::GetFullPath([string]$apiHealth.packageRoot).TrimEnd('\')
            if ($apiHealth.service -eq 'EPLAN Image-to-Project API' -and [string]::Equals($expectedRoot,$reportedRoot,[StringComparison]::OrdinalIgnoreCase)) { $apiHealthy = $true; break }
        } catch { Start-Sleep -Milliseconds 750 }
    } while ((Get-Date) -lt $deadline)
    if (!$apiHealthy) { throw 'Local API did not start. Inspect api\logs\uvicorn.err.log.' }

    Write-Step '8/8 - Open the image folder / camera selection panel'
    Write-Host 'LOCAL EPLAN IMAGE-TO-PROJECT API IS READY' -ForegroundColor Green
    Write-Host "Folder selection and camera UI: http://127.0.0.1:$ApiPort/" -ForegroundColor White
    Write-Host "API documentation:              http://127.0.0.1:$ApiPort/docs" -ForegroundColor White
    Write-Host 'Choose a folder of drawing photos in Edge/Chrome. It uploads the images to a new Job.' -ForegroundColor Green
    Write-Host 'The current writer needs a verified engineering JSON model and does not create electrical Pin-to-Pin connections.' -ForegroundColor Yellow
    Write-Host 'No existing EPLAN project is modified by startup.' -ForegroundColor Yellow
    Start-Process "http://127.0.0.1:$ApiPort/" | Out-Null
}
catch {
    Write-Host ''
    Write-Host ('STARTUP FAILED: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host "Details: $LogPath" -ForegroundColor Yellow
    Write-Host 'Check EPLAN, Bridge config, EPLAN API DLLs, and api\logs\uvicorn.err.log. No existing project was intentionally modified.' -ForegroundColor Yellow
    exit 1
}
finally {
    if ($transcript) { try { Stop-Transcript | Out-Null } catch { } }
}
