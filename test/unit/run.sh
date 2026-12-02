#!/usr/bin/env bash
# Unit tests for the action's steps. No network, no runner, no Ossprey API —
# each script is driven with the environment the composite action would give
# it and its outputs are asserted.
#
#   ./test/unit/run.sh
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
scripts="$root/scripts"
fixtures="$root/test/fixtures"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

# Each test group runs in a subshell so its environment can't leak into the
# next, which means the tallies have to live on disk — a variable incremented
# in a subshell is lost, and the suite would report green no matter what.
: >"$workdir/passed"
: >"$workdir/failed"

fail_test() {
  echo "$1" >>"$workdir/failed"
  printf '  ✗ %s\n' "$1"
  [ $# -gt 1 ] && printf '    %s\n' "$2"
  return 0
}

ok() {
  echo "$1" >>"$workdir/passed"
  printf '  ✓ %s\n' "$1"
}

# assert_contains <name> <haystack> <needle>
assert_contains() {
  case "$2" in
    *"$3"*) ok "$1" ;;
    *) fail_test "$1" "expected to contain: $3" ;;
  esac
}

# assert_not_contains <name> <haystack> <needle>
assert_not_contains() {
  case "$2" in
    *"$3"*) fail_test "$1" "expected NOT to contain: $3" ;;
    *) ok "$1" ;;
  esac
}

# assert_eq <name> <got> <want>
assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else fail_test "$1" "got '$2', want '$3'"; fi
}

# output <file> <name> — read one step output back out of a $GITHUB_OUTPUT file.
output() {
  awk -v key="$2" '
    $0 == key "<<" $0 { next }
    index($0, key "<<") == 1 { delim = substr($0, length(key) + 3); inblock = 1; next }
    inblock && $0 == delim { inblock = 0; next }
    inblock { print }
  ' "$1"
}

echo "resolve-inputs.sh"
(
  out="$workdir/out1"
  : >"$out"
  GITHUB_OUTPUT="$out" \
    INPUT_PATH="." INPUT_API_URL="https://api.ossprey.com" INPUT_COMMENT="on-failure" \
    INPUT_SOFT_FAIL="false" INPUT_VERBOSE="false" \
    INPUT_DRY_RUN_SAFE="false" INPUT_DRY_RUN_MALICIOUS="false" \
    "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "defaults: path" "$(output "$out" path)" "."
  assert_eq "defaults: comment" "$(output "$out" comment)" "on-failure"
  assert_eq "defaults: soft-fail" "$(output "$out" soft-fail)" "false"
)

# The v1 action's snake_case inputs must keep working — an upgrade should be a
# one-line change to `uses:`, not a rewrite of everyone's workflow.
(
  out="$workdir/out2"
  : >"$out"
  log="$(GITHUB_OUTPUT="$out" \
    INPUT_PATH="." INPUT_API_URL="https://api.ossprey.com" INPUT_COMMENT="on-failure" \
    LEGACY_PACKAGE="test/python_simple_math" LEGACY_MODE="python-requirements" \
    LEGACY_URL="https://qa.ossprey.com" LEGACY_GITHUB_COMMENTS="false" \
    LEGACY_SOFT_ERROR="true" LEGACY_DRY_RUN_SAFE="true" \
    "$scripts/resolve-inputs.sh" 2>&1)"
  assert_eq "legacy: package -> path" "$(output "$out" path)" "test/python_simple_math"
  assert_eq "legacy: url -> api-url" "$(output "$out" api-url)" "https://qa.ossprey.com"
  assert_eq "legacy: github_comments=false -> never" "$(output "$out" comment)" "never"
  assert_eq "legacy: soft_error -> soft-fail" "$(output "$out" soft-fail)" "true"
  assert_eq "legacy: dry_run_safe" "$(output "$out" dry-run-safe)" "true"
  assert_contains "legacy: mode warns" "$log" "'mode' input is deprecated"
  assert_contains "legacy: package warns" "$log" "'package' input is deprecated"
)

# Inputs arrive as strings; "TRUE"/"yes"/"1" all mean the same thing.
(
  out="$workdir/out3"
  : >"$out"
  GITHUB_OUTPUT="$out" INPUT_VERBOSE="TRUE" INPUT_SOFT_FAIL="yes" INPUT_DRY_RUN_SAFE="1" \
    "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "bool: TRUE" "$(output "$out" verbose)" "true"
  assert_eq "bool: yes" "$(output "$out" soft-fail)" "true"
  assert_eq "bool: 1" "$(output "$out" dry-run-safe)" "true"
)

(
  out="$workdir/out4"
  : >"$out"
  if GITHUB_OUTPUT="$out" INPUT_COMMENT="sometimes" "$scripts/resolve-inputs.sh" >/dev/null 2>&1; then
    fail_test "invalid comment mode is rejected" "expected a non-zero exit"
  else
    ok "invalid comment mode is rejected"
  fi
)

# An empty fail-on means the account's own floor applies, which is the common
# case and must not turn into a flag the CLI then treats as an override.
(
  out="$workdir/out5"
  : >"$out"
  GITHUB_OUTPUT="$out" "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "fail-on: unset stays empty" "$(output "$out" fail-on)" ""
)

(
  out="$workdir/out6"
  : >"$out"
  GITHUB_OUTPUT="$out" INPUT_FAIL_ON="  critical " "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "fail-on: canonicalised" "$(output "$out" fail-on)" "Critical"
)

