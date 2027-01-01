# bootstrap.ps1 - Standalone Engine Self-Registration logic

# ---------------------------------------------
# SELF-HEALING BOOTSTRAP (Handshake Logic)
# ---------------------------------------------
# ---------------------------------------------
# SELF-INSTALLATION AND REGISTRATION
# Copies the standalone engine to the system root and creates global shims.
# HOW IT WORKS:
# 1. If finalInstallEngine or running from non-system root, install to $global:ROMs_ENGINE_DIR.
# 2. Copy main script (rmspkg.ps1), entire lib/ folder, and roms_package.json.
# 3. Create shim script (rmspkg.bat) in $global:ROMs_BIN.
# 4. Register engine metadata in $global:ROMs_METADATA/rmspkg.json.
# Called during bootstrap command and on first install.
# ---------------------------------------------
function Invoke-SelfBootstrap {
    param([bool]$finalInstallEngine, [string]$scriptRoot)
    
    if ($finalInstallEngine -or ($scriptRoot -eq $global:ROMs_ENGINE_DIR)) {
        if (-not (Test-Path $global:ROMs_ENGINE_DIR)) { New-Item -ItemType Directory -Path $global:ROMs_ENGINE_DIR -Force | Out-Null }
        
        if ($scriptRoot -ne $global:ROMs_ENGINE_DIR) {
            Write-Log "Installing rmspkg engine to system root..." "INFO"
            # Copy main script and entire lib folder
            Write-Log "Tracing bootstrap copy: rmspkg.ps1" "TRACE"
            Copy-Item (Join-Path $scriptRoot "rmspkg.ps1") (Join-Path $global:ROMs_ENGINE_DIR "rmspkg.ps1") -Force
            
            # Iterative library copy for Total Visibility
            $libSrc = Join-Path $scriptRoot "lib"
            if (Test-Path $libSrc) {
                Get-ChildItem -Path $libSrc -File | ForEach-Object {
                    $src = $_.FullName
                    $safeName = Get-SafeName $_.Name
                    $dest = Join-Path $global:ROMs_ENGINE_DIR "lib/$safeName"
                    $destParent = Split-Path $dest
                    if (-not (Test-Path $destParent)) { New-Item -ItemType Directory -Path $destParent -Force | Out-Null }

                    Write-Log "Tracing bootstrap library copy: lib/$safeName" "TRACE"
                    Copy-Item $src $dest -Force
                }
            }
            
            $engineManifest = Join-Path $scriptRoot "roms_package.json"
            if (Test-Path $engineManifest) { 
                Write-Log "Tracing bootstrap manifest copy: roms_package.json" "TRACE"
                Copy-Item $engineManifest (Join-Path $global:ROMs_ENGINE_DIR "roms_package.json") -Force 
            }
        }

        if ($finalInstallEngine -or -not (Test-Path $global:ROMs_ENGINE_BIN)) {
            if (-not (Test-Path $global:ROMs_ENGINE_BIN)) { 
                Write-Log "Tracing shim creation: rmspkg" "TRACE"
                Create-Shim "rmspkg" (Join-Path $global:ROMs_ENGINE_DIR "rmspkg.ps1") 
            }
            
            $localManifest = Join-Path $global:ROMs_ENGINE_DIR "roms_package.json"
            if (Test-Path $localManifest) {
                try {
                    $eConfig = Get-Content $localManifest -Raw | ConvertFrom-Json
                } catch {
                    Write-Log "Corrupted engine manifest at '$localManifest': $_" "ERROR"
                    throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
                }
                Write-Log "Raw Engine Config before registration: $($eConfig | ConvertTo-Json -Compress)" "RAW"
                $eConfig | Add-Member -MemberType NoteProperty -Name "artifacts" -Value @($global:ROMs_ENGINE_BIN) -Force
                $eConfig | ConvertTo-Json -Depth 10 | Out-File (Join-Path $global:ROMs_METADATA "rmspkg.json") -Encoding utf8

                # TRUTH SIGNATURE (For Verification)
                Write-Log "Modular Engine Handshake active." "SUCCESS"
                Write-Log "Tracing registry update: rmspkg.json" "TRACE"
                Write-Log "Engine registered in metadata database" "DEBUG"

                # Mirror the same handshake.json an orchestrated "install" writes,
                # so a caller that triggered this self-bootstrap (e.g. roms detecting a
                # missing/outdated engine) has the same file to read regardless of which
                # path registered the engine. A missing priority is read as 100 by the
                # manager, same as the main-install handshake.
                if (-not (Test-Path $global:ROMs_TEMP)) { New-Item -ItemType Directory -Path $global:ROMs_TEMP -Force | Out-Null }
                $bootstrapReport = [PSCustomObject]@{
                    packageId         = if ($eConfig.version) { "$($eConfig.name)-$($eConfig.version)" } else { $eConfig.name }
                    commandName       = $eConfig.commandName
                    primaryExecutable = Join-Path $global:ROMs_ENGINE_DIR "rmspkg.ps1"
                    executables       = @($global:ROMs_ENGINE_BIN)
                    priority          = $eConfig.priority
                }
                $bootstrapReport | ConvertTo-Json -Depth 10 -Compress | Out-File -FilePath (Join-Path $global:ROMs_TEMP "handshake.json") -Encoding utf8 -Force
            }
            $global:globalArtifacts = @() # Reset for app
        }
    }
}
