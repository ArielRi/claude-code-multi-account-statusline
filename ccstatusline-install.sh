#!/usr/bin/env bash
# ccstatusline-install.sh — installs/updates/uninstalls ccstatusline with a
# Claude Code usage widget. Works over SSH (no browser needed). macOS/Linux.
# Only real dependencies: curl and Node.js (used instead of jq for JSON).
#
# Usage:
#   ./ccstatusline-install.sh              interactive install/repair
#   ./ccstatusline-install.sh --accounts work,personal   add or repair these
#   ./ccstatusline-install.sh --remove work              take one out
#   ./ccstatusline-install.sh --uninstall  remove ccstatusline + aliases
# --yes answers yes to every confirmation; with --accounts nothing is asked.
set -o pipefail

# Pinned on purpose: "@latest" would run every new release, unreviewed, on
# every machine. Bump it here after trying the new version.
CCSTATUSLINE_VERSION="2.2.34"
RAW_BASE="${CCS_RAW_BASE:-https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main}"
MIN_NODE_MAJOR=18

usage_error() { echo "$1" >&2; echo "Options: --accounts a,b | --remove a,b | --uninstall | --yes" >&2; exit 2; }

# Names become a folder and a shell function. "accounts" would clash with the
# claude-accounts command; "default" stands for plain ~/.claude.
check_names() {
    local name
    [ -n "$1" ] || usage_error "No account name given."
    for name in ${1//,/ }; do
        [[ "$name" =~ ^[a-z0-9-]+$ ]] || usage_error "Invalid account name '$name' (use a-z, 0-9 and -)."
        [ "$name" != accounts ] || usage_error "'accounts' is reserved for the claude-accounts command."
    done
}

UNINSTALL=false; YES=false; ACCOUNTS=""; REMOVE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall|-u) UNINSTALL=true ;;
        --yes|-y) YES=true ;;
        --accounts) check_names "${2:-}"; ACCOUNTS="$2"; shift ;;
        --remove) check_names "${2:-}"; REMOVE="$2"; shift ;;
        *) usage_error "Unknown option: $1" ;;
    esac
    shift
done
if [ "$UNINSTALL" = true ] && [ -n "$ACCOUNTS$REMOVE" ]; then usage_error "--uninstall can't be combined with --accounts or --remove."; fi
if [ -n "$ACCOUNTS" ] && [ -n "$REMOVE" ]; then usage_error "Use --accounts and --remove in separate runs."; fi

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_CYAN=$'\033[36m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_CYAN=""
fi
section() { echo; echo "${C_BOLD}${C_CYAN}▸ $1${C_RESET}"; }
ok()      { echo "  ${C_GREEN}✓${C_RESET} $1"; }
warn()    { echo "  ${C_YELLOW}!${C_RESET} $1"; }
fail()    { echo "  ${C_RED}✗${C_RESET} $1"; }
info()    { echo "  ${C_DIM}·${C_RESET} $1"; }
tolower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }

echo "${C_BOLD}╭─────────────────────────────────────────────╮${C_RESET}"
echo "${C_BOLD}│  ccstatusline · installer for Claude Code    │${C_RESET}"
echo "${C_BOLD}╰─────────────────────────────────────────────╯${C_RESET}"

PLATFORM="$(uname -s)"
case "$PLATFORM" in
    Darwin) PLATFORM=macos ;;
    Linux)  PLATFORM=linux ;;
    *) fail "Unsupported system: $PLATFORM"; exit 1 ;;
esac
info "Platform: $PLATFORM"

XDG_BASE="${XDG_CONFIG_HOME:-$HOME/.config}"
CCSTATUS_DIR="$XDG_BASE/ccstatusline"
SHELL_NAME="$(basename "${SHELL:-bash}")"
[ "$SHELL_NAME" = "zsh" ] && SHELL_RC="$HOME/.zshrc" || SHELL_RC="$HOME/.bashrc"

# confirm <question>: yes only on "y"/"yes", or with --yes
confirm() {
    local answer
    [ "$YES" = true ] && return 0
    read -rp "  $1 [y/N]: " answer
    answer="$(tolower "$answer")"
    [ "$answer" = y ] || [ "$answer" = yes ]
}

check_tool() { command -v "$1" >/dev/null 2>&1 || { fail "Missing '$1'. $2"; return 1; }; }

NODE_STANDALONE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/ccstatusline-node"
NODE_STANDALONE_MARKER="# ccstatusline: standalone Node.js (no package manager required)"
NODE_STANDALONE_INSTALLED_NOW=false

