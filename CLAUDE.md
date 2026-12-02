# CLAUDE.md

Guidance for Claude Code (claude.ai/code) working in this repository.

## What this is

`ossprey/gh-action` is the GitHub Action wrapper around the
[Ossprey CLI](https://github.com/ossprey/ossprey-cli): it scans a repository's
Python, JavaScript and Rust dependencies for supply-chain malware, fails the build on a
finding, and posts the malicious packages as a pull-request comment.

It holds no scanning logic of its own. Everything about *what* counts as
malware lives in the CLI; this repo is input plumbing, rendering and the
GitHub API call.

That division is deliberate and runs both ways. The CLI's job ends at
`--report`: a verdict plus the findings, in JSON, usable from any CI. Every
GitHub-shaped thing — the Markdown table, the sticky pull-request comment, the
job summary, `::error::` annotations, the v2 input aliases — lives here, and
stays here. When a change would be tidier as a CLI feature (`--report-format
markdown`, a `render` subcommand, the CLI posting the comment itself), that is
the wrong direction: it would put GitHub Actions UI in a binary that Python and
JavaScript developers install to run `ossprey scan`, and tie this repo's
rendering to the CLI's release cadence. Add it to `scripts/` instead. The only
changes to ask of the CLI are ones another CI system would want too.

## Layout

```text
action.yml            composite action: 6 steps, one script each
scripts/              the steps (bash); lib.sh is sourced, never executed
scripts/findings-table.jq   the Markdown table
test/unit/run.sh      unit tests — no network, no runner, no API
test/test_gh_action.sh      the whole flow, locally
test/*_simple_math/   scan fixtures (a dependency each, current — not our deps)
```

## Commands

```sh
./test/unit/run.sh                                    # unit tests
./test/test_gh_action.sh [path] [--live]              # end-to-end, locally
shellcheck -x scripts/*.sh test/*.sh test/unit/*.sh   # CI gates on this
OSSPREY_CLI=/path/to/ossprey ./test/test_gh_action.sh # against a local CLI build
```

## Architecture

The CLI is the contract. `scripts/scan.sh` runs `ossprey scan --report <file>`
and everything downstream reads that JSON: `verdict` (`clean` / `malware` /
`informational` / `unverified` / `too_large` / `analysis_failed` / `skipped`),
`components`, `unscanned` (omitted when 0), `findings[]` pre-split into `purl`,
`name`, `version`, `ecosystem`, `description`, `too_large[]` (omitted when
empty; same shape, no description) and `analysis_failed[]` (omitted when empty;
same shape plus `reason`, a free-form code such as `timed_out`; never repeats a
package already in `too_large[]`). **The action grades
nothing itself** — which findings fail is decided by the CLI against the
account's failing severity floor, served on the scan response (OSS-1994). The
`fail-on` input is passed straight through to `--fail-on` and validated here
only so a typo fails before the install rather than on "unknown flag".

**Those key names are a cross-repo contract** — `ossprey-cli`'s
`internal/scan/report.go` writes them and `test/smoke/report_smoke_test.go`
there pins them. The action needs a CLI carrying `scan --report`, which landed
after `v0.14.0`. `install-cli.sh` checks for the flag itself rather than
comparing versions — a hardcoded floor is one more number to keep in sync with
a cadence this repo does not control — and says so plainly rather than letting
the scan die on "unknown flag".

### Which client is this?

The action also names itself for the service's client-version metric:
`scripts/scan.sh` sets `OSSPREY_CLIENT=gh-action` on the CLI invocation, and a CLI
from the release that added `X-Ossprey-Client` / `X-Ossprey-Client-Version`
reports that name together with its own version. A submission from here is
therefore attributable to this action plus the CLI version it installed, and the
service counts anything older as `unknown` — the action never has to know or
hardcode a version, and must not try to: it cannot see its own ref
(`github.action_ref` is unreliable inside a composite action), which is exactly
why the CLI carries the version half of the pair.

When no report was written at all the action supplies a verdict of its own,
choosing between two by the CLI's exit code: `disabled` on exit 0 (a deliberate
no-verdict mode — `--skip-ci` / `--ci-cache-scan-only` or their env vars) and
`error` otherwise (the scan did not complete). Neither is clean — nothing was
checked either way — but only `error` fails the build. Do not collapse them:
calling a deliberate no-scan a failure turns the rollout kill switch into a red
build on every run.

Things that are the way they are on purpose:

- **Composite, not Docker.** v2 built a `python:3.12-slim` image on every run.
  The Go CLI is one downloaded binary, so jobs start in seconds. The cost is
  that Windows runners are out (the installer is `sh`, the binary Linux/macOS);
  `install-cli.sh` fails with that message rather than something cryptic.
- **Scanning and failing are separate steps.** `scan.sh` records the verdict
  and always exits 0; `verdict.sh` decides the exit status at the end. If the
  scan step failed the job directly, the pull-request comment would never be
  posted on the runs that most need it.