# Every level, in both directions from the default: OSS-1990 retired the rule
# that the floor could only ever be lowered.
(
  out="$workdir/out7"
  : >"$out"
  for level in Info Low Medium High Critical; do
    : >"$out"
    GITHUB_OUTPUT="$out" INPUT_FAIL_ON="$level" "$scripts/resolve-inputs.sh" >/dev/null
    assert_eq "fail-on: $level accepted" "$(output "$out" fail-on)" "$level"
  done
)

(
  out="$workdir/out8"
  : >"$out"
  if GITHUB_OUTPUT="$out" INPUT_FAIL_ON="Bananas" "$scripts/resolve-inputs.sh" >/dev/null 2>&1; then
    fail_test "invalid fail-on is rejected" "expected a non-zero exit"
  else
    ok "invalid fail-on is rejected"
  fi
)

# Surrounding whitespace is noise; internal whitespace is a different word.
# Deleting all of it would accept "M e d i u m" and set a threshold nobody wrote.
(
  out="$workdir/out9"
  for bad in "M e d i u m" "Cri tical" "  I n f o"; do
    : >"$out"
    if GITHUB_OUTPUT="$out" INPUT_FAIL_ON="$bad" "$scripts/resolve-inputs.sh" >/dev/null 2>&1; then
      fail_test "fail-on: '$bad' is rejected" "expected a non-zero exit"
    else
      ok "fail-on: '$bad' is rejected"
    fi
  done
)

(
  out="$workdir/out10"
  for good in " High " "	Low	" "
Critical
"; do
    : >"$out"
    GITHUB_OUTPUT="$out" INPUT_FAIL_ON="$good" "$scripts/resolve-inputs.sh" >/dev/null
    resolved="$(output "$out" fail-on)"
    case "$resolved" in
      High | Low | Critical) ok "fail-on: surrounding whitespace trimmed to $resolved" ;;
      *) fail_test "fail-on: surrounding whitespace trimmed" "got '$resolved'" ;;
    esac
  done
)

(
  out="$workdir/out11"
  : >"$out"
  GITHUB_OUTPUT="$out" "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "strict: defaults to false" "$(output "$out" strict)" "false"
  : >"$out"
  GITHUB_OUTPUT="$out" INPUT_STRICT="TRUE" "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "strict: TRUE -> true" "$(output "$out" strict)" "true"
)

(
  out="$workdir/out12"
  : >"$out"
  GITHUB_OUTPUT="$out" "$scripts/resolve-inputs.sh" >/dev/null
  assert_eq "on-too-large: unset stays empty" "$(output "$out" on-too-large)" ""
  for pair in "block:block" " WARN :warn" "Allow:allow"; do
    : >"$out"
    GITHUB_OUTPUT="$out" INPUT_ON_TOO_LARGE="${pair%%:*}" "$scripts/resolve-inputs.sh" >/dev/null
    assert_eq "on-too-large: '${pair%%:*}' -> ${pair##*:}" "$(output "$out" on-too-large)" "${pair##*:}"
  done
  # A typo must fail before the install, never fall back to a policy nobody wrote.
  for bad in "maybe" "w a r n" "ignore"; do
    : >"$out"
    if GITHUB_OUTPUT="$out" INPUT_ON_TOO_LARGE="$bad" "$scripts/resolve-inputs.sh" >/dev/null 2>&1; then
      fail_test "on-too-large: '$bad' is rejected" "expected a non-zero exit"
    else
      ok "on-too-large: '$bad' is rejected"
    fi
  done
)

echo "scan.sh (missing API key)"
# Which explanation a missing key gets depends on where the pull request came
# from: only a fork is withheld the secrets.
(
  event="$workdir/event.json"
  missing_key() {
    env -u OSSPREY_API_KEY -u API_KEY GITHUB_OUTPUT="$workdir/out-scan" \
      GITHUB_EVENT_PATH="$event" GITHUB_REPOSITORY="acme/app" "$@" "$scripts/scan.sh" 2>&1
  }
  echo '{"pull_request":{"head":{"repo":{"full_name":"someone/app"}}}}' >"$event"
  log="$(missing_key GITHUB_EVENT_NAME=pull_request GITHUB_ACTOR=someone)"
  assert_contains "fork PR: fork-secrets message" "$log" "opened from a fork"
  log="$(missing_key GITHUB_EVENT_NAME=pull_request_target GITHUB_ACTOR=someone)"
  assert_contains "fork PR (target): secret not set" "$log" "OSSPREY_API_KEY secret is not set"
  assert_not_contains "fork PR (target): does not blame forks" "$log" "opened from a fork"

  echo '{"pull_request":{"head":{"repo":{"full_name":"acme/app"}}}}' >"$event"
  log="$(missing_key GITHUB_EVENT_NAME=pull_request GITHUB_ACTOR=octocat)"
  assert_contains "same-repo PR: secret not set" "$log" "OSSPREY_API_KEY secret is not set"
  assert_not_contains "same-repo PR: does not blame forks" "$log" "opened from a fork"
  assert_not_contains "same-repo PR: no Dependabot note" "$log" "Dependabot secrets"

  : >"$workdir/out-scan"
  log="$(missing_key GITHUB_EVENT_NAME=pull_request "GITHUB_ACTOR=dependabot[bot]")"
  assert_contains "dependabot PR: secret not set" "$log" "OSSPREY_API_KEY secret is not set"
  assert_contains "dependabot PR: names Dependabot secrets" "$log" "Dependabot secrets"
  assert_not_contains "dependabot PR: does not blame forks" "$log" "opened from a fork"
  assert_eq "missing key: verdict error" "$(output "$workdir/out-scan" verdict)" "error"
)

