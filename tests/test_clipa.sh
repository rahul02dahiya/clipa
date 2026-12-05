#!/usr/bin/env bash
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0
FAIL=0

pass() {
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$1"
}

fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1" >&2
}

assert_eq() {
    local actual="$1" expected="$2" label="$3"
    if [ "$actual" = "$expected" ]; then
        pass "$label"
    else
        fail "$label (expected $(printf '%q' "$expected"), got $(printf '%q' "$actual"))"
    fi
}

assert_file_contains() {
    local file="$1" needle="$2" label="$3"
    if grep -Fq -- "$needle" "$file" 2>/dev/null; then
        pass "$label"
    else
        fail "$label (missing $(printf '%q' "$needle") in $file)"
    fi
}

make_sandbox() {
    mktemp -d
}

# Create a minimal mock environment with standard POSIX utilities symlinked
init_mock_bin() {
    local bin_dir="$1"
    mkdir -p "$bin_dir"
    local tool
    for tool in bash sh awk sed grep tac cat tr printf rm mv cp mkdir chmod touch tail head wc id sleep mktemp basename dirname stat df; do
        local found
        found="$(command -v "$tool" 2>/dev/null || true)"
        if [ -n "$found" ] && [ ! -e "$bin_dir/$tool" ]; then
            ln -s "$found" "$bin_dir/$tool"
        fi
    done
}

# -----------------------------------------------------------------------------
# 1. Monitor: --save-stdin encoding, flags, backslashes, lock, dedup, capping
# -----------------------------------------------------------------------------
test_monitor_save_stdin() {
    local sb
    sb="$(make_sandbox)"
    local hist="$sb/history.txt"
    local rt="$sb/rt"
    mkdir -p "$rt"

    # Empty input ignored
    printf '' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    if [ ! -s "$hist" ]; then
        pass "monitor: empty input ignored"
    else
        fail "monitor: empty input should be ignored"
    fi

    # Flag-like input (-n, -e) and backslashes saved literally
    printf '%s' '-n' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    printf '%s' 'foo\nbar\t%s' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    printf 'line1\r\nline2\r\nline3' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null

    local l1 l2 l3
    l1="$(sed -n '1p' "$hist")"
    l2="$(sed -n '2p' "$hist")"
    l3="$(sed -n '3p' "$hist")"
    assert_eq "$l1" '-n' "monitor: saves -n literally"
    assert_eq "$l2" 'foo\nbar\t%s' "monitor: preserves backslashes and %s"
    assert_eq "$l3" 'line1[NEWLINE_PLACEHOLDER]line2[NEWLINE_PLACEHOLDER]line3' "monitor: flattens CRLF multiline"

    # Lock file prevents saving
    local lock="$rt/clipa-$(id -u).lock"
    touch "$lock"
    printf '%s' 'blocked' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    rm -f "$lock"
    if ! grep -Fq 'blocked' "$hist"; then
        pass "monitor: lock file prevents anti-loop write"
    else
        fail "monitor: lock file did not block write"
    fi

    # Deduplication moves older match to newest
    printf '%s' '-n' | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    local count last
    count="$(wc -l < "$hist" | tr -d ' ')"
    last="$(tail -n 1 "$hist")"
    assert_eq "$count" "3" "monitor: dedup keeps total unique lines"
    assert_eq "$last" '-n' "monitor: dedup moves entry to newest"

    # Max history cap
    local i
    for i in 1 2 3 4 5; do
        printf 'item-%s' "$i" | HOME="$sb" XDG_RUNTIME_DIR="$rt" CLIPA_HISTORY_FILE="$hist" CLIPA_MAX_HISTORY=4 "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    done
    count="$(wc -l < "$hist" | tr -d ' ')"
    assert_eq "$count" "4" "monitor: enforces CLIPA_MAX_HISTORY=4"
    assert_eq "$(sed -n '1p' "$hist")" "item-2" "monitor: drops oldest entry when capped"

    rm -rf "$sb"
}

