#!/usr/bin/env bash
set -e

# ==============================================================================
# agystatusline - Script de Instalación Automatizada para Antigravity CLI (macOS/Linux)
# ==============================================================================

GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${CYAN}========================================================${NC}"
echo -e "${CYAN}   Instalador Automatizado agystatusline (macOS/Linux)  ${NC}"
echo -e "${CYAN}========================================================${NC}\n"

# 1. VERIFICACIÓN DE NODE.JS (v18+)
echo -e "${YELLOW}[1/3] Verificando Node.js...${NC}"
if ! command -v node >/dev/null 2>&1; then
    echo -e "${RED}❌ Error: Node.js no está instalado o no se encuentra en PATH. Por favor instala Node.js (v18+).${NC}"
    exit 1
fi

NODE_BIN=$(command -v node)
NODE_VER=$(node -v | sed 's/v//' | cut -d. -f1)

if [ "$NODE_VER" -lt 18 ]; then
    echo -e "${RED}❌ Error: Se requiere Node.js v18 o superior. Versión detectada: $(node -v)${NC}"
    exit 1
fi
echo -e "${GREEN}  [OK] Node.js detectado: $(node -v) ($NODE_BIN)${NC}"

# 2. VERIFICACIÓN DE ANTIGRAVITY CLI
echo -e "\n${YELLOW}[2/3] Verificando Antigravity CLI (agy)...${NC}"
if ! command -v agy >/dev/null 2>&1 && [ ! -d "$HOME/.gemini/antigravity-cli" ]; then
    echo -e "${YELLOW}  [!] Advertencia: No se encontró 'agy' en PATH.${NC}"
else
    echo -e "${GREEN}  [OK] Antigravity CLI detectado correctamente.${NC}"
fi

# 3. DESPLIEGUE Y CONFIGURACIÓN AUTOMÁTICA
echo -e "\n${YELLOW}[3/3] Desplegando agystatusline...${NC}"

TARGET_DIR="$HOME/.gemini/config/plugins/agystatusline"
HOOKS_DIR="$TARGET_DIR/hooks"
SH_PATH="$HOOKS_DIR/agystatusline.sh"
JS_PATH="$HOOKS_DIR/agystatusline.js"
SETTINGS_PATH="$HOME/.gemini/antigravity-cli/settings.json"

mkdir -p "$HOOKS_DIR"

# Escribir el ejecutable sh
cat <<'EOF' > "$SH_PATH"
#!/usr/bin/env sh
exec node "$(dirname "$0")/agystatusline.js"
EOF

chmod +x "$SH_PATH"
echo -e "${GREEN}  [OK] Creado ejecutable: $SH_PATH${NC}"

# Descargar / copiar agystatusline.js
REPO_JS_URL="https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/AntigravityCLI/agystatusline.sh"
SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd || echo "")

if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/agystatusline.js" ]; then
    cp "$SCRIPT_DIR/agystatusline.js" "$JS_PATH"
    echo -e "${GREEN}  [OK] Copiado agystatusline.js local a hooks.${NC}"
else
    JS_URL="https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/AntigravityCLI/agystatusline.js"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$JS_URL" -o "$JS_PATH"
        echo -e "${GREEN}  [OK] Descargado agystatusline.js desde GitHub (curl).${NC}"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$JS_PATH" "$JS_URL"
        echo -e "${GREEN}  [OK] Descargado agystatusline.js desde GitHub (wget).${NC}"
    else
        echo -e "${RED}  [!] Error: Se requiere curl o wget para descargar el script.${NC}"
    fi
fi

chmod +x "$JS_PATH" 2>/dev/null || true

# Actualizar settings.json con Node.js inline
node -e "
const fs = require('fs');
const path = require('path');
const settingsPath = '$SETTINGS_PATH';
const shPath = '$SH_PATH';

try {
  let settings = {};
  if (fs.existsSync(settingsPath)) {
    settings = JSON.parse(fs.readFileSync(settingsPath, 'utf8'));
  } else {
    fs.mkdirSync(path.dirname(settingsPath), { recursive: true });
  }

  settings.statusLine = {
    type: 'command',
    command: shPath
  };

  fs.writeFileSync(settingsPath, JSON.stringify(settings, null, 2), 'utf8');
  console.log('  \x1b[32m[OK] Configuración activada automáticamente en: ' + settingsPath + '\x1b[0m');
} catch (e) {
  console.log('  \x1b[33m[!] No se pudo actualizar settings.json automáticamente.\x1b[0m');
}
"

echo -e "\n${CYAN}========================================================${NC}"
echo -e "${GREEN}   ¡agystatusline instalado y activado exitosamente!   ${NC}"
echo -e "${CYAN}========================================================${NC}\n"
