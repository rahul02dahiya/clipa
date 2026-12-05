#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=clipa-lib
. "$SCRIPT_DIR/clipa-lib"

clipa_init_runtime

TARGET_DIR="$HOME/.local/bin"
AUTOSTART_DIR="$CONFIG_DIR/autostart"
OS_RELEASE_FILE="${CLIPA_OS_RELEASE:-/etc/os-release}"

mkdir -p "$TARGET_DIR" "$AUTOSTART_DIR"

echo "Welcome to the Clipa Setup Installer"

detect_pkg_manager() {
    local id="" id_like=""
    if [ -r "$OS_RELEASE_FILE" ]; then
        id="$(awk -F= '$1=="ID"{gsub(/"/,"",$2); print tolower($2)}' "$OS_RELEASE_FILE")"
        id_like="$(awk -F= '$1=="ID_LIKE"{gsub(/"/,"",$2); print tolower($2)}' "$OS_RELEASE_FILE")"
    fi

    if command -v pacman >/dev/null 2>&1 || [[ "$id $id_like" == *arch* ]]; then
        printf 'pacman'
    elif command -v dnf >/dev/null 2>&1 || [[ "$id $id_like" == *fedora* || "$id $id_like" == *rhel* ]]; then
        printf 'dnf'
    elif command -v apt-get >/dev/null 2>&1 || command -v apt >/dev/null 2>&1 || [[ "$id $id_like" == *debian* || "$id $id_like" == *ubuntu* ]]; then
        printf 'apt'
    elif command -v zypper >/dev/null 2>&1 || [[ "$id $id_like" == *suse* ]]; then
        printf 'zypper'
    elif command -v apk >/dev/null 2>&1 || [ "$id" = "alpine" ]; then
        printf 'apk'
    elif command -v xbps-install >/dev/null 2>&1 || [ "$id" = "void" ]; then
        printf 'xbps'
    elif command -v nix-env >/dev/null 2>&1 || [ "$id" = "nixos" ]; then
        printf 'nix'
    else
        printf 'unknown'
    fi
}

format_install_cmd() {
    local pm="$1"
    shift
    local pkgs="$*"
    case "$pm" in
        apt)    printf 'sudo apt update && sudo apt install -y %s' "$pkgs" ;;
        pacman) printf 'sudo pacman -S --needed %s' "$pkgs" ;;
        dnf)    printf 'sudo dnf install -y %s' "$pkgs" ;;
        zypper) printf 'sudo zypper install -y %s' "$pkgs" ;;
        apk)    printf 'sudo apk add %s' "$pkgs" ;;
        xbps)   printf 'sudo xbps-install -Sy %s' "$pkgs" ;;
        nix)    printf 'nix-env -iA %s' "$(printf '%s\n' "$pkgs" | sed 's/[^ ]*/nixpkgs.&/g')" ;;
        *)      printf 'Install using your package manager: %s' "$pkgs" ;;
    esac
}

find_clipnotify() {
    local cand
    cand="$(command -v clipnotify 2>/dev/null || true)"
    if [ -n "$cand" ] && [ -x "$cand" ]; then
        printf '%s' "$cand"
        return 0
    fi
    for cand in "$HOME/.local/bin/clipnotify" "/usr/local/bin/clipnotify" "/usr/bin/clipnotify"; do
        if [ -x "$cand" ]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    return 1
}

ensure_line_in_file() {
    local file="$1"
    local marker="$2"
    local line="$3"
    if ! grep -Fq -- "$marker" "$file" 2>/dev/null; then
        printf '%s\n' "$line" >> "$file"
        return 0
    fi
    return 1
}

PKG_MANAGER="$(detect_pkg_manager)"
IS_WAYLAND=0
if clipa_resolve_wayland_display; then
    IS_WAYLAND=1
fi

echo "Checking system dependencies..."

MISSING_PKGS=()

HAS_MENU=0
for launcher in rofi wofi fuzzel dmenu; do
    if command -v "$launcher" >/dev/null 2>&1; then
        HAS_MENU=1
        break
    fi
done
if [ "$HAS_MENU" -eq 0 ]; then
    MISSING_PKGS+=("rofi")
fi

if [ "$IS_WAYLAND" -eq 1 ]; then
    if ! command -v wl-paste >/dev/null 2>&1 || ! command -v wl-copy >/dev/null 2>&1; then
        MISSING_PKGS+=("wl-clipboard")
    fi
else
    if ! command -v xclip >/dev/null 2>&1 && ! command -v xsel >/dev/null 2>&1; then
        MISSING_PKGS+=("xclip")
    fi
fi

