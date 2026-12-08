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

# Resolve any target name or alias to its canonical target name.
canonical_target() {
  local t="${1:-}"
  [[ -n "$t" ]] || return 0
  case "$t" in
    os) echo "system" ;;
    hardening|audit) echo "security" ;;
    all) echo "full" ;;
    sysctl) echo "kernel" ;;
    disk|filesystem) echo "storage" ;;
    swap|zram) echo "memory" ;;
    governor|power) echo "cpu" ;;
    systemd|startup) echo "boot" ;;
    ufw|nftables|firewalld) echo "firewall" ;;
    sshd) echo "ssh" ;;
    net) echo "network" ;;
    systemd-security) echo "sandboxing" ;;
    pkg-audit|supply-chain) echo "package-audit" ;;
    wt) echo "windows-terminal" ;;
    kde|plasmashell|kwin_wayland|kwin_x11) echo "kde-plasma" ;;
    google-chrome|google-chrome-stable|chromium) echo "chrome" ;;
    msedge|microsoft-edge|microsoft-edge-stable) echo "edge" ;;
    brave-browser|brave-bin) echo "brave" ;;
    mozilla-firefox) echo "firefox" ;;
    stremio-linux-shell|stremio-shell|stremio-shell-ng|stremio-enhanced|com.stremio.Stremio) echo "stremio" ;;
    rtx|mise-en-place) echo "mise" ;;
    pi-agent|agent) echo "pi" ;;
    agy|antigravity-cli|antigravity-ide) echo "antigravity" ;;
    nvim) echo "neovim" ;;
    rust|rustc) echo "cargo" ;;
    python3|py) echo "python" ;;
    github-cli) echo "gh" ;;
    rg) echo "ripgrep" ;;
    fdfind) echo "fd" ;;
    batcat) echo "bat" ;;
    ffprobe) echo "ffmpeg" ;;
    yt_dlp|ytdlp) echo "yt-dlp" ;;
    paru) echo "yay" ;;
    pacman-contrib) echo "paccache" ;;
    btop4win) echo "btop" ;;
    sqlite) echo "sqlite3" ;;
    ctrld) echo "controld" ;;
    powershell) echo "pwsh" ;;
    *) printf '%s\n' "$t" ;;
  esac
}
