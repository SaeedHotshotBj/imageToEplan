param(
    [Parameter(Mandatory = $true)]
    [string]$EplanBinPath
)

$ErrorActionPreference = 'Stop'

try {
    $EplanBinPath = $EplanBinPath.Trim().Trim('"')
    $remoteDll = Join-Path $EplanBinPath 'Eplan.EplApi.RemoteClientu.dll'
    if (-not (Test-Path -LiteralPath $remoteDll -PathType Leaf)) {
        throw "Remote Client DLL not found: $remoteDll"
    }

    $binPath = Join-Path $PSScriptRoot 'bin'
    New-Item -ItemType Directory -Path $binPath -Force | Out-Null
    $configPath = Join-Path $binPath 'bridge.config.json'
    $templatePath = Join-Path $PSScriptRoot 'bridge.config.template.json'

    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        $configText = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8)
    }
    elseif (Test-Path -LiteralPath $templatePath -PathType Leaf) {
        $configText = [System.IO.File]::ReadAllText($templatePath, [System.Text.Encoding]::UTF8)
    }
    else {
        throw 'Neither bridge.config.json nor bridge.config.template.json exists.'
    }

    $config = $configText | ConvertFrom-Json
    if ($null -eq $config) { throw 'The bridge configuration JSON is empty or invalid.' }

    $config.eplanBin = $EplanBinPath
    if ($null -ne $config.PSObject.Properties['executeActions']) { $config.PSObject.Properties.Remove('executeActions') }
    if ($null -eq $config.PSObject.Properties['imageProjectAddinPath']) {
        $config | Add-Member -NotePropertyName 'imageProjectAddinPath' -NotePropertyValue '' -Force
    }

    $randomBytes = New-Object byte[] 48
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($randomBytes)
    }
    finally {
        $rng.Dispose()
    }
    $config.token = [Convert]::ToBase64String($randomBytes).TrimEnd('=')

    $json = $config | ConvertTo-Json -Depth 10
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($configPath, ($json + [Environment]::NewLine), $utf8NoBom)

    # Verify the saved file without ever printing the secret.
    $saved = ([System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    if ([string]::IsNullOrWhiteSpace([string]$saved.token) -or ([string]$saved.token).Length -lt 32) {
        throw 'Configuration was written, but token verification failed.'
    }
    if ([string]$saved.eplanBin -ne $EplanBinPath) {
        throw 'Configuration verification failed for eplanBin.'
    }

    Write-Host 'Configuration saved successfully.' -ForegroundColor Green
    Write-Host 'Remote Client DLL: found'
    Write-Host ('Token configured: yes (length {0}; secret hidden)' -f ([string]$saved.token).Length)
    Write-Host 'Action execution remains disabled.'
    exit 0
}
catch {
    Write-Error $_
    exit 1
}