if [ ${#MISSING_PKGS[@]} -ne 0 ]; then
    INSTALL_CMD="$(format_install_cmd "$PKG_MANAGER" "${MISSING_PKGS[*]}")"
    echo "Error: Missing required dependencies: ${MISSING_PKGS[*]}" >&2
    echo "-------------------------------------------------------" >&2
    echo "Please run the following command to install them:" >&2
    echo "   $INSTALL_CMD" >&2
    echo "-------------------------------------------------------" >&2
    exit 1
fi

echo "All core system dependencies are satisfied."

CLIPNOTIFY_FOUND="$(find_clipnotify || true)"

echo "Deploying components to local user space..."
cp "$SCRIPT_DIR/clipa-lib" "$TARGET_DIR/clipa-lib"
cp "$SCRIPT_DIR/clipa-monitor" "$TARGET_DIR/clipa-monitor"
cp "$SCRIPT_DIR/clipa-menu" "$TARGET_DIR/clipa-menu"
chmod 644 "$TARGET_DIR/clipa-lib"
chmod +x "$TARGET_DIR/clipa-monitor" "$TARGET_DIR/clipa-menu"

# Create user config file only if not already present (preserves user edits).
clipa_write_default_config "$CONFIG_FILE"
clipa_load_config

# Configure PATH idempotently for shells actually present on this system
PATH_LINE='export PATH="$HOME/.local/bin:$PATH"'
SHELL_NAME="$(basename "${SHELL:-bash}")"
UPDATED_SHELL_RC=""

if [ -f "$HOME/.bashrc" ] || [ "$SHELL_NAME" = "bash" ]; then
    if ensure_line_in_file "$HOME/.bashrc" ".local/bin" "$PATH_LINE"; then
        UPDATED_SHELL_RC="$HOME/.bashrc"
    fi
fi

if [ -f "$HOME/.zshrc" ] || command -v zsh >/dev/null 2>&1; then
    if ensure_line_in_file "$HOME/.zshrc" ".local/bin" "$PATH_LINE"; then
        UPDATED_SHELL_RC="${UPDATED_SHELL_RC:-$HOME/.zshrc}"
    fi
fi

if [ -f "$CONFIG_DIR/fish/config.fish" ] || command -v fish >/dev/null 2>&1; then
    mkdir -p "$CONFIG_DIR/fish"
    if ensure_line_in_file "$CONFIG_DIR/fish/config.fish" ".local/bin" 'fish_add_path -g "$HOME/.local/bin"'; then
        UPDATED_SHELL_RC="${UPDATED_SHELL_RC:-$CONFIG_DIR/fish/config.fish}"
    fi
fi

if [ -f "$HOME/.profile" ]; then
    ensure_line_in_file "$HOME/.profile" ".local/bin" "$PATH_LINE" || true
fi

if [ -n "$UPDATED_SHELL_RC" ]; then
    echo "System PATH updated in $UPDATED_SHELL_RC."
fi

echo "Configuring background startup manager..."
cat <<EOF > "$AUTOSTART_DIR/clipa-monitor.desktop"
[Desktop Entry]
Type=Application
Exec=$TARGET_DIR/clipa-monitor
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
Name=Clipa Monitor
Comment=Lightweight cross-platform clipboard engine
EOF

echo "-------------------------------------------------------"
echo "Clipa Local Components Configured Successfully"
echo "Config file: $CONFIG_FILE (STORAGE_MODE=$STORAGE_MODE -> $ACTIVE_HISTORY_FILE)"
if [ "$IS_WAYLAND" -eq 1 ]; then
    echo "Wayland Environment: Setup is 100% complete."
elif [ -n "$CLIPNOTIFY_FOUND" ]; then
    echo "X11 Environment: Found clipnotify at $CLIPNOTIFY_FOUND (0% idle CPU mode ready)."
else
    echo "X11 Environment: 'clipnotify' not found — polling fallback (${POLL_INTERVAL}s) will be used."
    echo "Optional: Install or compile 'clipnotify' for 0% idle CPU event-driven mode."
fi
echo "-------------------------------------------------------"
echo "Things to do:"
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    if [ "$SHELL_NAME" = "zsh" ] && [ -f "$HOME/.zshrc" ]; then
        echo "1. Run: source ~/.zshrc"
    elif [ "$SHELL_NAME" = "fish" ]; then
        echo "1. Run: source \"$CONFIG_DIR/fish/config.fish\""
    else
        echo "1. Run: source ~/.bashrc"
    fi
    echo "2. Launch the daemon: clipa-monitor &"
    echo "3. Bind 'clipa-menu' to your [Super + V] shortcut."
else
    echo "1. Launch the daemon: clipa-monitor &"
    echo "2. Bind 'clipa-menu' to your [Super + V] shortcut."
fi
