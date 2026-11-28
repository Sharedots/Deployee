param(
    [string]$Flutter = 'flutter',
    [ValidateRange(1, 32)][int]$Workers = [Math]::Min(8, [Environment]::ProcessorCount)
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$flutterPath = (Get-Command $Flutter -ErrorAction Stop).Source
Push-Location $project
try {
    & $flutterPath pub get
    if ($LASTEXITCODE -ne 0) { throw 'Flutter dependencies failed to resolve.' }
    & $flutterPath analyze --no-pub
    if ($LASTEXITCODE -ne 0) { throw 'Flutter analysis failed.' }
    & $flutterPath test --no-pub --concurrency $Workers --reporter expanded
    if ($LASTEXITCODE -ne 0) { throw 'Flutter tests failed.' }
} finally {
    Pop-Location
}