# "N" + "d" rather than ",+1d", which only GNU sed understands.
remove_node_path_entry() {
    if [ "$PLATFORM" = "macos" ]; then sed -i '' -e '/^# ccstatusline: standalone Node.js/{N;d;}' "$SHELL_RC"
    else sed -i -e '/^# ccstatusline: standalone Node.js/{N;d;}' "$SHELL_RC"; fi
}

# Installs Node.js from the official prebuilt tarballs at nodejs.org — no
# Homebrew, no system package manager, no sudo. Used whenever no such manager
# is available (or, on macOS, Homebrew specifically isn't installed).
install_node_standalone() {
    local os_name arch_name uname_m tmp_dir index_json version file url shasums_url \
          expected_sum actual_sum node_home
    case "$PLATFORM" in
        macos) os_name="darwin" ;;
        linux) os_name="linux" ;;
        *) return 1 ;;
    esac
    uname_m="$(uname -m)"
    case "$uname_m" in
        arm64|aarch64) arch_name="arm64" ;;
        x86_64|amd64)  arch_name="x64" ;;
        *) fail "Unsupported CPU architecture for standalone Node.js install: $uname_m"; return 1 ;;
    esac

    tmp_dir=$(mktemp -d) || return 1
    index_json="$tmp_dir/index.json"
    if ! curl -fsSL "https://nodejs.org/dist/index.json" -o "$index_json"; then
        fail "Could not reach nodejs.org to look up the latest Node.js version."
        rm -rf "$tmp_dir"; return 1
    fi
    # index.json has one release object per line, newest first; the first
    # line whose "lts" field is a quoted string (not the boolean false) is
    # the latest LTS release.
    version=$(grep -m1 '"lts":"' "$index_json" | grep -o '"version":"[^"]*"' | cut -d'"' -f4)
    if [ -z "$version" ]; then
        fail "Could not determine the latest Node.js LTS version."
        rm -rf "$tmp_dir"; return 1
    fi
    info "Installing Node.js $version standalone (from nodejs.org, no package manager)"

    file="node-${version}-${os_name}-${arch_name}.tar.gz"
    url="https://nodejs.org/dist/${version}/${file}"
    shasums_url="https://nodejs.org/dist/${version}/SHASUMS256.txt"
    if ! curl -fsSL "$url" -o "$tmp_dir/$file"; then
        fail "Could not download $file"; rm -rf "$tmp_dir"; return 1
    fi
    if ! curl -fsSL "$shasums_url" -o "$tmp_dir/SHASUMS256.txt"; then
        fail "Could not download SHASUMS256.txt to verify the Node.js download."
        rm -rf "$tmp_dir"; return 1
    fi
    expected_sum=$(grep " $file\$" "$tmp_dir/SHASUMS256.txt" | awk '{print $1}')
    if command -v shasum >/dev/null 2>&1; then actual_sum=$(shasum -a 256 "$tmp_dir/$file" | awk '{print $1}')
    else actual_sum=$(sha256sum "$tmp_dir/$file" | awk '{print $1}')
    fi
    if [ -z "$expected_sum" ] || [ "$expected_sum" != "$actual_sum" ]; then
        fail "Checksum mismatch for $file — aborting Node.js install."
        rm -rf "$tmp_dir"; return 1
    fi

    mkdir -p "$NODE_STANDALONE_DIR"
    rm -rf "${NODE_STANDALONE_DIR:?}/node-${os_name}-${arch_name}"
    tar -xzf "$tmp_dir/$file" -C "$NODE_STANDALONE_DIR" || { fail "Could not extract $file"; rm -rf "$tmp_dir"; return 1; }
    mv "$NODE_STANDALONE_DIR/node-${version}-${os_name}-${arch_name}" "$NODE_STANDALONE_DIR/node-${os_name}-${arch_name}"
    rm -rf "$tmp_dir"

    node_home="$NODE_STANDALONE_DIR/node-${os_name}-${arch_name}"
    export PATH="$node_home/bin:$PATH"

    touch "$SHELL_RC"
    remove_node_path_entry
    { echo ""; echo "$NODE_STANDALONE_MARKER"; echo "export PATH=\"$node_home/bin:\$PATH\""; } >>"$SHELL_RC"
    NODE_STANDALONE_INSTALLED_NOW=true
}

node_is_recent() {
    command -v node >/dev/null 2>&1 || return 1
    local major; major="$(node -v 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')"
    [ "${major:-0}" -ge "$MIN_NODE_MAJOR" ] 2>/dev/null
}