echo "install-cli.sh"
# A pinned CLI that predates --fail-on must say so before the catalogue rather
# than dying later on "unknown flag" and reporting it as a failed scan.
(
  stub="$workdir/stub"
  mkdir -p "$stub"
  cat >"$stub/old" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "--version" ] && { echo "ossprey v0.17.0"; exit 0; }
[ "$1" = "scan" ] && [ "$2" = "--help" ] && { echo "  --report string"; exit 0; }
exit 0
STUB
  cat >"$stub/new" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "--version" ] && { echo "ossprey v0.21.0"; exit 0; }
[ "$1" = "scan" ] && [ "$2" = "--help" ] && { echo "  --report string"; echo "  --fail-on string"; exit 0; }
exit 0
STUB
  chmod +x "$stub/old" "$stub/new"

  if OSSPREY_CLI="$stub/old" FAIL_ON="Critical" RUNNER_TEMP="$stub/t1" \
    "$scripts/install-cli.sh" >/dev/null 2>&1; then
    fail_test "fail-on on a CLI without the flag is refused" "expected a non-zero exit"
  else
    ok "fail-on on a CLI without the flag is refused"
  fi

  if OSSPREY_CLI="$stub/old" RUNNER_TEMP="$stub/t2" \
    "$scripts/install-cli.sh" >/dev/null 2>&1; then
    ok "the same CLI still installs when fail-on is unset"
  else
    fail_test "the same CLI still installs when fail-on is unset" "expected exit 0"
  fi

  if OSSPREY_CLI="$stub/new" FAIL_ON="Critical" RUNNER_TEMP="$stub/t3" \
    "$scripts/install-cli.sh" >/dev/null 2>&1; then
    ok "fail-on on a CLI that carries the flag is accepted"
  else
    fail_test "fail-on on a CLI that carries the flag is accepted" "expected exit 0"
  fi

  cat >"$stub/toolarge" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "--version" ] && { echo "ossprey v0.50.0"; exit 0; }
[ "$1" = "scan" ] && [ "$2" = "--help" ] && { echo "  --report string"; echo "  --on-too-large string"; exit 0; }
exit 0
STUB
  chmod +x "$stub/toolarge"

  if OSSPREY_CLI="$stub/new" ON_TOO_LARGE="warn" RUNNER_TEMP="$stub/t4" \
    "$scripts/install-cli.sh" >/dev/null 2>&1; then
    fail_test "on-too-large on a CLI without the flag is refused" "expected a non-zero exit"
  else
    ok "on-too-large on a CLI without the flag is refused"
  fi

  if OSSPREY_CLI="$stub/toolarge" ON_TOO_LARGE="warn" RUNNER_TEMP="$stub/t5" \
    "$scripts/install-cli.sh" >/dev/null 2>&1; then
    ok "on-too-large on a CLI that carries the flag is accepted"
  else
    fail_test "on-too-large on a CLI that carries the flag is accepted" "expected exit 0"
  fi
)