# -----------------------------------------------------------------------------
# 2. Monitor: display server detection & X11 clipnotify / polling fallback / Wayland
# -----------------------------------------------------------------------------
test_monitor_backends() {
    local sb
    sb="$(make_sandbox)"
    local rt="$sb/rt"
    local bin="$sb/bin"
    mkdir -p "$rt" "$sb/.local/bin"
    init_mock_bin "$bin"

    # 2a: Headless (no WAYLAND_DISPLAY, no DISPLAY) fails clearly
    local out rc
    out="$(env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" "$REPO_DIR/clipa-monitor" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        pass "monitor: headless fails cleanly (exit $rc)"
    else
        fail "monitor: headless should fail"
    fi

    # 2b: X11 with clipnotify in $PATH (not ~/.local/bin) + xclip
    cat > "$bin/clipnotify" <<'EOF'
#!/usr/bin/env bash
count_file="${MOCK_DIR}/cn_count"
n=0
[ -f "$count_file" ] && n=$(cat "$count_file")
n=$((n + 1))
echo "$n" > "$count_file"
[ "$n" -le 1 ] && exit 0
exit 1
EOF
    cat > "$bin/xclip" <<'EOF'
#!/usr/bin/env bash
printf '%s' 'from-path-clipnotify'
EOF
    chmod +x "$bin/clipnotify" "$bin/xclip"

    env -i MOCK_DIR="$sb" PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" DISPLAY=":0" \
        CLIPA_HISTORY_FILE="$sb/h_cn.txt" "$REPO_DIR/clipa-monitor" >/dev/null 2>&1
    assert_eq "$(cat "$sb/h_cn.txt")" "from-path-clipnotify" "monitor: X11 finds clipnotify in PATH"

    # 2c: X11 WITHOUT clipnotify falls back to polling with xsel (no xclip)
    rm -f "$bin/clipnotify" "$bin/xclip"
    cat > "$bin/xsel" <<'EOF'
#!/usr/bin/env bash
count_file="${MOCK_DIR}/xsel_count"
n=0
[ -f "$count_file" ] && n=$(cat "$count_file")
n=$((n + 1))
echo "$n" > "$count_file"
if [ "$n" -eq 1 ]; then
    printf '%s' 'from-xsel-poll'
    exit 0
fi
printf "Error: Can't open display: :0\n" >&2
exit 1
EOF
    chmod +x "$bin/xsel"

    env -i MOCK_DIR="$sb" PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" DISPLAY=":0" \
        CLIPA_NO_CLIPNOTIFY="1" CLIPA_POLL_INTERVAL="0.02" CLIPA_HISTORY_FILE="$sb/h_xsel.txt" \
        "$REPO_DIR/clipa-monitor" >/dev/null 2>&1
    assert_eq "$(cat "$sb/h_xsel.txt")" "from-xsel-poll" "monitor: X11 polling fallback works with xsel"

    # 2d: Wayland mode via XDG_SESSION_TYPE=wayland + socket fallback
    rm -f "$bin/xsel"
    if command -v python3 >/dev/null 2>&1; then
        python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.bind('$rt/wayland-0')"
    else
        touch "$rt/wayland-0"
    fi
    cat > "$bin/wl-paste" <<'EOF'
#!/usr/bin/env bash
# Simulate wl-paste --watch passing clipboard payload to watcher command
shift 3 # --type text --watch
printf 'wayland-line1\nwayland-line2' | "$@"
EOF
    cat > "$bin/wl-copy" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
EOF
    chmod +x "$bin/wl-paste" "$bin/wl-copy"

    env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" XDG_SESSION_TYPE="wayland" \
        CLIPA_HISTORY_FILE="$sb/h_wl.txt" "$REPO_DIR/clipa-monitor" >/dev/null 2>&1
    assert_eq "$(cat "$sb/h_wl.txt")" 'wayland-line1[NEWLINE_PLACEHOLDER]wayland-line2' "monitor: Wayland socket detection and watch works"

    # 2e: Wayland compositor without data-control falls back to X11 if DISPLAY available
    cat > "$bin/wl-paste" <<'EOF'
#!/usr/bin/env bash
echo "Compositor doesn't support the data-control protocol" >&2
exit 1
EOF
    cat > "$bin/xclip" <<'EOF'
#!/usr/bin/env bash
count_file="${MOCK_DIR}/xwl_count"
n=0
[ -f "$count_file" ] && n=$(cat "$count_file")
n=$((n + 1))
echo "$n" > "$count_file"
if [ "$n" -eq 1 ]; then
    printf '%s' 'xwayland-fallback'
    exit 0
fi
printf "Error: Can't open display: :0\n" >&2
exit 1
EOF
    chmod +x "$bin/wl-paste" "$bin/xclip"

    env -i MOCK_DIR="$sb" PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" WAYLAND_DISPLAY="wayland-0" DISPLAY=":0" \
        CLIPA_NO_CLIPNOTIFY="1" CLIPA_POLL_INTERVAL="0.02" CLIPA_HISTORY_FILE="$sb/h_xwl.txt" \
        "$REPO_DIR/clipa-monitor" >/dev/null 2>&1
    assert_eq "$(cat "$sb/h_xwl.txt")" "xwayland-fallback" "monitor: Wayland unsupported falls back to X11"

    rm -rf "$sb"
}

