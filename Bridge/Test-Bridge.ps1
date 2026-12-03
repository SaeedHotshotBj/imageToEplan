param(
  [string]$BaseUrl = 'http://127.0.0.1:8765'
)
$ErrorActionPreference = 'Stop'
$configPath = Join-Path $PSScriptRoot 'bin\bridge.config.json'
if (!(Test-Path $configPath)) { throw 'bin\bridge.config.json not found. Run the root RUN.bat first or Configure.bat.' }
$config = Get-Content -Raw $configPath | ConvertFrom-Json
$headers = @{ Authorization = "Bearer $($config.token)" }
Write-Host '--- Bridge health ---' -ForegroundColor Cyan
Invoke-RestMethod -Method Get -Uri "$BaseUrl/health" -Headers $headers | Format-List
Write-Host '--- EPLAN remoting status ---' -ForegroundColor Cyan
$status = Invoke-RestMethod -Method Get -Uri "$BaseUrl/eplan/status" -Headers $headers
$status | Format-List
if ($status.eplanPortListening) {
  Write-Host '--- Connecting to EPLAN ---' -ForegroundColor Cyan
  Invoke-RestMethod -Method Post -Uri "$BaseUrl/eplan/connect" -Headers $headers | Format-List
} else {
  Write-Warning 'EPLAN remoting port is not listening yet; start EPLAN normally and rerun this test.'
}