echo "scan.sh"
# The stub CLI writes $FIXTURE as its report, or no report when FIXTURE is unset.
(
  stub="$workdir/scanstub"
  mkdir -p "$stub"
  cat >"$stub/ossprey" <<'STUB'
#!/usr/bin/env bash
[ -n "${ARGS_LOG:-}" ] && printf '%s\n' "$*" >"$ARGS_LOG"
while [ $# -gt 0 ]; do
  [ "$1" = "--report" ] && [ -n "${FIXTURE:-}" ] && cp "$FIXTURE" "$2"
  shift
done
exit "${STUB_EXIT:-0}"
STUB
  chmod +x "$stub/ossprey"

  out="$workdir/scan1"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-clean-unscanned.json" RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "unscanned: verdict" "$(output "$out" verdict)" "clean"
  assert_eq "unscanned: read from the report" "$(output "$out" unscanned)" "2"

  out="$workdir/scan2"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-clean.json" RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "unscanned: 0 when the report omits it" "$(output "$out" unscanned)" "0"

  out="$workdir/scan3"
  : >"$out"
  PATH="$stub:$PATH" RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "no report: verdict disabled" "$(output "$out" verdict)" "disabled"
  assert_eq "no report: unscanned 0" "$(output "$out" unscanned)" "0"
  assert_eq "no report: too-large-count 0" "$(output "$out" too-large-count)" "0"

  # A too-large block exits 2, the code an error shares. The report is written
  # first, and it is the verdict: reading the exit code would call it a failed scan.
  out="$workdir/scan4"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-too-large.json" STUB_EXIT=2 RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "too_large exit 2: verdict from the report" "$(output "$out" verdict)" "too_large"
  assert_eq "too_large exit 2: too-large-count" "$(output "$out" too-large-count)" "2"
  assert_eq "too_large exit 2: too-large names the package" \
    "$(output "$out" too-large | jq -r '.[0].name')" "huge-blob"
  assert_eq "too_large exit 2: exit code recorded" "$(output "$out" exit-code)" "2"

  out="$workdir/scan5"
  : >"$out"
  PATH="$stub:$PATH" STUB_EXIT=2 RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "exit 2 with no report: verdict error" "$(output "$out" verdict)" "error"

  out="$workdir/scan6"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-malware-too-large.json" STUB_EXIT=1 RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "malware + too_large: verdict malware" "$(output "$out" verdict)" "malware"
  assert_eq "malware + too_large: too-large-count" "$(output "$out" too-large-count)" "1"

  out="$workdir/scan7"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-clean.json" RUNNER_TEMP="$stub" ARGS_LOG="$workdir/args7" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x ON_TOO_LARGE=warn "$scripts/scan.sh" >/dev/null 2>&1
  assert_contains "on-too-large: passed as the flag" "$(cat "$workdir/args7")" "--on-too-large warn"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-clean.json" RUNNER_TEMP="$stub" ARGS_LOG="$workdir/args8" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_not_contains "on-too-large: unset passes no flag" "$(cat "$workdir/args8")" "--on-too-large"

  # analysis_failed under block exits 2 as too_large does; the report decides.
  out="$workdir/scan9"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-analysis-failed.json" STUB_EXIT=2 RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "analysis_failed exit 2: verdict from the report" "$(output "$out" verdict)" "analysis_failed"
  assert_eq "analysis_failed exit 2: analysis-failed-count" "$(output "$out" analysis-failed-count)" "2"
  assert_eq "analysis_failed exit 2: carries the reason" \
    "$(output "$out" analysis-failed | jq -r '.[0].reason')" "timed_out"
  assert_eq "analysis_failed exit 2: too-large-count 0" "$(output "$out" too-large-count)" "0"

  out="$workdir/scan10"
  : >"$out"
  PATH="$stub:$PATH" FIXTURE="$fixtures/report-too-large-and-analysis-failed.json" STUB_EXIT=2 RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "too_large + analysis_failed: verdict too_large" "$(output "$out" verdict)" "too_large"
  assert_eq "too_large + analysis_failed: both counted" \
    "$(output "$out" too-large-count)/$(output "$out" analysis-failed-count)" "1/1"

  out="$workdir/scan11"
  : >"$out"
  PATH="$stub:$PATH" RUNNER_TEMP="$stub" \
    GITHUB_OUTPUT="$out" INPUT_API_KEY=x "$scripts/scan.sh" >/dev/null 2>&1
  assert_eq "no report: analysis-failed-count 0" "$(output "$out" analysis-failed-count)" "0"
  assert_eq "no report: analysis-failed empty" "$(output "$out" analysis-failed)" "[]"
)

echo "summary.sh"
(
  out="$workdir/out5"
  : >"$out"
  summary="$workdir/summary.md"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" \
    VERDICT="malware" REPORT="$fixtures/report-malware.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "malware: heading" "$md" "malware detected"
  assert_contains "malware: count" "$md" "**2 malicious packages**"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "malware: names the package" "$md" '`requests`'
  # shellcheck disable=SC2016
  assert_contains "malware: names the scoped package" "$md" '`@acme/logger`'
  assert_contains "malware: marker leads the body" "$md" '<!-- ossprey-scan -->'
  # A description is API text dropped into a Markdown table in a comment: a raw
  # "|" would break the table and raw HTML would render.
  assert_contains "malware: escapes pipes" "$md" 'Pipes \| through a table'
  assert_not_contains "malware: escapes HTML" "$md" '<img src=x>'
  assert_contains "malware: flattens newlines" "$md" 'and embeds &lt;img src=x> HTML.'
  assert_contains "malware: writes the job summary" "$(cat "$summary")" "malware detected"
  assert_contains "malware: writes a body file" "$(cat "$workdir/ossprey-comment.md")" "malware detected"
)

(
  out="$workdir/out5i"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="informational" REPORT="$fixtures/report-informational.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "informational: heading" "$md" "informational findings"
  assert_contains "informational: count" "$md" "**1 informational finding**"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "informational: names the package" "$md" '`left-bad`'
  assert_contains "informational: says it does not fail" "$md" "do **not** fail the build"
  assert_not_contains "informational: never says malware detected" "$md" "malware detected"
  assert_not_contains "informational: never says clean" "$md" "no malware found"
)

# A mixed scan must count only the malicious packages, or the comment overstates
# what was found.
(
  out="$workdir/out5m"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="malware" REPORT="$fixtures/report-mixed.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "mixed: heading" "$md" "malware detected"
  assert_contains "mixed: counts only the malicious" "$md" "**2 malicious packages**"
  assert_not_contains "mixed: does not count the informational" "$md" "**3 malicious packages**"
  # shellcheck disable=SC2016
  assert_not_contains "mixed: informational not in the malware table" "$md" '`left-bad`'
)

# A CLI released before the informational array existed omits the key entirely.
# The action has to keep working against it, because the action and the CLI are
# versioned separately and users pin whatever they pin.
(
  out="$workdir/out5l"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="malware" REPORT="$fixtures/report-legacy-cli.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "legacy cli: still renders the malware verdict" "$md" "**2 malicious packages**"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "legacy cli: still names the package" "$md" '`requests`'
)

(
  out="$workdir/out6"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="clean" REPORT="$fixtures/report-clean.json" SCAN_PATH="." \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "clean: heading" "$md" "no malware found"
  assert_contains "clean: component count" "$md" "Scanned 7 dependencies"
  assert_not_contains "clean: full coverage says nothing about unanalysed" "$md" "not analysed"
)

# A clean scan that did not analyse some dependencies must not read as full coverage.
(
  out="$workdir/out6u"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="clean" REPORT="$fixtures/report-clean-unscanned.json" SCAN_PATH="." \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "clean/unscanned: heading" "$md" "no malware found"
  assert_contains "clean/unscanned: scanned of total" "$md" "Scanned 5 of 7 dependencies"
  assert_contains "clean/unscanned: names the gap" "$md" "2 were not analysed"
  assert_not_contains "clean/unscanned: never claims all were scanned" "$md" "Scanned 7 dependencies"
)

# A quota skip checked nothing. Rendering it as "clean" would be a lie the
# whole pipeline then acts on.
(
  out="$workdir/out7"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="skipped" REPORT="$fixtures/report-skipped.json" SCAN_PATH="." \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "skipped: heading" "$md" "scan skipped"
  assert_contains "skipped: reason" "$md" "Monthly scan quota exhausted."
  assert_contains "skipped: reset time" "$md" "Quota resets at 2026-09-01T00:00:00Z."
  assert_contains "skipped: not a clean verdict" "$md" "Nothing was checked"
  assert_not_contains "skipped: never says clean" "$md" "no malware found"
)

(
  out="$workdir/out7u"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="skipped" REPORT="$fixtures/report-skipped-unscannable.json" SCAN_PATH="." \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "skipped/unscannable: heading" "$md" "scan skipped"
  assert_contains "skipped/unscannable: reason" "$md" "nothing in this project is in an ecosystem Ossprey scans"
  assert_contains "skipped/unscannable: not a clean verdict" "$md" "Nothing was checked"
  assert_not_contains "skipped/unscannable: no quota reset" "$md" "Quota resets"
  assert_not_contains "skipped/unscannable: never says clean" "$md" "no malware found"
)

# A package too large to verify was not checked. Neither verdict may read as
# clean, and the names are API text, escaped like a finding's.
(
  out="$workdir/out7t"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="too_large" REPORT="$fixtures/report-too-large.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "too_large: heading" "$md" "packages too large to verify"
  assert_contains "too_large: count" "$md" "**2 packages**"
  assert_contains "too_large: says not checked" "$md" "not checked for malware"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "too_large: names the package" "$md" '`huge-blob`'
  assert_contains "too_large: escapes pipes and HTML" "$md" '@acme/big\|pipe&lt;b>'
  assert_not_contains "too_large: no raw HTML" "$md" '<b>'
  assert_contains "too_large: says the build fails" "$md" "fails the build"
  assert_not_contains "too_large: never says clean" "$md" "no malware found"
  assert_not_contains "too_large: never says malware detected" "$md" "malware detected"
)
(
  out="$workdir/out7v"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="unverified" REPORT="$fixtures/report-unverified.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "unverified: heading" "$md" "packages not verified"
  assert_contains "unverified: count is singular" "$md" "**1 package** in"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "unverified: names the package" "$md" '`torch`'
  assert_contains "unverified: says not checked" "$md" "not checked for malware"
  assert_contains "unverified: not a clean verdict" "$md" "not a clean verdict"
  assert_not_contains "unverified: never says clean" "$md" "no malware found"
)
(
  out="$workdir/out7mt"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="malware" REPORT="$fixtures/report-malware-too-large.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "malware + too_large: heading" "$md" "malware detected"
  assert_contains "malware + too_large: lists the unverified" "$md" "Also not verified"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "malware + too_large: names the too-large package" "$md" '`torch`'
  # A malware report without the array shows no such section.
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="malware" REPORT="$fixtures/report-malware.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  assert_not_contains "malware alone: no unverified section" "$(output "$out" markdown)" "Also not verified"
)

# A package the platform could not analyse fails under block with its own
# heading, never the generic "scan failed" one, and shows each reason.
(
  out="$workdir/out7c"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="analysis_failed" REPORT="$fixtures/report-analysis-failed.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "analysis_failed: heading" "$md" "packages could not be analysed"
  assert_contains "analysis_failed: count" "$md" "**2 packages**"
  assert_contains "analysis_failed: says not checked" "$md" "not checked for malware"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "analysis_failed: names the package" "$md" '`slow-pkg`'
  assert_contains "analysis_failed: shows the description" "$md" "Analysis timed out before a verdict was reached."
  assert_contains "analysis_failed: shows the reason" "$md" "(reason: timed_out)"
  assert_contains "analysis_failed: escapes the name" "$md" '@acme/odd\|pkg&lt;i>'
  assert_contains "analysis_failed: escapes the description" "$md" '&lt;b>retry&lt;/b> \| later.'
  assert_not_contains "analysis_failed: no raw HTML" "$md" '<b>'
  assert_contains "analysis_failed: says the build fails" "$md" "fails the build"
  assert_not_contains "analysis_failed: not a failed scan" "$md" "scan failed"
  assert_not_contains "analysis_failed: never says nothing was checked" "$md" "nothing was checked"
  assert_not_contains "analysis_failed: never says clean" "$md" "no malware found"
  assert_contains "analysis_failed: writes a body file" "$(cat "$workdir/ossprey-comment.md")" "could not be analysed"
)
(
  out="$workdir/out7d"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="unverified" REPORT="$fixtures/report-unverified-analysis-failed.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "unverified/analysis_failed: heading" "$md" "packages not verified"
  assert_contains "unverified/analysis_failed: counts the package" "$md" "**1 package** in"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "unverified/analysis_failed: names it" "$md" '`flaky`'
  assert_contains "unverified/analysis_failed: shows the reason" "$md" "(reason: worker_failed)"
  assert_not_contains "unverified/analysis_failed: no empty size-limit section" "$md" "size limit"
  assert_contains "unverified/analysis_failed: not a clean verdict" "$md" "not a clean verdict"
  assert_not_contains "unverified/analysis_failed: never says clean" "$md" "no malware found"
)
(
  out="$workdir/out7e"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="too_large" REPORT="$fixtures/report-too-large-and-analysis-failed.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "too_large + analysis_failed: heading" "$md" "packages too large to verify"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "too_large + analysis_failed: names the too-large package" "$md" '`torch`'
  assert_contains "too_large + analysis_failed: lists the analysis failure" "$md" "Also not analysed"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "too_large + analysis_failed: names it" "$md" '`flaky`'
)
(
  out="$workdir/out7f"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" \
    VERDICT="malware" REPORT="$fixtures/report-malware-analysis-failed.json" SCAN_PATH="app" \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "malware + analysis_failed: heading" "$md" "malware detected"
  assert_contains "malware + analysis_failed: lists the analysis failure" "$md" "Also not analysed"
  # shellcheck disable=SC2016  # backticks are Markdown, not a subshell
  assert_contains "malware + analysis_failed: names it" "$md" '`flaky`'
  assert_not_contains "malware + analysis_failed: no too-large section" "$md" "Also not verified"
)

(
  out="$workdir/out8"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" VERDICT="error" REPORT="" SCAN_PATH="." \
    "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "error: heading" "$md" "scan failed"
  assert_contains "error: says nothing was checked" "$md" "nothing was checked"
)

# A deliberate no-scan is neither clean nor a failure, and the summary has to
# name which switch did it — otherwise a green-but-unscanned build looks like a
# passing one.
(
  out="$workdir/out8b"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" VERDICT="disabled" REPORT="" SCAN_PATH="." \
    OSSPREY_CI_CACHE_SCAN_ONLY=1 "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "disabled: heading" "$md" "scanning disabled"
  assert_contains "disabled: names the switch" "$md" "OSSPREY_CI_CACHE_SCAN_ONLY"
  assert_contains "disabled: not a clean verdict" "$md" "Nothing was checked"
  assert_not_contains "disabled: never says clean" "$md" "no malware found"
  assert_not_contains "disabled: is not a failure" "$md" "scan failed"
)
(
  out="$workdir/out8c"
  : >"$out"
  RUNNER_TEMP="$workdir" GITHUB_OUTPUT="$out" VERDICT="disabled" REPORT="" SCAN_PATH="." \
    OSSPREY_SKIP_CI=true "$scripts/summary.sh" >/dev/null
  md="$(output "$out" markdown)"
  assert_contains "disabled/skip-ci: names the switch" "$(output "$out" markdown)" "OSSPREY_SKIP_CI"
  assert_contains "disabled/skip-ci: no scan ran" "$md" "no scan ran"
)

echo "comment.sh"
# On "on-failure" a failing verdict opens a comment and a passing one does not.
# curl is stubbed: no earlier comment exists, and every call is logged.
(
  stub="$workdir/curlstub"
  mkdir -p "$stub"
  cat >"$stub/curl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$CURL_LOG"
case "$*" in
  *"-X POST"*) echo '{}' ;;
  *) echo '[]' ;;
