# agystatusline.ps1 - installs or removes the Antigravity CLI statusline (Windows)
#
#   .\agystatusline.ps1             install or update
#   .\agystatusline.ps1 -Uninstall  remove it
#
# Keep this file pure ASCII: PowerShell 5.1 misreads anything else without a BOM.
param(
    [switch]$Uninstall
)

# In a child scope: under "iex" this is the person's own session, where "exit"
# would close the window and preferences would leak.
$AgyRun = @{ ExitCode = 0 }
& {
    param([bool]$Uninstall, $Run)

    $ErrorActionPreference = 'Stop'
    $RawBase = if ($env:CCS_RAW_BASE) { $env:CCS_RAW_BASE } else { 'https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main' }
    $HomeDir = if ($env:CCS_HOME) { $env:CCS_HOME } else { $env:USERPROFILE }   # CCS_HOME: for the tests

    function Ok($msg) { Write-Host "  [OK] $msg" -ForegroundColor Green }
    function WarnMsg($msg) { Write-Host "  [!] $msg" -ForegroundColor Yellow }

    $TargetDir = Join-Path $HomeDir '.gemini\config\plugins\agystatusline'
    $HooksDir = Join-Path $TargetDir 'hooks'
    $SettingsPath = Join-Path $HomeDir '.gemini\antigravity-cli\settings.json'
    $TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "agy-$([guid]::NewGuid().ToString('N'))"

    # From beside this script, else from the installed copy when removing (so it
    # works offline), else from the repository.
    function Get-File([string]$name) {
        $dest = Join-Path $TmpDir $name
        $beside = if ($PSScriptRoot) { Join-Path $PSScriptRoot $name } else { $null }
        $installed = Join-Path $HooksDir $name
        if ($beside -and (Test-Path -LiteralPath $beside)) { Copy-Item -LiteralPath $beside -Destination $dest }
        elseif ($Uninstall -and (Test-Path -LiteralPath $installed)) { Copy-Item -LiteralPath $installed -Destination $dest }
        else {
            try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
            try { Invoke-WebRequest -Uri "$RawBase/AntigravityCLI/$name" -OutFile $dest -UseBasicParsing }
            catch { throw "Could not get ${name}: $($_.Exception.Message). Nothing was changed." }
        }
        return $dest
    }

    function Invoke-Settings {
        # 5.1 turns a native command's stderr into a terminating error under Stop.
        $ErrorActionPreference = 'Continue'
        $text = (& $NodeBin $SettingsJs @args 2>&1 | ForEach-Object { "$_" }) -join ' '
        return @{ Code = $LASTEXITCODE; Text = $text.Trim() }
    }

    try {
        $nodeCmd = Get-Command node -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        $NodeBin = if ($nodeCmd) { $nodeCmd.Source } elseif (Test-Path 'C:\Program Files\nodejs\node.exe') { 'C:\Program Files\nodejs\node.exe' } else { $null }
        if (-not $NodeBin) { throw 'Node.js v18 or higher is required and was not found. Install it from https://nodejs.org/' }
        $nodeVersion = & $NodeBin -v
        if ([int]($nodeVersion -replace '^v', '' -replace '\..*$', '') -lt 18) { throw "Node.js v18 or higher is required. Detected version: $nodeVersion" }
        Ok "Node.js detected: $nodeVersion ($NodeBin)"

        New-Item -ItemType Directory -Path $TmpDir | Out-Null
        $SettingsJs = Get-File 'settings.js'

        if ($Uninstall) {
            if (Test-Path -LiteralPath $SettingsPath) {
                $r = Invoke-Settings off $SettingsPath
                if ($r.Code -ne 0) { throw "Nothing was changed: $($r.Text)" }
                if ($r.Text -eq 'removed') { Ok "Removed statusLine from $SettingsPath" }
                else { WarnMsg "Left $SettingsPath alone: its statusLine isn't agystatusline" }
            }
            if (Test-Path -LiteralPath $TargetDir) { Remove-Item -LiteralPath $TargetDir -Recurse -Force; Ok "Removed $TargetDir" }
            Write-Host ''
            Ok 'agystatusline is uninstalled.'
            return
        }

        if (-not (Get-Command agy -ErrorAction SilentlyContinue) -and -not (Test-Path -LiteralPath (Split-Path $SettingsPath -Parent))) {
            WarnMsg 'Could not find Antigravity CLI (agy). Installing anyway.'
        }

        $WidgetJs = Get-File 'agystatusline.js'
        New-Item -ItemType Directory -Path $HooksDir -Force | Out-Null
        Copy-Item -LiteralPath $WidgetJs, $SettingsJs -Destination $HooksDir -Force
        $batPath = Join-Path $HooksDir 'agystatusline.bat'
        [System.IO.File]::WriteAllText($batPath, "@echo off`r`n`"$NodeBin`" `"%~dp0agystatusline.js`"`r`n")
        Ok "Installed in $HooksDir"

        $r = Invoke-Settings on $SettingsPath $batPath
        if ($r.Code -ne 0) { throw "The files are installed but not enabled. Left untouched: $($r.Text). Fix that file and run this again." }
        Ok "Enabled in $SettingsPath"
        Write-Host ''
        Ok 'agystatusline is ready. Open a new Antigravity CLI session to see it.'
    } catch {
        Write-Host "  [x] $($_.Exception.Message)" -ForegroundColor Red
        $Run.ExitCode = 1
    } finally {
        if (Test-Path -LiteralPath $TmpDir) { Remove-Item -LiteralPath $TmpDir -Recurse -Force }
    }
} ([bool]$Uninstall) $AgyRun

# Only a script file may exit; under "iex" that would close the window.
if ($PSCommandPath) { exit $AgyRun.ExitCode }
