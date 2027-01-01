# Test-Security.ps1 - Engine behavior security tests (package_installer / rmspkg)
#
# Covers the security-relevant behaviors the rmspkg ENGINE actually implements:
#   - wildcard `files` expansion during .rms installs
#   - wildcard `files` expansion during folder installs
#   - the declined-uninstall contract (exit 2, registration kept)
# Signature and registry-index verification is NOT part of the engine (it
# performs no signature checks); those tests live in the manager suite
# (package_manager/tests/Test-Signature.ps1).
#
# Runs against ROMS_TEST_ROOT (engine sandbox) and ROMS_TESTNET_ROOT
# (rebuilt fixtures from package_testnet). With both env vars set, nothing
# touches the live C:\roms.

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path $PSScriptRoot -Parent
$Engine   = Join-Path $RepoRoot "rmspkg.ps1"

if (-not $env:ROMS_TEST_ROOT) {
    Write-Host "WARNING: ROMS_TEST_ROOT not set; using C:\roms (LIVE - not recommended)" -ForegroundColor Yellow
    $env:ROMS_TEST_ROOT = "C:\roms"
}
if (-not $env:ROMS_TESTNET_ROOT) {
    Write-Host "FATAL: ROMS_TESTNET_ROOT not set - point it at package_testnet/packages" -ForegroundColor Red
    exit 2
}

$TestRoot = $env:ROMS_TEST_ROOT
$TestNet  = $env:ROMS_TESTNET_ROOT
$MetaDir  = Join-Path $TestRoot ".metadata"
$BinDir   = Join-Path $TestRoot "bin"
$LogsDir  = Join-Path $TestRoot "logs"

# Log scaffold so the sandbox is usable on a fresh run.
if (-not (Test-Path $LogsDir)) { New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null }

$script:Pass = 0
$script:Fail = 0
$script:Skip = 0

function Report {
    param([bool]$Ok, [string]$Name, [string]$Detail = "")
    if ($Ok) { $script:Pass++; Write-Host "  [PASS] $Name" }
    else { $script:Fail++; Write-Host "  [FAIL] $Name -- $Detail" -ForegroundColor Red }
}

function Report-Skip {
    param([string]$Name, [string]$Reason)
    $script:Skip++
    Write-Host "  [SKIP] $Name -- $Reason" -ForegroundColor Yellow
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
    param([string[]]$EngineArgs)
    $out = & pwsh -NoProfile -File $Engine @EngineArgs 2>&1
    return [PSCustomObject]@{ Exit = $LASTEXITCODE; Out = ($out | Out-String) }
}

# Runs the engine with stdin closed (native process, input stream closed
# immediately) so interactive prompts receive $null - the declined path.
function Invoke-Engine-StdinClosed {
    param([string[]]$EngineArgs)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "pwsh"
    $psi.Arguments = '-NoProfile -File "{0}" {1}' -f $Engine, (($EngineArgs | ForEach-Object { '"' + $_ + '"' }) -join " ")
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    # Drain both streams CONCURRENTLY: reading stdout to EOF before touching
    # stderr deadlocks the child if the stderr pipe fills first (the child
    # blocks on its stderr write and never closes stdout). The 30-second
    # ceiling fails the test loudly instead of stalling CI forever.
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(30000)) {
        $p.Kill($true)
        throw "Invoke-Engine-StdinClosed: engine did not exit within 30 seconds (killed) - args: $($psi.Arguments)"
    }
    $out = $outTask.GetAwaiter().GetResult() + $errTask.GetAwaiter().GetResult()
    return [PSCustomObject]@{ Exit = $p.ExitCode; Out = $out }
}

# ----- Test 1: wildcard files expansion in .rms install --------------------
Write-Host "`n--- Test 1: wildcard files expansion (.rms install) ---"

$wc = Join-Path $TestNet "wild-card-demo-1.0.0.rms"
if (-not (Test-Path $wc)) { Write-Host "FATAL: $wc missing - run build-fixtures.ps1 first"; exit 2 }