ensure_node() {
    node_is_recent && { ok "Node.js detected ($(node -v))"; return 0; }
    if command -v node >/dev/null 2>&1; then
        # Leave the system's own Node alone and put a current one before it.
        warn "Node.js $(node -v) is too old (v$MIN_NODE_MAJOR+ needed)."
        { install_node_standalone && node_is_recent; } || { fail "Node.js installation failed."; return 1; }
        ok "Node.js installed successfully ($(node -v))"
        warn "Added to PATH in $SHELL_RC — run 'source $SHELL_RC' or open a new terminal."
        return 0
    fi
    warn "Node.js not found. Installing it (needed for npx and JSON parsing)..."
    case "$PLATFORM" in
        macos)
            if command -v brew >/dev/null 2>&1; then
                brew install node
            else
                info "Homebrew not found — installing Node.js directly from nodejs.org instead."
                install_node_standalone
            fi
            ;;
        linux)
            if command -v apt-get >/dev/null 2>&1; then sudo apt-get update && sudo apt-get install -y nodejs npm
            elif command -v dnf >/dev/null 2>&1; then sudo dnf install -y nodejs npm
            elif command -v yum >/dev/null 2>&1; then sudo yum install -y nodejs npm
            elif command -v pacman >/dev/null 2>&1; then sudo pacman -Sy --noconfirm nodejs npm
            elif command -v apk >/dev/null 2>&1; then sudo apk add --no-cache nodejs npm
            else
                info "No supported package manager found — installing Node.js directly from nodejs.org instead."
                install_node_standalone
            fi
            ;;
    esac
    # Some distributions still package an old Node.js.
    node_is_recent || { hash -r; install_node_standalone; }
    node_is_recent || { fail "Node.js installation failed."; return 1; }
    ok "Node.js installed successfully ($(node -v))"
    if [ "$NODE_STANDALONE_INSTALLED_NOW" = true ]; then
        warn "Installed Node.js standalone to $NODE_STANDALONE_DIR — added to PATH in $SHELL_RC (run 'source $SHELL_RC' or open a new terminal so other tools can find it too)."
    fi
}

NERD_FONT_URL="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Hack.zip"
NERD_FONT_INSTALLED_NOW=false

# The statusline's powerline separators need a Nerd Font-patched font. On
# Linux and Windows terminals this has been fine without any extra font (their
# default/fallback fonts already cover the glyph); macOS's Terminal.app and
# iTerm2 don't, so a fresh Mac renders the separator as a "?" in a box. Only
# macOS needs this step.
ensure_nerd_font_macos() {
    [ "$PLATFORM" = "macos" ] || return 0
    [ -n "$(find "$HOME/Library/Fonts" /Library/Fonts -iname "*nerdfont*" 2>/dev/null)" ] \
        && { ok "A Nerd Font is already installed"; return 0; }

    warn "No Nerd Font found. Installing Hack Nerd Font (needed for the statusline's separator glyphs)..."
    local font_dir="$HOME/Library/Fonts" tmp_dir
    mkdir -p "$font_dir"
    tmp_dir=$(mktemp -d) || return 1
    if ! curl -fsSL "$NERD_FONT_URL" -o "$tmp_dir/Hack.zip"; then
        fail "Could not download Hack Nerd Font. Install one manually: https://www.nerdfonts.com/font-downloads"
        rm -rf "$tmp_dir"; return 1
    fi
    unzip -oq "$tmp_dir/Hack.zip" '*.ttf' -d "$font_dir"
    rm -rf "$tmp_dir"
    ok "Hack Nerd Font installed to $font_dir"
    NERD_FONT_INSTALLED_NOW=true
}

section "Checking required tools"
# Removing things must never install anything.
if [ "$UNINSTALL" = true ] || [ -n "$REMOVE" ]; then
    node_is_recent || { fail "Node.js v$MIN_NODE_MAJOR+ is needed to edit settings.json safely. Nothing was changed."; exit 1; }
else
    check_tool curl "Check your system's installation." || exit 1
    ensure_node || exit 1
fi

# ccs.js does all the JSON work and is the widget itself. Taken from beside this
# script when run from a clone, else from the copy a previous install left
# (when removing, so it works offline), else from the repository.
CCS_TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$CCS_TMP"' EXIT
CCS="$CCS_TMP/ccs.js"
fetch_ccs() {
    local here
    here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
    if [ -n "$here" ] && [ -f "$here/ccs.js" ]; then cp "$here/ccs.js" "$CCS"
    elif { [ "$UNINSTALL" = true ] || [ -n "$REMOVE" ]; } && [ -f "$CCSTATUS_DIR/ccs.js" ]; then cp "$CCSTATUS_DIR/ccs.js" "$CCS"
    else curl -fsSL "$RAW_BASE/ccs.js" -o "$CCS" && node --check "$CCS"; fi
}
fetch_ccs || { fail "Could not get ccs.js from $RAW_BASE. Nothing was changed."; exit 1; }

