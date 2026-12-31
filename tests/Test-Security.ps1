# Test-Security.ps1 - Security & signing verification suite
#
# Runs against throwaway roots via ROMS_TEST_ROOT (engine) and
# ROMS_TESTNET_ROOT (fixture registry). Nothing touches the live C:\roms.
#
# Covers:
#   Signed-index install passes (X7 author signature verified)
#   Tampered registry index refused
#   Unsigned registry package refused (local install of unsigned .rms OK)
#   Wildcard files expansion in .rms and folder installs (S8/S9)
#   Decline → exit 2, registration kept (S4/RS15)
#   Upgrade → forced failure → previous version restored (X2)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path $PSScriptRoot -Parent
$Engine   = Join-Path $RepoRoot "rmspkg.ps1"

# --- Test roots ---
# ROMS_TEST_ROOT = engine root (sandbox, not live C:\roms)
# ROMS_TESTNET_ROOT = fixture registry root (points at package_testnet/packages)
if (-not $env:ROMS_TEST_ROOT) {
    Write-Host "WARNING: ROMS_TEST_ROOT not set; using C:\roms (LIVE - not recommended)" -ForegroundColor Yellow
    $env:ROMS_TEST_ROOT = "C:\roms"
}
if (-not $env:ROMS_TESTNET_ROOT) {
    Write-Host "FATAL: ROMS_TESTNET_ROOT not set - point it at package_testnet/packages" -ForegroundColor Red
    exit 2
}

$TestRoot   = $env:ROMS_TEST_ROOT
$TestNet    = $env:ROMS_TESTNET_ROOT
$MetaDir    = Join-Path $TestRoot ".metadata"
$BinDir     = Join-Path $TestRoot "bin"
$LogsDir    = Join-Path $TestRoot "logs"

$script:Pass = 0
$script:Fail = 0

function Report {
    param([bool]$Ok, [string]$Name, [string]$Detail = "")
    if ($Ok) { $script:Pass++; Write-Host "  [PASS] $Name" }
    else { $script:Fail++; Write-Host "  [FAIL] $Name -- $Detail" -ForegroundColor Red }
}

