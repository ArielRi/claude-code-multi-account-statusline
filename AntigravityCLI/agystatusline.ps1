# ==============================================================================
# agystatusline - Automated Installer Script for Antigravity CLI
# ==============================================================================

& {
    $ErrorActionPreference = "Stop"

    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host "      Automated Installer for agystatusline            " -ForegroundColor Cyan
    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. NODE.JS VERIFICATION (Version 18+)
    Write-Host "[1/3] Checking Node.js..." -ForegroundColor Yellow
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
        if (Test-Path "C:\Program Files\nodejs\node.exe") {
            $nodeBin = "C:\Program Files\nodejs\node.exe"
        } else {
            Write-Error "Error: Node.js is not installed or was not found in PATH. Please install Node.js (v18+) from https://nodejs.org/"
            return
        }
    } else {
        $nodeBin = $nodeCmd.Path
    }

    $rawVersion = & $nodeBin -v
    $versionNum = [int]($rawVersion -replace 'v', '' -replace '\..*', '')

    if ($versionNum -lt 18) {
        Write-Error "Error: Node.js v18 or higher is required. Detected version: $rawVersion"
        return
    }
    Write-Host "  [OK] Node.js detected: $rawVersion ($nodeBin)" -ForegroundColor Green

    # 2. ANTIGRAVITY CLI VERIFICATION (agy)
    Write-Host "`n[2/3] Checking Antigravity CLI (agy)..." -ForegroundColor Yellow
    $agyCmd = Get-Command agy -ErrorAction SilentlyContinue
    $geminiDir = Join-Path $env:USERPROFILE ".gemini\antigravity-cli"

    if ((-not $agyCmd) -and (-not (Test-Path $geminiDir))) {
        Write-Host "  [!] Warning: Could not find agy CLI in PATH." -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] Antigravity CLI detected." -ForegroundColor Green
    }

    # 3. DEPLOYMENT AND AUTOMATIC CONFIGURATION
    Write-Host "`n[3/3] Deploying agystatusline..." -ForegroundColor Yellow

    $userDir = $env:USERPROFILE
    $targetDir = Join-Path $userDir ".gemini\config\plugins\agystatusline"
    $hooksDir = Join-Path $targetDir "hooks"
    $batPath = Join-Path $hooksDir "agystatusline.bat"
    $jsPath = Join-Path $hooksDir "agystatusline.js"
    $settingsPath = Join-Path $userDir ".gemini\antigravity-cli\settings.json"

    if (-not (Test-Path $hooksDir)) {
        New-Item -ItemType Directory -Path $hooksDir -Force | Out-Null
    }

    # Write silent launcher agystatusline.bat
    $batLine1 = "@echo off"
    $batLine2 = '"' + $nodeBin + '" "%~dp0agystatusline.js"'
    $batContent = $batLine1 + "`r`n" + $batLine2 + "`r`n"
    [System.IO.File]::WriteAllText($batPath, $batContent)
    Write-Host "  [OK] Created silent launcher: $batPath" -ForegroundColor Green

    # Copy local or download agystatusline.js from GitHub
    $repoJsUrl = "https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/AntigravityCLI/agystatusline.js"
    $localJsFile = $null

    if ($MyInvocation -and $MyInvocation.MyCommand -and $MyInvocation.MyCommand.Path) {
        $localScriptDir = Split-Path $MyInvocation.MyCommand.Path -Parent
        if ($localScriptDir) {
            $candidate = Join-Path $localScriptDir "agystatusline.js"
            if (Test-Path $candidate) {
                $localJsFile = $candidate
            }
        }
    }

    if ($localJsFile) {
        Copy-Item -Path $localJsFile -Destination $jsPath -Force
        Write-Host "  [OK] Copied local agystatusline.js to hooks." -ForegroundColor Green
    } else {
        try {
            Invoke-WebRequest -Uri $repoJsUrl -OutFile $jsPath -UseBasicParsing
            Write-Host "  [OK] Downloaded agystatusline.js from GitHub." -ForegroundColor Green
        } catch {
            Write-Host "  [!] Error downloading agystatusline.js from GitHub: $_" -ForegroundColor Red
        }
    }

    # Automatically update Antigravity CLI settings.json
    try {
        if (Test-Path $settingsPath) {
            $rawSettings = Get-Content -Path $settingsPath -Raw
            if ($rawSettings) {
                $jsonObj = ConvertFrom-Json $rawSettings
            } else {
                $jsonObj = [PSCustomObject]@{}
            }
        } else {
            $jsonObj = [PSCustomObject]@{}
            $parentDir = Split-Path $settingsPath -Parent
            if (-not (Test-Path $parentDir)) {
                New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
            }
        }

        $statusObj = [PSCustomObject]@{ type = "command"; command = $batPath }
        $jsonObj | Add-Member -MemberType NoteProperty -Name "statusLine" -Value $statusObj -Force
        $jsonString = ConvertTo-Json $jsonObj -Depth 10
        [System.IO.File]::WriteAllText($settingsPath, $jsonString)
        Write-Host "  [OK] Configuration automatically enabled in: $settingsPath" -ForegroundColor Green
    } catch {
        Write-Host "  [!] Failed to update settings.json automatically: $_" -ForegroundColor Yellow
    }

    Write-Host "`n========================================================" -ForegroundColor Cyan
    Write-Host "  agystatusline successfully installed and enabled!   " -ForegroundColor Green
    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host ""
}
