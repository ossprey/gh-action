#!/usr/bin/env bash
# Run the scan and publish the verdict as step outputs.
#
# This step never fails the job itself — scripts/verdict.sh does that at the
# end, so the pull-request comment still gets posted on a malware verdict.
set -uo pipefail

# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

scan_path="${SCAN_PATH:-.}"
report="${RUNNER_TEMP:-/tmp}/ossprey-report.json"
rm -f "$report"

dry_run=false
if is_true "${DRY_RUN_SAFE:-}" || is_true "${DRY_RUN_MALICIOUS:-}"; then
  dry_run=true
fi

# The api-key input wins, then the environment — the CLI's own order. Resolving
# it here rather than leaning on the CLI is what lets the action explain a
# missing key, which is the single most common way this job goes red.
key="${INPUT_API_KEY:-}"
[ -n "$key" ] || key="${OSSPREY_API_KEY:-}"
[ -n "$key" ] || key="${API_KEY:-}"

if [ -z "$key" ] && [ "$dry_run" = false ]; then
  event="${GITHUB_EVENT_NAME:-}"
  case "$event" in
    pull_request | pull_request_target) is_pr=true ;;
    *) is_pr=false ;;
  esac
  # Fork only when the event says so: a same-repo pull request has the
  # secrets, so blaming forks there sends people after the wrong fix. A null
  # head repo is a deleted fork.
  fork=false
  # pull_request_target gets secrets even from a fork, so only pull_request.
  if [ "$event" = pull_request ] && [ -r "${GITHUB_EVENT_PATH:-}" ]; then
    head_repo="$(jq -r '.pull_request.head.repo.full_name // ""' "$GITHUB_EVENT_PATH" 2>/dev/null)" &&
      [ "$head_repo" != "${GITHUB_REPOSITORY:-}" ] && fork=true
  fi
  not_set="No Ossprey API key: the OSSPREY_API_KEY secret is not set, or not passed to this action. Add it under Settings > Secrets and variables > Actions and pass it as the 'api-key' input. Create a key with 'ossprey init' or at https://dashboard.ossprey.com."
  if [ "$fork" = true ]; then
    error "No Ossprey API key. GitHub withholds repository secrets from pull requests opened from a fork, so this run has none. Guard the job so fork pull requests skip it:

    if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository

Do not switch the trigger to pull_request_target to work around this — that hands your secrets to code from the fork."
  elif [ "$event" = "pull_request" ] && [ "${GITHUB_ACTOR:-}" = "dependabot[bot]" ]; then
    error "$not_set Dependabot pull requests get Dependabot secrets, not Actions secrets, so OSSPREY_API_KEY must also be added under Settings > Secrets and variables > Dependabot."
  elif [ "$is_pr" = true ]; then
    error "$not_set"
  else
    error "No Ossprey API key. Pass one as the 'api-key' input (from a secret), or set OSSPREY_API_KEY on the job. Create a key with 'ossprey init' or at https://dashboard.ossprey.com."
  fi
  set_output verdict error
  set_output findings-count 0
  set_output informational-count 0
  set_output unscanned 0
  set_output findings "[]"
  set_output too-large-count 0
  set_output too-large "[]"
  set_output analysis-failed-count 0
  set_output analysis-failed "[]"
  set_output report ""
  set_output exit-code 1
  exit 0
fi

args=(scan "$scan_path" --report "$report" --url "${API_URL:-https://api.ossprey.com}")
is_true "${VERBOSE:-}" && args+=(--verbose)
is_true "${DRY_RUN_SAFE:-}" && args+=(--dry-run-safe)
is_true "${DRY_RUN_MALICIOUS:-}" && args+=(--dry-run-malicious)
[ -n "${SBOM_PATH:-}" ] && args+=(-o "$SBOM_PATH")
# Empty means the account's own floor applies, which is the common case; the
# flag is only passed when this workflow deliberately overrides it.
[ -n "${FAIL_ON:-}" ] && args+=(--fail-on "$FAIL_ON")
# Likewise empty unless the workflow chose a too-large policy; the CLI then
# reads OSSPREY_ON_TOO_LARGE from the step's env itself, else applies its own
# default (warn; block in older CLIs).
[ -n "${ON_TOO_LARGE:-}" ] && args+=(--on-too-large "$ON_TOO_LARGE")

# OSSPREY_CLIENT names this wrapper for the API's client-version metric. The CLI
# reports its own version alongside it, so a run here reads as gh-action/<cli
# version> instead of as an unidentified CLI. Nothing to do for an older CLI:
# it sends no header and the submission counts as unknown.
OSSPREY_API_KEY="$key" OSSPREY_CLIENT=gh-action ossprey "${args[@]}"
code=$?

# The CLI writes the report before exiting non-zero on malware (1) or, under
# the block policy, on a package too large to verify or one the platform could
# not analyse (2, the same code as an error), so a present
# report is the verdict whatever the exit code; only a missing report means the
# run reached no verdict. Which of the two reasons applies is
# told by the exit code, and the difference matters a lot:
#
#   exit 0 — a deliberate no-verdict mode (--skip-ci / --ci-cache-scan-only,
#            or their env vars). Calling that a failure would turn the
#            observe-only rollout switch into a red build on every run, which
#            is the exact opposite of what it is for.
#   exit n — the scan itself failed (bad path, bad key, network).
#
# Neither is "clean": nothing was checked either way.
if [ -s "$report" ]; then
  verdict="$(jq -r '.verdict // "error"' "$report")"
  findings="$(jq -c '.findings // []' "$report")"
  count="$(jq -r '.findings | length' "$report")"
  info_count="$(jq -r '(.informational // []) | length' "$report")"
  unscanned="$(jq -r '.unscanned // 0' "$report")"
  too_large="$(jq -c '.too_large // []' "$report")"
  too_large_count="$(jq -r '(.too_large // []) | length' "$report")"
  analysis_failed="$(jq -c '.analysis_failed // []' "$report")"
  analysis_failed_count="$(jq -r '(.analysis_failed // []) | length' "$report")"
elif [ "$code" -eq 0 ]; then
  verdict="disabled"
  findings="[]"
  count=0
  info_count=0
  unscanned=0
  too_large="[]"
  too_large_count=0
  analysis_failed="[]"
  analysis_failed_count=0
  report=""
else
  verdict="error"
  findings="[]"
  count=0
  info_count=0
  unscanned=0
  too_large="[]"
  too_large_count=0
  analysis_failed="[]"
  analysis_failed_count=0
  report=""
fi

set_output verdict "$verdict"
set_output findings "$findings"
set_output findings-count "$count"
set_output informational-count "$info_count"
set_output unscanned "$unscanned"
set_output too-large "$too_large"
set_output too-large-count "$too_large_count"
set_output analysis-failed "$analysis_failed"
set_output analysis-failed-count "$analysis_failed_count"
set_output report "$report"
set_output exit-code "$code"
