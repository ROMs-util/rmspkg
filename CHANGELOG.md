# Changelog - rmspkg (Package Installer)

All notable changes to the `rmspkg` standalone engine will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [v0.2.0-rc.2] - 2027-01-02
### Security
- **Validate the manifest command name before composing the shim path**: `lib/installer.ps1` - a missing, empty, or non-token `commandName` (e.g. `..\..\evil`) is refused with a named error instead of writing a shim outside `bin` or a shim literally named `.bat`.
- **Confine the post-install hook to its own package**: `lib/installer.ps1` - post-install now uses the same per-package containment guard as every other hook type, so one package's hook path cannot reach another installed package's files.
- **Zip extraction matches by spec and refuses missing required files**: `lib/installer.ps1` - both sides of the entry lookup normalize to forward slashes (the old pairing worked only by an accident of the builder's entry naming), wildcard entries expand with the same part-count rule the builder uses, and a required file missing from the archive stops the install instead of succeeding silently.
- **Guard all manifest JSON reads**: `rmspkg.ps1` - corrupted manifests log a named error and stop with the containment sentinel; the ZIP-peek path no longer swallows errors or leaks its temp file.
- **Escape percent signs in shim paths**: `lib/environment.ps1` - cmd.exe expands `%VAR%` even inside quotes; a percent path no longer mangles the generated shim.

### Fixed
- **Guard the portable-mode prompt against closed stdin**: `rmspkg.ps1` - `Read-Host` returns `$null` when stdin is closed (CI, piped automation); the portable-mode ADVICE prompt called `.Trim()` on it and crashed. The prompt now treats `$null` like any non-y answer: decline, no crash.
- **Folder installs copy the given project folder**: `rmspkg.ps1` - the source directory was the engine's own folder, so folder installs copied the engine's files and rolled back with a path error naming the engine location.
- **Back up before an upgrade and restore on failure**: `lib/installer.ps1` - an upgrade over an existing version now backs up the install directory and metadata, discards the backup on success, and restores it (rename-aside, move, then delete) when the upgrade fails, so a locked file cannot leave a half-deleted install.
- **A declined uninstall exits 2**: `lib/uninstaller.ps1` - a decline is distinguishable from success by automation; a closed stdin declines cleanly instead of crashing, and the hand-typed log tag next to the logger's own level tag is gone.
- **Standalone installs create the temp folder**: `rmspkg.ps1` - a standalone install no longer reports failure after successfully installing, because the handshake write targeted a folder that was never created.
- **Start pwsh 7 from the launcher and generated shims**: `rmspkg.bat`, `lib/environment.ps1` - the engine and every generated `.ps1` shim run under pwsh 7; the launcher prints one clear message when pwsh is missing.
- **Self-bootstrap writes the install handshake**: `lib/bootstrap.ps1` - callers that trigger the self-bootstrap get the same `handshake.json` an orchestrated install produces.
- **The engine root is test-overridable**: `lib/core.ps1` - `ROMS_TEST_ROOT` redirects the root for test runs; production is unaffected.
- **Dead code removed**: the never-called elevation function with its dead switches, the never-read verbosity boolean and `IsQuiet` term, and `run.bat`, which pointed at a script that does not exist.
- **Readme matches the code**: usage examples carry the required `install` subcommand, the elevation claim describes the Machine/User fallback, and the module diagram matches the module.

### Added
- **Honor the `-skipAdvice` flag**: `rmspkg.ps1` - the flag AGENTS.md documented was collected but never parsed; it now gates the portable-mode ADVICE prompt alongside `-y`, so automation can suppress the prompt deterministically.
- `ROMS_TEST_ROOT` support in `lib/core.ps1` for sandboxed test runs.

## [v0.2.0-rc.1] - 2026-12-29
### Fixed
- **Write shims UTF-8 without BOM**: `lib/environment.ps1` — `Create-Shim` wrote `.bat` shims with ASCII encoding, which corrupted non-ASCII characters in executable paths to `?`. Shims are now written via `[System.IO.File]::WriteAllText` with UTF-8 without BOM: non-ASCII paths are preserved, and cmd.exe can parse the file (a BOM would break the first `@echo off` line of every generated shim).

## [v0.2.0-beta.1] - 2026-09-20
### Fixed
- **Forward manifest priority to handshake JSON**: `rmspkg.ps1` — engine now forwards the `priority` field from `roms_package.json` to the handshake JSON, allowing the manager's alternatives system to honor manifest-declared priorities. Previously, all packages defaulted to priority 100 regardless of their manifest declaration.

### Security
- **Overwrite warning for environment variables**: `lib/environment.ps1` — `Invoke-RomsEnvironmentSet` checks the target scope before writing. A differing Machine value receives a conditional warning because elevation may fail; if Machine scope is denied and execution falls back to User, the existing User value receives an overwrite warning. The write itself and the `env:` artifact tracking are unchanged.
- **Deterministic UNC rejection in path guards**: `lib/safety.ps1` — `Get-SafeRelativePath` normalizes path separators before its prefix check, so a manifest path that starts with any separator form (`\server\...`, `\\server\...`, `/server/...`, `//server/...`) is rejected before any join or write. Previously only the forward-slash forms were caught reliably; backslash-rooted paths were swallowed into the install root by the join (contained, never an escape) instead of tripping the guard.
- **Case-insensitive path equality**: `lib/safety.ps1` — `Assert-PathWithinRoot` now uses `OrdinalIgnoreCase` comparison for the root-vs-path equality check, preventing false rejections on Windows where filesystem casing is arbitrary.

### Changed
- **Redundant Add-Type replaced with using namespace**: `lib/installer.ps1` — two redundant `Add-Type -AssemblyName System.IO.Compression.FileSystem` calls replaced with `using namespace System.IO.Compression` at file top.
- **Extraction failures now trigger rollback**: `lib/installer.ps1` — `ExtractToFile` calls are now wrapped in try/catch. A mid-archive extraction failure (locked path, disk full) is no longer silently swallowed; the error is logged and a containment sentinel is thrown, causing the main catch block to trigger full rollback.
- **Uninstall sweep skips escaping artifacts**: `lib/uninstaller.ps1` — the artifact containment guard now uses `continue` instead of `throw`. A single escaping artifact is logged and skipped, allowing the rest of the sweep to finish. Previously, the throw aborted the entire loop, leaving behind shims, app files, and the app directory.
- **Metadata JSON hardening**: `lib/installer.ps1` — metadata write is now wrapped in try/catch; a failed write (disk full, permissions) aborts the transaction via containment sentinel. `rmspkg.ps1` — metadata read now catches corrupted JSON and logs a clear error instead of crashing.
- **ZipFile handle leak prevented**: `lib/installer.ps1` — both `finally` blocks now guard `$zip.Dispose()` against `$null`, preventing a secondary exception if `ZipFile.OpenRead` throws before assignment.
- **Uninstall log-path failure routed through logger**: `rmspkg.ps1` — the per-package log path composition for uninstall is now inside try/catch, so a name validation failure logs one `[ERROR]` line and throws the containment sentinel per the Log-Only Error Abort pattern.
- **Log parent-dir guard**: `rmspkg.ps1` — both install and uninstall paths now create `$global:ROMs_LOGS` if missing before composing the per-package log file path, preventing unhandled `DirectoryNotFoundException`.

### Test
- **Negative case tests**: `tests/Negative-Cases.ps1` — 6 defensive code path tests (P1b env var overwrite, P4 metadata corruption, P6 logs dir auto-creation, P8 case-insensitive path equality).
- **Lab integration tests**: `tests/Run-Lab.ps1` — 40 engine-level scenarios using `package_testnet` .rms files: happy-path round trip, lifecycle hooks, subdirectory hooks, failing hook rollback, metadata artifact tracking, environment variables, verbosity regression.
- **Test suite documentation**: `tests/README.md` — full architecture, fixture catalog, phase details, and how to add new tests.
- **Master log truncation**: `tests/Run-E2E.ps1`, `tests/Run-Lab.ps1` — truncate `roms.log` at start of each run to prevent stale log contamination.

## [v0.2.0-alpha] - 2026-09-15
### Added
- **Shared containment guards**: new `lib/safety.ps1` module providing `Get-SafeName` (strict identifier allowlist), `Assert-PathWithinRoot`, and `Get-SafeRelativePath` (rejects `..` traversal, drive letters, UNC prefixes, and Alternate Data Stream names). All manifest-driven path sinks now route through this single module.
- **CMD metacharacter escaping for shims**: `Get-CmdEscapedPath` in `lib/environment.ps1` caret-escapes `& | < >` (and literal `^`) in the executable path embedded in generated `.bat` shims, so a crafted manifest cannot inject commands into a launched shim.

### Security
- **Package name validation**: the manifest `name` is validated against the identifier allowlist before it composes the install root, blocking `..` traversal and absolute-path values.
- **Per-package log path containment**: `rmspkg.ps1` validates the name through `Get-SafeName` before composing `C:\roms\logs\<name>.log` on both install and uninstall, so an attacker-controlled manifest name can no longer plant a log file outside the logs directory.
- **File extraction containment**: every manifest `files[]` entry is resolved through `Get-SafeRelativePath` against the app directory before `ExtractToFile` writes it.
- **Hook extraction and execution containment**: manifest hook paths (`preInstall`, `postInstall`, `preUninstall`, `postUninstall`) are validated relative to the app directory before extraction, and hook execution passes through a root-containment check before invoking `pwsh` (the legitimately staged post-uninstall copy is the sole explicit exception).
- **Uninstall artifact containment**: stored artifact entries are checked against the sandbox roots (app directory or managed bin) before deletion; an escaping artifact aborts the uninstall with a single logged error.
- **Bootstrap copy validation**: engine library filenames are validated as plain leaf names before being joined into the destination path during self-registration.
- **Dependency identifier validation**: dependency tokens are passed through `Get-SafeName` before metadata lookups, closing the same trust-boundary gap on the dependency list.
- **Elevation argument hardening**: the UAC relaunch builds its argument list from discrete tokens instead of a concatenated string, so paths containing spaces or metacharacters cannot inject extra flags into the elevated process.

### Fixed
- **Environment variable orchestration restored**: `lib/environment.ps1` — reinstated `Invoke-RomsEnvironmentSet` / `Invoke-RomsEnvironmentRemove` (collaterally removed during a logging refactor while `installer.ps1` still called them, crashing any package that declares `environment_variables`) and the matching `env:<KEY>` artifact branch in `lib/uninstaller.ps1`. Machine-scope writes fall back to User scope with a warning when the session is not elevated; removal clears both scopes and deletes the value properly (no ghost empty entry).
- **Uninstall artifact path parse error**: the artifact containment resolution used a bare `if` expression that PowerShell parsed as a command; corrected to a subexpression.
- **Fatal errors now persist to disk**: the engine's fatal paths ("Could not identify package", "Installation failed", "Unknown command", missing dependency, hook rejections) were written to the raw error stream and lost when stdout was redirected; they now go through the dual-target logger into the on-disk log.
- **Rollback purges environment variables**: `lib/installer.ps1` — a failed post-install hook now clears every environment variable the install had already applied before re-throwing the original error. Previously the rollback deleted the app directory and metadata while the variables stayed in the registry with no artifact record, orphaning them permanently.
- **Rollback purges command shims too**: `lib/installer.ps1` — the rollback artifact sweep now removes every tracked artifact of the failed transaction, not just environment markers, so a rolled-back install can no longer leave a launcher stub in the managed bin directory pointing at files that were deleted.
- **Duplicate error lines removed**: containment rejections previously emitted the same message twice (throw string + log line). The guard layer now logs the descriptive reason exactly once and aborts with a message-less sentinel that callers recognize and do not re-log.

## [0.1.0-beta.2] - 2026-09-06
### Fixed
- **Package Dependency Parsing**: `lib/core.ps1` — Fixed missing handling for the `dependencies.packages` property in `Check-RomsDependencies`, ensuring dependencies declared under the Trinity v1.1 schema are properly validated before installation.

## [v0.1.0-beta.1] - 2026-09-06
### Fixed
- **Mirror Pipe Banner Visibility**:
  - Fixed a bug where the engine's success/uninstall banners (`[SUCCESS] ... installed/uninstalled.`) and the raw JSON handshake output were invisible when `roms install pkg:>constraint` triggered Mirror Pipe mode. CMD redirected stdout to a trash file, and the engine's `Write-Host` calls were being swallowed along with it.
  - Applied the Mirror Pipe Standard (established in `fix#58`) to `rmspkg.ps1`: all three `Write-Host` banner blocks (install, uninstall, raw JSON) now check `$global:Roms_MirrorLogs` and route through `[Console]::Error.WriteLine()` with ANSI escape sequences when mirroring is active, falling back to `Write-Host` in normal mode.

## [d8b157c] - 2026-06-14
### Added
- **Mirror Pipe Standard (Standalone Fidelity)**:
  - Ported the Mirror Pipe architecture to the standalone engine, enabling logs to bypass stdout redirection via ANSI-colored Stderr.
  - Implemented hardcoded ANSI escape sequences in `Write-Log` to maintain UI colors even when `Write-Host` is suppressed by the shell.
- **Log Handshake Protocol**:
  - Added support for the `--mirror` flag to allow the high-level manager to synchronize redirection states.
  - Standardized the global redirection state variable to `$global:Roms_MirrorLogs`.


---

## [v0.1.0-alpha] - 2026-05-31
### Added
- **Industrial Diagnostic Standardization**:
  - **RAW Standard:** Implemented dual-target formatting. Level 3 (RAW) now provides **Pretty-Printed Magenta** JSON in the console for human Architects while maintaining **Tight-Inline** compressed strings in log files for machine auditing.
  - **File-by-File Physical Truth:** Upgraded Level 2 (TRACE) to provide granular visibility. The engine now logs every individual file copy, extraction, and deletion as a unique event.
  - **Anti-Ghost Audit:** All diagnostic logs are now physically verified via `Test-Path` before emission, ensuring logs reflect physical truth rather than just code-flow intent.
  - **Variable Purity:** Standardized all global variables to use the **`$global:ROMs_`** prefix and purged legacy/double-underscore variants.
- **Machine Handshake Protocol**:
  - Implemented the **File Handshake**: the engine now writes a temporary `handshake.json` report to `C:\roms\temp\`, allowing the Manager to receive 100% accurate installation data without polluting the user's console stream.
- **Robustness**:
  - Introduced **Audit Before Purge** pattern: the engine now recursively audits all items being destroyed during uninstallation before directory removal.
  - Hardened argument parsing using array sub-expressions `@($args | ...)` to prevent null-indexing crashes.


### Changed
- **Honest Diagnostics:** Eliminated "Ghost Logs". All TRACE/DEBUG events for hooks and file operations are now strictly conditional and only appear if the physical action is actually performed.
- **Help Interface:** Refactored the `Show-Help` command with strict column alignment, exit code definitions, and comprehensive documentation of bilingual flags (-v/--verbose, -y/--yes).
- **Hardened Argument Parsing:** Updated the main router to use robust array sub-expressions (`@(...)`), preventing null-indexing errors when no arguments are provided.

### Fixed
- **Greedy Regex Bug:** Resolved a flaw in the JSON extraction logic that misidentified nested JSON colons as message prefixes.
- **Variable Delimiter Bug:** Fixed a PowerShell parser error in the logging system by implementing explicit variable delimiters (`${prefix}:`).
- **Telemetry Leakage:** Purged "Dummy Data" from RAW logs; empty variables or irrelevant placeholders (like empty input paths during bootstrap) are now correctly suppressed.

## [e12b6a0] - 2026-05-28
### Fixed
- **Dependency String Hardening:** Updated `Check-RomsDependencies` in `lib/core.ps1` to strip version constraints (e.g., everything after the colon) from package names before verifying metadata existence. This ensures the engine can correctly validate dependencies that were resolved and passed by the high-level manager.

## [c9ac5b3] - 2026-05-27
### Added
- **Environment Orchestration:** Implemented the `environment_variables` manifest field. The engine now supports persistent system-level configuration (User/Machine scope) using native .NET.
- **Artifact Tracking:** Introduced `env:` prefix for environment variable artifacts in metadata, allowing for surgical cleanup during uninstallation.
- **Unified Logging:** Enabled per-package logging for the `uninstall` command to improve auditability of system cleanup actions.

## [abe4087] - 2026-05-26
### Added
- **Success Handshake:** Added "Modular Engine Handshake active" log to provide empirical proof of successful modular initialization.

## [7ea292e] - 2026-05-26
### Changed
- **Bootstrap Modularization:** Relocated the engine's self-registration logic to a dedicated `lib/bootstrap.ps1` module.
- **Pure Environment Module:** Restored `lib/environment.ps1` to a pure state focused exclusively on system PATH and shim management.
- **Router Compliance:** Updated the engine entry point to follow the industrial-strength modular loading sequence.

## [7fa87fc] - 2026-05-25
### Fixed
- **Positional Data Integrity:** Forced `[array]` type casting on positional arguments to resolve a character-indexing bug (the 'o' input error).
- **Transactional Success Handshake:** Added explicit `exit 0` to all success paths and honored the `AutoConfirm` flag in UI advice blocks.

## [a64a155] - 2026-05-25
### Added
- **Bootstrap Command:** Implemented first-class support for the `bootstrap` command to handle self-registration and shim creation during manager-led recovery.

### Changed
- **Router Compliance:** Refactored the main entry point to strictly follow the Global Flag Pattern ($args -contains) and index-based positional parsing as per Design Standards.
- **Industrial Strength CLI:** Purged legacy "PowerShell-style" switches in favor of standard hyphenated flags.

## [21798d1] - 2026-05-24
### Added
- **Modular Hook System:** Introduced `lib/hooks.ps1` for centralized, manifest-driven hook management.
- **Full Lifecycle Support:** Added support for `pre-install`, `post-install`, `pre-uninstall`, and `post-uninstall` events.
- **Path Integrity:** Implemented "Slash-Agnostic" pathing and auto-directory provisioning to support hooks located in subdirectories.
- **Staged Persistence:** Implemented temporary staging for post-uninstall scripts to ensure availability after application directory removal.

## [5a8ea2d] - 2026-05-23
### Fixed
- **Lifecycle Hook Hardening:** Implemented support for manifest-defined `hooks` and enforced success verification via `$LASTEXITCODE` to prevent silent installation failures.
- **Hook Extraction:** Hardened the ZIP extractor to automatically pull hook scripts even if missing from the `files` array.
- **Rollback Hygiene:** Fixed a metadata cleanup bug by standardizing on the package `name` for all registry operations during rollback.

## [9892313] - 2026-05-23
### Added
- **Trinity v1.1.0 Logic Sync**:
  - Hardened metadata registration to persist verified SHA256 hashes and architecture/author fields.
  - Enforced the "Name-as-Folder" installation standard.

---

## [b0b2dd2] - 2026-05-20
### Fixed
- **Current Directory Pollution:** Enforced absolute, anchored path resolution for all installations to prevent apps from installing in the user's working directory.
- **Broken Shims:** Forced absolute path resolution for all entry points, ensuring shims work correctly regardless of the caller's location.

### Changed
- **Manifest Standardization (Relocatable Apps):** Purged `installDir` from the engine logic. Application folders are now strictly derived from the package `name`.
- **Metadata Registry Cleanup:** Removed persistence of the deprecated `installDir` property in the metadata database; the uninstaller now resolves paths dynamically based on the package name.

---

## [f0676c1] - 2026-05-18
### Added
- **Flexible Dependency Validation:** Hardened the engine-side dependency checker to support both array and object-based manifest formats for the Atomic AVC model.
- **Transaction Depth:** Improved transaction reliability for multi-package orchestrated installs.

---

## [8b6062a] - 2026-05-16
### Added
- **Hardened Path Resolution:** Implemented mandatory absolute path resolution for executables and directories to ensure reliability during UAC elevation and manager hand-off.
- **Manager-Led Orchestration:** Added `-noShim` switch to allow the manager (`roms`) to control environment orchestration.

### Changed
- **Metadata Persistence:** Enhanced metadata records to include `installDir` and `executable` for reliable standalone uninstallation.

---

## [f16f31d] - 2026-05-14
### Added
- **Initial Release:** Core `rmspkg` engine with transactional installation and atomic rollback.
- **Industrial Strength (.NET Rule):** Standardized on native .NET `ZipFile` and `SHA256` primitives for zero-dependency portability.
- **Lifecycle Hooks:** Support for `rms_install.ps1` and `rms_uninstall.ps1` post-extraction scripts.
- **Metadata Registry:** Hidden registry in `C:\roms\.metadata` for artifact tracking.