esac
STUB
  chmod +x "$stub/curl"
  body="$workdir/comment-body.md"
  printf '%s\n' '<!-- ossprey-scan -->' 'body' >"$body"

  # comment_posts <verdict> prints "yes" when the script POSTed a new comment.
  comment_posts() {
    local log="$workdir/curl-$1.log"
    : >"$log"
    PATH="$stub:$PATH" CURL_LOG="$log" MODE=on-failure VERDICT="$1" BODY_FILE="$body" \
      GH_TOKEN=t PR_NUMBER=1 REPO=o/r API=http://api.invalid "$scripts/comment.sh" >/dev/null 2>&1
    if grep -q -- "-X POST" "$log"; then echo yes; else echo no; fi
  }
  assert_eq "on-failure: analysis_failed opens a comment" "$(comment_posts analysis_failed)" "yes"
  assert_eq "on-failure: too_large opens a comment" "$(comment_posts too_large)" "yes"
  assert_eq "on-failure: malware opens a comment" "$(comment_posts malware)" "yes"
  assert_eq "on-failure: unverified opens no comment" "$(comment_posts unverified)" "no"
  assert_eq "on-failure: clean opens no comment" "$(comment_posts clean)" "no"
)

echo "verdict.sh"
(
  VERDICT="clean" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "clean exits 0" "$?" "0"
)
(
  log="$(VERDICT="clean" "$scripts/verdict.sh" 2>&1)"
  assert_contains "clean log: found no malware" "$log" "found no malware"
  assert_not_contains "clean log: full coverage says nothing about unanalysed" "$log" "not analysed"
)
(
  log="$(VERDICT="clean" UNSCANNED=2 "$scripts/verdict.sh" 2>&1)"
  assert_eq "clean with unscanned exits 0" "$?" "0"
  assert_contains "clean with unscanned names the gap" "$log" "2 dependencies were not analysed"
  assert_not_contains "clean with unscanned is not an annotation" "$log" "::"
  log="$(VERDICT="clean" UNSCANNED=1 "$scripts/verdict.sh" 2>&1)"
  assert_contains "clean with one unscanned is singular" "$log" "1 dependency was not analysed"
)
(
  # A quota skip is not the user's fault and must not fail their build.
  VERDICT="skipped" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "skipped exits 0" "$?" "0"
)
(
  VERDICT="malware" FINDINGS_COUNT=2 "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "malware exits 1" "$?" "1"
)
(
  VERDICT="error" EXIT_CODE=1 "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "error exits 1" "$?" "1"
)
(
  # Below the severity floor: reported, never a reason to fail someone's build.
  VERDICT="informational" INFORMATIONAL_COUNT=1 "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "informational exits 0" "$?" "0"
)
(
  log="$(VERDICT="informational" INFORMATIONAL_COUNT=1 "$scripts/verdict.sh" 2>&1)"
  assert_contains "informational warns rather than erroring" "$log" "::warning::"
  assert_not_contains "informational never claims the scan failed" "$log" "did not complete"
)
(
  # The regression this whole change exists to prevent: before the verdict was
  # recognised it fell through to the error branch and failed the job.
  VERDICT="informational" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "informational with no count still exits 0" "$?" "0"
)
(
  # The rollout kill switch exists to stop scanning, not to stop the build.
  VERDICT="disabled" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "disabled exits 0" "$?" "0"
)
(
  VERDICT="malware" FINDINGS_COUNT=2 SOFT_FAIL=true "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "soft-fail keeps malware green" "$?" "0"
)
(
  log="$(VERDICT="malware" FINDINGS_COUNT=2 "$scripts/verdict.sh" 2>&1)"
  assert_contains "malware annotates the log" "$log" "::error::"
)

