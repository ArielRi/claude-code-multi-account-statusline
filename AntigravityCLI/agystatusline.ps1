# ==============================================================================
# agystatusline - Script de Instalación Automatizada para Antigravity CLI
# ==============================================================================

& {
    $ErrorActionPreference = "Stop"

    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host "     Instalador Automatizado de agystatusline          " -ForegroundColor Cyan
    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. VERIFICACIÓN DE NODE.JS (Versión 18+)
    Write-Host "[1/3] Verificando Node.js..." -ForegroundColor Yellow
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
        if (Test-Path "C:\Program Files\nodejs\node.exe") {
            $nodeBin = "C:\Program Files\nodejs\node.exe"
        } else {
            Write-Error "Error: Node.js no está instalado o no fue encontrado en el PATH. Instala Node.js (v18+) desde https://nodejs.org/"
            return
        }
    } else {
        $nodeBin = $nodeCmd.Path
    }

    $rawVersion = & $nodeBin -v
    $versionNum = [int]($rawVersion -replace 'v', '' -replace '\..*', '')

    if ($versionNum -lt 18) {
        Write-Error "Error: Se requiere Node.js v18 o superior. Versión detectada: $rawVersion"
        return
    }
    Write-Host "  [OK] Node.js detectado: $rawVersion ($nodeBin)" -ForegroundColor Green

    # 2. VERIFICACIÓN DE ANTIGRAVITY CLI (agy)
    Write-Host "`n[2/3] Verificando Antigravity CLI (agy)..." -ForegroundColor Yellow
    $agyCmd = Get-Command agy -ErrorAction SilentlyContinue
    $geminiDir = Join-Path $env:USERPROFILE ".gemini\antigravity-cli"

    if ((-not $agyCmd) -and (-not (Test-Path $geminiDir))) {
        Write-Host "  [!] Advertencia: No se encontró la CLI agy en PATH." -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] Antigravity CLI detectado correctamente." -ForegroundColor Green
    }

    # 3. INSTALACIÓN Y CONFIGURACIÓN AUTOMÁTICA
    Write-Host "`n[3/3] Desplegando agystatusline..." -ForegroundColor Yellow

    $userDir = $env:USERPROFILE
    $targetDir = Join-Path $userDir ".gemini\config\plugins\agystatusline"
    $hooksDir = Join-Path $targetDir "hooks"
    $batPath = Join-Path $hooksDir "agystatusline.bat"
    $jsPath = Join-Path $hooksDir "agystatusline.js"
    $settingsPath = Join-Path $userDir ".gemini\antigravity-cli\settings.json"

    if (-not (Test-Path $hooksDir)) {
        New-Item -ItemType Directory -Path $hooksDir -Force | Out-Null
    }

    # Escribir agystatusline.bat en hooks
    $batLine1 = "@echo off"
    $batLine2 = '"' + $nodeBin + '" "%~dp0agystatusline.js"'
    $batContent = $batLine1 + "`r`n" + $batLine2 + "`r`n"
    [System.IO.File]::WriteAllText($batPath, $batContent)
    Write-Host "  [OK] Creado ejecutable silencioso: $batPath" -ForegroundColor Green

    # Copiar local o descargar agystatusline.js desde GitHub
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
        Write-Host "  [OK] Copiado agystatusline.js local a hooks." -ForegroundColor Green
    } else {
        try {
            Invoke-WebRequest -Uri $repoJsUrl -OutFile $jsPath -UseBasicParsing
            Write-Host "  [OK] Descargado agystatusline.js desde GitHub." -ForegroundColor Green
        } catch {
            Write-Host "  [!] Error al descargar agystatusline.js de GitHub: $_" -ForegroundColor Red
        }
    }

    # Actualizar settings.json de Antigravity CLI automáticamente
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
        Write-Host "  [OK] Configuración activada automáticamente en: $settingsPath" -ForegroundColor Green
    } catch {
        Write-Host "  [!] No se pudo actualizar settings.json automáticamente: $_" -ForegroundColor Yellow
    }

    Write-Host "`n========================================================" -ForegroundColor Cyan
    Write-Host "   agystatusline instalado y activado exitosamente!   " -ForegroundColor Green
    Write-Host "========================================================" -ForegroundColor Cyan
    Write-Host ""
}