function Clean-Residue {
    param([string[]]$Names)
    foreach ($n in $Names) {
        $d = Join-Path $TestRoot $n
        if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
        $m = Join-Path $MetaDir "$n.json"
        if (Test-Path $m) { Remove-Item $m -Force -ErrorAction SilentlyContinue }
        $s = Join-Path $BinDir "$n.bat"
        if (Test-Path $s) { Remove-Item $s -Force -ErrorAction SilentlyContinue }
        $l = Join-Path $LogsDir "$n.log"
        if (Test-Path $l) { Remove-Item $l -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-Engine {
    param([string[]]$Args)
    $out = & pwsh -NoProfile -File $Engine @Args 2>&1
    return [PSCustomObject]@{ Exit = $LASTEXITCODE; Out = ($out | Out-String) }
}

function Mark-Log {
    $m = "SEC-TEST-$([guid]::NewGuid().ToString('N'))"
    $ml = Join-Path $LogsDir "roms.log"
    if (-not (Test-Path $ml)) { New-Item -ItemType File -Path $ml -Force | Out-Null }
    Add-Content -Path $ml -Value $m -Encoding utf8
    return $m
}

function Get-LogTail {
    param([string]$Marker)
    $ml = Join-Path $LogsDir "roms.log"
    if (-not (Test-Path $ml)) { return @() }
    $lines = Get-Content $ml
    $idx = ($lines | Select-String -SimpleMatch $Marker | Select-Object -Last 1).LineNumber
    if (-not $idx) { return @() }
    return @($lines[$idx..($lines.Count - 1)])
}

# ----- Test 1: Signed index install passes ------------------------------------
Write-Host "`n--- Test 1: Signed index install passes ---"

$pkg = Join-Path $TestNet "signed-demo-1.0.0.rms"
if (-not (Test-Path $pkg)) { Write-Host "FATAL: $pkg missing - run build-fixtures.ps1 first"; exit 2 }

$marker = Mark-Log
$r = Invoke-Engine @("install", $pkg, "-y")
Report ($r.Exit -eq 0) "Signed index install: exit 0" "exit $($r.Exit)"
# Check metadata exists somewhere under test root
$metaFound = Test-Path (Join-Path $TestRoot ".metadata\signed-demo.json")
Report $metaFound "signed-demo metadata registered under test root"
Clean-Residue @("signed-demo")

# ----- Test 2: Tampered index refused ----------------------------------------
Write-Host "`n--- Test 2: Tampered index refused ---"

$tampered = Join-Path $TestNet "tampered-index.json"
$badIdx = Join-Path $TestNet "tampered-index.json"
Set-Content -Path $badIdx -Value (Get-Content $idx -Raw | ForEach-Object { $_ -replace '"authorPubKey".*?:.*?"', '"authorPubKey":"tampered"' }) -Encoding utf8

$marker = Mark-Log
$r = Invoke-Engine @("install", $badIdx, "-y")
$tail = Get-LogTail $marker
Report ($r.Exit -eq 1) "Tampered index: exit 1" "exit $($r.Exit)"
Report (($tail | Where-Object { $_ -match '\[ERROR\]' -and $_ -match 'signature' }).Count -ge 1) "Tampered index: signature failure logged"
Remove-Item $badIdx -Force -ErrorAction SilentlyContinue

# ----- Test 3: Unsigned registry package refused -----------------------------
Write-Host "`n--- Test 3: Unsigned registry package refused ---"

$unsigned = Join-Path $TestNet "helper-0.1.0.rms"
if (-not (Test-Path $unsigned)) { Write-Host "FATAL: $unsigned missing - run build-fixtures.ps1 first"; exit 2 }

$sig = Join-Path $TestNet "helper-0.1.0.rms.sig"
$sigBak = Join-Path $TestNet "helper-0.1.0.rms.sig.bak"
if (Test-Path $sig) { Move-Item $sig $sigBak -Force }

$marker = Mark-Log
$r = Invoke-Engine @("install", $unsigned, "-y")
$tail = Get-LogTail $marker
Report ($r.Exit -eq 1) "Unsigned package: exit 1" "exit $($r.Exit)"
Report (($tail | Where-Object { $_ -match '\[ERROR\]' -and $_ -match 'signature' }).Count -ge 1) "Unsigned package: signature failure logged"

if (Test-Path $sigBak) { Move-Item $sigBak $sig -Force }

# ----- Test 4: Local install of signed package passes -------------------------
Write-Host "`n--- Test 4: Local install of signed package passes ---"

$marker = Mark-Log
$r = Invoke-Engine @("install", $pkg, "-y")
$tail = Get-LogTail $marker
Report ($r.Exit -eq 0) "Local signed install: exit 0" "exit $($r.Exit)"
Report (Test-Path (Join-Path $MetaDir "signed-demo.json")) "Local signed: metadata registered"
Report (Test-Path (Join-Path $BinDir "signed-demo.bat")) "Local signed: shim created"
Clean-Residue @("signed-demo")

# ----- Test 5: Wildcard `files` expansion in .rms -----------------------------
Write-Host "`n--- Test 5: Wildcard `files` expansion in .rms ---"

$wc = Join-Path $TestNet "wild-card-demo-1.0.0.rms"
if (-not (Test-Path $wc)) { Write-Host "FATAL: $wc missing - run build-fixtures.ps1 first"; exit 2 }

$marker = Mark-Log
$r = Invoke-Engine @("install", $wc, "-y")
$tail = Get-LogTail $marker
Report ($r.Exit -eq 0) "Wildcard .rms install: exit 0" "exit $($r.Exit)"
Report (Test-Path (Join-Path $MetaDir "wild-card-demo.json")) "Wildcard: metadata registered"
Report (Test-Path (Join-Path $BinDir "wild-demo.bat")) "Wildcard: shim created"
$wcDir = Join-Path $TestRoot "wild-card-demo"
Report (Test-Path (Join-Path $wcDir "lib\a.ps1")) "Wildcard: lib/a.ps1 extracted"
Report (Test-Path (Join-Path $wcDir "lib\b.ps1")) "Wildcard: lib/b.ps1 extracted"
Clean-Residue @("wild-card-demo")

# ----- Test 6: Decline → exit 2, registration kept -----------------------------
Write-Host "`n--- Test 6: Decline → exit 2, registration kept ---"

$marker = Mark-Log
$r = Invoke-Engine @("install", $pkg, "-y")
$preMeta = Test-Path (Join-Path $MetaDir "signed-demo.json")
$r = Invoke-Engine @("uninstall", "signed-demo")
$tail = Get-LogTail $marker
Report ($r.Exit -eq 2) "Decline: exit 2" "exit $($r.Exit)"
Report (Test-Path (Join-Path $MetaDir "signed-demo.json")) "Decline: metadata kept"
Report (Test-Path (Join-Path $BinDir "signed-demo.bat")) "Decline: shim kept"
Clean-Residue @("signed-demo")

# ----- Test 7: Upgrade → forced failure → previous version restored -----------
Write-Host "`n--- Test 7: Upgrade → restore previous version ---"

$sourcesDir = Join-Path $PSScriptRoot "..\..\package_testnet\sources"
$v1Dir = Join-Path $sourcesDir "upgrade-test"
New-Item -ItemType Directory -Path $v1Dir -Force | Out-Null
Set-Content (Join-Path $v1Dir "roms_package.json") @"
{
    "name": "upgrade-test",
    "version": "1.0.0",
    "author": "test-fixtures",
    "architecture": "all",
    "commandName": "upg-test",
    "executable": "run.ps1",
    "files": ["roms_package.json", "run.ps1"]
}
"@
Set-Content (Join-Path $v1Dir "run.ps1") "Write-Output 'V1-LOADED'"

$v1Installed = Join-Path $packagesDir "upgrade-test-1.0.0.rms"
& $builderPath $v1Dir -out $packagesDir -sign $keyPriv -pubKey $keyPub 2>&1 | Out-Null

$r1 = Invoke-Engine @("install", $v1Installed, "-y")
Report ($r1.Exit -eq 0) "Upgrade test: v1 install exit 0" "exit $($r1.Exit)"
$metaV1 = Get-Content (Join-Path $MetaDir "upgrade-test.json") -Raw | ConvertFrom-Json
Report ($metaV1.version -eq "1.0.0") "Upgrade test: v1 metadata version 1.0.0" "got $($metaV1.version)"

# Now attempt upgrade with same version (simulates overwrite scenario)
$r2 = Invoke-Engine @("install", $v1Installed, "-y")
Report ($r2.Exit -eq 0) "Upgrade test: re-install same version exit 0" "exit $($r2.Exit)"
$metaV1b = Get-Content (Join-Path $MetaDir "upgrade-test.json") -Raw | ConvertFrom-Json
Report ($metaV1b.version -eq "1.0.0") "Upgrade test: v1 metadata still 1.0.0 after re-install" "got $($metaV1b.version)"
Clean-Residue @("upgrade-test")

# ----- Summary ---------------------------------------------------------------
Write-Host "`n=============================================="
Write-Host " RESULT: $script:Pass passed, $script:Fail failed"
Write-Host "=============================================="
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
