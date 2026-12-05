# Clipa

Clipa is a lightweight, resource-efficient clipboard history manager designed for Linux environments. It brings a persistent multi-copy experience similar to the "Windows + V" shortcut to your Linux desktop. 

The project features a dual-engine design optimized to work efficiently across both modern Wayland and classic X11 display servers with minimal memory and CPU footprints.

## Features

* **Multi-Line Support**: Seamlessly captures paragraphs and code snippets, preserving original formatting and structural spacing.
* **Dual Display Server Support**: Utilizes zero-latency native event listeners on Wayland and event-driven triggers via [clipnotify](https://github.com/cdown/clipnotify) on X11.
* **Searchable UI Interface**: Leverages [rofi](https://github.com/davatorium/rofi) for an instantaneous, text-filtered popup interface.
* **History Management**: Includes a secure clear-history pipeline triggered by a custom keybinding (`Alt + c`) with built-in confirmation toggles.
* **Non-Root Execution**: Installs directly into the user space directory (`~/.local/bin/`), avoiding unwanted global system pollution.

## Directory Structure

Ensure your local repository contains the following files before launching the installation process:

```text
├── clipa-lib       # Shared config, storage path, and display helpers
├── clipa-monitor   # Background clipboard event listener daemon
├── clipa-menu      # Graphical search and selection interface
├── setup.sh        # Universal Linux setup script
└── tests/          # Automated test suite
```

## Prerequisites

Clipa relies on minimal native tools depending on your display platform:
* **Wayland**: [wl-clipboard](https://github.com/bugaevc/wl-clipboard) (`wl-paste`, `wl-copy`) + a launcher (`rofi`, `wofi`, `fuzzel`, or `dmenu`)
* **X11 / Xorg**: `xclip` or `xsel` + a launcher (`rofi`, `dmenu`, `wofi`, or `fuzzel`), plus [clipnotify](https://github.com/cdown/clipnotify) (recommended for 0% idle CPU; Clipa automatically falls back to lightweight polling if `clipnotify` is not installed)

The `setup.sh` installer automatically detects your distribution (`apt`, `pacman`, `dnf`, `zypper`, `apk`, `xbps-install`, `nix`), active display server, and shell (`bash`, `zsh`, `fish`), verifies dependencies, and prints the exact install command if anything is missing.

### Quick Dependency Install by Distro

* **Arch Linux / Manjaro / EndeavourOS:**
  * X11: `sudo pacman -S --needed rofi xclip clipnotify`
  * Wayland: `sudo pacman -S --needed rofi wl-clipboard` *(or `wofi` / `fuzzel` instead of `rofi`)*
* **Debian / Ubuntu / Kali / Mint:**
  * X11: `sudo apt update && sudo apt install -y rofi xclip` *(see optional `clipnotify` build guide below)*
  * Wayland: `sudo apt update && sudo apt install -y rofi wl-clipboard`
* **Fedora / RHEL:**
  * X11: `sudo dnf install -y rofi xclip`
  * Wayland: `sudo dnf install -y rofi wl-clipboard`
* **Alpine Linux:**
  * X11: `sudo apk add rofi xclip`
  * Wayland: `sudo apk add wofi wl-clipboard`

## Installation

1. Clone or copy the project files to a local directory.
2. Grant execution privileges to the installer script:
   ```bash
   chmod +x setup.sh
   ```
3. Run the installer script:
   ```bash
   ./setup.sh
   ```
4. Refresh your shell profile if `~/.local/bin` was just added (`source ~/.bashrc`, `source ~/.zshrc`, or restart your terminal).

## Configuration (`~/.config/clipa/config`)

`setup.sh` creates `~/.config/clipa/config` on first install (and never overwrites it on re-runs). You can edit it anytime—changes apply automatically on the next copy or menu launch without reinstalling or restarting `clipa-monitor`:

```ini
# Storage backend:
#   memory - Save clips in RAM (tmpfs: zero disk writes, fastest retrieval, cleared on reboot)
#   file   - Save clips to a persistent file on disk
STORAGE_MODE=memory

# File path used when STORAGE_MODE=file
HISTORY_FILE="$HOME/.clipboard_history.txt"

# Optional override path when STORAGE_MODE=memory (empty = auto tmpfs)
MEMORY_FILE=""

# Maximum number of clipboard entries to retain (0 = unlimited)
MAX_HISTORY=500

# Polling interval in seconds (only used on X11 when clipnotify is not installed)
POLL_INTERVAL=0.5

# Launcher backend: auto | rofi | wofi | fuzzel | dmenu
MENU_BACKEND=auto
```

* **`memory` mode (default):** Stores clipboard history in kernel RAM (`tmpfs` under `$XDG_RUNTIME_DIR` or `/dev/shm` with `0600` permissions) with zero SSD/HDD writes and sub-millisecond retrieval.
* **`file` mode:** Stores clipboard history persistently on disk (`HISTORY_FILE`) across reboots.

## Testing

Run the automated test suite across Wayland, X11, launcher fallbacks, encoding edge cases, and multi-distro `setup.sh` simulation:
```bash
./tests/test_clipa.sh
```

---

## Clipnotify Guide (X11 Environments)

[clipnotify](https://github.com/cdown/clipnotify) hooks directly into the low-level X11 `XFixes` framework so `clipa-monitor` stays at 0% idle CPU until a copy event fires. *(If `clipnotify` is not installed, `clipa-monitor` still works automatically using lightweight polling.)*

### Arch Linux (Official Repository)

On Arch Linux, `clipnotify` is available directly in the `extra` repository:
```bash
sudo pacman -S --needed clipnotify
```

### Method A: Compile & Install Globally (Debian/Ubuntu/Fedora, Requires Sudo)

1. Install build tools and X11/Xfixes development headers:
   * **Debian/Ubuntu/Kali:** `sudo apt update && sudo apt install -y build-essential libx11-dev libxfixes-dev libxtst-dev git`
   * **Fedora:** `sudo dnf install -y gcc make libX11-devel libXfixes-devel git`
2. Fetch and compile `clipnotify`:
   ```bash
   git clone https://github.com/cdown/clipnotify.git
   cd clipnotify
   make
   sudo make install
   ```
3. Confirm it is on your `PATH`:
   ```bash
   which clipnotify
   ```
   *Expected output: `/usr/local/bin/clipnotify` or `/usr/bin/clipnotify`*

### Method B: Portable User-Space Build (No Sudo)

If `gcc`, `libX11`, and `libXfixes` headers are already installed on the machine:
```bash
git clone https://github.com/cdown/clipnotify.git
cd clipnotify
gcc clipnotify.c -o clipnotify -lX11 -lXfixes
cp clipnotify ~/.local/bin/
chmod +x ~/.local/bin/clipnotify
```
---

## System Configuration & Keybindings (`Super + V` / `Win + V`)

To emulate the "Windows + V" clipboard menu, bind `~/.local/bin/clipa-menu` to `Super + V` in your desktop environment or window manager:

### i3wm (Arch Linux / X11)
1. Ensure autostart runs (either via `dex` or an explicit `exec` line in `~/.config/i3/config`):
   ```i3config
   exec --no-startup-id dex --autostart --environment i3
   # Or, if you don't use dex:
   # exec --no-startup-id ~/.local/bin/clipa-monitor
   ```
2. By default, i3 binds `$mod+v` (`Win + V`) to `split v`. Move or remove `bindsym $mod+v split v` in `~/.config/i3/config` (e.g. rebind it to `$mod+Shift+v` or `$mod+b`), then add:
   ```i3config
   bindsym $mod+v exec --no-startup-id $HOME/.local/bin/clipa-menu
   ```
3. Reload i3 with **`$mod + Shift + c`** (or `i3-msg reload`).

### Sway / Hyprland (Wayland)
* **Hyprland (`~/.config/hypr/hyprland.conf`):**
  ```ini
  exec-once = ~/.local/bin/clipa-monitor
  bind = $mainMod, V, exec, ~/.local/bin/clipa-menu
  ```
* **Sway (`~/.config/sway/config`):**
  ```swayconfig
  exec ~/.local/bin/clipa-monitor
  bindsym $mod+v exec ~/.local/bin/clipa-menu
  ```

### XFCE Desktop Integration (Kali / Xubuntu)
1. Navigate to **Applications** -> **Settings** -> **Keyboard**.
2. Select the **Application Shortcuts** tab and click **Add**.
3. Set Command to: `clipa-menu` (or `~/.local/bin/clipa-menu`).
4. Click **OK** and press **`Super + V`**.

### GNOME Desktop Integration (Ubuntu / Fedora)
1. Open **Settings** -> **Keyboard** -> **Keyboard Shortcuts** -> **View and Customise Shortcuts** -> **Custom Shortcuts**.
2. Add a shortcut with **Name**: `Clipa Menu`, **Command**: `clipa-menu`, **Shortcut**: `Super + V`.

### KDE Plasma
1. Open **System Settings** -> **Shortcuts** -> **Add New** -> **Command or Script...**
2. Set the command to `~/.local/bin/clipa-menu` and assign **`Meta + V`**.

---

## Troubleshooting

* **`Win + V` doesn't open `clipa-menu` in i3:** Check `~/.config/i3/config` for an existing `bindsym $mod+v split v` binding and replace/move it, then run `i3-msg reload`.
* **Daemon doesn't start after login on a window manager:** Minimal WMs (like `dwm`, `bspwm`, or `i3` without `dex`) ignore `~/.config/autostart/*.desktop`. Add `~/.local/bin/clipa-monitor &` to your `~/.xinitrc` or WM startup config.
* **`clipa-menu` says `No supported launcher found`:** Install any of `rofi`, `wofi`, `fuzzel`, or `dmenu`, or set `CLIPA_MENU` to your preferred launcher.
* **Clipboard entries aren't being captured on Wayland:** Ensure `wl-clipboard` is installed. If your compositor blocks `wlr-data-control` and XWayland (`DISPLAY`) is active, `clipa-monitor` automatically falls back to X11 monitoring (`xclip` or `xsel`).
