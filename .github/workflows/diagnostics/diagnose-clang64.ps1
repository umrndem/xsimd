$PSNativeCommandUseErrorActionPreference = $false
$ErrorActionPreference = 'Continue'
$env:PATH = "$env:CLANG_RUNTIME_DIR;$env:PATH"

function Invoke-Captured {
    param([string]$Label, [string]$Executable, [string[]]$Arguments, [string]$Log, [int]$Tail = 100)
    Write-Host "BEGIN $Label"
    & $Executable @Arguments *> $Log
    $code = $LASTEXITCODE
    Write-Host "EXIT $Label $code"
    if (Test-Path $Log) { Get-Content $Log -Tail $Tail | ForEach-Object { Write-Host $_ } }
    return $code
}

$sources = @(
    @{ Name = 'pr'; Exe = '_build/test/test_xsimd.exe'; Probe = '_build/reduce-double.exe'; Full = 'full.log' },
    @{ Name = 'baseline'; Exe = '_baseline_build/test/test_xsimd.exe'; Probe = '_baseline_build/reduce-double.exe'; Full = 'baseline-full.log' }
)
$failed = $false
foreach ($source in $sources) {
    if (!(Test-Path $source.Exe)) {
        Write-Host "MISSING EXECUTABLE $($source.Name) $($source.Exe)"
        $failed = $true
        continue
    }
    $exe = Join-Path $PWD $source.Exe
    $code = Invoke-Captured -Label "$($source.Name) full suite" -Executable $exe -Arguments @('--no-colors=1', '--no-breaks=1') -Log $source.Full
    $source.FullExit = $code
    $failed = $failed -or ($code -ne 0)
}

foreach ($source in $sources) {
    if (!(Test-Path $source.Exe)) { continue }
    $exe = Join-Path $PWD $source.Exe
    $countArgs = @('--count', '--test-case=[batch]*double*', '--subcase=horizontal_operations', '--no-colors=1')
    $null = Invoke-Captured -Label "$($source.Name) horizontal count" -Executable $exe -Arguments $countArgs -Log "$($source.Name)-horizontal-count.log"
    $focusArgs = @('--test-case=[batch]*double*', '--subcase=horizontal_operations', '--no-colors=1', '--no-breaks=1', '--success=1', '--duration=1')
    $code = Invoke-Captured -Label "$($source.Name) double horizontal_operations" -Executable $exe -Arguments $focusArgs -Log "$($source.Name)-horizontal.log" -Tail 200
    $failed = $failed -or ($code -ne 0)
    if (Test-Path $source.Probe) {
        $probe = Join-Path $PWD $source.Probe
        $code = Invoke-Captured -Label "$($source.Name) standalone lane probe" -Executable $probe -Arguments @('1.7976931348623157e308') -Log "$($source.Name)-probe.log" -Tail 200
        $failed = $failed -or ($code -ne 0)
    }
}

foreach ($source in $sources) {
    if (!(Test-Path $source.Exe)) { continue }
    $exe = Join-Path $PWD $source.Exe
    $countFile = "$($source.Name)-case-count.log"
    $countExit = Invoke-Captured -Label "$($source.Name) enumerate" -Executable $exe -Arguments @('--count', '--no-colors=1') -Log $countFile
    $match = [regex]::Match((Get-Content $countFile -Raw), 'test cases passing the current filters:\s*(\d+)')
    if ($countExit -ne 0 -or !$match.Success) {
        Write-Host "ENUMERATION FAILED $($source.Name)"
        $failed = $true
        continue
    }
    $count = [int]$match.Groups[1].Value
    $trace = "$($source.Name)-case-trace.log"
    $caseFailed = $false
    for ($i = 1; $i -le $count; $i++) {
        $caseLog = "$($source.Name)-case-last.log"
        & $exe "--first=$i" "--last=$i" --no-colors=1 --no-breaks=1 --duration=1 *> $caseLog
        $code = $LASTEXITCODE
        "CASE $i EXIT $code" | Tee-Object -FilePath $trace -Append | Write-Host
        if ($code -ne 0) {
            Write-Host "FIRST FAILING CASE $($source.Name) $i EXIT $code"
            Get-Content $caseLog -Tail 120 | ForEach-Object { Write-Host $_ }
            Copy-Item $caseLog "$($source.Name)-case-first-failure.log"
            $caseFailed = $true
            $failed = $true
            break
        }
    }
    if (!$caseFailed) { Write-Host "ALL ISOLATED CASES PASSED $($source.Name) $count" }
    Get-Content $trace -Tail 40 | ForEach-Object { Write-Host $_ }
    if (!$caseFailed -and $source.FullExit -ne 0) {
        $lo = 1
        $hi = $count
        while ($lo -lt $hi) {
            $mid = [int][math]::Floor(($lo + $hi) / 2)
            & $exe --first=1 "--last=$mid" --no-colors=1 --no-breaks=1 *> "$($source.Name)-prefix-last.log"
            $code = $LASTEXITCODE
            "PREFIX $mid EXIT $code" | Tee-Object -FilePath "$($source.Name)-prefix-trace.log" -Append | Write-Host
            if ($code -ne 0) { $hi = $mid } else { $lo = $mid + 1 }
        }
        $null = Invoke-Captured -Label "$($source.Name) first failing prefix $lo" -Executable $exe -Arguments @('--first=1', "--last=$lo", '--no-colors=1', '--no-breaks=1', '--duration=1') -Log "$($source.Name)-prefix-first-failure.log" -Tail 150
    }
}
Write-Host "DIAGNOSTIC_FAILURE_OBSERVED $failed"
if ($failed) { exit 1 }
exit 0
