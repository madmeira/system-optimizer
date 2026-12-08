#!/usr/bin/env bash
# target-aliases.sh - verifies canonical_target alias resolution in scripts/lib.sh
# and cross-script parity between target-inspect.sh and tool-drift-check.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=test-env.sh
source "$ROOT/tests/test-env.sh"
PY="$(so_real_python)"
[[ -n "$PY" ]] || { echo "FAIL - python3/python not found" >&2; exit 1; }

# shellcheck source=../scripts/lib.sh
source "$ROOT/scripts/lib.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home" "$WORK/appdata/Local" "$WORK/appdata/Roaming" "$WORK/emptybin" "$WORK/mockbin"

for b in bash sh env grep sed awk cat tr cut head tail wc dirname basename uname date mktemp sort rm mkdir printf chmod readlink realpath timeout cygpath; do
  p="$(type -P "$b" 2>/dev/null || true)"
  if [[ -n "$p" && -f "$p" ]]; then
    ln -sf "$p" "$WORK/emptybin/$(basename "$p")"
  fi
done
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    for dll in /usr/bin/*.dll /bin/*.dll; do
      [[ -f "$dll" ]] && cp -f "$dll" "$WORK/emptybin/"
    done
    ;;
esac

EMPTY_PATH="$WORK/emptybin"
ISOLATED_BASH="$WORK/emptybin/bash"
if ! env -i PATH="$EMPTY_PATH" "$ISOLATED_BASH" -c true >/dev/null 2>&1; then
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
      EMPTY_PATH="/usr/bin:/bin"
      ISOLATED_BASH="/usr/bin/bash"
      ;;
  esac
fi

run_isolated() {
  local path_val="$1"
  shift
  env -i "${SO_TEST_ENV[@]}" PATH="$path_val" HOME="$WORK/home" USERPROFILE="$WORK/home" \
    LOCALAPPDATA="$WORK/appdata/Local" APPDATA="$WORK/appdata/Roaming" LANG=C \
    SYSTEMROOT="${SYSTEMROOT:-}" WINDIR="${WINDIR:-}" MSYS2_ARG_CONV_EXCL="*" \
    "$ISOLATED_BASH" "$@"
}

# --- Suite 1: canonical_target exhaustive alias resolution ---
assert_canon() {
  local raw="$1" expected="$2" actual
  actual="$(canonical_target "$raw")"
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL - canonical_target '$raw': expected '$expected', got '$actual'" >&2
    exit 1
  fi
}

declare -A expected_aliases=(
  [github-cli]=gh
  [rtx]=mise
  [mise-en-place]=mise
  [sqlite]=sqlite3
  [py]=python
  [python3]=python
  [rust]=cargo
  [rustc]=cargo
  [pi-agent]=pi
  [agent]=pi
  [agy]=antigravity
  [antigravity-cli]=antigravity
  [antigravity-ide]=antigravity
  [nvim]=neovim
  [rg]=ripgrep
  [ctrld]=controld
  [fdfind]=fd
  [batcat]=bat
  [paru]=yay
  [pacman-contrib]=paccache
  [btop4win]=btop
  [powershell]=pwsh
  [wt]=windows-terminal
  [ffprobe]=ffmpeg
  [yt_dlp]=yt-dlp
  [ytdlp]=yt-dlp
  [chromium]=chrome
  [google-chrome]=chrome
  [google-chrome-stable]=chrome
  [msedge]=edge
  [microsoft-edge]=edge
  [microsoft-edge-stable]=edge
  [brave-browser]=brave
  [brave-bin]=brave
  [mozilla-firefox]=firefox
  [kde]=kde-plasma
  [plasmashell]=kde-plasma
  [kwin_wayland]=kde-plasma
  [kwin_x11]=kde-plasma
  [stremio-linux-shell]=stremio
  [stremio-shell]=stremio
  [stremio-shell-ng]=stremio
  [stremio-enhanced]=stremio
  [com.stremio.Stremio]=stremio
  [os]=system
  [hardening]=security
  [audit]=security
  [all]=full
  [sysctl]=kernel
  [disk]=storage
  [filesystem]=storage
  [swap]=memory
  [zram]=memory
  [governor]=cpu
  [power]=cpu
  [systemd]=boot
  [startup]=boot
  [ufw]=firewall
  [nftables]=firewall
  [firewalld]=firewall
  [sshd]=ssh
  [net]=network
  [systemd-security]=sandboxing
  [pkg-audit]=package-audit
  [supply-chain]=package-audit
)

for alias_name in "${!expected_aliases[@]}"; do
  assert_canon "$alias_name" "${expected_aliases[$alias_name]}"
done

assert_canon "ripgrep" "ripgrep"
assert_canon "baloo" "baloo"
assert_canon "unknown-future-tool" "unknown-future-tool"
[[ -z "$(canonical_target "")" ]] || { echo "FAIL - canonical_target on empty string was non-empty" >&2; exit 1; }
echo "ok   - canonical_target resolves all ${#expected_aliases[@]} aliases and preserves pass-throughs"

# --- Suite 2: Cross-script parity for github-cli, rtx, mise-en-place, sqlite, py ---
cat > "$WORK/mockbin/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "gh version 2.104.0"; elif [[ "${1:-}" == "config" ]]; then echo "telemetry git_protocol"; fi
EOF
cat > "$WORK/mockbin/mise" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "2026.11.0 linux-x64"; elif [[ "${1:-}" == "settings" ]]; then echo "download_cache = true"; fi
EOF
cat > "$WORK/mockbin/sqlite3" <<'EOF'
#!/usr/bin/env bash
echo "3.54.0 2026-10-01"
EOF
cat > "$WORK/mockbin/python3" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "Python 3.15.0"; fi
EOF
chmod +x "$WORK/mockbin/gh" "$WORK/mockbin/mise" "$WORK/mockbin/sqlite3" "$WORK/mockbin/python3"

issue18_args=(github-cli rtx mise-en-place sqlite py)
for arg in "${issue18_args[@]}"; do
  ins_present="$(run_isolated "$WORK/mockbin:$EMPTY_PATH" "$ROOT/scripts/target-inspect.sh" "$arg")"
  drift_present="$(run_isolated "$WORK/mockbin:$EMPTY_PATH" "$ROOT/scripts/tool-drift-check.sh" --json "$arg")"
  if ! grep -qE '^(Status: INSTALLED|Binary: /)' <<< "$ins_present" || grep -qE '^(Binary: Not installed|Status: NOT FOUND IN PATH)' <<< "$ins_present"; then
    echo "FAIL - target-inspect '$arg' did not report installed with mockbin" >&2
    exit 1
  fi
  "$PY" - "$arg" "$drift_present" <<'PYEOF'
import json, sys
arg, raw = sys.argv[1], sys.argv[2]
d = json.loads(raw)
t = d["targets"][0]
assert t["installed"] is True, f"drift-check '{arg}' expected installed=True, got {t}"
PYEOF

  ins_absent="$(run_isolated "$EMPTY_PATH" "$ROOT/scripts/target-inspect.sh" "$arg")"
  drift_absent="$(run_isolated "$EMPTY_PATH" "$ROOT/scripts/tool-drift-check.sh" --json "$arg")"
  if ! grep -qE '^(Status: NOT FOUND IN PATH|Binary: Not installed)' <<< "$ins_absent" || grep -q '^Status: INSTALLED' <<< "$ins_absent"; then
    echo "FAIL - target-inspect '$arg' did not report not installed in empty PATH" >&2
    exit 1
  fi
  "$PY" - "$arg" "$drift_absent" <<'PYEOF'
import json, sys
arg, raw = sys.argv[1], sys.argv[2]
d = json.loads(raw)
t = d["targets"][0]
assert t["installed"] is False, f"drift-check '{arg}' expected installed=False, got {t}"
assert not any("Unrecognized target" in f for f in t["findings"]), f"drift-check '{arg}' reported Unrecognized target: {t}"
PYEOF
done
echo "ok   - cross-script parity verified for github-cli, rtx, mise-en-place, sqlite, py"
echo "target-aliases: 2 suites passed"