# Resolve the real, absolute path of the claude binary once (via PATH, an
# interactive shell — since rc files often skip loading for non-interactive
# ones — "alias claude", or common install locations), so generated aliases
# call it directly instead of depending on shell resolution at call time.
CLAUDE_REAL_BIN=""
resolve_claude_bin() {
    local candidate dump alias_line shell_bin="bash"
    candidate="$(command -v claude 2>/dev/null)"

    if [ -z "$candidate" ] && [ -f "$SHELL_RC" ]; then
        [ "$SHELL_NAME" = "zsh" ] && command -v zsh >/dev/null 2>&1 && shell_bin="zsh"
        dump="$("$shell_bin" -ic 'echo "==P=="; command -v claude 2>/dev/null; echo "==A=="; alias claude 2>/dev/null' 2>/dev/null)"
        candidate="$(sed -n '/==P==/,/==A==/p' <<<"$dump" | sed '1d;$d' | head -n1)"
        if [ -z "$candidate" ] || [ "${candidate#/}" = "$candidate" ]; then
            alias_line="$(sed -n '/==A==/,$p' <<<"$dump" | sed '1d')"
            # bash: alias claude='/path'   |   zsh: claude=/path
            candidate="$(sed -E "s/^alias //; s/^claude=//; s/^['\"]//; s/['\"]\$//" <<<"$alias_line" | awk '{print $1}')"
        fi
    fi

    if [ -z "$candidate" ]; then
        for candidate in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" "$HOME/.npm-global/bin/claude" \
                          "/usr/local/bin/claude" "/opt/homebrew/bin/claude" "$(npm bin -g 2>/dev/null)/claude"; do
            [ -x "$candidate" ] && break
            candidate=""
        done
    fi

    [ -z "$candidate" ] && return 1
    [ "${candidate#/}" != "$candidate" ] || return 1   # must be an absolute path
    # Keep the launcher path as is: Homebrew, the native installer and npm all
    # repoint that symlink on update, while its target is a versioned path that
    # goes away. Exception: fnm's launcher dir is per-shell, so resolve that one.
    case "$candidate" in
        */fnm_multishells/*) candidate="$(readlink -f "$candidate" 2>/dev/null || echo "$candidate")" ;;
    esac
    [ -x "$candidate" ] || return 1
    CLAUDE_REAL_BIN="$candidate"
}
if resolve_claude_bin; then
    ok "Resolved claude binary: $CLAUDE_REAL_BIN"
else
    warn "Could not resolve an absolute path for 'claude'. Aliases will call 'claude' directly (not 'command claude'), so any existing function/alias in $SHELL_RC still works."
fi

CCSTATUSLINE_INSTALLED=false
[ -f "$CCSTATUS_DIR/settings.json" ] && CCSTATUSLINE_INSTALLED=true

# Deletes only the exact one-line aliases this script writes. A function of
# your own with the same name (multi-line, extra env vars, ...) is left alone.
remove_generated_alias() {
    [ -f "$SHELL_RC" ] || return 0
    local pre="^claude-$1() { CLAUDE_CONFIG_DIR=\"[^\"]*\"" post='"$@"; }$'
    if [ "$PLATFORM" = "macos" ]; then
        sed -i '' -e "/$pre \"[^\"]*\" $post/d" -e "/$pre claude $post/d" "$SHELL_RC"
    else
        sed -i -e "/$pre \"[^\"]*\" $post/d" -e "/$pre claude $post/d" "$SHELL_RC"
    fi
}
has_generated_alias() {
    [ -f "$SHELL_RC" ] || return 1
    grep -q "^claude-$1() { CLAUDE_CONFIG_DIR=\"[^\"]*\" .* \"\$@\"; }\$" "$SHELL_RC"
}
# Any claude-<name> in the rc, whoever wrote it.
has_custom_alias() {
    [ -f "$SHELL_RC" ] || return 1
    grep -qE "^[[:space:]]*((function[[:space:]]+)?claude-$1[[:space:]]*\(\)|function[[:space:]]+claude-$1([[:space:]{]|\$)|alias[[:space:]]+claude-$1=)" "$SHELL_RC"
}

# claude-accounts: usage of every account, from any terminal.
remove_accounts_command() {
    [ -f "$SHELL_RC" ] || return 0
    local line='^claude-accounts() { node "[^"]*" accounts "$@"; }$'
    if [ "$PLATFORM" = "macos" ]; then sed -i '' -e "/$line/d" "$SHELL_RC"; else sed -i -e "/$line/d" "$SHELL_RC"; fi
}
add_accounts_command() {
    remove_accounts_command
    if has_custom_alias accounts; then warn "Kept your own claude-accounts in $SHELL_RC"; return 0; fi
    echo "claude-accounts() { node \"$CCSTATUS_DIR/ccs.js\" accounts \"\$@\"; }" >>"$SHELL_RC"
    ok "Command claude-accounts: usage of every account"
}

has_ccs_statusline() { [ -f "$1/settings.json" ] && node "$CCS" is-wired "$1/settings.json" 2>/dev/null; }

# A ~/.claude-* folder is an account only if it already uses this statusline or
# the shell rc has an alias this script wrote for it. A claude-<name> of your own
# isn't enough: it outlives --remove, and would bring the account back. Backups and other tools' folders match
# the pattern too, and must not get an alias or have their CLAUDE.md replaced.
EXIST_NAMES=(); EXIST_DIRS=(); IGNORED_DIRS=()
for d in "$HOME"/.claude-*; do
    [ -d "$d" ] || continue
    name="${d##*/.claude-}"
    if [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] && [ "$name" != accounts ] && { has_ccs_statusline "$d" || has_generated_alias "$name"; }; then
        EXIST_NAMES+=("$name"); EXIST_DIRS+=("$d")
    else
        IGNORED_DIRS+=("$d")
    fi
