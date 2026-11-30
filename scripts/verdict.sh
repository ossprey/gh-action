#!/usr/bin/env bash
# Turn the verdict into the step's exit status. Separate from the scan itself
# so the pull-request comment gets posted before the job goes red.
set -euo pipefail

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

verdict="${VERDICT:-error}"
count="${FINDINGS_COUNT:-0}"
info_count="${INFORMATIONAL_COUNT:-0}"
unscanned="${UNSCANNED:-0}"

# strict: a pass must mean "scanned and clean". Anything that checked nothing,
# or not everything, fails instead of passing with a warning.
strict=false
is_true "${STRICT:-}" && strict=true

# strict_coverage prints why a passing verdict's report is not a full scan, if
# it is not. An absent `unscanned` is 0; an absent `transitive` is fine.
strict_coverage() {
  local report="${REPORT:-}"
  if [ -z "$report" ] || [ ! -s "$report" ]; then
    echo "no scan report to confirm what was checked"
    return
  fi
  jq -r '
    (.components // 0) as $c | (.unscanned // 0) as $u
    | if $c == 0 then "the scan found no dependencies to check"
      elif $u >= $c then "none of the \($c) dependencies could be scanned"
      elif .transitive == "partial" then "transitive dependencies were only partly resolved"
      else empty end
  ' "$report" 2>/dev/null || echo "the scan report could not be read"
}

# too_large_names lists the packages the report says were too large to
# verify, as "name@version (ecosystem)", comma-separated and on one line: the
# names are API text and end up in a workflow-command annotation.
too_large_names() {
  local report="${REPORT:-}"
  [ -n "$report" ] && [ -s "$report" ] || return 0
  jq -r '
    def one: (. // "") | tostring | gsub("[[:cntrl:]]+"; " ");
    [ (.too_large // [])[]
      | (.name // .purl | one)
        + (if (.version // "") != "" then "@" + (.version | one) else "" end)
        + (if (.ecosystem // "") != "" then " (" + (.ecosystem | one) + ")" else "" end)
    ] | join(", ")' "$report" 2>/dev/null || true
}

too_large="$(too_large_names)"
too_large_count="${TOO_LARGE_COUNT:-0}"
if [ -n "${REPORT:-}" ] && [ -s "${REPORT:-}" ]; then
  too_large_count="$(jq -r '(.too_large // []) | length' "$REPORT" 2>/dev/null || echo "$too_large_count")"
fi
too_large_desc="$too_large_count $(plural "$too_large_count" package packages)"
[ -n "$too_large" ] && too_large_desc+=": $too_large"

if [ "$strict" = true ]; then
  case "$verdict" in
    clean | informational)
      reason="$(strict_coverage)"
      if [ -n "$reason" ]; then
        error "strict: $reason, so this run cannot pass as clean."
        verdict="strict"
      fi
      ;;
    skipped | disabled)
      error "strict: verdict was '$verdict' — nothing was checked on this run."
      verdict="strict"
      ;;
    unverified)
      error "strict: Ossprey could not verify $too_large_desc (too large to check for malware), so this run cannot pass."
      verdict="strict"
      ;;
  esac
fi

case "$verdict" in
  clean)
    if [ "$unscanned" -gt 0 ]; then
      echo "✅ Ossprey found no malware, but $unscanned $(plural "$unscanned" dependency dependencies) $(plural "$unscanned" was were) not analysed. See the job summary."
    else
      echo "✅ Ossprey found no malware."
    fi
    exit 0
    ;;
  skipped)
    # Exit 0 to match the CLI: a quota limit or a project with nothing scannable must not fail the build.
    # The warning is the whole point — nothing was checked.
    warn "Ossprey scan skipped — nothing was checked on this run."
    exit 0
    ;;
  disabled)
    # A deliberate no-scan must never fail the build — that is the whole point
    # of the kill switch. The warning is what keeps it from passing silently.
    warn "Ossprey scanning is disabled for this run — nothing was checked."
    exit 0
    ;;
  informational)
    # Reported, deliberately not failed: the finding is below the failing
    # severity floor this scan was graded at, which is the account's setting
    # unless `fail-on` overrode it. Warning rather than silence, because
    # something was found.
    warn "Ossprey found $info_count informational finding(s) — see the job summary. Nothing blocking."
    exit 0
    ;;
  unverified)
    # The user's on-too-large policy (warn or allow) chose not to fail on
    # these, but they were not checked, so this is never reported as clean.
    warn "Ossprey could not verify $too_large_desc. Too large to check for malware, and not failed because the too-large policy is warn or allow. See the job summary."
    exit 0
    ;;
  strict) ;; # already reported above
  malware)
    error "Ossprey found $count malicious package(s). See the job summary."
    # Malware wins the verdict; the too-large packages still went unchecked.
    if [ "$too_large_count" -gt 0 ]; then
      error "Ossprey also could not verify $too_large_desc. Too large to check for malware."
    fi
    ;;
  too_large)
    # Fails by default: padding a package past the size limit is an evasion.
    error "Ossprey could not verify $too_large_desc. Too large to check for malware, so this run cannot pass. See the job summary; set on-too-large: warn to report them without failing."
    ;;
  *)
    error "The Ossprey scan did not complete (exit ${EXIT_CODE:-?}). See the log above."
    ;;
esac

if is_true "${SOFT_FAIL:-}"; then
  warn "soft-fail is set, so the job continues."
  exit 0
fi
exit 1
