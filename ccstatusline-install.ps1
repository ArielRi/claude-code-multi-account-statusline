#!/usr/bin/env pwsh
# ccstatusline-install.ps1 - installs/updates/uninstalls ccstatusline with a
# Claude Code usage widget, for native Windows (PowerShell 5.1+ or 7+).
# Mirrors ccstatusline-install.sh (macOS/Linux). Only real dependency: Node.js.
#
# Keep this file pure ASCII. Windows PowerShell 5.1 reads a BOM-less file in the
# system codepage (a UTF-8 dash becomes a quote and breaks the parser), and a BOM
# breaks "iex (irm ...)". Glyphs are built from their code points below.
#
# Usage:
#   .\ccstatusline-install.ps1              interactive install/repair
#   .\ccstatusline-install.ps1 -Accounts work,personal   add or repair these
#   .\ccstatusline-install.ps1 -Remove work              take one out
#   .\ccstatusline-install.ps1 -Uninstall   remove ccstatusline + aliases
# -Yes answers yes to every confirmation; with -Accounts nothing is asked.
param(
    [string[]]$Accounts,
    [string[]]$Remove,
    [switch]$Uninstall,
    [switch]$Yes
)

# Everything runs in a child scope: under "iex" this is the person's own session,
# where "exit" would close the window and preferences or functions would leak.
$CcsRun = @{ ExitCode = 0 }
& {
    param([string]$AccountsArg, [string]$RemoveArg, [bool]$Uninstall, [bool]$Yes, $Run)

    $ErrorActionPreference = 'Stop'
    $StopMessage = 'ccs-installer-stop'

    # Pinned on purpose: "@latest" would run every new release, unreviewed, on
    # every machine. Bump it here after trying the new version.
    $CcstatuslineVersion = '2.2.34'
    $RawBase = if ($env:CCS_RAW_BASE) { $env:CCS_RAW_BASE } else { 'https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main' }
    $MinNodeMajor = 18

    $GlyphSection = [string][char]0x25B8; $GlyphOk = [string][char]0x2713
    $GlyphFail = [string][char]0x2717; $GlyphInfo = [string][char]0x00B7

    function Section($msg) { Write-Host ""; Write-Host "$GlyphSection $msg" -ForegroundColor Cyan }
    function Ok($msg)      { Write-Host "  $GlyphOk $msg" -ForegroundColor Green }
    function WarnMsg($msg) { Write-Host "  ! $msg" -ForegroundColor Yellow }
    function FailMsg($msg) { Write-Host "  $GlyphFail $msg" -ForegroundColor Red }
    function Info($msg)    { Write-Host "  $GlyphInfo $msg" -ForegroundColor DarkGray }
    function Test-Tool([string]$name) { return [bool](Get-Command $name -ErrorAction SilentlyContinue) }
    function Stop-Installer([int]$code) { $Run.ExitCode = $code; throw $StopMessage }

    # Yes only on "y"/"yes", or with -Yes.
    function Confirm-Step([string]$question) {
        return $Yes -or ("$(Read-Host "  $question [y/N]")".Trim().ToLower() -in @('y', 'yes'))
    }

    # Names become a folder and a function. "accounts" would clash with the
    # claude-accounts command; "default" stands for plain ~\.claude.
    function Get-Names([string]$list) {
        $names = @($list.ToLower() -split '[,\s]+' | Where-Object { $_ } | Select-Object -Unique)
        if (-not $names.Count) { FailMsg 'No account name given.'; Stop-Installer 2 }
        foreach ($n in $names) {
            if ($n -notmatch '^[a-z0-9-]+$') { FailMsg "Invalid account name '$n' (use a-z, 0-9 and -)."; Stop-Installer 2 }
            if ($n -eq 'accounts') { FailMsg "'accounts' is reserved for the claude-accounts command."; Stop-Installer 2 }
        }
        return $names
    }

    # CCS_HOME redirects every path below; the tests use it.
    $HomeDir = if ($env:CCS_HOME) { $env:CCS_HOME } else { $HOME }
    $DefaultCfgDir = Join-Path $HomeDir '.claude'
    $CcstatusDir = Join-Path (Join-Path $HomeDir '.config') 'ccstatusline'
    $CcstatusSettings = Join-Path $CcstatusDir 'settings.json'
    $InstalledCcs = Join-Path $CcstatusDir 'ccs.js'

    # Windows PowerShell 5.1 and PowerShell 7+ use different CurrentUserAllHosts
    # profile files and most machines have both, so aliases go to both. Documents
    # is asked of Windows because OneDrive often moves it out of the home folder;
    # the unmoved path is still cleaned, as earlier versions wrote there.
    $PlainDocuments = Join-Path $HomeDir 'Documents'
    $Documents = if ($env:CCS_HOME) { $PlainDocuments } else { [Environment]::GetFolderPath('MyDocuments') }
    if (-not $Documents) { $Documents = $PlainDocuments }
    function Get-ProfilePaths([string]$docs) {
        foreach ($shell in @('WindowsPowerShell', 'PowerShell')) { Join-Path (Join-Path $docs $shell) 'profile.ps1' }
    }
    $ProfilePaths = @(Get-ProfilePaths $Documents)
    $KnownProfilePaths = @($ProfilePaths + @(Get-ProfilePaths $PlainDocuments) | Select-Object -Unique)

    # ------------------------------------------------------------ text files
    # Reads a file as whatever it is, so that writing it back keeps every accent:
    # BOM if present, else UTF-8 if it decodes cleanly, else the system codepage.
    function Read-TextFile([string]$path) {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $enc = $null
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object System.Text.UTF8Encoding($true) }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = New-Object System.Text.UnicodeEncoding($false, $true) }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = New-Object System.Text.UnicodeEncoding($true, $true) }
        if ($enc) {
            $skip = $enc.GetPreamble().Length
            return @{ Text = $enc.GetString($bytes, $skip, $bytes.Length - $skip); Encoding = $enc }
        }
        try {
            $strict = New-Object System.Text.UTF8Encoding($false, $true)
            return @{ Text = $strict.GetString($bytes); Encoding = (New-Object System.Text.UTF8Encoding($false)) }
        } catch {
            return @{ Text = [System.Text.Encoding]::Default.GetString($bytes); Encoding = [System.Text.Encoding]::Default }
        }
    }

    # ----------------------------------------------------------------- Node.js
    function Test-NodeRecent {
        if (-not (Test-Tool node)) { return $false }
        $major = 0
        [void][int]::TryParse(((node -v) -replace '^v', '' -replace '\..*$', ''), [ref]$major)
        return $major -ge $MinNodeMajor
    }

    function Install-Node {
        if (Test-NodeRecent) { Ok "Node.js detected ($(node -v))"; return }
        if (Test-Tool node) {
            FailMsg "Node.js $(node -v) is too old (v$MinNodeMajor+ needed). Update it from https://nodejs.org/ and re-run this script."
            Stop-Installer 1
        }
        WarnMsg "Node.js not found. Installing it..."
        if (Test-Tool winget) {
            # Per-user first: no elevation prompt. Falls back to machine scope if
            # the manifest doesn't support --scope user.
            winget install -e --id OpenJS.NodeJS.LTS --scope user --accept-source-agreements --accept-package-agreements | Out-Null
            if ($LASTEXITCODE -ne 0) {
                winget install -e --id OpenJS.NodeJS.LTS --accept-source-agreements --accept-package-agreements | Out-Null
            }
        } elseif (Test-Tool choco) {
            choco install nodejs-lts -y | Out-Null
        } else {
            FailMsg "No supported package manager found (winget/choco). Install Node.js manually: https://nodejs.org/"
            Stop-Installer 1
        }
        # The installer changed the PATH in the registry, not in this process.
        $env:Path = (@($env:Path, [Environment]::GetEnvironmentVariable('Path', 'User'), [Environment]::GetEnvironmentVariable('Path', 'Machine')) | Where-Object { $_ }) -join ';'
        if (-not (Test-NodeRecent)) {
            FailMsg "Node.js was installed but isn't on PATH yet. Close and reopen your terminal, then re-run this script."
            Stop-Installer 1
        }
        Ok "Node.js installed successfully ($(node -v))"
    }

    # ------------------------------------------------------------------ ccs.js
    # Does all the JSON work and is the widget itself. Taken from beside this
    # script in a clone, else from the copy a previous install left (when
    # removing, so it works offline), else from the repository.
    function Get-Ccs([string]$dest) {
        $beside = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'ccs.js' } else { $null }
        if ($beside -and (Test-Path -LiteralPath $beside)) { Copy-Item -LiteralPath $beside -Destination $dest }
        elseif (($Uninstall -or $RemoveArg) -and (Test-Path -LiteralPath $InstalledCcs)) { Copy-Item -LiteralPath $InstalledCcs -Destination $dest }
        else {
            try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
            Invoke-WebRequest -Uri "$RawBase/ccs.js" -OutFile $dest -UseBasicParsing
        }
    }

    function Invoke-Ccs {
        # 5.1 turns a native command's stderr into a terminating error under Stop.
        $ErrorActionPreference = 'Continue'
        $text = (& node $Ccs @args 2>&1 | ForEach-Object { "$_" }) -join ' '
        return @{ Code = $LASTEXITCODE; Text = $text.Trim() }
    }

    # ----------------------------------------------------------------- aliases
    function Remove-AliasBlock([string]$name) {
        $id = [regex]::Escape($name)
        $pattern = "(?ms)(\r?\n)*^# ccstatusline-alias:$id start.*?^# ccstatusline-alias:$id end[^\S\r\n]*(\r?\n)?"
        foreach ($p in $KnownProfilePaths) {
            if (-not (Test-Path -LiteralPath $p)) { continue }
            $file = Read-TextFile $p
            $new = [regex]::Replace($file.Text, $pattern, "`r`n")
            if ($new -eq $file.Text) { continue }
            if (-not $new.Trim()) { $new = '' }
            [System.IO.File]::WriteAllText($p, $new, $file.Encoding)
        }
    }

    function Test-Alias([string]$name) {
        foreach ($p in $KnownProfilePaths) {
            if ((Test-Path -LiteralPath $p) -and (Select-String -LiteralPath $p -SimpleMatch "# ccstatusline-alias:$name start" -Quiet)) { return $true }
        }
        return $false
    }

    function Add-AliasBlock([string]$name, [string]$cfgDir) {
        $quotedDir = "'" + ($cfgDir -replace "'", "''") + "'"
        $call = if ($ClaudeRealBin) { "& '" + ($ClaudeRealBin -replace "'", "''") + "' @args" } else { 'claude @args' }
        Add-FunctionBlock $name @(
            '    $prevConfigDir = $env:CLAUDE_CONFIG_DIR',
            "    `$env:CLAUDE_CONFIG_DIR = $quotedDir",
            "    try { $call } finally { `$env:CLAUDE_CONFIG_DIR = `$prevConfigDir }"
        )
    }

    # Writes function claude-<name>, between markers Remove-AliasBlock knows.
    function Add-FunctionBlock([string]$name, [string[]]$body) {
        $block = (@("# ccstatusline-alias:$name start", "function claude-$name {") + $body +
            @('}', "# ccstatusline-alias:$name end", '')) -join "`r`n"
        foreach ($p in $ProfilePaths) {
            New-Item -ItemType Directory -Path (Split-Path $p -Parent) -Force | Out-Null
            $file = if (Test-Path -LiteralPath $p) { Read-TextFile $p } else { @{ Text = ''; Encoding = (New-Object System.Text.UTF8Encoding($false)) } }
            $text = $file.Text
            if ($text -and -not $text.EndsWith("`n")) { $text += "`r`n" }
            $text += $block
            # 5.1 needs a BOM to read an accented user name in the path as UTF-8.
            $enc = $file.Encoding
            if ($enc -is [System.Text.UTF8Encoding] -and $text -match '[^\x00-\x7F]') { $enc = New-Object System.Text.UTF8Encoding($true) }
            [System.IO.File]::WriteAllText($p, $text, $enc)
        }
    }

    # ------------------------------------------------------ claude binary path
    # Resolved once, so generated aliases call it directly instead of depending on
    # shell resolution at call time.
    function Resolve-ClaudeBin {
        $cmd = Get-Command claude -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
        $candidates = @(
            (Join-Path $HomeDir '.local\bin\claude.exe'),
            (Join-Path $HomeDir '.claude\local\claude.exe')
        )
        if ($env:APPDATA) { $candidates += (Join-Path $env:APPDATA 'npm\claude.cmd') }
        if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\claude.exe') }
        foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
        return $null
    }

    # The policy a new window of this shell will have: the first scope that sets one,
    # leaving out Process, which only lasts for this window.
    function Get-NewWindowPolicy {
        foreach ($p in @(Get-ExecutionPolicy -List)) {
            if ("$($p.Scope)" -ne 'Process' -and "$($p.ExecutionPolicy)" -ne 'Undefined') { return $p }
        }
        return [pscustomobject]@{ Scope = 'Default'; ExecutionPolicy = 'Restricted' }
    }

    # Aliases live in the profile, which is a script: a blocking policy hides them all.
    function Show-PolicyWarning {
        $p = Get-NewWindowPolicy
        if ("$($p.ExecutionPolicy)" -notin @('Restricted', 'AllSigned')) { return }
        WarnMsg "Windows blocks PowerShell scripts here (policy: $($p.ExecutionPolicy)), so the aliases will NOT load in new windows."
        if ("$($p.Scope)" -in @('MachinePolicy', 'UserPolicy')) {
            WarnMsg 'Your organization sets that policy, so only its administrator can change it.'
        } else {
            WarnMsg 'To allow your own scripts, run this once and then open a new terminal:'
            Write-Host '      Set-ExecutionPolicy -Scope CurrentUser RemoteSigned'
        }
        Write-Host ''
    }

    # ----------- Shared instructions: ~\.claude\CLAUDE.md + ~\.claude\rules
    # With CLAUDE_CONFIG_DIR set, Claude Code stops loading these from ~\.claude,
    # so each profile points back to them. CLAUDE.md uses an import line because
    # file symlinks need admin/Developer Mode; rules uses a junction, which doesn't.
    $SharedImport = '@~/.claude/CLAUDE.md'

    function Test-LinkTo([string]$path, [string]$target) {
        $it = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if (-not $it -or -not $it.LinkType) { return $false }
        return ([string](@($it.Target)[0])).TrimEnd('\', '/') -eq $target.TrimEnd('\', '/')
    }

    function Link-SharedContext([string]$cfgDir) {
        # Never link ~\.claude to itself
        if ($cfgDir -eq $DefaultCfgDir -or (Test-LinkTo $cfgDir $DefaultCfgDir)) { return }
        try {
            $sharedRules = Join-Path $DefaultCfgDir 'rules'
            $sharedMd = Join-Path $DefaultCfgDir 'CLAUDE.md'
            if (-not (Test-Path -LiteralPath $sharedRules)) { New-Item -ItemType Directory -Path $sharedRules -Force | Out-Null }
            if (-not (Test-Path -LiteralPath $sharedMd)) { New-Item -ItemType File -Path $sharedMd | Out-Null }

            foreach ($item in @('CLAUDE.md', 'rules')) {
                $src = Join-Path $DefaultCfgDir $item
                $dst = Join-Path $cfgDir $item
                if ((Test-LinkTo $dst $src) -or (Test-LinkTo $src $dst)) { continue }
                $it = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
                if ($it -and $it.LinkType -in @('SymbolicLink', 'Junction')) {
                    $it.Delete()   # removes the link only; Remove-Item can recurse into the target on 5.1
                } elseif ($it) {
                    # Imports the shared file, plus maybe profile-only lines: keep it
                    if (-not $it.PSIsContainer -and ([System.IO.File]::ReadAllText($dst) -split '\r?\n')[0] -eq $SharedImport) { continue }
                    $bak = "$dst.bak.$(Get-Date -Format 'yyyyMMddHHmmss')"
                    Move-Item -LiteralPath $dst -Destination $bak
                    WarnMsg "Existing $dst moved to $bak - merge what you need into $src"
                }
                if ($item -eq 'rules') {
                    New-Item -ItemType Junction -Path $dst -Value $src | Out-Null
                } else {
                    [System.IO.File]::WriteAllText($dst, "$SharedImport`r`n")
                }
                Ok "Linked $dst -> $src"
            }
        } catch {
            WarnMsg "Could not link shared instructions for ${cfgDir}: $($_.Exception.Message)"
        }
    }

    # Removes only what Link-SharedContext creates; never ~\.claude or backups.
    function Unlink-SharedContext([string]$cfgDir) {
        if ($cfgDir -eq $DefaultCfgDir -or (Test-LinkTo $cfgDir $DefaultCfgDir)) { return }
        foreach ($item in @('CLAUDE.md', 'rules')) {
            $dst = Join-Path $cfgDir $item
            $it = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
            if (-not $it) { continue }
            try {
                $isImport = -not $it.LinkType -and -not $it.PSIsContainer -and [System.IO.File]::ReadAllText($dst).Trim() -eq $SharedImport
                if ($isImport -or (Test-LinkTo $dst (Join-Path $DefaultCfgDir $item))) {
                    $it.Delete()
                    Ok "Removed shared link $dst"
                }
            } catch {
                WarnMsg "Could not remove ${dst}: $($_.Exception.Message)"
            }
        }
    }

    # ---------------------------------------------------------- remove/uninstall
    # Everything this script set up for an account, never its folder.
    function Remove-Account($a) {
        $settingsFile = Join-Path $a.Dir 'settings.json'
        if (Test-Path -LiteralPath $settingsFile) {
            $r = Invoke-Ccs unwire $settingsFile
            if ($r.Code -ne 0) { WarnMsg "Left untouched: $($r.Text)"; $Run.ExitCode = 1 }
            elseif ($r.Text -eq 'removed') { Ok "Removed statusLine from $settingsFile" }
            else { Info "Left $settingsFile alone - its statusLine isn't ccstatusline" }
        }
        if ($a.Name) {
            Remove-AliasBlock $a.Name
            Ok "Removed alias claude-$($a.Name) from PowerShell profiles"
            Unlink-SharedContext $a.Dir
        }
    }

    function Invoke-Remove([string[]]$names) {
        Section 'Removing accounts'
        $targets = @()
        foreach ($n in $names) {   # all or nothing: check every name first
            $match = @($Existing | Where-Object { $_.Name -eq $n -or ($n -eq 'default' -and -not $_.Name) })
            if (-not $match.Count) { FailMsg "'$n' is not a configured account. Nothing was changed."; Stop-Installer 1 }
            $targets += $match
        }
        if (-not (Confirm-Step "Remove the alias and statusline of: $($names -join ', '). Continue?")) { Info 'Cancelled.'; Stop-Installer 0 }
        foreach ($a in $targets) { Remove-Account $a }
        Write-Host ''
        Info 'The account folders were kept, with their login and history.'
        Info 'Open a new terminal to apply the alias removal.'
        Stop-Installer $Run.ExitCode
    }

    function Invoke-Uninstall {
        Section 'Uninstalling ccstatusline'
        if (-not $CcstatuslineInstalled -and $Existing.Count -eq 0) {
            Info 'Nothing to uninstall - no ccstatusline config or accounts found.'
            Stop-Installer 0
        }
        if (-not (Confirm-Step 'Remove ccstatusline config, statusLine settings and PowerShell aliases. Continue?')) {
            Info 'Uninstall cancelled.'
            Stop-Installer 0
        }
        foreach ($a in $Existing) { Remove-Account $a }
        Remove-AliasBlock 'accounts'
        if (Test-Path -LiteralPath $CcstatusDir) {
            Remove-Item -LiteralPath $CcstatusDir -Recurse -Force
            Ok "Removed $CcstatusDir"
        }

        Write-Host ''
        Write-Host '== Uninstall complete ==' -ForegroundColor Green
        Write-Host 'Account directories (~\.claude-*) were kept - they may hold credentials unrelated to ccstatusline.'
        Write-Host 'Open a new terminal to apply the alias removal.'
        Stop-Installer $Run.ExitCode
    }

    # ===================================================================== main
    $TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "ccs-$([guid]::NewGuid().ToString('N'))"
    try {
        Write-Host '== ccstatusline - Windows installer for Claude Code =='

        if (@($AccountsArg, $RemoveArg, $(if ($Uninstall) { 'x' }) | Where-Object { $_ }).Count -gt 1) {
            FailMsg 'Use only one of -Accounts, -Remove and -Uninstall.'
            Stop-Installer 2
        }
        $NewNames = @(if ($AccountsArg) { Get-Names $AccountsArg })
        $RemoveNames = @(if ($RemoveArg) { Get-Names $RemoveArg })

        Section 'Checking required tools'
        if (-not $Uninstall -and -not $RemoveNames.Count) {
            Install-Node
        } elseif (-not (Test-NodeRecent)) {
            # Removing things must never install anything.
            FailMsg "Node.js v$MinNodeMajor+ is needed to edit settings.json safely. Nothing was changed."
            Stop-Installer 1
        }

        New-Item -ItemType Directory -Path $TmpDir | Out-Null
        $Ccs = Join-Path $TmpDir 'ccs.js'
        try { Get-Ccs $Ccs } catch {
            FailMsg "Could not get ccs.js from ${RawBase}: $($_.Exception.Message). Nothing was changed."
            Stop-Installer 1
        }

        # A ~\.claude-* folder is an account only if it already uses this
        # statusline or a profile has our alias for it. Backups and other tools'
        # folders match the pattern too, and must be left alone.
        $CcstatuslineInstalled = Test-Path -LiteralPath $CcstatusSettings
        $Existing = @(); $Ignored = @()
        foreach ($d in @(Get-ChildItem -LiteralPath $HomeDir -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '.claude-*' })) {
            $name = $d.Name -replace '^\.claude-', ''
            $isWired = (Invoke-Ccs is-wired (Join-Path $d.FullName 'settings.json')).Code -eq 0
            if ($name -match '^[A-Za-z0-9_-]+$' -and $name -ne 'accounts' -and ($isWired -or (Test-Alias $name))) { $Existing += @{ Name = $name; Dir = $d.FullName } }
            else { $Ignored += $d.FullName }
        }
        # Single-session setup: plain ~\.claude, tracked with an empty name.
        if ((Invoke-Ccs is-wired (Join-Path $DefaultCfgDir 'settings.json')).Code -eq 0) { $Existing += @{ Name = ''; Dir = $DefaultCfgDir } }

        if ($Uninstall) { Invoke-Uninstall }
        if ($RemoveNames.Count) { Invoke-Remove $RemoveNames }

        $ClaudeRealBin = Resolve-ClaudeBin
        if ($ClaudeRealBin) { Ok "Resolved claude binary: $ClaudeRealBin" }
        else { WarnMsg "Could not resolve an absolute path for 'claude'. Aliases will call 'claude' directly, so any existing function in your profile still works." }

        $Mode = 'fresh'
        if ($NewNames.Count -or ($Yes -and $CcstatuslineInstalled)) {
            $Mode = 'verify'
        } elseif ($Yes) {
            FailMsg 'Nothing is installed yet: say which accounts with -Accounts.'
            Stop-Installer 2
        } elseif ($CcstatuslineInstalled) {
            Section 'Existing installation detected'
            foreach ($a in $Existing) {
                if ($a.Name) { Ok "Active account: '$($a.Name)'" } else { Ok "Active session: default (plain 'claude', no alias)" }
            }
            foreach ($d in $Ignored) { Info "Ignored $d (not set up as an account)" }
            Write-Host ''
            Write-Host '  What would you like to do?'
            Write-Host '    1) Repair aliases and update statusline (Recommended)'
            Write-Host '    2) Reconfigure everything from scratch'
            Write-Host '    3) Uninstall ccstatusline and remove aliases'
            Write-Host '    4) Add an account'
            Write-Host '    5) Remove an account'
            switch ("$(Read-Host '  Choose an option [1]')") {
                '2' { $Mode = 'reset' }
                '3' { Invoke-Uninstall }
                '4' { $NewNames = @(Get-Names "$(Read-Host '  Name of the new account (several: comma-separated)')"); $Mode = 'verify' }
                '5' { Invoke-Remove @(Get-Names "$(Read-Host '  Account to remove')") }
                default { $Mode = 'verify' }
            }
        }

        # Accounts to set up
        $Accounts = @()
        if ($Mode -eq 'verify') {
            $Accounts = $Existing
            foreach ($n in $NewNames) {
                $name = if ($n -eq 'default') { '' } else { $n }
                if (@($Accounts | Where-Object { $_.Name -eq $name }).Count) { continue }   # repaired below
                $Accounts += @{ Name = $name; Dir = $(if ($name) { Join-Path $HomeDir ".claude-$name" } else { $DefaultCfgDir }) }
            }
        } else {
            Section 'How many Claude Code accounts will you use?'
            $amount = "$(Read-Host '  Amount [2]')".Trim()
            if (-not $amount) { $amount = '2' }
            if ($amount -notmatch '^[1-9][0-9]?$') { FailMsg "'$amount' is not a valid amount of accounts (1-99)."; Stop-Installer 1 }
            if ($amount -eq '1') {
                Info "Single session selected - keeping the standard 'claude' command and ~\.claude config (no new name/alias)."
                $Accounts += @{ Name = ''; Dir = $DefaultCfgDir }
            } else {
                for ($i = 1; $i -le [int]$amount; $i++) {
                    Section "Configuring Account $i of $amount"
                    $name = "$(Read-Host "  Short account name [$i]")"
                    if ([string]::IsNullOrWhiteSpace($name)) { $name = "$i" }
                    $name = $name.ToLower() -replace '[^a-z0-9-]', ''
                    if (-not $name) { WarnMsg 'Invalid name, skipping slot.'; continue }
                    if ($name -eq 'accounts') { WarnMsg "'accounts' is reserved, skipping slot."; continue }
                    if (@($Accounts | Where-Object { $_.Name -eq $name }).Count) { WarnMsg "'$name' is already in the list, skipping slot."; continue }
                    $Accounts += @{ Name = $name; Dir = (Join-Path $HomeDir ".claude-$name") }
                }
            }
        }

        foreach ($a in $Accounts) {
            New-Item -ItemType Directory -Path $a.Dir -Force | Out-Null
            if (-not $a.Name) { continue }
            $verb = if (Test-Alias $a.Name) { 'updated' } else { 'added' }
            Remove-AliasBlock $a.Name
            Add-AliasBlock $a.Name $a.Dir
            Ok "Alias ${verb}: claude-$($a.Name)"
            Link-SharedContext $a.Dir
        }

        if ($Mode -eq 'reset') {
            foreach ($a in $Existing) {
                if (@($Accounts | Where-Object { $_.Name -eq $a.Name }).Count) { continue }
                $label = if ($a.Name) { $a.Name } else { 'default' }
                Info "'$label' is still set up. To take it out, run this again and choose option 5."
            }
        }

        # ccstatusline runtime & settings
        New-Item -ItemType Directory -Path $CcstatusDir -Force | Out-Null
        if (Test-Tool npx) {
            $CcsCmd = "npx -y ccstatusline@$CcstatuslineVersion"
        } else {
            npm install -g "ccstatusline@$CcstatuslineVersion" | Out-Null
            if ($LASTEXITCODE -ne 0) { FailMsg 'Neither npx nor npm could provide ccstatusline.'; Stop-Installer 1 }
            $CcsCmd = 'ccstatusline'
        }
        Copy-Item -LiteralPath $Ccs -Destination $InstalledCcs -Force
        $oldWidget = Join-Path $CcstatusDir 'usage.ps1'   # the widget before ccs.js
        if (Test-Path -LiteralPath $oldWidget) { Remove-Item -LiteralPath $oldWidget }

        $layoutArgs = @('layout', $CcstatusSettings, $InstalledCcs)
        if ($Mode -eq 'reset') { $layoutArgs += '--reset' }
        $r = Invoke-Ccs @layoutArgs
        if ($r.Code -ne 0) { FailMsg "Could not write ${CcstatusSettings}: $($r.Text)"; $Run.ExitCode = 1 }
        elseif ($r.Text -eq 'no-widget') { WarnMsg "Your ccstatusline layout has no usage widget, so it was left as is. Choose 'Reconfigure' to restore the default." }
        else { Ok "Statusline layout $($r.Text)" }

        foreach ($a in $Accounts) {
            $settingsFile = Join-Path $a.Dir 'settings.json'
            $r = Invoke-Ccs wire $settingsFile $CcsCmd
            if ($r.Code -eq 0) { Ok "Statusline enabled in $settingsFile"; continue }
            WarnMsg "Left untouched: $($r.Text)"
            WarnMsg 'Fix that file and run this installer again.'
            $Run.ExitCode = 1
        }

        $named = @($Accounts | Where-Object { $_.Name })
        if ($named.Count) {
            Remove-AliasBlock 'accounts'
            Add-FunctionBlock 'accounts' @("    node '$($InstalledCcs -replace "'", "''")' accounts @args")
            Ok 'Command claude-accounts: usage of every account'
        }

        Write-Host ''
        if ($Run.ExitCode -eq 0) { Write-Host '== Setup ready ==' -ForegroundColor Green }
        else { Write-Host '== Setup finished with problems (see above) ==' -ForegroundColor Yellow }
        if ($named.Count -eq 0) {
            Write-Host "1. Open a fresh 'claude' session - no alias needed, it uses ~\.claude as always."
        } else {
            Show-PolicyWarning
            Write-Host '1. Open a new terminal (Windows PowerShell or PowerShell 7 - aliases were added to both).'
            Write-Host '2. Open a fresh session with each corresponding alias.'
            if ($named.Count -lt @($Accounts).Count) { Write-Host "   (the default session keeps using plain 'claude' - no alias for it)" }
            Write-Host '3. Edit shared instructions in ~\.claude\CLAUDE.md and ~\.claude\rules\ - verify with /memory inside each profile.'
            Write-Host "4. Run claude-accounts to see every account's usage and which one has most room."
        }
        Write-Host ''
        Info 'To uninstall later: run this installer again and choose option 3.'
    } catch {
        if ($_.Exception.Message -ne $StopMessage) {
            FailMsg "Unexpected error: $($_.Exception.Message)"
            $Run.ExitCode = 1
        }
    } finally {
        if (Test-Path -LiteralPath $TmpDir) { Remove-Item -LiteralPath $TmpDir -Recurse -Force }
    }
} ($Accounts -join ',') ($Remove -join ',') ([bool]$Uninstall) ([bool]$Yes) $CcsRun

# Only a script file may exit; under "iex" that would close the window.
if ($PSCommandPath) { exit $CcsRun.ExitCode }
