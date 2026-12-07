# shellcheck shell=bash
# lib.sh - helpers shared by the scripts in this folder. Source it; do not run it.
set -euo pipefail

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "lib.sh is a library: source it from another script in scripts/." >&2
  exit 1
fi

is_windows() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*|Windows_NT*) return 0 ;;
  esac
  [[ -n "${WINDIR:-}" || ( -n "${OS:-}" && "$OS" == "Windows_NT" ) ]]
}

# Run a PowerShell command and print its output without carriage returns (PowerShell ends lines with
# CRLF, and a stray \r garbles text output). With pipefail a PowerShell failure is still reported.
run_ps() {
  local ps
  if command -v pwsh >/dev/null 2>&1; then
    ps=pwsh
  elif command -v powershell.exe >/dev/null 2>&1; then
    ps=powershell.exe
  elif command -v powershell >/dev/null 2>&1; then
    ps=powershell
  else
    return 1
  fi
  "$ps" -NoProfile -NonInteractive -Command "$1" | tr -d '\r'
}

# powercfg prints "<label>: <GUID>  (<plan name>)". Print the plan name; without parentheses, print the input.
power_plan_name() {
  local raw="$1"
  if [[ "$raw" =~ \(([^\)]*)\)[[:space:]]*$ ]]; then printf '%s' "${BASH_REMATCH[1]}"; else printf '%s' "$raw"; fi
}

