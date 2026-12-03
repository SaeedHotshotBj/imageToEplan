$ErrorActionPreference = 'Stop'
$target = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'bin\Eplan2022Bridge.exe'))
if (!(Test-Path -LiteralPath $target -PathType Leaf)) {
    Write-Host 'No Bridge executable exists in this repository yet.' -ForegroundColor Yellow
    exit 0
}
$processes = @(Get-CimInstance Win32_Process -Filter "Name='Eplan2022Bridge.exe'" -ErrorAction SilentlyContinue)
$stopped = 0
foreach ($process in $processes) {
    if (![string]::IsNullOrWhiteSpace($process.ExecutablePath) -and
        [string]::Equals([IO.Path]::GetFullPath($process.ExecutablePath), $target, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Process -Id $process.ProcessId -Force
        $stopped++
    }
}
Write-Host ("Stopped {0} Bridge process(es) belonging to this repository." -f $stopped) -ForegroundColor Green