Clean-Residue @("wild-card-demo")
$r = Invoke-Engine @("install", $wc, "-y")
Report ($r.Exit -eq 0) "wild-card-demo .rms install: exit 0" "exit $($r.Exit)"
Report (Test-Path (Join-Path $MetaDir "wild-card-demo.json")) "metadata registered"
Report (Test-Path (Join-Path $BinDir "wild-demo.bat")) "shim created (commandName wild-demo)"
Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\helper.ps1")) "wildcard entry lib/helper.ps1 extracted"
Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\wild.ps1")) "wildcard entry lib/wild.ps1 extracted"
Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\run.ps1")) "executable lib/run.ps1 extracted"
Clean-Residue @("wild-card-demo")

# ----- Test 2: wildcard files expansion in folder install ------------------
Write-Host "`n--- Test 2: wildcard files expansion (folder install) ---"

$srcDir = Join-Path (Split-Path $TestNet -Parent) "sources\wild-card-demo"
if (-not (Test-Path $srcDir)) {
    Report-Skip "folder install" "source project not found at $srcDir (needs a full package_testnet checkout)"
} else {
    Clean-Residue @("wild-card-demo")
    $r = Invoke-Engine @("install", $srcDir, "-y")
    Report ($r.Exit -eq 0) "wild-card-demo folder install: exit 0" "exit $($r.Exit)"
    Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\helper.ps1")) "wildcard entry lib/helper.ps1 extracted"
    Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\wild.ps1")) "wildcard entry lib/wild.ps1 extracted"
    Report (Test-Path (Join-Path $TestRoot "wild-card-demo\lib\run.ps1")) "executable lib/run.ps1 extracted"
    Clean-Residue @("wild-card-demo")
}

# ----- Test 3: declined uninstall exits 2 and keeps registration ------------
Write-Host "`n--- Test 3: declined uninstall exits 2, registration kept ---"

$pkg = Join-Path $TestNet "signed-demo-1.0.0.rms"
if (-not (Test-Path $pkg)) { Write-Host "FATAL: $pkg missing - run build-fixtures.ps1 first"; exit 2 }

Clean-Residue @("signed-demo")
$r = Invoke-Engine @("install", $pkg, "-y")
Report ($r.Exit -eq 0) "signed-demo installed for decline test" "exit $($r.Exit)"
# Force portable mode so the ADVICE prompt is on the decline path: the prompt
# only fires when the engine is not installed in the engine root. With the
# null guard (548e889) a closed stdin must decline cleanly - no crash record.
$engineDir = Join-Path $TestRoot "rmspkg"
$engineBin = Join-Path $BinDir "rmspkg.bat"
if (Test-Path $engineDir) { Remove-Item $engineDir -Recurse -Force -ErrorAction SilentlyContinue }
if (Test-Path $engineBin) { Remove-Item $engineBin -Force -ErrorAction SilentlyContinue }
$r = Invoke-Engine-StdinClosed @("uninstall", "signed-demo")
Report ($r.Exit -eq 2) "declined uninstall: exit 2" "exit $($r.Exit)"
Report (-not ($r.Out -match "null-valued expression")) "decline: no null-method crash record" "closed-stdin run still emits a null-method error"
Report (Test-Path (Join-Path $MetaDir "signed-demo.json")) "decline: metadata kept"
Report (Test-Path (Join-Path $BinDir "signed-demo.bat")) "decline: shim kept"
# Clean up the installed package.
$null = Invoke-Engine @("uninstall", "signed-demo", "-y")
Clean-Residue @("signed-demo")

# ----- Test 4: upgrade forced failure restores previous version -------------
Write-Host "`n--- Test 4: upgrade forced failure restores previous version ---"
Report-Skip "upgrade restore" "upgrade/restore is manager-orchestrated; engine-level coverage needs a manager harness plus a failing-upgrade fixture pair (recorded follow-up)"

# ----- Summary ---------------------------------------------------------------
Write-Host "`n=============================================="
Write-Host " RESULT: $script:Pass passed, $script:Fail failed, $script:Skip skipped"
Write-Host "=============================================="
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }