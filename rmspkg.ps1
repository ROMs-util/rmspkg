# rmspkg.ps1 - The ROMs-util Standalone Engine
# Usage: rmspkg <command> [inputPath] [flags]

# ---------------------------------------------
# ARGUMENT PARSING
# ---------------------------------------------
# Separates global flags (options) from positional data (command/path).
# Uses StartsWith("-") to identify flags, rest is command/input.
#
$flags = @($args | Where-Object { $_ -is [string] -and $_.StartsWith("-") })
[array]$data = @($args | Where-Object { -not ($_ -is [string] -and $_.StartsWith("-")) })

# Command-Based Actions: Plain words (Design Standard)
$command   = $data[0]
$inputPath = $data[1]

# Global Flag Pattern (Design Standard: $args -contains)
$global:AutoConfirm = ($flags -contains "-y") -or ($flags -contains "--yes")
$global:NoShim      = ($flags -contains "--no-shim")
$global:Roms_MirrorLogs = ($flags -contains "--mirror")
$global:SkipAdvice  = ($flags -contains "-skipAdvice")

# Multi-Level Verbosity Parsing
$global:VerboseLevel = 0
if ($flags -contains "-vvv") { $global:VerboseLevel = 3 }
elseif ($flags -contains "-vv") { $global:VerboseLevel = 2 }
elseif ($flags -contains "-v" -or $flags -contains "--verbose") { $global:VerboseLevel = 1 }

# Legacy flag compatibility
# $global:Verbose removed here - set but never read anywhere in
# rmspkg, roms, or rms-builder (grepped all three repos, including tests and hooks).
# $global:VerboseLevel (set just above) is the real, actively-used verbosity value --
# use that instead.
# If an external hook script outside this ecosystem reads this boolean instead of
# VerboseLevel, deleting this will break it -- not possible to check from inside
# these repos. Same residual caveat as roms and rms-builder.

# Bootstrap Detection (The Handshake)
$global:IsBootstrap = ($command -eq "bootstrap")

# ---------------------------------------------
# LOAD MODULES (Loading Sequence)
# ---------------------------------------------
$libPath = Join-Path $PSScriptRoot "lib"
if (-not (Test-Path $libPath)) {
    # Written as Write-Error, not Write-Log, because Write-Log is defined in
    # lib/core.ps1 which has not been dot-sourced yet at this point in the load
    # sequence (see line 45). Write-Log would be undefined here, so the raw
    # error stream is the only channel available this early in bootstrap.
    Write-Error "[FATAL] Library folder not found at $libPath"
    exit 1
}

# 1. Foundations
. (Join-Path $libPath "safety.ps1")
. (Join-Path $libPath "core.ps1")
. (Join-Path $libPath "help.ps1")
. (Join-Path $libPath "environment.ps1")
. (Join-Path $libPath "bootstrap.ps1")  # Self-Registration Logic

# 2. Logic
. (Join-Path $libPath "hooks.ps1")
. (Join-Path $libPath "installer.ps1")
. (Join-Path $libPath "uninstaller.ps1")

# ---------------------------------------------
# COMMAND ROUTING
# ---------------------------------------------
# Default to help if nothing provided or help requested
if (-not $global:IsBootstrap -and (-not $command -or $command -in @("help", "h", "?"))) {
    $invokedAs = if ($PSScriptRoot -notlike "*C:\roms*") { ".\rmspkg.bat" } else { "rmspkg" }
    Show-Help -invokedAs $invokedAs
    exit 0
}

# ---------------------------------------------
# IDENTITY DISCOVERY (The Brain)
# ---------------------------------------------
if ($args) { Write-Log "Raw Args: $($args -join ' ')" "RAW" }
if ($inputPath) { Write-Log "Input Path: $inputPath" "RAW" }
$packageConfig = $null
$isRmsPackage  = $false
$resolvedPath  = $null

# SPECIAL CASE: Bootstrap handles its own identity
if ($global:IsBootstrap) {
    $localJson = Join-Path $PSScriptRoot "roms_package.json"
    if (Test-Path $localJson) {
        try {
            $packageConfig = Get-Content $localJson -Raw | ConvertFrom-Json
        } catch {
            Write-Log "Corrupted roms_package.json at '$localJson': $_" "ERROR"
            throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
        }
    }
}
else {
    if ($inputPath) {
        # 1. Check if it's a direct file path
        if (Test-Path $inputPath -PathType Leaf) {
            $resolvedPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Get-Location).Path, $inputPath))
            
            if ($resolvedPath.EndsWith(".rms", [System.StringComparison]::OrdinalIgnoreCase)) {
                $isRmsPackage = $true
                # Peek inside ZIP for manifest using native .NET
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                try {
                    $zip = [System.IO.Compression.ZipFile]::OpenRead($resolvedPath)
                    $entry = $zip.Entries | Where-Object { $_.FullName -eq "roms_package.json" }
                    if ($entry) {
                        $temp = Join-Path $env:TEMP "rmspkg_peek_$([guid]::NewGuid().ToString()).json"
                        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $temp)
                        try {
                            $rawJson = Get-Content $temp -Raw
                            Write-Log "Raw Manifest Dump: $rawJson" "RAW"
                            $packageConfig = $rawJson | ConvertFrom-Json
                        } finally {
                            Remove-Item $temp -ErrorAction SilentlyContinue
                        }
                    }
                    $zip.Dispose()
                } catch {
                    Write-Log "Failed to read manifest from inside '$resolvedPath': $_" "WARN"
                    if ($zip) { $zip.Dispose() }
                }
            } elseif ($resolvedPath.EndsWith(".json", [System.StringComparison]::OrdinalIgnoreCase)) {
                try {
                    $packageConfig = Get-Content $resolvedPath -Raw | ConvertFrom-Json
                } catch {
                    Write-Log "Corrupted package manifest at '$resolvedPath': $_" "ERROR"
                    throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
                }
            }
        } 
        # 2. Check if it's a directory
        elseif (Test-Path $inputPath -PathType Container) {
            $resolvedPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Get-Location).Path, $inputPath))
            $localJson = Join-Path $resolvedPath "roms_package.json"
            if (Test-Path $localJson) {
                try {
                    $packageConfig = Get-Content $localJson -Raw | ConvertFrom-Json
                } catch {
                    Write-Log "Corrupted roms_package.json at '$localJson': $_" "ERROR"
                    throw [System.Security.SecurityException]::new($global:ROMS_REASON_CONTAINMENT)
                }
            }
        }
        # 3. Assume it's an App Name (Registry Lookup)
        else {
            $metaJson = Join-Path $global:ROMs_METADATA "$inputPath.json"
            if (Test-Path $metaJson) {
                try {
                    $packageConfig = Get-Content $metaJson -Raw | ConvertFrom-Json
                } catch {
                    Write-Log "Corrupted metadata for '$inputPath': $_" "ERROR"
                    throw [System.Security.SecurityException]::new("containment")
                }
            }
        }
    } elseif ($command -eq "uninstall") {
        # Naked uninstall, check current directory
        $localJson = Join-Path (Get-Location).Path "roms_package.json"
        if (Test-Path $localJson) { $packageConfig = Get-Content $localJson -Raw | ConvertFrom-Json }
    }
}

if (-not $packageConfig) {
    Write-Log "Could not identify package or application from input: '$inputPath'" "ERROR"
    exit 1
}

$commandName = $packageConfig.commandName

# ---------------------------------------------
# ADVICE (UX)
# ---------------------------------------------
$finalInstallEngine = $global:IsBootstrap
# NOTE: a "-not $global:IsQuiet" term was removed here.
# $global:IsQuiet was never set anywhere in this codebase -- it only ever
# existed as this one dead reference -- so the term was always true and
# changed nothing. There is no quiet/silent flag today that suppresses this
# advice prompt; -y/--yes ($global:AutoConfirm) is the only existing way to
# skip it. A real quiet mode is a new flag to design and parse in the
# argument-parsing block above -- it is not this name coming back.
# UPDATE: -skipAdvice is now parsed (see the flag block above) and gates this
# prompt alongside -y -- the flag AGENTS.md documents is real as of this fix.
if (-not $global:AutoConfirm -and -not $global:SkipAdvice -and -not (Test-Path $global:ROMs_ENGINE_DIR) -and -not (Test-Path $global:ROMs_ENGINE_BIN) -and ($PSScriptRoot -ne $global:ROMs_ENGINE_DIR)) {
    Write-Host "`nADVICE: rmspkg is running in portable mode." -ForegroundColor Yellow
    Write-Host "Would you like to install it permanently to $global:ROMs_ENGINE_DIR?"
    Write-Host "This will also register 'rmspkg' as a global command."
    $choice = Read-Host "Install rmspkg globally? (y/n)"
    # Read-Host returns $null when stdin is closed (CI, piped automation).
    # Without the null check the .Trim() below crashes on it - the same
    # defect class fixed for the uninstaller confirmation. Treat $null and
    # any non-y answer identically: decline, no crash.
    if ($choice -and $choice.Trim().ToLower() -eq "y") { $finalInstallEngine = $true }
}


# ---------------------------------------------
# EXECUTION
# ---------------------------------------------
# Initialize System Folders
@($global:ROMs_ROOT, $global:ROMs_METADATA, $global:ROMs_LOGS, $global:ROMs_BIN, $global:ROMs_TEMP) | ForEach-Object { if (-not (Test-Path $_)) { New-Item -ItemType Directory -Path $_ | Out-Null; if ($_ -eq $global:ROMs_METADATA) { (Get-Item $_).Attributes = "Hidden" } } }

# Environment Setup
Update-EnvironmentPath
Invoke-SelfBootstrap -finalInstallEngine $finalInstallEngine -scriptRoot $PSScriptRoot