# -----------------------------------------------------------------------------
# 3. Menu: rofi + dmenu/wofi fallback, literal decoding, flags, wipe, lock cleanup
# -----------------------------------------------------------------------------
test_menu_backends() {
    local sb
    sb="$(make_sandbox)"
    local rt="$sb/rt"
    local bin="$sb/bin"
    local hist="$sb/history.txt"
    mkdir -p "$rt"
    init_mock_bin "$bin"

    # Mock xclip to capture written clipboard payload verbatim
    cat > "$bin/xclip" <<'EOF'
#!/usr/bin/env bash
cat > "${MOCK_CLIP}"
EOF
    chmod +x "$bin/xclip"

    # 3a: rofi selects flag-like & backslash & multiline items accurately
    printf '%s\n' '-e' 'path\nliteral\t%s' 'alpha[NEWLINE_PLACEHOLDER]beta' > "$hist"

    cat > "$bin/rofi" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    if [ "$arg" = "-e" ]; then
        exit 0
    fi
done
cat > /dev/null
printf '%s' "$MOCK_SELECT"
EOF
    chmod +x "$bin/rofi"

    env -i MOCK_CLIP="$sb/clip.out" MOCK_SELECT='-e' PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    assert_eq "$(cat "$sb/clip.out")" '-e' "menu(rofi): copies -e literally without echo flag corruption"

    env -i MOCK_CLIP="$sb/clip.out" MOCK_SELECT='path\nliteral\t%s' PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    assert_eq "$(cat "$sb/clip.out")" 'path\nliteral\t%s' "menu(rofi): preserves literal backslashes and %s"

    env -i MOCK_CLIP="$sb/clip.out" MOCK_SELECT='alpha[NEWLINE_PLACEHOLDER]beta' PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    assert_eq "$(cat "$sb/clip.out")" $'alpha\nbeta' "menu(rofi): decodes multiline placeholders"

    # Lock file must be cleaned up
    if [ ! -e "$rt/clipa-$(id -u).lock" ]; then
        pass "menu(rofi): cleans up lock file"
    else
        fail "menu(rofi): left lock file behind"
    fi

    # 3b: rofi Alt+c clears history when confirmed Yes
    cat > "$bin/rofi" <<'EOF'
#!/usr/bin/env bash
if grep -q "Wipe all" <<< "$*"; then
    cat > /dev/null
    printf 'Yes'
    exit 0
fi
for arg in "$@"; do
    if [ "$arg" = "-e" ]; then exit 0; fi
done
cat > /dev/null
exit 10
EOF
    chmod +x "$bin/rofi"
    env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" \
        "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    if [ ! -s "$hist" ]; then
        pass "menu(rofi): Alt+c wipes history"
    else
        fail "menu(rofi): Alt+c failed to wipe history"
    fi

    # 3c: dmenu fallback when rofi is absent
    rm -f "$bin/rofi"
    printf '%s\n' 'first' 'second[NEWLINE_PLACEHOLDER]line' > "$hist"
    cat > "$bin/dmenu" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
printf '%s' "$MOCK_SELECT"
EOF
    chmod +x "$bin/dmenu"

    env -i MOCK_CLIP="$sb/clip.out" MOCK_SELECT='second[NEWLINE_PLACEHOLDER]line' PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    assert_eq "$(cat "$sb/clip.out")" $'second\nline' "menu(dmenu): fallback launcher works"

    # 3d: dmenu fallback clear history option
    # Simulate Yes on confirmation prompt
    cat > "$bin/dmenu" <<'EOF'
#!/usr/bin/env bash
if grep -q "Wipe" <<< "$*"; then
    cat > /dev/null
    printf 'Yes'
else
    cat > /dev/null
    printf '[Clear Clipboard History]'
fi
EOF
    chmod +x "$bin/dmenu"
    env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" DISPLAY=":0" CLIPA_HISTORY_FILE="$hist" \
        "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    if [ ! -s "$hist" ]; then
        pass "menu(dmenu): clear history option works"
    else
        fail "menu(dmenu): clear history failed"
    fi

    rm -rf "$sb"
}