(
  tl="$fixtures/report-too-large.json"
  VERDICT="too_large" REPORT="$tl" EXIT_CODE=2 "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "too_large exits 1" "$?" "1"
  log="$(VERDICT="too_large" REPORT="$tl" EXIT_CODE=2 "$scripts/verdict.sh" 2>&1)"
  assert_contains "too_large is an error annotation" "$log" "::error::"
  assert_contains "too_large names each package" "$log" "huge-blob@9.9.9 (npm), @acme/big|pipe<b>@1.0.0 (npm)"
  assert_not_contains "too_large is not a failed scan" "$log" "did not complete"
  assert_not_contains "too_large never claims clean" "$log" "found no malware"
  VERDICT="too_large" REPORT="$tl" SOFT_FAIL=true "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "soft-fail keeps too_large green" "$?" "0"

  # A name with a newline must not forge a second workflow command.
  nl="$workdir/too-large-newline.json"
  printf '%s\n' '{"verdict":"too_large","findings":[],"too_large":[{"name":"evil\n::notice::forged","version":"1"}]}' >"$nl"
  log="$(VERDICT="too_large" REPORT="$nl" "$scripts/verdict.sh" 2>&1)"
  assert_eq "too_large: one annotation line per package list" "$(printf '%s\n' "$log" | grep -c '^::')" "1"
)
(
  un="$fixtures/report-unverified.json"
  VERDICT="unverified" REPORT="$un" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "unverified exits 0" "$?" "0"
  log="$(VERDICT="unverified" REPORT="$un" "$scripts/verdict.sh" 2>&1)"
  assert_contains "unverified warns" "$log" "::warning::"
  assert_contains "unverified names the package" "$log" "torch@2.5.1 (pypi)"
  assert_not_contains "unverified never claims clean" "$log" "found no malware"
  assert_not_contains "unverified is not a failed scan" "$log" "did not complete"
)
(
  mt="$fixtures/report-malware-too-large.json"
  log="$(VERDICT="malware" FINDINGS_COUNT=1 REPORT="$mt" "$scripts/verdict.sh" 2>&1)"
  assert_contains "malware + too_large names the too-large package" "$log" "also could not verify 1 package: torch@2.5.1 (pypi)"
  log="$(VERDICT="malware" FINDINGS_COUNT=2 REPORT="$fixtures/report-malware.json" "$scripts/verdict.sh" 2>&1)"
  assert_not_contains "malware alone says nothing of too-large" "$log" "could not verify"
)
(
  af="$fixtures/report-analysis-failed.json"
  VERDICT="analysis_failed" REPORT="$af" EXIT_CODE=2 "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "analysis_failed exits 1" "$?" "1"
  log="$(VERDICT="analysis_failed" REPORT="$af" EXIT_CODE=2 "$scripts/verdict.sh" 2>&1)"
  assert_contains "analysis_failed is an error annotation" "$log" "::error::"
  assert_contains "analysis_failed names each package with its reason" "$log" \
    "slow-pkg@1.2.3 (npm): Analysis timed out before a verdict was reached."
  assert_contains "analysis_failed names the second package" "$log" "@acme/odd|pkg<i>@2.0.0 (npm)"
  assert_not_contains "analysis_failed is not a failed scan" "$log" "did not complete"
  assert_not_contains "analysis_failed never claims clean" "$log" "found no malware"
  VERDICT="analysis_failed" REPORT="$af" SOFT_FAIL=true "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "soft-fail keeps analysis_failed green" "$?" "0"

  nl="$workdir/analysis-failed-newline.json"
  printf '%s\n' '{"verdict":"analysis_failed","findings":[],"analysis_failed":[{"name":"x","description":"bad\n::notice::forged"}]}' >"$nl"
  log="$(VERDICT="analysis_failed" REPORT="$nl" "$scripts/verdict.sh" 2>&1)"
  assert_eq "analysis_failed: one annotation line" "$(printf '%s\n' "$log" | grep -c '^::')" "1"

  ua="$fixtures/report-unverified-analysis-failed.json"
  VERDICT="unverified" REPORT="$ua" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "unverified/analysis_failed exits 0" "$?" "0"
  log="$(VERDICT="unverified" REPORT="$ua" "$scripts/verdict.sh" 2>&1)"
  assert_contains "unverified/analysis_failed warns" "$log" "::warning::"
  assert_contains "unverified/analysis_failed names the package" "$log" "flaky@0.1.0 (pypi): The analysis worker failed."
  assert_not_contains "unverified/analysis_failed never says too large" "$log" "too large"
  assert_not_contains "unverified/analysis_failed never says 0 packages" "$log" "0 packages"

  both="$fixtures/report-too-large-and-analysis-failed.json"
  log="$(VERDICT="too_large" REPORT="$both" EXIT_CODE=2 "$scripts/verdict.sh" 2>&1)"
  assert_contains "too_large + analysis_failed names the too-large package" "$log" "torch@2.5.1 (pypi)"
  assert_contains "too_large + analysis_failed names the analysis failure" "$log" "also could not analyse 1 package: flaky@0.1.0"

  log="$(VERDICT="malware" FINDINGS_COUNT=1 REPORT="$fixtures/report-malware-analysis-failed.json" "$scripts/verdict.sh" 2>&1)"
  assert_contains "malware + analysis_failed names the analysis failure" "$log" "also could not analyse 1 package: flaky@0.1.0"
)

