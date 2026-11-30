#!/usr/bin/env bash
# Render the verdict as Markdown: to the job summary, to a step output, and to
# a file for scripts/comment.sh to post.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$here/lib.sh"

verdict="${VERDICT:-error}"
report="${REPORT:-}"
scan_path="${SCAN_PATH:-.}"

# The marker is how comment.sh finds its own earlier comment to update, so it
# must lead every body and never change.
MARKER='<!-- ossprey-scan -->'
DASHBOARD='https://dashboard.ossprey.com'

count=0
components=0
unscanned=0
info_count=0
too_large_count=0
skip_message=""
have_report=false
if [ -n "$report" ] && [ -s "$report" ]; then
  have_report=true
  count="$(jq -r '.findings | length' "$report")"
  info_count="$(jq -r '.informational | length' "$report")"
  too_large_count="$(jq -r '(.too_large // []) | length' "$report")"
  components="$(jq -r '.components // 0' "$report")"
  unscanned="$(jq -r '.unscanned // 0' "$report")"
  skip_message="$(jq -r '
    [ .skipped.message // "",
      (if .skipped.reset_at then "Quota resets at " + .skipped.reset_at + "." else "" end)
    ] | map(select(. != "")) | join(" ")' "$report")"
fi

# too_large_table renders the packages the platform could not verify. They
# reach the same escaping as findings: a name is API text too.
too_large_table() {
  jq -r --arg section too_large --arg detail "Too large to verify; not checked" \
    -f "$here/findings-table.jq" "$report"
}

body="$MARKER"$'\n'
case "$verdict" in
  malware)
    body+="## 🚨 Ossprey — malware detected"$'\n\n'
    body+="**$count malicious $(plural "$count" package packages)** in \`$scan_path\`:"$'\n\n'
    if [ "$have_report" = true ]; then
      body+="$(jq -r --arg section findings -f "$here/findings-table.jq" "$report")"$'\n\n'
    fi
    body+="Remove these packages — and anything that depends on them — before merging."$'\n'
    # Malware wins the verdict, but a package too large to verify is still a
    # package nobody checked, so it is listed rather than lost behind it.
    if [ "$too_large_count" -gt 0 ]; then
      body+=$'\n'"**Also not verified:** $too_large_count $(plural "$too_large_count" package packages) $(plural "$too_large_count" was were) too large for Ossprey to check for malware:"$'\n\n'
      body+="$(too_large_table)"$'\n'
    fi
    ;;
  too_large)
    body+="## 🛑 Ossprey — packages too large to verify"$'\n\n'
    body+="**$too_large_count $(plural "$too_large_count" package packages)** in \`$scan_path\` $(plural "$too_large_count" is are) over Ossprey's size limit, so $(plural "$too_large_count" "it was" "they were") **not checked for malware**:"$'\n\n'
    if [ "$have_report" = true ]; then
      body+="$(too_large_table)"$'\n\n'
    fi
    body+="This is not a clean verdict, and it fails the build unless \`soft-fail\` is set: a package can be padded past the limit on purpose to escape the check. Review these packages, or set \`on-too-large: warn\` to report them without failing (\`strict\` still fails that)."$'\n'
    ;;
  unverified)
    body+="## ⚠️ Ossprey — packages not verified"$'\n\n'
    body+="**$too_large_count $(plural "$too_large_count" package packages)** in \`$scan_path\` $(plural "$too_large_count" is are) over Ossprey's size limit, so $(plural "$too_large_count" "it was" "they were") **not checked for malware**:"$'\n\n'
    if [ "$have_report" = true ]; then
      body+="$(too_large_table)"$'\n\n'
    fi
    body+="The too-large policy is \`warn\` or \`allow\` (\`on-too-large\` or \`OSSPREY_ON_TOO_LARGE\`), so this does not fail the build unless \`strict\` is set. **This is not a clean verdict.**"$'\n'
    ;;
  informational)
    body+="## ℹ️ Ossprey — informational findings"$'\n\n'
    body+="**$info_count informational $(plural "$info_count" finding findings)** in \`$scan_path\`, and no malicious packages:"$'\n\n'
    if [ "$have_report" = true ]; then
      body+="$(jq -r --arg section informational -f "$here/findings-table.jq" "$report")"$'\n\n'
    fi
    body+="These are recorded for your awareness and do **not** fail the build."$'\n'
    ;;
  clean)
    body+="## ✅ Ossprey — no malware found"$'\n\n'
    if [ "$unscanned" -gt 0 ]; then
      scanned=$((components > unscanned ? components - unscanned : 0))
      body+="Scanned $scanned of $components $(plural "$components" dependency dependencies) in \`$scan_path\`; $unscanned $(plural "$unscanned" was were) not analysed."$'\n'
    else
      body+="Scanned $components $(plural "$components" dependency dependencies) in \`$scan_path\`."$'\n'
    fi
    ;;
  skipped)
    body+="## ⚠️ Ossprey — scan skipped"$'\n\n'
    body+="${skip_message:-The Ossprey API declined to run this scan.}"$'\n\n'
    body+="**Nothing was checked on this run** — this is not a clean verdict."$'\n'
    ;;
  disabled)
    body+="## ⚠️ Ossprey — scanning disabled"$'\n\n'
    if env_enabled "${OSSPREY_CI_CACHE_SCAN_ONLY:-}"; then
      body+="\`OSSPREY_CI_CACHE_SCAN_ONLY\` is set: the scan was submitted to the dashboard, but no verdict was fetched and the build is never failed."$'\n\n'
    elif env_enabled "${OSSPREY_SKIP_CI:-}"; then
      body+="\`OSSPREY_SKIP_CI\` is set: no scan ran."$'\n\n'
    else
      body+="The scan completed without reaching a verdict."$'\n\n'
    fi
    body+="**Nothing was checked on this run** — this is not a clean verdict."$'\n'
    ;;
  *)
    body+="## ❌ Ossprey — scan failed"$'\n\n'
    body+="The scan did not complete, so nothing was checked. See the job log for the error."$'\n'
    ;;
esac
body+=$'\n'"<sub>Scanned by [Ossprey](https://ossprey.com) · [dashboard]($DASHBOARD)</sub>"$'\n'

body_file="${RUNNER_TEMP:-/tmp}/ossprey-comment.md"
printf '%s' "$body" >"$body_file"

printf '%s' "$body" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
set_output markdown "$body"
set_output body-file "$body_file"