# -----------------------------------------------------------------------------
# 4. setup.sh: multi-distro detection, non-destructive rc, idempotency
# -----------------------------------------------------------------------------
test_setup_sh() {
    local sb
    sb="$(make_sandbox)"
    local bin="$sb/bin"
    init_mock_bin "$bin"

    # Simulate Arch Linux X11 with xclip + rofi, NO clipnotify, NO zsh
    cat > "$sb/os-release" <<'EOF'
ID=arch
NAME="Arch Linux"
EOF
    touch "$sb/.bashrc"
    cat > "$bin/xclip" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat > "$bin/rofi" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin/xclip" "$bin/rofi"

    local out
    out="$(cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" CLIPA_OS_RELEASE="$sb/os-release" ./setup.sh 2>&1)"
    local rc=$?
    assert_eq "$rc" "0" "setup.sh: succeeds on X11 without clipnotify (polling fallback)"
    if [ ! -e "$sb/.zshrc" ]; then
        pass "setup.sh: does not create orphan ~/.zshrc"
    else
        fail "setup.sh: created ~/.zshrc even though zsh is absent"
    fi
    assert_file_contains "$sb/.bashrc" '.local/bin' "setup.sh: adds ~/.local/bin to .bashrc"
    assert_file_contains "$sb/.config/autostart/clipa-monitor.desktop" "$sb/.local/bin/clipa-monitor" "setup.sh: creates autostart entry"

    # Idempotency check
    (cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" CLIPA_OS_RELEASE="$sb/os-release" ./setup.sh >/dev/null 2>&1)
    local path_lines
    path_lines="$(grep -c '.local/bin' "$sb/.bashrc")"
    assert_eq "$path_lines" "1" "setup.sh: PATH line is idempotent across re-runs"

    # Missing deps on Fedora outputs dnf command
    rm -f "$bin/xclip"
    cat > "$sb/os-release" <<'EOF'
ID=fedora
NAME="Fedora Linux"
EOF
    cat > "$bin/dnf" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin/dnf"
    out="$(cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" CLIPA_OS_RELEASE="$sb/os-release" ./setup.sh 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'dnf install' <<< "$out"; then
        pass "setup.sh: prints dnf command on Fedora when deps missing"
    else
        fail "setup.sh: expected dnf hint on Fedora (rc=$rc, out=$out)"
    fi

    # Missing deps on Alpine outputs apk command
    rm -f "$bin/dnf"
    cat > "$sb/os-release" <<'EOF'
ID=alpine
NAME="Alpine Linux"
EOF
    cat > "$bin/apk" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin/apk"
    out="$(cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" CLIPA_OS_RELEASE="$sb/os-release" ./setup.sh 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'apk add' <<< "$out"; then
        pass "setup.sh: prints apk command on Alpine when deps missing"
    else
        fail "setup.sh: expected apk hint on Alpine (rc=$rc, out=$out)"
    fi

    # Missing deps on Arch outputs pacman command
    rm -f "$bin/apk"
    cat > "$sb/os-release" <<'EOF'
ID=arch
NAME="Arch Linux"
EOF
    cat > "$bin/pacman" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin/pacman"
    out="$(cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" CLIPA_OS_RELEASE="$sb/os-release" ./setup.sh 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'pacman -S' <<< "$out"; then
        pass "setup.sh: prints pacman command on Arch when deps missing"
    else
        fail "setup.sh: expected pacman hint on Arch (rc=$rc, out=$out)"
    fi

    # Single-instance guard in monitor blocks duplicate active PID
    local rt2="$sb/rt2"
    mkdir -p "$rt2"
    sleep 5 &
    local bg_pid=$!
    printf '%s\n' "$bg_pid" > "$rt2/clipa-monitor-$(id -u).pid"
    out="$(env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt2" "$REPO_DIR/clipa-monitor" 2>&1)"
    rc=$?
    kill "$bg_pid" 2>/dev/null || true
    wait "$bg_pid" 2>/dev/null || true
    if [ "$rc" -ne 0 ] && grep -q 'already running' <<< "$out"; then
        pass "monitor: single-instance guard blocks duplicate daemon"
    else
        fail "monitor: single-instance guard did not block duplicate (rc=$rc)"
    fi

    rm -rf "$sb"
}