# JSON helpers: never emit an invented value.
json_num()  { if [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; then printf '%s' "$1"; else printf 'null'; fi; }
json_bool() { case "$1" in true|false) printf '%s' "$1" ;; *) printf '"unknown"' ;; esac; }
# Escape a text value for use inside a JSON string: newlines and tabs become spaces, other control
# characters are dropped, then backslash first and quote second.
json_str()  { printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '\000-\010\013\014\016-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# Print a JSON array of strings from the arguments (each one escaped with json_str).
to_json_arr() {
  local arr=("$@") json="[" i
  if [[ ${#arr[@]} -eq 0 ]]; then
    echo "[]"
    return
  fi
  for i in "${!arr[@]}"; do
    json+="\"$(json_str "${arr[i]}")\""
    [[ $i -lt $((${#arr[@]} - 1)) ]] && json+=", "
  done
  json+="]"
  echo "$json"
}

# Print the parent disk of a block device (nvme0n1p2 -> nvme0n1, mmcblk0p1 -> mmcblk0, sda1 -> sda).
# Uses lsblk when it knows the device, otherwise a name pattern. A whole disk is returned unchanged.
parent_disk() {
  local dev="${1#/dev/}" parent=""
  if command -v lsblk >/dev/null 2>&1; then
    parent="$(lsblk -no pkname "/dev/$dev" 2>/dev/null | head -n 1 || true)"
  fi
  if [[ -z "$parent" ]]; then
    parent="$(printf '%s' "$dev" | sed -E 's#^(nvme[0-9]+n[0-9]+|mmcblk[0-9]+)p[0-9]+$#\1#; s#^([sv]d[a-z]+)[0-9]+$#\1#')"
  fi
  printf '%s' "$parent"
}

# Run a command and print the first line of its output, or the default when it prints nothing.
# Never fails. Use it instead of $(cmd || echo default): systemctl is-active prints "inactive" AND
# exits 3, so the fallback echo would add a second line.
first_line_or() {
  local default="$1" out
  shift
  out="$("$@" 2>/dev/null || true)"
  out="${out%%$'\n'*}"
  printf '%s' "${out:-$default}"
}

# True when "$1 --version" prints a line starting "Python <digit>...". The Microsoft Store shortcut in
# WindowsApps is a stub that only prints a hint, so it is not a Python. Any line may match: runtime
# managers (mise, pyenv, asdf shims) can print a warning on stderr before the version line.
python_ok() {
  local out
  [[ -n "${1:-}" ]] || return 1
  out="$("$1" --version 2>&1 </dev/null || true)"
  [[ "$out" =~ (^|$'\n')Python[[:space:]][0-9] ]]
}

# Normalize a Windows path to POSIX slashes when cygpath is available (Git Bash / MSYS2) so
# path comparisons against $PATH and string concatenations do not mix backslashes and slashes.
win_path_unix() {
  local p="$1"
  if [[ -z "$p" ]]; then
    return
  fi
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -u "$p" 2>/dev/null || printf '%s' "${p//\\//}"
  else
    printf '%s' "${p//\\//}"
  fi
}

# Extract a string, number, or boolean field from single-line JSON (such as PowerShell ConvertTo-Json -Compress)
# while properly handling escaped quotes (\") and backslashes (\\). Prints default ($3, or "unknown") when absent/null.
ps_json_str() {
  local json="$1" key="$2" default="${3:-unknown}" raw
  raw=$(printf '%s' "$json" | grep -oE "\"${key}\"[[:space:]]*:[[:space:]]*\"(\\\\.|[^\"\\\\])*\"" | head -n 1 || true)
  if [[ -z "$raw" ]]; then
    printf '%s' "$default"
    return
  fi
  raw=$(printf '%s' "$raw" | sed -E "s/^\"${key}\"[[:space:]]*:[[:space:]]*\"//; s/\"$//")
  printf '%s' "$raw" | awk '{
    out = ""
    for (i = 1; i <= length($0); i++) {
      c = substr($0, i, 1)
      if (c == "\\" && i < length($0)) {
        i++; n = substr($0, i, 1)
        if (n == "n" || n == "r" || n == "t") out = out " "
        else out = out n
      } else {
        out = out c
      }
    }
    printf "%s", out
  }'
}

ps_json_num() {
  local json="$1" key="$2" default="${3:-unknown}" raw
  raw=$(printf '%s' "$json" | grep -oE "\"${key}\"[[:space:]]*:[[:space:]]*-?[0-9]+([.][0-9]+)?" | head -n 1 | sed -E 's/^[^:]+:[[:space:]]*//' || true)
  printf '%s' "${raw:-$default}"
}

ps_json_bool() {
  local json="$1" key="$2" default="${3:-unknown}" raw
  raw=$(printf '%s' "$json" | grep -oE "\"${key}\"[[:space:]]*:[[:space:]]*(true|false)" | head -n 1 | grep -oE '(true|false)$' || true)
  printf '%s' "${raw:-$default}"
}

# Strip ANSI CSI escape sequences, NUL bytes, and CR from CLI output.
strip_ansi() {
  local esc
  esc=$(printf '\033')
  tr -d '\0\r' | sed -E "s/${esc}\\[[0-9;]*[A-Za-z]//g"
}

# Return 0 if any .lua file under $1 sets automatic_installation inside a mason-lspconfig spec/setup block.
has_mason_lspconfig_deprecated() {
  local dir="$1" f
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    if awk '
      /^[[:space:]]*--/ { next }
      {
        line = $0
        sub(/[[:space:]]*--.*$/, "", line)
        if (line ~ /mason-lspconfig/) { in_mlsp = 1 }
        else if (line ~ /["'\''][[:alnum:]_.-]+\/[[:alnum:]_.-]+["'\'']/ || line ~ /mason-(tool-installer|nvim-dap|null-ls)/) { in_mlsp = 0 }
        if (in_mlsp && line ~ /automatic_installation[[:space:]]*=/) { found = 1; exit }
      }
      END { exit !found }
    ' "$f" 2>/dev/null; then
      return 0
    fi
  done < <(grep -RIl --include='*.lua' --exclude-dir=.git 'automatic_installation' "$dir" 2>/dev/null || true)
  return 1
}

# Print deduplicated .wslconfig candidate paths in POSIX-first order (one per line).
wslconfig_candidates() {
  local -A seen=()
  local c norm_up wsl_prof wsl_u
  _emit_wsl_cand() {
    local p="$1"
    [[ -n "$p" && -z "${seen[$p]:-}" ]] || return 0
    seen["$p"]=1
    printf '%s\n' "$p"
  }
  _emit_wsl_cand "$HOME/.wslconfig"
  if [[ -n "${USERPROFILE:-}" ]]; then
    norm_up="$(win_path_unix "$USERPROFILE")"
    [[ -n "$norm_up" ]] && _emit_wsl_cand "$norm_up/.wslconfig"
    [[ "$USERPROFILE" != "$norm_up" ]] && _emit_wsl_cand "$USERPROFILE/.wslconfig"
  fi
  if command -v wslpath >/dev/null 2>&1 && command -v cmd.exe >/dev/null 2>&1; then
    wsl_prof="$(cmd.exe /c "echo %USERPROFILE%" 2>/dev/null | tr -d '\r\n' || true)"
    if [[ -n "$wsl_prof" ]]; then
      wsl_u="$(wslpath -u "$wsl_prof" 2>/dev/null || true)"
      [[ -n "$wsl_u" ]] && _emit_wsl_cand "$wsl_u/.wslconfig"
    fi
  fi
  unset -f _emit_wsl_cand
}

# Print the first existing .wslconfig file, checking local paths before spawning cmd.exe/wslpath.
find_wslconfig() {
  local c norm_up wsl_prof wsl_u
  local fast_cands=("$HOME/.wslconfig")
  if [[ -n "${USERPROFILE:-}" ]]; then
    norm_up="$(win_path_unix "$USERPROFILE")"
    [[ -n "$norm_up" ]] && fast_cands+=("$norm_up/.wslconfig")
    [[ "$USERPROFILE" != "$norm_up" ]] && fast_cands+=("$USERPROFILE/.wslconfig")
  fi
  for c in "${fast_cands[@]}"; do
    if [[ -f "$c" ]]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  if command -v wslpath >/dev/null 2>&1 && command -v cmd.exe >/dev/null 2>&1; then
    wsl_prof="$(cmd.exe /c "echo %USERPROFILE%" 2>/dev/null | tr -d '\r\n' || true)"
    if [[ -n "$wsl_prof" ]]; then
      wsl_u="$(wslpath -u "$wsl_prof" 2>/dev/null || true)"
      if [[ -n "$wsl_u" && -f "$wsl_u/.wslconfig" ]]; then
        printf '%s\n' "$wsl_u/.wslconfig"
        return 0
      fi
    fi
  fi
  return 1
}

# --- Single Target Registry (canonical names, aliases, binary candidates, baselines) ---
declare -A _SO_TARGET_KIND=()      # cli | non-cli | domain
declare -A _SO_TARGET_BINS=()      # space-separated binary candidates (empty for domain / dir-only targets)
declare -A _SO_TARGET_BASELINE=()  # verified major.minor baseline for tool-drift-check.sh
declare -A _SO_TARGET_ALIASES=()   # alias -> canonical_name
_SO_DRIFT_TARGETS=()               # ordered canonical targets tracked by tool-drift-check.sh
_SO_ALL_KNOWN_TARGETS=()           # ordered all registered canonical targets

_register_target() {
  local name="$1" kind="$2" bins="$3" baseline="$4" aliases="${5:-}" a
  _SO_TARGET_KIND["$name"]="$kind"
  _SO_TARGET_BINS["$name"]="$bins"
  _SO_TARGET_BASELINE["$name"]="$baseline"
  _SO_ALL_KNOWN_TARGETS+=("$name")
  if [[ "$kind" == "cli" && -n "$baseline" ]]; then
    _SO_DRIFT_TARGETS+=("$name")
  fi
  for a in $aliases; do
    _SO_TARGET_ALIASES["$a"]="$name"
  done
}

# Domains
_register_target "system"           "domain" "" "" "os"
_register_target "security"         "domain" "" "" "hardening audit"
_register_target "full"             "domain" "" "" "all"
_register_target "kernel"           "domain" "" "" "sysctl"
_register_target "sysctl-security"  "domain" "" "" ""
_register_target "storage"          "domain" "" "" "disk filesystem"
_register_target "memory"           "domain" "" "" "swap zram"
_register_target "cpu"              "domain" "" "" "governor power"
_register_target "boot"             "domain" "" "" "systemd startup"
_register_target "firewall"         "domain" "" "" "ufw nftables firewalld"
_register_target "defender"         "domain" "" "" ""
_register_target "ssh"              "domain" "" "" "sshd"
_register_target "execution-policy" "domain" "" "" ""
_register_target "uac"              "domain" "" "" ""
_register_target "network"          "domain" "" "" "net"
_register_target "sandboxing"       "domain" "" "" "systemd-security"
_register_target "package-audit"    "domain" "" "" "pkg-audit supply-chain"

# Non-CLI / GUI / OS-Shell targets
_register_target "bash"             "non-cli" "bash" "" ""
_register_target "windows-terminal" "non-cli" "wt" "" "wt"
_register_target "makepkg"          "non-cli" "makepkg" "" ""
_register_target "kde-plasma"       "non-cli" "plasmashell kwin_wayland kwin_x11" "" "kde plasmashell kwin_wayland kwin_x11"
_register_target "baloo"            "non-cli" "balooctl6" "" ""
_register_target "winget"           "non-cli" "winget" "" ""
_register_target "powertoys"        "non-cli" "" "" ""
_register_target "chrome"           "non-cli" "google-chrome-stable google-chrome chromium" "" "google-chrome google-chrome-stable chromium"
_register_target "edge"             "non-cli" "microsoft-edge-stable microsoft-edge msedge" "" "msedge microsoft-edge microsoft-edge-stable"
_register_target "brave"            "non-cli" "brave-browser brave brave-bin" "" "brave-browser brave-bin"
_register_target "firefox"          "non-cli" "firefox" "" "mozilla-firefox"
_register_target "librewolf"        "non-cli" "librewolf" "" ""
_register_target "falkon"           "non-cli" "falkon" "" ""
_register_target "dolphin"          "non-cli" "dolphin" "" ""
_register_target "kate"             "non-cli" "kate" "" ""
_register_target "konsole"          "non-cli" "konsole" "" ""
_register_target "stremio"          "non-cli" "stremio stremio-linux-shell stremio-shell-ng" "" "stremio-linux-shell stremio-shell stremio-shell-ng stremio-enhanced com.stremio.Stremio"

# CLI targets with verified drift baselines (preserve tool-drift-check.sh order)
_register_target "mise"        "cli" "mise"           "2026.11" "rtx mise-en-place"
_register_target "pi"          "cli" "pi"             "1.5"     "pi-agent agent"
_register_target "antigravity" "cli" "agy antigravity" "1.5"    "agy antigravity-cli antigravity-ide"
_register_target "topgrade"    "cli" "topgrade"       "17.16"   ""
_register_target "neovim"      "cli" "nvim neovim"    "0.12"    "nvim"
_register_target "herdr"       "cli" "herdr"          "0.9"     ""
_register_target "lazygit"     "cli" "lazygit"        "0.66"    ""
_register_target "fzf"         "cli" "fzf"            "0.75"    ""
_register_target "cargo"       "cli" "cargo"          "1.100"   "rust rustc"
_register_target "python"      "cli" "python python3" "3.15"    "python3 py"
_register_target "uv"          "cli" "uv"             "0.13"    ""
_register_target "git"         "cli" "git"            "2.56"    ""
_register_target "gh"          "cli" "gh"             "2.104"   "github-cli"
_register_target "starship"    "cli" "starship"       "1.27"    ""
_register_target "zoxide"      "cli" "zoxide"         "0.10"    ""
_register_target "ripgrep"     "cli" "rg ripgrep"     "15.2"    "rg"
_register_target "fd"          "cli" "fd fdfind"      "10.5"    "fdfind"
_register_target "eza"         "cli" "eza"            "0.23"    ""
_register_target "bat"         "cli" "bat batcat"     "0.26"    "batcat"
_register_target "mpv"         "cli" "mpv"            "0.42"    ""
_register_target "ffmpeg"      "cli" "ffmpeg"         "9.0"     "ffprobe"
_register_target "zstd"        "cli" "zstd"           "1.5"     ""
_register_target "yt-dlp"      "cli" "yt-dlp"         "2026.10" "yt_dlp ytdlp"
_register_target "syncthing"   "cli" "syncthing"      "2.1"     ""
_register_target "podman"      "cli" "podman"         "6.2"     ""
_register_target "docker"      "cli" "docker"         "28.0"    ""
_register_target "lazydocker"  "cli" "lazydocker"     "0.25"    ""
_register_target "flatpak"     "cli" "flatpak"        "1.18"    ""
_register_target "pacman"      "cli" "pacman"         "7.1"     ""
_register_target "yay"         "cli" "yay paru"       "13.1"    "paru"
_register_target "paccache"    "cli" "paccache"       "1.13"    "pacman-contrib"
_register_target "btop"        "cli" "btop btop4win"  "1.4"     "btop4win"
_register_target "htop"        "cli" "htop"           "3.5"     ""
_register_target "sqlite3"     "cli" "sqlite3"        "3.54"    "sqlite"
_register_target "rustdesk"    "cli" "rustdesk"       "1.5"     ""
_register_target "controld"    "cli" "ctrld controld" "1.5"     "ctrld"
_register_target "pwsh"        "cli" "pwsh"           "7.6"     "powershell"
_register_target "wsl"         "cli" "wsl.exe wsl"    "2.6"     ""

# Resolve a target name or alias to its canonical target name.
canonical_target() {
  local t="${1:-}"
  [[ -n "$t" ]] || return 0
  printf '%s\n' "${_SO_TARGET_ALIASES[$t]:-$t}"
}

target_is_known() {
  local c
  c="$(canonical_target "${1:-}")"
  [[ -n "$c" && -n "${_SO_TARGET_KIND[$c]:-}" ]]
}

target_is_cli() {
  local c
  c="$(canonical_target "${1:-}")"
  [[ -n "$c" && "${_SO_TARGET_KIND[$c]:-}" == "cli" ]]
}

target_is_non_cli() {
  local c
  c="$(canonical_target "${1:-}")"
  [[ -n "$c" && ( "${_SO_TARGET_KIND[$c]:-}" == "non-cli" || "${_SO_TARGET_KIND[$c]:-}" == "domain" ) ]]
}

target_binaries() {
  local c
  c="$(canonical_target "${1:-}")"
  [[ -n "$c" ]] || return 0
  printf '%s\n' "${_SO_TARGET_BINS[$c]:-}"
}

target_baseline() {
  local c
  c="$(canonical_target "${1:-}")"
  [[ -n "$c" ]] || return 0
  printf '%s\n' "${_SO_TARGET_BASELINE[$c]:-}"
}

target_all_known() {
  printf '%s\n' "${_SO_ALL_KNOWN_TARGETS[@]}"
}

# Print the first installed binary path for target $1 (using registry candidates, or command -v for unknown tools).
target_find_binary() {
  local raw="${1:-}" c bins b p
  [[ -n "$raw" ]] || return 1
  c="$(canonical_target "$raw")"
  if target_is_known "$c"; then
    bins="${_SO_TARGET_BINS[$c]:-}"
    for b in $bins; do
      if p="$(command -v -- "$b" 2>/dev/null)"; then
        printf '%s\n' "$p"
        return 0
      fi
    done
    if [[ "$c" == "antigravity" && -x "$HOME/.local/bin/agy" ]]; then
      printf '%s\n' "$HOME/.local/bin/agy"
      return 0
    fi
    return 1
  fi
  p="$(command -v -- "$raw" 2>/dev/null || true)"
  if [[ -n "$p" ]]; then
    printf '%s\n' "$p"
    return 0
  fi
  return 1
}

# Print the ordered CLI targets tracked by tool-drift-check.sh (one per line).
target_drift_list() {
  local t
  for t in "${_SO_DRIFT_TARGETS[@]}"; do
    if [[ "$t" == "wsl" ]] && ! is_windows && ! find_wslconfig >/dev/null 2>&1; then
      continue
    fi
    printf '%s\n' "$t"
  done
}