echo "verdict.sh (strict)"
# report <name> <json> — write a report fixture and print its path.
report() {
  printf '%s\n' "$2" >"$workdir/$1.json"
  echo "$workdir/$1.json"
}
# strict_exit <report> <verdict> — the exit status under strict: true.
strict_exit() {
  VERDICT="$2" REPORT="$1" STRICT=true EXIT_CODE=1 "$scripts/verdict.sh" >/dev/null 2>&1
  echo "$?"
}
(
  assert_eq "strict: clean report passes" "$(strict_exit "$fixtures/report-clean.json" clean)" "0"
  assert_eq "strict: informational passes" \
    "$(strict_exit "$fixtures/report-informational.json" informational)" "0"
  assert_eq "strict: skipped fails" "$(strict_exit "$fixtures/report-skipped.json" skipped)" "1"
  assert_eq "strict: disabled fails" "$(strict_exit "" disabled)" "1"
  assert_eq "strict: error fails" "$(strict_exit "" error)" "1"
  assert_eq "strict: malware fails" "$(strict_exit "$fixtures/report-malware.json" malware)" "1"
  assert_eq "strict: unverified fails" "$(strict_exit "$fixtures/report-unverified.json" unverified)" "1"
  assert_eq "strict: too_large fails" "$(strict_exit "$fixtures/report-too-large.json" too_large)" "1"
  log="$(VERDICT=unverified REPORT="$fixtures/report-unverified.json" STRICT=true "$scripts/verdict.sh" 2>&1)"
  assert_contains "strict: unverified names the package" "$log" "torch@2.5.1 (pypi)"
  assert_eq "strict: analysis_failed fails" \
    "$(strict_exit "$fixtures/report-analysis-failed.json" analysis_failed)" "1"
  assert_eq "strict: unverified analysis failure fails" \
    "$(strict_exit "$fixtures/report-unverified-analysis-failed.json" unverified)" "1"
  log="$(VERDICT=unverified REPORT="$fixtures/report-unverified-analysis-failed.json" STRICT=true "$scripts/verdict.sh" 2>&1)"
  assert_contains "strict: unverified analysis failure names the package" "$log" "flaky@0.1.0 (pypi)"

  zero="$(report zero '{"verdict":"clean","components":0,"findings":[]}')"
  assert_eq "strict: zero components fails" "$(strict_exit "$zero" clean)" "1"
  none="$(report none '{"verdict":"clean","components":4,"unscanned":4,"findings":[]}')"
  assert_eq "strict: unscanned >= components fails" "$(strict_exit "$none" clean)" "1"
  some="$(report some '{"verdict":"clean","components":4,"unscanned":1,"findings":[]}')"
  assert_eq "strict: some unscanned passes" "$(strict_exit "$some" clean)" "0"
  partial="$(report partial '{"verdict":"clean","components":4,"transitive":"partial","findings":[]}')"
  assert_eq "strict: transitive partial fails" "$(strict_exit "$partial" clean)" "1"
  full="$(report full '{"verdict":"clean","components":4,"transitive":"complete","findings":[]}')"
  assert_eq "strict: transitive complete passes" "$(strict_exit "$full" clean)" "0"
  assert_eq "strict: clean with no report fails" "$(strict_exit "" clean)" "1"

  log="$(VERDICT=clean REPORT="$partial" STRICT=true "$scripts/verdict.sh" 2>&1)"
  assert_contains "strict: says why" "$log" "transitive dependencies were only partly resolved"
  assert_not_contains "strict: never claims clean" "$log" "found no malware"

  VERDICT=skipped STRICT=true SOFT_FAIL=true "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "strict: soft-fail still wins" "$?" "0"

  # Non-strict is unchanged by any of it.
  VERDICT=clean REPORT="$zero" "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "non-strict: zero components passes" "$?" "0"
  VERDICT=clean REPORT="$partial" STRICT=false "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "non-strict: transitive partial passes" "$?" "0"
  VERDICT=disabled STRICT=false "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "non-strict: disabled passes" "$?" "0"
  VERDICT=unverified REPORT="$fixtures/report-unverified.json" STRICT=false "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "non-strict: unverified passes" "$?" "0"
  VERDICT=unverified REPORT="$fixtures/report-unverified-analysis-failed.json" STRICT=false "$scripts/verdict.sh" >/dev/null 2>&1
  assert_eq "non-strict: unverified analysis failure passes" "$?" "0"
)

echo
pass="$(wc -l <"$workdir/passed" | tr -d ' ')"
fail="$(wc -l <"$workdir/failed" | tr -d ' ')"
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