# -----------------------------------------------------------------------------
# 5. Config file: memory vs file storage modes, hot reload, safe parsing, permissions
# -----------------------------------------------------------------------------
test_config_modes() {
    local sb
    sb="$(make_sandbox)"
    local rt="$sb/rt"
    local cfg_dir="$sb/.config/clipa"
    local cfg="$cfg_dir/config"
    local bin="$sb/bin"
    mkdir -p "$rt" "$cfg_dir"
    init_mock_bin "$bin"

    # 5a: Default setup.sh creates config file without clobbering existing edits
    cat > "$sb/os-release" <<'EOF'
ID=arch
NAME="Arch Linux"
EOF
    cat > "$bin/xclip" <<'EOF'
#!/usr/bin/env bash
cat > "${MOCK_CLIP:-/dev/null}"
EOF
    cat > "$bin/rofi" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    if [ "$arg" = "-e" ]; then exit 0; fi
done
cat > /dev/null
printf '%s' "${MOCK_SELECT:-}"
EOF
    chmod +x "$bin/xclip" "$bin/rofi"

    (cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" XDG_RUNTIME_DIR="$rt" CLIPA_OS_RELEASE="$sb/os-release" \
        ./setup.sh >/dev/null 2>&1)

    if [ -f "$cfg" ]; then
        pass "config: setup.sh creates default config file"
    else
        fail "config: setup.sh did not create $cfg"
    fi
    assert_file_contains "$cfg" "STORAGE_MODE=" "config: includes STORAGE_MODE option"

    # Preserve user custom config across re-runs of setup.sh
    sed 's/^STORAGE_MODE=.*/STORAGE_MODE=file/' "$cfg" > "$cfg.tmp" && mv "$cfg.tmp" "$cfg"
    (cd "$REPO_DIR" && env -i PATH="$bin" HOME="$sb" SHELL="/bin/bash" DISPLAY=":0" \
        XDG_CONFIG_HOME="$sb/.config" XDG_RUNTIME_DIR="$rt" CLIPA_OS_RELEASE="$sb/os-release" \
        ./setup.sh >/dev/null 2>&1)
    assert_file_contains "$cfg" "STORAGE_MODE=file" "config: setup.sh preserves existing user config on re-run"

    # 5b: STORAGE_MODE=file writes to HISTORY_FILE
    cat > "$cfg" <<EOF
STORAGE_MODE=file
HISTORY_FILE="$sb/disk-history.txt"
MEMORY_FILE="$rt/mem-history.txt"
MAX_HISTORY=50
EOF
    printf '%s' 'saved-on-disk' | env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        CLIPA_CONFIG_FILE="$cfg" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    assert_eq "$(cat "$sb/disk-history.txt" 2>/dev/null || true)" "saved-on-disk" "config: STORAGE_MODE=file writes to disk file"
    if [ ! -e "$rt/mem-history.txt" ]; then
        pass "config: STORAGE_MODE=file does not touch memory file"
    else
        fail "config: STORAGE_MODE=file should not write memory file"
    fi

    # 5c: Switch config to STORAGE_MODE=memory after installation -> monitor & menu both switch
    cat > "$cfg" <<EOF
STORAGE_MODE=memory
HISTORY_FILE="$sb/disk-history.txt"
MEMORY_FILE="$rt/mem-history.txt"
MAX_HISTORY=50
EOF
    printf '%s' 'saved-in-memory' | env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        CLIPA_CONFIG_FILE="$cfg" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    assert_eq "$(cat "$rt/mem-history.txt" 2>/dev/null || true)" "saved-in-memory" "config: STORAGE_MODE=memory writes to memory path"
    assert_eq "$(cat "$sb/disk-history.txt" 2>/dev/null || true)" "saved-on-disk" "config: STORAGE_MODE=memory stops writing disk file"

    # Menu reads from the active storage mode (memory)
    env -i MOCK_CLIP="$sb/clip.out" MOCK_SELECT="saved-in-memory" PATH="$bin" HOME="$sb" \
        XDG_RUNTIME_DIR="$rt" DISPLAY=":0" CLIPA_CONFIG_FILE="$cfg" \
        "$REPO_DIR/clipa-menu" >/dev/null 2>&1
    assert_eq "$(cat "$sb/clip.out" 2>/dev/null || true)" "saved-in-memory" "config: clipa-menu retrieves from active memory storage"

    # 5d: Safe config parser does NOT execute injected shell commands
    cat > "$cfg" <<EOF
STORAGE_MODE=memory
MEMORY_FILE="$rt/mem-safe.txt"
\$(touch $sb/pwned)
FAKE_KEY=\`touch $sb/pwned2\`
EOF
    printf '%s' 'safe-entry' | env -i PATH="$bin" HOME="$sb" XDG_RUNTIME_DIR="$rt" \
        CLIPA_CONFIG_FILE="$cfg" "$REPO_DIR/clipa-monitor" --save-stdin 2>/dev/null
    if [ ! -e "$sb/pwned" ] && [ ! -e "$sb/pwned2" ]; then
        pass "config: safe parser blocks shell command execution"
    else
        fail "config: unsafe evaluation executed shell command from config!"
    fi

    # 5e: Invalid STORAGE_MODE falls back safely to memory, and file permissions are 0600
    local perm
    perm="$(stat -c '%a' "$rt/mem-safe.txt" 2>/dev/null || true)"
    assert_eq "$perm" "600" "config: history file created with private 0600 permissions"

    rm -rf "$sb"
}

test_monitor_save_stdin
test_monitor_backends
test_menu_backends
test_setup_sh
test_config_modes

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
