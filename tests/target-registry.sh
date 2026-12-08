#!/usr/bin/env bash
# target-registry.sh - verifies the single target registry functions in scripts/lib.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=test-env.sh
source "$ROOT/tests/test-env.sh"

# shellcheck source=../scripts/lib.sh
source "$ROOT/scripts/lib.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/emptybin" "$WORK/lookupbin" "$WORK/home_agy/.local/bin"

# 1. Every alias in _SO_TARGET_ALIASES must resolve to a known canonical target
for alias_name in "${!_SO_TARGET_ALIASES[@]}"; do
  canon="$(canonical_target "$alias_name")"
  if ! target_is_known "$canon"; then
    echo "FAIL - alias '$alias_name' maps to unknown target '$canon'" >&2
    exit 1
  fi
done

# 2. Validate every registered canonical target's metadata consistency
known_count=0
while IFS= read -r t; do
  [[ -n "$t" ]] || continue
  known_count=$((known_count + 1))
  target_is_known "$t" || { echo "FAIL - target_all_known item '$t' is not known" >&2; exit 1; }
  if target_is_cli "$t"; then
    [[ -n "$(target_baseline "$t")" ]] || { echo "FAIL - CLI target '$t' has empty baseline" >&2; exit 1; }
    [[ -n "$(target_binaries "$t")" ]] || { echo "FAIL - CLI target '$t' has empty binary list" >&2; exit 1; }
    if target_is_non_cli "$t"; then
      echo "FAIL - CLI target '$t' also matched target_is_non_cli" >&2
      exit 1
    fi
  else
    target_is_non_cli "$t" || { echo "FAIL - non-CLI target '$t' failed target_is_non_cli" >&2; exit 1; }
    [[ -z "$(target_baseline "$t")" ]] || { echo "FAIL - non-CLI target '$t' unexpectedly has baseline" >&2; exit 1; }
  fi
done < <(target_all_known)
[[ "$known_count" -ge 70 ]] || { echo "FAIL - expected >=70 known targets, got $known_count" >&2; exit 1; }

# 3. Specific target facts and alias resolution through registry query functions
[[ "$(target_binaries baloo)" == "balooctl6" ]] || { echo "FAIL - baloo binary mismatch" >&2; exit 1; }
[[ "$(target_binaries python)" == "python python3" ]] || { echo "FAIL - python binary order mismatch" >&2; exit 1; }
[[ "$(target_baseline github-cli)" == "$(target_baseline gh)" && -n "$(target_baseline gh)" ]] || { echo "FAIL - target_baseline alias lookup failed" >&2; exit 1; }
target_is_cli "powershell" || { echo "FAIL - powershell alias should resolve to cli target pwsh" >&2; exit 1; }
target_is_non_cli "firefox" || { echo "FAIL - firefox should match target_is_non_cli" >&2; exit 1; }
target_is_non_cli "storage" || { echo "FAIL - storage domain should match target_is_non_cli" >&2; exit 1; }
if target_is_known "nonexistent-tool-xyz"; then
  echo "FAIL - unknown target reported as known" >&2
  exit 1
fi

drift_items=()
while IFS= read -r t; do
  [[ -n "$t" ]] && drift_items+=("$t")
done < <(target_drift_list)
[[ ${#drift_items[@]} -ge 37 ]] || { echo "FAIL - expected >=37 drift targets, got ${#drift_items[@]}" >&2; exit 1; }

# 4. target_find_binary with mock binaries and antigravity fallback
printf '#!/usr/bin/env bash\necho ok\n' > "$WORK/lookupbin/balooctl6"
printf '#!/usr/bin/env bash\necho ok\n' > "$WORK/home_agy/.local/bin/agy"
chmod +x "$WORK/lookupbin/balooctl6" "$WORK/home_agy/.local/bin/agy"

found_baloo="$(PATH="$WORK/lookupbin:$WORK/emptybin" target_find_binary baloo || true)"
[[ "$found_baloo" == "$WORK/lookupbin/balooctl6" ]] || { echo "FAIL - target_find_binary baloo returned '$found_baloo'" >&2; exit 1; }
found_agy="$(HOME="$WORK/home_agy" PATH="$WORK/emptybin" target_find_binary antigravity-cli || true)"
[[ "$found_agy" == "$WORK/home_agy/.local/bin/agy" ]] || { echo "FAIL - target_find_binary antigravity fallback returned '$found_agy'" >&2; exit 1; }

echo "ok   - registry metadata, alias targets, drift list, and target_find_binary verified ($known_count targets)"