# Action Routing
switch ($command) {
    "uninstall" {
        # B1 guard: the log file name must pass Get-SafeName BEFORE composition.
        # A manifest name is attacker-controlled text; joining it raw lets a
        # traversal value ("..\x") plant a log file OUTSIDE C:\roms\logs before
        # any deeper guard runs. Rejection aborts via the message-less
        # "containment" sentinel (Log-Only Error Abort).
        if (-not (Test-Path $global:ROMs_LOGS)) { New-Item -ItemType Directory -Path $global:ROMs_LOGS -Force | Out-Null }
        try {
            $script:logFile = Join-Path $global:ROMs_LOGS "$(Get-SafeName $packageConfig.name).log"
        } catch {
            Write-Log "Failed to compose log path for uninstall: $_" "ERROR"
            throw [System.Security.SecurityException]::new("containment")
        }
        Write-Log "Starting uninstallation for $commandName"
        Invoke-Uninstallation -packageConfig $packageConfig
        # MIRROR PIPE: When stdout is redirected, route banner through Console.Error
        # so it remains visible in the current terminal (same standard as core.ps1).
        if ($global:Roms_MirrorLogs) {
            [Console]::Error.WriteLine("$([char]27)[90m`n-----------------------------------------------------$([char]27)[0m")
            [Console]::Error.WriteLine("$([char]27)[32m[SUCCESS] $commandName uninstalled.$([char]27)[0m")
            [Console]::Error.WriteLine("$([char]27)[90m-----------------------------------------------------`n$([char]27)[0m")
        } else {
            Write-Host "`n-----------------------------------------------------" -ForegroundColor Gray
            Write-Host "[SUCCESS] $commandName uninstalled." -ForegroundColor Green
            Write-Host "-----------------------------------------------------`n" -ForegroundColor Gray
        }
        exit 0
    }
    "bootstrap" {
        # Bootstrap logic is handled in Invoke-SelfBootstrap above
        exit 0
    }
    "install" {
        Write-Log "Starting installation for $commandName"
        if (-not (Test-Path $global:ROMs_LOGS)) { New-Item -ItemType Directory -Path $global:ROMs_LOGS -Force | Out-Null }
        try {
            # B1 guard: validate the manifest name via Get-SafeName before the
            # per-package log file is ever composed. A manifest name is
            # attacker-controlled text; joining it raw lets a traversal value
            # ("..\x") plant a log OUTSIDE C:\roms\logs. Inside the try, a
            # rejection throws the message-less "containment" sentinel, the
            # catch below logs one failure line, and $script:logFile stays
            # unset — so no file handle is ever opened under a bad name.
            $safeName = Get-SafeName $packageConfig.name
            $script:logFile = Join-Path $global:ROMs_LOGS "$safeName.log"
            # The source directory for a folder install is the folder the user gave -
            # NOT this script's own folder. The old value (Split-Path $PSCommandPath)
            # made folder installs copy the engine's own files: the manifest copied by
            # accident (the engine folder carries one too), everything else failed the
            # copy with a path inside the engine folder.
            $installedPath = Invoke-Installation -packageConfig $packageConfig -isRmsPackage $isRmsPackage -packagePath $resolvedPath -sourceDir $resolvedPath -noShim:$global:NoShim

            $packageId = if ($packageConfig.version) { "$($packageConfig.name)-$($packageConfig.version)" } else { $packageConfig.name }
            $foundExecutables = Find-PackageExecutables -AppDirectory $installedPath
            
            # Identify the primary executable
            $primaryExecutable = Join-Path $installedPath "$($packageConfig.commandName).bat"
            if (-not (Test-Path $primaryExecutable)) { $primaryExecutable = Join-Path $installedPath "$($packageConfig.commandName).exe" }
            if (-not (Test-Path $primaryExecutable)) { $primaryExecutable = Join-Path $installedPath "$($packageConfig.commandName).ps1" }
            if (-not (Test-Path $primaryExecutable) -and $foundExecutables.Count -gt 0) { $primaryExecutable = $foundExecutables[0] }

            $installationReport = [PSCustomObject]@{
                name = $packageConfig.name
                packageId = $packageId
                commandName = $packageConfig.commandName
                primaryExecutable = $primaryExecutable
                executables = $foundExecutables
                priority = $packageConfig.priority
            }
            $reportJson = $installationReport | ConvertTo-Json -Depth 10 -Compress
            Write-Log "Raw Installation Report: $reportJson" "RAW"
            # MIRROR PIPE: Raw JSON is also stdout; mirror it so handshake is visible in terminal.
            if ($global:Roms_MirrorLogs) {
                [Console]::Error.WriteLine($reportJson)
            } else {
                $reportJson # Still output for pipeline compatibility
            }
            
            # File Handshake
            $handshakeFile = Join-Path $global:ROMs_TEMP "handshake.json"
            $reportJson | Out-File -FilePath $handshakeFile -Encoding utf8 -Force

            # MIRROR PIPE: When stdout is redirected, route banner through Console.Error
            # so it remains visible in the current terminal (same standard as core.ps1).
            if ($global:Roms_MirrorLogs) {
                [Console]::Error.WriteLine("$([char]27)[90m`n-----------------------------------------------------$([char]27)[0m")
                [Console]::Error.WriteLine("$([char]27)[32m[SUCCESS] $commandName installed.$([char]27)[0m")
                [Console]::Error.WriteLine("$([char]27)[37m          Log: $script:logFile$([char]27)[0m")
                [Console]::Error.WriteLine("$([char]27)[90m-----------------------------------------------------`n$([char]27)[0m")
            } else {
                Write-Host "`n-----------------------------------------------------" -ForegroundColor Gray
                Write-Host "[SUCCESS] $commandName installed." -ForegroundColor Green
                Write-Host "          Log: $script:logFile"
                Write-Host "-----------------------------------------------------`n" -ForegroundColor Gray
            }
            exit 0
        } catch {
            Write-Log "Installation failed. See log: $script:logFile" "ERROR"
            exit 1
        }
    }
    Default {
        Write-Log "Unknown command: $command" "ERROR"
        exit 1
    }
}