- **`skipped` is not `clean`.** A scan skipped for an exhausted quota, or
  because nothing in the project is in an ecosystem Ossprey scans, checked
  nothing. It exits 0 (neither must break someone's build) but the summary says
  so, and nothing may render it as "no malware found". `disabled` is the same
  bargain for a deliberate no-scan, and its summary names the switch
  responsible so a green run is never mistaken for a scanned one.
- **A verdict is never inferred from config.** `scan.sh` classifies on what the
  CLI *did* — report present, exit code — not on reading `OSSPREY_SKIP_CI`
  itself. The CLI's env truthiness is looser than the action's `is_true`
  (`lib.sh: env_enabled` mirrors it), so guessing would misclassify
  `OSSPREY_SKIP_CI=yep` as a failed scan. The env vars are read only to word
  the message.
- **Unverified is never clean.** The platform can refuse a package over its
  size limit (`too_large[]`) or fail to analyse one (`analysis_failed[]`, with
  a description and reason). One policy governs both: the `on-too-large`
  input, passed as `--on-too-large`, or `OSSPREY_ON_TOO_LARGE` from the step's
  env. Under the CLI's default `warn` (or `allow`) the verdict is
  `unverified`: exit 0 with a warning, failed only by `strict`. Under the
  opt-in `block` it is `too_large` (any too-large package, analysis failures
  listed beside it) or `analysis_failed` (only analysis failures), and the
  CLI exits 2, the code an error shares, so `scan.sh` must classify on the
  report whenever one exists and never on the exit code. `verdict.sh` fails
  both (soft-fail aside) and names each package. CLIs from before OSS-2942
  default to `block`, so the action never sets an input default of its own:
  empty means the CLI decides. Malware wins the verdict when either array is
  filled, so the malware rendering and annotation list both. Nothing renders
  any of them as "no malware found", and `analysis_failed` must never fall to
  the generic "scan failed" branch, since the rest of the scan completed.
- **Failing to comment never fails the build.** A missing
  `pull-requests: write` warns. A clean scan turning red over a comment
  permission would be indefensible.
- **The comment is sticky**, keyed on the `<!-- ossprey-scan -->` marker that
  leads every rendered body. Never change that marker: existing pull requests
  would sprout a second comment instead of updating the first. On
  `comment: on-failure` a clean run updates an existing comment but never opens
  one — so a fixed pull request shows ✅ instead of a stale 🚨.
- **Findings text is escaped before it reaches Markdown**
  (`findings-table.jq`): a `|` in a description would break the table and a `<`
  would render as HTML in a comment.
- **Step outputs are always heredoc-delimited** (`lib.sh: set_output`). A
  description can contain a newline, which the `name=value` form truncates —
  or worse, lets the remainder be parsed as further outputs.
- **The v2 snake_case inputs still work** and each warns
  (`resolve-inputs.sh`). Upgrading should be a one-line change to `uses:`.
  `mode` is accepted and *ignored*: the CLI detects the ecosystem from the
  files on disk. `test/unit/run.sh` and the `legacy-inputs` CI job pin this.
- **The scan fixtures carry one dependency each, kept current.** The
  scanner needs something to catalogue, and nothing more: `requests` for
  Python, `@ossprey/test-package` for npm and yarn — both zero-drama, the
  latter our own benign package that the API flags as malicious, so a `--live`
  run against the JavaScript fixtures reaches a real malware verdict rather
  than a simulated one. They used to be a stale set with a jest tree behind it,
  which bought no coverage — the CI cases run under `--dry-run-safe` /
  `--dry-run-malicious`, so the verdict never depended on what was in the
  lockfile — and cost a standing pile of Dependabot security alerts against
  files that are not this action's supply chain. Do not add dependencies here
  to make a fixture look realistic; the SBOM only needs a component.

- **A missing API key gets an explanation, not a stack trace.** On a
  pull request from a fork (head repo, read from `GITHUB_EVENT_PATH`, differs
  from `GITHUB_REPOSITORY`) the error is about fork secrets and prints the
  `if:` guard to add — and says not to reach for `pull_request_target`, which
  would hand secrets to fork code. A same-repo pull request is told the secret
  is not set; a Dependabot one, that it must be a Dependabot secret too.
- **`strict` is opt-in and only adds failures.** `verdict.sh` fails
  `skipped` / `disabled` / `unverified` (either kind of unchecked package), and a passing verdict whose report shows
  `components` 0, `unscanned` >= `components` or `transitive: "partial"`.
  Without it, behaviour is exactly as above. `soft-fail` still wins.

## CI

`.github/workflows/test.yml`: shellcheck, the unit tests, then the action run
end-to-end against a CLI **built from source** (via `OSSPREY_CLI`) rather than
a release, so a change there that breaks the report contract fails here instead
of in a user's pipeline.

Which CLI source: if a branch of the same name as this pull request's exists in
`ossprey-cli`, CI builds that; otherwise `main`. So a change spanning both repos
— which the `--report` contract regularly forces — is tested against its other
half, and falls back to `main` on its own once the CLI side merges. Give the two
branches the same name and it just works; there is nothing to undo afterwards.

Releases are cut by the manual `tag.yml` workflow, which tags the version,
moves the major tag (`v3`) when it is the newest in that major, and creates the
GitHub release. This rewrite is v3 (v2 was the Docker/Python action); the
README's examples and the dashboard's snippet reference `@v3`, so that tag must
exist.