done

# A single-session setup: the plain "claude" config dir (~/.claude) already
# wired to ccstatusline, with no per-account alias involved. Tracked with the
# empty-string sentinel name throughout this script.
DEFAULT_CFGDIR="$HOME/.claude"
if has_ccs_statusline "$DEFAULT_CFGDIR"; then
    EXIST_NAMES+=(""); EXIST_DIRS+=("$DEFAULT_CFGDIR")
fi
PROBLEMS=0

# ============================================================
# Shared instructions: ~/.claude/CLAUDE.md + ~/.claude/rules
# ============================================================
# With CLAUDE_CONFIG_DIR set, Claude Code stops loading these from ~/.claude,
# so each profile links back to them. Everything else stays per profile.
SHARED_IMPORT='@~/.claude/CLAUDE.md'

link_shared_context() {
    local CFGDIR="$1" item src dst bak
    [ "$CFGDIR" -ef "$DEFAULT_CFGDIR" ] && return 0   # never link ~/.claude to itself
    if ! mkdir -p "$DEFAULT_CFGDIR/rules" || ! { [ -e "$DEFAULT_CFGDIR/CLAUDE.md" ] || : >"$DEFAULT_CFGDIR/CLAUDE.md"; }; then
        warn "Could not prepare $DEFAULT_CFGDIR — shared instructions not linked for $CFGDIR"; return 0
    fi
    for item in CLAUDE.md rules; do
        src="$DEFAULT_CFGDIR/$item"; dst="$CFGDIR/$item"
        [ "$dst" -ef "$src" ] && continue
        if [ -L "$dst" ]; then
            rm -f "$dst"
        elif [ -f "$dst" ] && [ "$(head -n1 "$dst" | tr -d '\r')" = "$SHARED_IMPORT" ]; then
            continue   # imports the shared file, plus maybe profile-only lines
        elif [ -e "$dst" ]; then
            bak="$dst.bak.$(date +%Y%m%d%H%M%S)"
            mv "$dst" "$bak" || { warn "Could not back up $dst, leaving it as is"; continue; }
            warn "Existing $dst moved to $bak — merge what you need into $src"
        fi
        if ln -s "$src" "$dst"; then ok "Linked $dst -> $src"; else warn "Could not link $dst -> $src"; fi
    done
}

# Removes only what link_shared_context creates; never ~/.claude or backups.
unlink_shared_context() {
    local CFGDIR="$1" item dst
    [ "$CFGDIR" -ef "$DEFAULT_CFGDIR" ] && return 0
    for item in CLAUDE.md rules; do
        dst="$CFGDIR/$item"
        if [ -L "$dst" ]; then
            [ "$(readlink "$dst")" = "$DEFAULT_CFGDIR/$item" ] || continue
        else
            [ -f "$dst" ] && [ "$(tr -d '\r' <"$dst")" = "$SHARED_IMPORT" ] || continue
        fi
        rm -f "$dst" && ok "Removed shared link $dst"
    done
}

