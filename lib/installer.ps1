using namespace System.IO.Compression

# ---------------------------------------------
# PACKAGE INSTALLATION (Atomic)
# Extracts and registers an .rms package or project folder.
# HOW IT WORKS:
# 1. Check dependencies via Check-RomsDependencies.
# 2. Create app directory under $global:ROMs_ROOT.
# 3. Extract files from ZIP (if .rms) or copy from source directory.
# 4. Run preInstall hook before any file writes.
# 5. Extract/copy package files.
# 6. Create shims for each command in package config.
# 7. Apply environment variables if defined.
# 8. Run postInstall hook after all files in place.
# 9. Create metadata JSON in $global:ROMs_METADATA.
# ---------------------------------------------
function Invoke-Installation {
    param($packageConfig, $isRmsPackage, $packagePath, $sourceDir, [switch]$noShim)

    $rollbackNeeded = $false
    $createdDir = $false
    $upgradeBackupDir = $null
    $upgradeBackupMeta = $null
    # commandName names the shim file (bin\<commandName>.bat), so it must be a plain token.
    # Get-SafeName cannot take an empty value (its parameter is Mandatory), so for a missing or
    # empty commandName it fails during parameter binding, before it can log anything. Say what is
    # wrong first, then let Get-SafeName check the characters.
    if ([string]::IsNullOrEmpty($packageConfig.commandName)) {
        Write-Log "Package manifest has no 'commandName'. rmspkg needs it to name the command for '$($packageConfig.name)'." "ERROR"
        throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
    }
    $commandName = Get-SafeName $packageConfig.commandName

    # Robustness: Force absolute, name-based installation paths (Enforce Standard)
    # Containment: validate the name is a plain token, then join to the root and
    # verify the resolved directory stays inside $global:ROMs_ROOT (no ".." escape).
    $appDir = Assert-PathWithinRoot -Path (Join-Path $global:ROMs_ROOT (Get-SafeName $packageConfig.name)) -Root $global:ROMs_ROOT
    $metaPath = Join-Path $global:ROMs_METADATA "$($packageConfig.name).json"

    try {
        Check-RomsDependencies $packageConfig.dependencies

        # 1. Surgical Hook Extraction (Pre-Check)
        if (-not (Test-Path $appDir)) {
            Write-Log "Tracing directory initialization: $appDir" "TRACE"
            New-Item -ItemType Directory -Path $appDir -Force | Out-Null
            $createdDir = $true
            $rollbackNeeded = $true
            Write-Log "Created directory: $appDir" "DEBUG"
        } else {
            # Upgrade over an existing install. Back up the old directory and
            # its metadata before touching either, so a failure partway
            # through restores the old working version instead of leaving a
            # half-old, half-new mess with nothing cleaned up.
            $upgradeBackupDir = "$appDir.rollback-bak"
            if (Test-Path $upgradeBackupDir) { Remove-Item $upgradeBackupDir -Recurse -Force }
            Write-Log "Upgrade detected. Backing up existing install before overwrite." "DEBUG"
            try {
                Copy-Item -Path $appDir -Destination $upgradeBackupDir -Recurse -Force -ErrorAction Stop
                if (Test-Path $metaPath) {
                    $upgradeBackupMeta = "$metaPath.rollback-bak"
                    Copy-Item -Path $metaPath -Destination $upgradeBackupMeta -Force -ErrorAction Stop
                }
            } catch {
                # The backup is incomplete: drop it and stop BEFORE anything is overwritten.
                # $rollbackNeeded is still $false here, so the catch block below leaves the old install alone.
                Write-Log "Could not back up the existing install ($_). Upgrade aborted; the old version is untouched." "ERROR"
                Remove-Item $upgradeBackupDir -Recurse -Force -ErrorAction SilentlyContinue
                if ($upgradeBackupMeta) { Remove-Item $upgradeBackupMeta -Force -ErrorAction SilentlyContinue }
                throw $_
            }
            $rollbackNeeded = $true
        }

        if ($isRmsPackage) {
            Write-Log "Tracing hook discovery in ZIP..." "TRACE"
            $zip = [System.IO.Compression.ZipFile]::OpenRead($packagePath)
            try {
                $preRel = Get-RomsHookPath -PackageConfig $packageConfig -AppDir $appDir -HookType "preInstall"
                # Normalize BOTH sides to forward-slash for ZIP lookup. Previously only
                # $preRel was normalized (to backslash) and compared raw against the zip
                # entry's own FullName -- that only ever matched because the builder's
                # current entry-naming happens to also produce backslash, an unexamined
                # side effect of building names from a Windows path, not a documented
                # contract. The ZIP spec itself calls for forward-slash entry names, so
                # normalizing both sides to "/" here is correct regardless of what either
                # side does.
                $preRelNormalized = $preRel.Replace("\", "/")
                $e = $zip.Entries | Where-Object { $_.FullName.Replace("\", "/") -eq $preRelNormalized }
                if ($e) {
                    Write-Log "Tracing preInstall hook extraction: $preRel" "TRACE"
                    $d = Get-SafeRelativePath -Relative $preRel -Root $appDir
                    $p = Split-Path $d
                    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
                    try {
                        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $d, $true)
                    } catch {
                        Write-Log "Extraction failed for hook $preRel : $_" "ERROR"
                        throw [System.Security.SecurityException]::new("containment")
                    }
                    Write-Log "Pre-extracted hook: $preRel" "DEBUG"
                }
            } finally { if ($null -ne $zip) { $zip.Dispose() } }
        }

        # 2. Pre-Install Hook
        $preRel = Get-RomsHookPath -PackageConfig $packageConfig -AppDir $appDir -HookType "preInstall"
        $preAbs = Get-SafeRelativePath -Relative $preRel -Root $appDir
        if (Test-Path $preAbs) {
            Write-Log "Tracing hook execution: $preRel" "TRACE"
            $res = Invoke-RomsHook -Path $preAbs -ContextName "preInstall"
            if ($res -and $res -ne 0) {
                Write-Log "Pre-install hook failed with exit code $res." "ERROR"
                throw [System.Security.SecurityException]::new("containment")
            }
        }

        if ($isRmsPackage) {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($packagePath)
            try {
                # Required files (manifest "files" array + the manifest itself) are tracked
                # separately from hook files so a missing hook (optional) and a missing
                # required file (a corrupt/mis-built package) can be told apart below.
                $requiredFiles = @($packageConfig.files) + @("roms_package.json")
                $allHookTypes = @("preInstall", "postInstall", "preUninstall", "postUninstall")
                $hookFiles = @()
                foreach ($ht in $allHookTypes) {
                    $hookFiles += Get-RomsHookPath -PackageConfig $packageConfig -AppDir $appDir -HookType $ht
                }
                $pack = @($requiredFiles) + @($hookFiles) | Select-Object -Unique

                foreach ($f in $pack) {
                    # Normalize BOTH sides to forward-slash for ZIP lookup -- see the
                    # preInstall-hook block above for why backslash-only never matched
                    # on anything but the current, accidental builder pairing.
                    $fNormalized = $f.Replace("\", "/")
                    if ($fNormalized.Contains("*") -or $fNormalized.Contains("?")) {
                        # Wildcard entry. The builder accepts these and expands them with
                        # Get-ChildItem when it builds the package, but the manifest inside
                        # the package keeps the pattern. Same number of "/" parts as the
                        # pattern means "*" can never reach into a sub-folder. Directory
                        # entries (empty Name) are never matched.
                        $partCount = $fNormalized.Split("/").Count
                        $hits = @($zip.Entries | Where-Object {
                            $n = $_.FullName.Replace("\", "/")
                            $_.Name -and ($n.Split("/").Count -eq $partCount) -and ($n -like $fNormalized)
                        })
                    } else {
                        $hits = @($zip.Entries | Where-Object { $_.FullName.Replace("\", "/") -eq $fNormalized })
                    }

                    foreach ($e in $hits) {
                        $entryRel = $e.FullName.Replace("\", "/")
                        Write-Log "Tracing extraction: $entryRel" "TRACE"
                        # Containment: resolve the entry's own relative path under $appDir
                        # and reject any that escape it (.., drive, UNC, ADS).
                        $d = Get-SafeRelativePath -Relative $entryRel -Root $appDir
                        $p = Split-Path $d
                        if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
                        try {
                            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $d, $true)
                        } catch {
                            Write-Log "Extraction failed for $entryRel : $_" "ERROR"
                            throw [System.Security.SecurityException]::new("containment")
                        }
                        Write-Log "Extracted: $entryRel" "DEBUG"
                    }

                    if ($hits.Count -eq 0 -and $requiredFiles -contains $f) {
                        # A manifest-declared required file (or wildcard) matched nothing in
                        # the archive -- the package is corrupt or was built wrong. Hook files
                        # stay silently skippable (an absent hook just means the package
                        # doesn't define one).
                        Write-Log "Required file '$f' declared in manifest but not found in package archive." "ERROR"
                        throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
                    }
                }
            } finally { if ($null -ne $zip) { $zip.Dispose() } }
        } else {
            # A "files" entry may hold a wildcard (the builder accepts them and expands them when it
            # builds the package). Copy-Item cannot do that here: with a wildcard in the destination it
            # wrote ONE file literally named like the pattern (for example "*.ps1"). Expand the entries
            # first, with the same rule the .rms branch uses: same number of "/" parts, so "*" never
            # reaches into a sub-folder. A wildcard that matches nothing is refused, like in the .rms branch.
            $sourceFull = (Resolve-Path -LiteralPath $sourceDir).ProviderPath.TrimEnd("\", "/")
            $sourceFiles = $null
            $folderFiles = [System.Collections.Generic.List[string]]::new()
            foreach ($entry in (@($packageConfig.files) + @("roms_package.json"))) {
                $entryNormalized = $entry.Replace("\", "/")
                if ($entryNormalized.Contains("*") -or $entryNormalized.Contains("?")) {
                    if ($null -eq $sourceFiles) {
                        $sourceFiles = @(Get-ChildItem -LiteralPath $sourceDir -Recurse -File -Force | ForEach-Object {
                            $_.FullName.Substring($sourceFull.Length).TrimStart("\", "/").Replace("\", "/")
                        })
                    }
                    $partCount = $entryNormalized.Split("/").Count
                    $found = @($sourceFiles | Where-Object { ($_.Split("/").Count -eq $partCount) -and ($_ -like $entryNormalized) })
                    if ($found.Count -eq 0) {
                        Write-Log "Required file '$entry' declared in manifest but not found in package folder." "ERROR"
                        throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
                    }
                    foreach ($name in $found) { $folderFiles.Add($name) }
                } else {
                    $folderFiles.Add($entry)
                }
            }
            foreach ($f in $folderFiles) {
                # Containment: resolve both source and destination under their
                # respective roots, rejecting traversal/absolute escapes.
                $s = Get-SafeRelativePath -Relative $f -Root $sourceDir; $d = Get-SafeRelativePath -Relative $f -Root $appDir
                if ($s -ne $d) {
                    $destParent = Split-Path $d
                    if (-not (Test-Path $destParent)) { New-Item -ItemType Directory -Path $destParent -Force | Out-Null }

                    Write-Log "Tracing copy: $f" "TRACE"
                    # Copy each file by its literal path, so names with [ or ] are copied correctly
                    # (Copy-Item reads those as a wildcard range without -LiteralPath).
                    Copy-Item -LiteralPath $s -Destination $d -Force -ErrorAction Stop
                    Write-Log "Copied: $f" "DEBUG"
                }
            }
        }

        # Create Shim (Force absolute path resolution for executable)
        $exec = $packageConfig.executable
        if ($exec -and -not [System.IO.Path]::IsPathRooted($exec)) {
            $exec = [System.IO.Path]::GetFullPath((Join-Path $appDir $exec))
        }

        if (-not $exec) { 
            $exec = [System.IO.Path]::GetFullPath((Join-Path $appDir "$commandName.bat"))
            if (-not (Test-Path $exec)) { 
                $exec = [System.IO.Path]::GetFullPath((Join-Path $appDir "$commandName.ps1")) 
            } 
        }
        if (-not $noShim) { Create-Shim $commandName $exec }

        # Register metadata
        $final = $packageConfig
        # Ensure absolute path is persisted
        $final.executable = $exec
        
        # Audit Trail (Persist hash if provided by manager)
        if ($env:ROMS_STAGED_HASH) {
            $final | Add-Member -MemberType NoteProperty -Name "sha256" -Value $env:ROMS_STAGED_HASH -Force
        }

        if ($global:globalArtifacts.Count -gt 0) { 
            $final | Add-Member -MemberType NoteProperty -Name "artifacts" -Value $global:globalArtifacts -Force 
        }

        # Apply Environment Variables
        if ($packageConfig.environment_variables) {
            Invoke-RomsEnvironmentSet -Variables $packageConfig.environment_variables
        }

        # Re-sync artifacts if they were modified by Invoke-RomsEnvironmentSet
        if ($null -eq $final.artifacts) {
            $final | Add-Member -MemberType NoteProperty -Name "artifacts" -Value $global:globalArtifacts -Force
        } else {
            $final.artifacts = $global:globalArtifacts
        }

        try {
            $final | ConvertTo-Json -Depth 10 | Out-File (Join-Path $global:ROMs_METADATA "$($packageConfig.name).json") -Encoding utf8
        } catch {
            Write-Log "Failed to write metadata for $($packageConfig.name): $_" "ERROR"
            throw [System.Security.SecurityException]::new("containment")
        }
        if (-not $noShim) { Write-Log "Registered with $($global:globalArtifacts.Count) artifacts." "DEBUG" }

        # 2. Post-Install Hook
        $postRel = Get-RomsHookPath -PackageConfig $packageConfig -AppDir $appDir -HookType "postInstall"
        # Containment: same guard as every other hook type (pre-install above, both
        # uninstall hooks in uninstaller.ps1). Without this, Invoke-RomsHook's own
        # Assert-PathWithinRoot only confines the path to $global:ROMs_ROOT, which
        # still lets a malformed/malicious postInstall path reach OTHER installed
        # packages' directories or the shared bin/metadata/logs folders - not the
        # whole filesystem, but still a break of per-package isolation.
        $postAbs = Get-SafeRelativePath -Relative $postRel -Root $appDir
        if (Test-Path $postAbs) {
            Write-Log "Tracing hook execution: $postRel" "TRACE"
            $res = Invoke-RomsHook -Path $postAbs -ContextName "postInstall"
            if ($res -and $res -ne 0) {
                Write-Log "Post-install hook failed with exit code $res." "ERROR"
                throw [System.Security.SecurityException]::new("containment")
            }
        }

        $rollbackNeeded = $false
        if ($upgradeBackupDir -and (Test-Path $upgradeBackupDir)) { Remove-Item $upgradeBackupDir -Recurse -Force }
        if ($upgradeBackupMeta -and (Test-Path $upgradeBackupMeta)) { Remove-Item $upgradeBackupMeta -Force }
        return $appDir # Return the installation directory
    } catch {
        # Only re-log errors that were not already logged upstream. Sentinels
        # thrown by safety.ps1 / hook guards carry the message "containment"
        # and were already emitted via Write-Log at their source, so we skip
        # re-logging them here to avoid a duplicate error line.
        if ($_.Exception.Message -ne "containment") {
            Write-Log "CRITICAL ERROR: $_" "ERROR"
        }
        if ($rollbackNeeded) {
            if ($upgradeBackupDir) {
                # Restore, don't purge -- purging here would delete a shim that is
                # actually valid again once the previous version is back in place.
                Write-Log "Rolling back upgrade: restoring previous version of $appDir" "WARN"
                # Rename the failed version aside instead of deleting it first, so a locked file cannot
                # leave a half-deleted folder in the way. Delete it only after the restore worked.
                $failedDir = "$appDir.failed-upgrade"
                try {
                    if (Test-Path $failedDir) { Remove-Item $failedDir -Recurse -Force -ErrorAction Stop }
                    if (Test-Path $appDir) { Rename-Item -Path $appDir -NewName (Split-Path $failedDir -Leaf) -ErrorAction Stop }
                    Move-Item -Path $upgradeBackupDir -Destination $appDir -ErrorAction Stop
                    if ($upgradeBackupMeta) { Move-Item -Path $upgradeBackupMeta -Destination $metaPath -Force -ErrorAction Stop }
                    Remove-Item $failedDir -Recurse -Force -ErrorAction SilentlyContinue
                } catch {
                    # A failed restore must not mask the original install error that is re-thrown below.
                    Write-Log "Restore FAILED ($_). Previous version: '$upgradeBackupDir' if that folder still exists, otherwise it was already moved back to '$appDir'. Metadata backup: '$upgradeBackupMeta'. Failed new version: '$failedDir' or '$appDir'." "ERROR"
                }
            } else {
                if ($createdDir) {
                    Write-Log "Rolling back: Deleting $appDir" "WARN"
                    Remove-Item $appDir -Recurse -Force
                }
                if (Test-Path $metaPath) {
                    Write-Log "Rolling back: Deleting metadata $metaPath" "WARN"
                    Remove-Item $metaPath -Force
                }
            # B7+B8: environment variables (step 7) and the command shim
            # (step 6) are applied BEFORE the post-install hook runs, but
            # their artifact entries only reach the metadata file on
            # success. Without this purge, a hook failure rolls back the
            # app directory and metadata yet leaves the variables orphaned
            # in the registry and the shim dangling in ROMs_BIN — no later
            # uninstall can find either, because the artifact record is
            # gone. Walk the in-memory artifact list: "env:<KEY>" markers
            # go through scope-neutral removal (Machine then User) exactly
            # like the uninstall path; raw-path entries (shims) are deleted
            # if still present. Only the engine itself appends raw paths to
            # this list (Create-Shim, under ROMs_BIN from a name already
            # validated by Get-SafeName), so they are trusted values.
            # Each purge is isolated in its own try/catch so a failed
            # cleanup can never mask the original install error we re-throw.
            foreach ($art in @($global:globalArtifacts)) {
                try {
                    if ($art.StartsWith("env:")) {
                        Invoke-RomsEnvironmentRemove -Key $art.Substring(4)
                    } elseif (Test-Path $art -PathType Leaf) {
                        Remove-Item $art -Force
                        Write-Log "Rollback removed artifact: $art" "INFO"
                    }
                } catch {
                    Write-Log "Rollback could not purge artifact: $art" "WARN"
                }
            }
            }
        }
        throw $_
    }
}

# ---------------------------------------------
# EXECUTABLE DISCOVERY
# Scans the extracted package directory for executable files to create shims for.
# HOW IT WORKS:
# 1. Define recognized executable extensions (.exe, .bat, .cmd, .ps1).
# 2. Recursively scan appDir for files with these extensions.
# 3. Exclude files in "hooks" and "tools" subdirectories.
# 4. Return array of executable paths, or null if none found.
# This auto-discovers executables if not explicitly defined in package config.
# ---------------------------------------------
function Find-PackageExecutables {
    param(
        [string]$AppDirectory
    )

    $executables = @()
    $executableExtensions = @(".exe", ".cmd", ".ps1", ".bat")
    $excludedFileNames = @("rms_install.ps1", "rms_uninstall.ps1")

    Get-ChildItem -Path $AppDirectory -File -Recurse | ForEach-Object {
        $file = $_
        if ($executableExtensions -contains $file.Extension.ToLower()) {
            # Exclude specific internal scripts
            if ($excludedFileNames -notcontains $file.Name.ToLower()) {
                $executables += $file.FullName
            }
        }
    }
    return $executables
}
