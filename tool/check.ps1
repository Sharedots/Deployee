param(
    [string]$Flutter = 'flutter',
    [string]$Go = 'd:\DEPLOYEE\.tooling\go\bin\go.exe',
    [ValidateRange(1, 32)][int]$Workers = [Math]::Min(8, [Environment]::ProcessorCount),
    [switch]$ForcePubGet,
    [switch]$FlutterOnly
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$flutterPath = (Get-Command $Flutter -ErrorAction Stop).Source
$totalSw = [System.Diagnostics.Stopwatch]::StartNew()

Push-Location $project
try {
    # Skip pub get when package_config.json is already newer than pubspec files
    $pkgConfig = Join-Path $project '.dart_tool\package_config.json'
    $pubspec = Join-Path $project 'pubspec.yaml'
    $pubLock = Join-Path $project 'pubspec.lock'
    $needsPubGet = $ForcePubGet -or !(Test-Path $pkgConfig)
    if (!$needsPubGet) {
        $pkgTime = (Get-Item $pkgConfig).LastWriteTimeUtc
        if ((Get-Item $pubspec).LastWriteTimeUtc -gt $pkgTime -or
            ((Test-Path $pubLock) -and (Get-Item $pubLock).LastWriteTimeUtc -gt $pkgTime)) {
            $needsPubGet = $true
        }
    }
    if ($needsPubGet) {
        & $flutterPath pub get
        if ($LASTEXITCODE -ne 0) { throw 'Flutter dependencies failed to resolve.' }
    }

    if ($FlutterOnly) {
        & $flutterPath analyze --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'Flutter analysis failed.' }
        & $flutterPath test --no-pub --concurrency $Workers --reporter expanded
        if ($LASTEXITCODE -ne 0) { throw 'Flutter tests failed.' }
        return
    }

    $jobs = @()

    $jobs += Start-Job -Name 'FlutterAnalyzeAndTest' -ScriptBlock {
        param($proj, $flt, $w)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Set-Location $proj
        $analyzeOut = & $flt analyze --no-pub 2>&1
        $analyzeCode = $LASTEXITCODE
        if ($analyzeCode -ne 0) {
            return [pscustomobject]@{ Name = 'Flutter'; Code = $analyzeCode; Elapsed = $sw.Elapsed.TotalSeconds; Output = ($analyzeOut -join "`n") }
        }
        $testOut = & $flt test --no-pub --concurrency $w --reporter compact 2>&1
        $testCode = $LASTEXITCODE
        return [pscustomobject]@{
            Name = 'Flutter'
            Code = $testCode
            Elapsed = [math]::Round($sw.Elapsed.TotalSeconds, 2)
            Output = (($analyzeOut + $testOut) -join "`n")
        }
    } -ArgumentList $project, $flutterPath, $Workers

    $goCmd = if (Test-Path $Go) { $Go } elseif (Get-Command go -ErrorAction SilentlyContinue) { (Get-Command go).Source } else { $null }
    if ($goCmd) {
        $jobs += Start-Job -Name 'GoRunnerTests' -ScriptBlock {
            param($proj, $goBin, $w)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Set-Location (Join-Path $proj 'runner')
            $out = & $goBin test -p $w -parallel $w -count=1 ./... 2>&1
            return [pscustomobject]@{
                Name = 'GoRunner'
                Code = $LASTEXITCODE
                Elapsed = [math]::Round($sw.Elapsed.TotalSeconds, 2)
                Output = ($out -join "`n")
            }
        } -ArgumentList $project, $goCmd, $Workers
    }

    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($pyCmd -and (Test-Path (Join-Path $project 'runner\legacy_python\tests'))) {
        $jobs += Start-Job -Name 'PythonLegacyTests' -ScriptBlock {
            param($proj, $pyBin)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Set-Location $proj
            $out = & $pyBin -m unittest discover -s runner/legacy_python/tests -p 'test_*.py' 2>&1
            return [pscustomobject]@{
                Name = 'PythonLegacy'
                Code = $LASTEXITCODE
                Elapsed = [math]::Round($sw.Elapsed.TotalSeconds, 2)
                Output = ($out -join "`n")
            }
        } -ArgumentList $project, $pyCmd.Source
    }

    $results = $jobs | Wait-Job | Receive-Job
    $jobs | Remove-Job

    $failed = $false
    foreach ($r in $results) {
        Write-Output "=== $($r.Name) (exit=$($r.Code), $($r.Elapsed)s) ==="
        Write-Output $r.Output
        if ($r.Code -ne 0) { $failed = $true }
    }
    Write-Output "Total parallel check time: $([math]::Round($totalSw.Elapsed.TotalSeconds, 2))s (workers=$Workers)"
    if ($failed) { throw 'One or more test suites failed.' }
} finally {
    Pop-Location
}