# remove_account <name> <dir>: everything this script set up, never the folder.
remove_account() {
    local name="$1" d="$2" result
    if [ -f "$d/settings.json" ]; then
        if result="$(node "$CCS" unwire "$d/settings.json" 2>&1)"; then
            if [ "$result" = removed ]; then ok "Removed statusLine from $d/settings.json"
            else info "Left $d/settings.json alone — its statusLine isn't ccstatusline"; fi
        else warn "Left untouched: $result"; PROBLEMS=1; fi
    fi
    [ -n "$name" ] || return 0
    if [ -f "$SHELL_RC" ]; then
        remove_generated_alias "$name"
        if has_custom_alias "$name"; then warn "Kept your own claude-$name in $SHELL_RC: this script didn't create it. Delete it there if you no longer want it."
        else ok "Removed alias claude-$name from $SHELL_RC"; fi
    fi
    unlink_shared_context "$d"
}

remove_accounts() {
    local wanted i found index=()
    section "Removing accounts"
    for wanted in ${REMOVE//,/ }; do   # all or nothing: check every name first
        found=false
        for i in "${!EXIST_NAMES[@]}"; do
            if [ "${EXIST_NAMES[$i]:-default}" = "$wanted" ]; then index+=("$i"); found=true; fi
        done
        if [ "$found" = false ]; then fail "'$wanted' is not a configured account. Nothing was changed."; exit 1; fi
    done
    confirm "Remove the alias and statusline of: ${REMOVE//,/, }. Continue?" || { info "Cancelled."; exit 0; }
    for i in "${index[@]}"; do remove_account "${EXIST_NAMES[$i]}" "${EXIST_DIRS[$i]}"; done
    echo; info "The account folders were kept, with their login and history."
    info "Open a new terminal to apply the alias removal."
    exit "$PROBLEMS"
}

uninstall_ccstatusline() {
    local i
    section "Uninstalling ccstatusline"
    if [ "$CCSTATUSLINE_INSTALLED" != true ] && [ "${#EXIST_NAMES[@]}" -eq 0 ]; then
        info "Nothing to uninstall — no ccstatusline config or accounts found."; exit 0
    fi
    confirm "Remove ccstatusline config, statusLine settings and shell aliases. Continue?" || { info "Uninstall cancelled."; exit 0; }

    for i in "${!EXIST_NAMES[@]}"; do remove_account "${EXIST_NAMES[$i]}" "${EXIST_DIRS[$i]}"; done
    remove_accounts_command
    [ -d "$CCSTATUS_DIR" ] && { rm -rf "$CCSTATUS_DIR"; ok "Removed $CCSTATUS_DIR"; }

    if [ -d "$NODE_STANDALONE_DIR" ] && [ "$YES" = true ]; then
        info "Kept the Node.js in $NODE_STANDALONE_DIR — other tools may be using it."
    elif [ -d "$NODE_STANDALONE_DIR" ]; then
        if confirm "Also remove the Node.js this installer added ($NODE_STANDALONE_DIR)? Other tools may be using it."; then
            rm -rf "$NODE_STANDALONE_DIR"
            [ -f "$SHELL_RC" ] && remove_node_path_entry
            ok "Removed $NODE_STANDALONE_DIR"
        fi
    fi

    echo; echo "${C_BOLD}${C_GREEN}== Uninstall complete ==${C_RESET}"
    echo "Account directories (~/.claude-*) were kept — they may hold credentials unrelated to ccstatusline."
    echo "Run: source $SHELL_RC   to apply the alias removal."
    exit "$PROBLEMS"
}
[ "$UNINSTALL" = true ] && uninstall_ccstatusline
[ -n "$REMOVE" ] && remove_accounts

# ask_names <question>: sets NAMES to a checked, comma-separated list
ask_names() {
    read -rp "  $1: " NAMES
    NAMES="$(tolower "$NAMES" | tr -s ' ,' ',')"; NAMES="${NAMES#,}"; NAMES="${NAMES%,}"
    check_names "$NAMES"
}

MODE="fresh"
if [ -n "$ACCOUNTS" ]; then
    MODE="verify"
elif [ "$YES" = true ] && [ "$CCSTATUSLINE_INSTALLED" = true ]; then
    MODE="verify"
elif [ "$YES" = true ]; then
    usage_error "Nothing is installed yet: say which accounts with --accounts."
elif [ "$CCSTATUSLINE_INSTALLED" = true ]; then
    section "Existing installation detected"
    for name in "${EXIST_NAMES[@]}"; do
        if [ -z "$name" ]; then ok "Active session: default (plain 'claude', no alias)"; else ok "Active account: '$name'"; fi
    done
    for d in ${IGNORED_DIRS[@]+"${IGNORED_DIRS[@]}"}; do info "Ignored $d (not set up as an account)"; done
    echo
    echo "  What would you like to do?"
    echo "    1) Repair aliases and update statusline (Recommended)"
    echo "    2) Reconfigure everything from scratch"
    echo "    3) Uninstall ccstatusline and remove aliases"
    echo "    4) Add an account"
    echo "    5) Remove an account"
    read -rp "  Choose an option [1]: " MENU_CHOICE
    case "${MENU_CHOICE:-1}" in
        2) MODE="reset" ;;
        3) uninstall_ccstatusline ;;
        4) ask_names "Name of the new account (several: comma-separated)"; ACCOUNTS="$NAMES"; MODE="verify" ;;
        5) ask_names "Account to remove"; REMOVE="$NAMES"; remove_accounts ;;
        *) MODE="verify" ;;
    esac
