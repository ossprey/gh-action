# Ossprey GitHub Action

Scan your repository's Python, JavaScript and Rust dependencies for
supply-chain malware on every push and pull request. The action installs the
[Ossprey CLI](https://github.com/ossprey/ossprey-cli), catalogues the manifests
and lockfiles already in your repo, checks them against the
[Ossprey](https://www.ossprey.com) platform, and fails the build if any package
is known to be malicious.

Nothing is installed or executed from your dependency tree — the scan is static.
Rust (crates.io) scanning is available on Teams and Enterprise plans.

## Usage

```yaml
name: Ossprey

on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read
  pull-requests: write # only needed for the pull-request comment

jobs:
  ossprey:
    runs-on: ubuntu-latest
    # GitHub withholds repository secrets from pull requests opened from a
    # fork, so OSSPREY_API_KEY would be empty and every external contribution
    # would fail for a missing key rather than for malware. Skip those runs.
    # Do NOT switch this to pull_request_target — that hands your secrets to
    # code from the fork.
    if: >-
      github.event_name != 'pull_request' ||
      github.event.pull_request.head.repo.full_name == github.repository
    steps:
      - uses: actions/checkout@v4
      - uses: ossprey/gh-action@v3
        with:
          api-key: ${{ secrets.OSSPREY_API_KEY }}
```

Get an API key by running [`ossprey init`](https://github.com/ossprey/ossprey-cli#init--one-command-setup)
or from [dashboard.ossprey.com](https://dashboard.ossprey.com), and store it as
a repository secret.

Runs on Linux and macOS runners.

## What you get

On a pull request the action posts (and keeps updated) a single comment naming
the malicious packages, and writes the same table to the job summary:

> ## 🚨 Ossprey — malware detected
>
> **1 malicious package** in `.`:
>
> | Package | Version | Ecosystem | Detail |
> | --- | --- | --- | --- |
> | `@acme/logger` | `1.4.2` | npm | Exfiltrates environment variables on postinstall. |

The comment is sticky: the same comment is edited on every run, and flips to
✅ once the offending package is gone.

## Inputs

| Input | Default | Description |
|---|---|---|
| `path` | `.` | Directory to scan. |
| `api-key` | — | Ossprey API key. Falls back to the `OSSPREY_API_KEY` / `API_KEY` environment variables. |
| `api-url` | `https://api.ossprey.com` | Ossprey API URL. |
| `comment` | `on-failure` | Pull-request comment: `always`, `on-failure` (malware, a package too large to verify or that could not be analysed under the `block` policy, or a failed scan), or `never`. |
| `github-token` | `${{ github.token }}` | Token used to post that comment. |
| `soft-fail` | `false` | Report findings but let the job pass. |
| `strict` | `false` | Fail closed, for a required check: also fail on `skipped`, `disabled`, `unverified`, a scan that found or could scan no dependencies, and partly resolved transitive dependencies. See [Using as a required check](#using-as-a-required-check). |
| `fail-on` | account setting | Fail on findings graded at or above this severity: `Info`, `Low`, `Medium`, `High` or `Critical`. |
| `on-too-large` | the CLI's (`warn`) | What a package Ossprey could not verify (too large, or not analysed) does: `warn` or `allow` passes the job with a warning, `block` fails it. See [Packages Ossprey could not verify](#packages-ossprey-could-not-verify). |
| `sbom` | — | Path to write the full OSSBOM JSON to. |
| `cli-version` | `latest` | Ossprey CLI version, e.g. `v0.15.0`. Must be a release carrying `scan --report`; `v0.14.0` and earlier predate it. |
| `verbose` | `false` | Verbose CLI logging. |
| `dry-run-safe` | `false` | Skip the API and report clean. For testing the wiring. |
| `dry-run-malicious` | `false` | Skip the API and report a fake finding. For testing the wiring. |

`comment: on-failure` never opens a comment on a clean run, but it does update
one that is already there — so a pull request that removed its malware shows
the fix rather than a stale 🚨.

## What fails the build

Every finding is reported. Whether it *fails* the build is a severity floor: a
finding graded at or above the floor fails, one below it is a warning, and a
finding Ossprey could not grade fails whatever the floor is set to.

The floor is your **account's** setting, served with the scan, so changing it
once in the dashboard changes every repository and every other integration with
it. It defaults to `Low`, which makes `Info` the only grade reported without
failing.

`fail-on` overrides it for one workflow, in either direction:

```yaml
  - uses: ossprey/gh-action@v3
    with:
      api-key: ${{ secrets.OSSPREY_API_KEY }}
      fail-on: Critical   # a High finding is reported, not blocking
```

Prefer the account setting when every repository should agree. `fail-on` needs
a CLI carrying `scan --fail-on`, so leave `cli-version` at `latest` or pin one
new enough.

## Packages Ossprey could not verify

Two kinds of package can come back **not checked for malware**:

- **Too large to verify.** Ossprey does not download or unpack a package over
  its size limit. The platform decides what is too large; the action and the
  CLI only report it.
- **Could not be analysed.** The platform tried and failed to analyse the
  package, for example because the analysis timed out or the registry was
  unavailable. Each one carries a description and a reason code (`timed_out`,
  `worker_failed`, `registry_unavailable` and so on), shown in the summary and
  the pull-request comment. A rerun may succeed.

By default the job passes with the verdict `unverified`: a warning naming each
package, and a table of them in the summary and the pull-request comment. It is
never reported as clean. Under `strict: true`, `unverified` fails like
`skipped`.

To fail the job on them instead, choose the `block` policy with the
`on-too-large` input:

```yaml
  - uses: ossprey/gh-action@v3
    with:
      api-key: ${{ secrets.OSSPREY_API_KEY }}
      on-too-large: block   # fail on packages nobody could check
```

Under `block` the verdict is `too_large` when any package was too large to
verify (packages that could not be analysed are listed beside them), or
`analysis_failed` when the only unchecked packages are ones that could not be
analysed. Both fail the job unless `soft-fail` is set; padding a package past
the size limit is a way to slip it past the check. `warn` and `allow` both give
`unverified` (`allow` differs from `warn` only in the CLI's own log output).

The CLI also reads `OSSPREY_ON_TOO_LARGE` (`block`, `warn` or `allow`), so the
same policy can come from the step's, job's or an organisation's `env` instead
of the input; the input wins when both are set. Leaving both unset uses the
CLI's default, which is `warn`; CLI releases from before that change default
to `block`. A malware verdict still lists any packages that were too large to
verify or could not be analysed, so check `too-large-count` and
`analysis-failed-count` on that verdict too. `on-too-large` needs a CLI
carrying `scan --on-too-large`, so leave `cli-version` at `latest` or pin one
new enough.

## Using as a required check

A required status check should not go green on a scan that checked nothing.
`strict: true` makes the job fail, rather than pass with a warning, when:

- the verdict is `skipped`, `disabled`, `unverified` or `error` (`malware`,
  `too_large` and `analysis_failed` fail already);
- the scan found no dependencies (`components` is 0);
- none of them could be scanned (`unscanned` >= `components`);
- the report says transitive dependencies were only partly resolved
  (`transitive: "partial"`, from a CLI that reports it).

It does not demand full coverage: a scan where only some packages went
unscanned (private or unsupported ones) still passes, with a warning.

```yaml
jobs:
  ossprey:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      # Pin the action to a full commit SHA, so the code this check runs can't
      # change under it; keep the tag in a comment for Dependabot.
      - uses: ossprey/gh-action@<full-commit-sha> # v3.x.y
        with:
          api-key: ${{ secrets.OSSPREY_API_KEY }}
          strict: true
          # A pinned CLI is the binary you last reviewed, not whatever
          # `latest` resolves to on the day.
          cli-version: v0.45.1
```

Leave `soft-fail` unset: it still overrides `strict`. The CLI download is
checksum-verified against its release either way, which proves integrity, not
provenance — pinning both the action and `cli-version` is what fixes what runs.

**Dependabot pull requests** run with Dependabot secrets, not Actions secrets.
If the check is required on Dependabot's pull requests too, add
`OSSPREY_API_KEY` under *Settings → Secrets and variables → Dependabot* as
well, or every Dependabot pull request fails for a missing key.

Fork pull requests get no secrets at all, so a job with the `if:` guard from
[Usage](#usage) is skipped on them, and GitHub counts a skipped job as a
passing required check. If unscanned fork pull requests must be blocked, use a
separate gate (for example, require a review before merging fork pull
requests).

## Outputs

| Output | Description |
|---|---|
| `verdict` | `clean`, `malware`, `informational`, `unverified`, `too_large`, `analysis_failed`, `skipped`, `disabled` or `error`. |
| `findings-count` | Number of malicious packages. |
| `informational-count` | Number of informational findings. |
| `findings` | The malicious packages, as a compact JSON array. |
| `too-large-count` | Number of packages too large to verify, which were not checked. Can be non-zero on a `malware` verdict too. |
| `too-large` | Those packages, as a compact JSON array (`purl`, `ecosystem`, `name`, `version`, `type`). |
| `analysis-failed-count` | Number of packages Ossprey could not analyse, which were not checked. Can be non-zero on a `malware` or `too_large` verdict too. |
| `analysis-failed` | Those packages, as a compact JSON array (`purl`, `ecosystem`, `name`, `version`, `type`, `description`, `reason`). |
| `report` | Path to the JSON report from `ossprey scan --report`. |
| `summary` | The verdict as Markdown — the same text posted to the pull request. |

`informational` means the scan found something worth telling you about, but
nothing at or above the failing severity floor — for example a package npm has
since removed for malware, where there is no longer any code to install.
The job passes and the summary lists what was found. Unlike `skipped` this
verdict does mean the scan ran.

`unverified` means no malware was flagged, but at least one package was too
large to verify or could not be analysed, and so was not checked. The job
passes with a warning under the default `on-too-large` policy (`warn`) or
`allow`; it is not clean. `too_large` and `analysis_failed` are the same
outcome under `block`, and fail the job (unless `soft-fail`): `too_large` when
any package was too large, `analysis_failed` when every unchecked package was
one the platform could not analyse. See
[Packages Ossprey could not verify](#packages-ossprey-could-not-verify).

`skipped` means **nothing was checked**, because your Ossprey quota was
exhausted or nothing in the project is in an ecosystem Ossprey scans. It is not
a clean verdict; the job passes (neither should break your build) but the
summary says so plainly.

`disabled` means the CLI was told not to produce a verdict — `OSSPREY_SKIP_CI`
(no scan at all) or `OSSPREY_CI_CACHE_SCAN_ONLY` (submitted to the dashboard,
build never failed). Set either as job or org-level `env` while rolling Ossprey
out. Like `skipped` it passes the job and is not clean; the summary names which
switch did it, so a green run is never mistaken for a scanned one.

### Failing closed

The default is fail-open on `skipped` and `disabled`, because a quota limit is
a billing problem and a rollout switch shouldn't stop a team merging. If you
would rather a scan that checked nothing block the merge, set `strict: true` —
see [Using as a required check](#using-as-a-required-check).

Use the outputs to do your own thing with a finding:

```yaml
- uses: ossprey/gh-action@v3
  id: ossprey
  with:
    api-key: ${{ secrets.OSSPREY_API_KEY }}
    soft-fail: true
- if: steps.ossprey.outputs.verdict == 'malware'
  # Through the environment, never interpolated into the script: a package
  # description is text from the registry, and an apostrophe in it would end
  # the quoting — with whatever follows read as shell.
  env:
    FINDINGS: ${{ steps.ossprey.outputs.findings }}
  run: |
    printf '%s\n' "$FINDINGS" | jq -r '.[] | "\(.name)@\(.version)"'
```

## Upgrading from v2

v2 was a Docker action wrapping the Python CLI. v3 runs the Go CLI directly:
no image build, so jobs start in seconds instead of minutes.

The v2 input names still work and warn. Two behaviour changes:

- **`mode` is ignored.** The CLI detects `python-requirements` / `pipenv` /
  `poetry` / `npm` / `yarn` / `pnpm` / `uv` from the files in the directory and
  scans every ecosystem it finds, so there is nothing to declare.
- **Comments come from this action, not the CLI**, and need
  `permissions: pull-requests: write` on the job. `github_comments: true` maps
  to `comment: on-failure`.

| v2 | v3 |
|---|---|
| `package` | `path` |
| `url` | `api-url` |
| `github_comments` | `comment` |
| `soft_error` | `soft-fail` |
| `dry_run_safe` / `dry_run_malicious` | `dry-run-safe` / `dry-run-malicious` |
| `mode` | *(removed — detected automatically)* |
| `API_KEY` env var | `api-key` input (the env var still works) |

## How it works

`action.yml` is a composite action; each step is a script in `scripts/`:

| Script | Does |
|---|---|
| `resolve-inputs.sh` | Resolves inputs, maps the deprecated v2 names, warns. |
| `install-cli.sh` | Downloads the CLI (sha256-verified) onto `PATH`. |
| `scan.sh` | Runs `ossprey scan --report`, publishes the verdict as step outputs. |
| `summary.sh` | Renders the verdict as Markdown for the job summary and the comment. |
| `comment.sh` | Posts/updates the sticky pull-request comment. |
| `verdict.sh` | Decides the step's exit status. |

The scan and the exit status are separate steps on purpose: the comment has to
be posted before the job goes red.

Set `OSSPREY_CLI` to the path of an `ossprey` binary to use it instead of
downloading one — for self-hosted runners that pre-install the CLI, or ones
that can't reach github.com.

## Testing

```sh
./test/unit/run.sh          # unit tests for the step scripts — no network
./test/test_gh_action.sh    # the whole flow end to end, on your machine
shellcheck -x scripts/*.sh test/*.sh test/unit/*.sh
```

CI additionally runs the action end to end against a CLI built from source. If
a branch of the same name exists in `ossprey-cli`, it builds that one — so a
change spanning both repos is tested against its other half.

`test/test_gh_action.sh` uses `--dry-run-malicious`, so it needs no API key.
Pass `--live` (with `OSSPREY_API_KEY` set) to hit the real API. The projects
under `test/` are fixtures with deliberately old dependency sets for the
scanner to catalogue — they are not this repo's dependencies.

## Learn more

- [Ossprey](https://www.ossprey.com)
- [Ossprey CLI](https://github.com/ossprey/ossprey-cli) — the same scan on your machine, in pre-commit, or in front of `npm install`
