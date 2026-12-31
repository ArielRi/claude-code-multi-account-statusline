#!/usr/bin/env bash
# agystatusline.sh — installs or removes the Antigravity CLI statusline (macOS/Linux)
#
#   bash agystatusline.sh              install or update
#   bash agystatusline.sh --uninstall  remove it
set -euo pipefail

RAW_BASE="${CCS_RAW_BASE:-https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main}"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; RED=$'\033[0;31m'; NC=$'\033[0m'
else
    GREEN=""; YELLOW=""; RED=""; NC=""
fi
ok()   { echo "${GREEN}  [OK] $1${NC}"; }
warn() { echo "${YELLOW}  [!] $1${NC}"; }
die()  { echo "${RED}  [x] $1${NC}" >&2; exit 1; }

UNINSTALL=false
case "${1:-}" in
    "") ;;
    --uninstall|-u) UNINSTALL=true ;;
    *) die "Unknown option: $1 (only --uninstall is supported)" ;;
esac

TARGET_DIR="$HOME/.gemini/config/plugins/agystatusline"
HOOKS_DIR="$TARGET_DIR/hooks"
SETTINGS_PATH="$HOME/.gemini/antigravity-cli/settings.json"

command -v node >/dev/null 2>&1 || die "Node.js v18 or higher is required and was not found in PATH."
NODE_MAJOR="$(node -v | sed -E 's/^v([0-9]+).*/\1/')"
[ "$NODE_MAJOR" -ge 18 ] || die "Node.js v18 or higher is required. Detected version: $(node -v)"
ok "Node.js detected: $(node -v)"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd || true)"

# get_file <name>: from beside this script, else from the installed copy when
# removing (so it works offline), else from the repository.
get_file() {
    if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/$1" ]; then cp "$SCRIPT_DIR/$1" "$TMP_DIR/$1"
    elif [ "$UNINSTALL" = true ] && [ -f "$HOOKS_DIR/$1" ]; then cp "$HOOKS_DIR/$1" "$TMP_DIR/$1"
    elif command -v curl >/dev/null 2>&1; then curl -fsSL "$RAW_BASE/AntigravityCLI/$1" -o "$TMP_DIR/$1"
    elif command -v wget >/dev/null 2>&1; then wget -qO "$TMP_DIR/$1" "$RAW_BASE/AntigravityCLI/$1"
    else die "curl or wget is required to download $1."; fi
}
get_file settings.js || die "Could not get settings.js. Nothing was changed."

if [ "$UNINSTALL" = true ]; then
    if [ -f "$SETTINGS_PATH" ]; then
        RESULT="$(node "$TMP_DIR/settings.js" off "$SETTINGS_PATH" 2>&1)" || die "Nothing was changed: $RESULT"
        if [ "$RESULT" = removed ]; then ok "Removed statusLine from $SETTINGS_PATH"
        else warn "Left $SETTINGS_PATH alone: its statusLine isn't agystatusline"; fi
    fi
    if [ -d "$TARGET_DIR" ]; then rm -rf "$TARGET_DIR"; ok "Removed $TARGET_DIR"; fi
    echo; ok "agystatusline is uninstalled."
    exit 0
fi

if ! command -v agy >/dev/null 2>&1 && [ ! -d "$HOME/.gemini/antigravity-cli" ]; then
    warn "Could not find Antigravity CLI (agy). Installing anyway."
fi

if ! get_file agystatusline.js || ! node --check "$TMP_DIR/agystatusline.js"; then
    die "Could not get agystatusline.js. Nothing was changed."
fi

mkdir -p "$HOOKS_DIR"
cp "$TMP_DIR/agystatusline.js" "$TMP_DIR/settings.js" "$HOOKS_DIR/"
cat >"$HOOKS_DIR/agystatusline.sh" <<'EOF'
#!/usr/bin/env sh
exec node "$(dirname "$0")/agystatusline.js"
EOF
chmod +x "$HOOKS_DIR/agystatusline.sh"
ok "Installed in $HOOKS_DIR"

RESULT="$(node "$TMP_DIR/settings.js" on "$SETTINGS_PATH" "$HOOKS_DIR/agystatusline.sh" 2>&1)" \
    || die "The files are installed but not enabled. Left untouched: $RESULT. Fix that file and run this again."
ok "Enabled in $SETTINGS_PATH"

echo; ok "agystatusline is ready. Open a new Antigravity CLI session to see it."