fi
ensure_nerd_font_macos

ALL_CFG_DIRS=(); ALL_CFG_NAMES=()
add_unique_cfgdir() {
    local dir="$1" name="$2" existing
    for existing in "${ALL_CFG_DIRS[@]}"; do [ "$existing" = "$dir" ] && return 0; done
    ALL_CFG_DIRS+=("$dir"); ALL_CFG_NAMES+=("$name")
}

ensure_account_extras() {
    local NOMBRE="$1" CFGDIR="$2" verb="added"
    touch "$SHELL_RC"
    link_shared_context "$CFGDIR"
    grep -q "^claude-$NOMBRE()" "$SHELL_RC" && verb="updated"
    remove_generated_alias "$NOMBRE"
    if has_custom_alias "$NOMBRE"; then
        warn "Kept your own claude-$NOMBRE in $SHELL_RC — no alias added"; return 0
    fi

    # Use the resolved real binary when we have one; otherwise call "claude"
    # plainly (no "command") so it still resolves through your own
    # function/alias — "command" would skip shell functions entirely.
    [ -n "$(tail -c1 "$SHELL_RC")" ] && echo >>"$SHELL_RC"   # rc without a final newline
    {
        if [ -n "$CLAUDE_REAL_BIN" ]; then
            echo "claude-$NOMBRE() { CLAUDE_CONFIG_DIR=\"$CFGDIR\" \"$CLAUDE_REAL_BIN\" \"\$@\"; }"
        else
            echo "claude-$NOMBRE() { CLAUDE_CONFIG_DIR=\"$CFGDIR\" claude \"\$@\"; }"
        fi
    } >>"$SHELL_RC"
    ok "Alias $verb: claude-$NOMBRE"
}

configure_account_slots() {
    local count="$1" i NOMBRE CFGDIR
    for ((i = 1; i <= count; i++)); do
        section "Configuring Account $i of $count"
        read -rp "  Short account name [$i]: " NOMBRE
        NOMBRE="$(tolower "${NOMBRE:-$i}" | tr -cd 'a-z0-9-')"
        [ -z "$NOMBRE" ] && { warn "Invalid name, skipping slot."; continue; }
        [ "$NOMBRE" = accounts ] && { warn "'accounts' is reserved, skipping slot."; continue; }
        CFGDIR="$HOME/.claude-$NOMBRE"
        mkdir -p "$CFGDIR"
        add_unique_cfgdir "$CFGDIR" "$NOMBRE"
        ensure_account_extras "$NOMBRE" "$CFGDIR"
    done
}

if [ "$MODE" = "fresh" ] || [ "$MODE" = "reset" ]; then
    section "How many Claude Code accounts will you use?"
    read -rp "  Amount [2]: " NCUENTAS
    NCUENTAS="${NCUENTAS:-2}"
    if ! [[ "$NCUENTAS" =~ ^[1-9][0-9]?$ ]]; then fail "'$NCUENTAS' is not a valid amount of accounts (1-99)."; exit 1; fi
    if [ "$NCUENTAS" = "1" ]; then
        info "Single session selected — keeping the standard 'claude' command and ~/.claude config (no new name/alias)."
        add_unique_cfgdir "$HOME/.claude" ""
    else
        configure_account_slots "$NCUENTAS"
    fi
else
    for i in "${!EXIST_NAMES[@]}"; do
        name="${EXIST_NAMES[$i]}"; dir="${EXIST_DIRS[$i]}"
        add_unique_cfgdir "$dir" "$name"
        [ -n "$name" ] && ensure_account_extras "$name" "$dir"
    done
    for name in ${ACCOUNTS//,/ }; do
        [ "$name" = default ] && { add_unique_cfgdir "$DEFAULT_CFGDIR" ""; continue; }
        dir="$HOME/.claude-$name"; before="${#ALL_CFG_DIRS[@]}"
        add_unique_cfgdir "$dir" "$name"
        [ "${#ALL_CFG_DIRS[@]}" -gt "$before" ] || continue   # already set up, repaired above
        mkdir -p "$dir"
        ensure_account_extras "$name" "$dir"
    done
fi
if [ "$MODE" = "reset" ]; then
    for name in "${EXIST_NAMES[@]}"; do
        [[ " ${ALL_CFG_NAMES[*]} " == *" $name "* ]] || info "'${name:-default}' is still set up. To take it out, run this again and choose option 5."
    done
fi

# ============================================================
# ccstatusline runtime & settings
# ============================================================
mkdir -p "$CCSTATUS_DIR"
if command -v npx >/dev/null 2>&1; then CCS_CMD="npx -y ccstatusline@$CCSTATUSLINE_VERSION"
elif npm install -g "ccstatusline@$CCSTATUSLINE_VERSION"; then CCS_CMD="ccstatusline"
else fail "Neither npx nor npm could provide ccstatusline."; exit 1; fi

cp "$CCS" "$CCSTATUS_DIR/ccs.js" || { fail "Could not write $CCSTATUS_DIR/ccs.js"; exit 1; }
rm -f "$CCSTATUS_DIR/usage.sh"   # the widget before ccs.js

RESET_FLAG=""; [ "$MODE" = "reset" ] && RESET_FLAG="--reset"
if ! LAYOUT="$(node "$CCS" layout "$CCSTATUS_DIR/settings.json" "$CCSTATUS_DIR/ccs.js" $RESET_FLAG)"; then
    fail "Could not write $CCSTATUS_DIR/settings.json"; PROBLEMS=1
elif [ "$LAYOUT" = "no-widget" ]; then
    warn "Your ccstatusline layout has no usage widget, so it was left as is. Choose 'Reconfigure' to restore the default."
else ok "Statusline layout $LAYOUT"; fi

for d in "${ALL_CFG_DIRS[@]}"; do
    if result="$(node "$CCS" wire "$d/settings.json" "$CCS_CMD" 2>&1)"; then ok "Statusline enabled in $d/settings.json"
    else warn "Left untouched: $result"; warn "Fix that file and run this installer again."; PROBLEMS=1; fi
done

for n in "${ALL_CFG_NAMES[@]}"; do [ -n "$n" ] && { add_accounts_command; break; }; done

echo
if [ "$PROBLEMS" -eq 0 ]; then echo "${C_BOLD}${C_GREEN}== Setup ready ==${C_RESET}"
else echo "${C_BOLD}${C_YELLOW}== Setup finished with problems (see above) ==${C_RESET}"; fi
HAS_DEFAULT=false
for n in "${ALL_CFG_NAMES[@]}"; do [ -z "$n" ] && HAS_DEFAULT=true; done
if [ "$HAS_DEFAULT" = true ] && [ "${#ALL_CFG_NAMES[@]}" -eq 1 ]; then
    echo "1. Open a fresh 'claude' session — no alias needed, it uses ~/.claude as always."
else
    echo "1. Run: source $SHELL_RC"
    echo "2. Open a fresh session with each corresponding alias."
    [ "$HAS_DEFAULT" = true ] && echo "   (the default session keeps using plain 'claude' — no alias for it)"
    echo "3. Edit shared instructions in ~/.claude/CLAUDE.md and ~/.claude/rules/ — verify with /memory inside each profile."
    echo "4. Run claude-accounts to see every account's usage and which one has most room."
fi
if [ "$NERD_FONT_INSTALLED_NOW" = true ]; then
    echo
    warn "Set your terminal's font to 'Hack Nerd Font Mono' (Terminal.app: Settings > Profiles > Text; iTerm2: Settings > Profiles > Text) so the statusline separators render correctly instead of as boxes."
fi
echo
info "To uninstall later: run this installer again and choose option 3."
exit "$PROBLEMS"
