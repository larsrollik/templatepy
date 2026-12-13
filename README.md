# templatepy

[![DOI](https://zenodo.org/badge/doi/10.5281/zenodo.20360320.svg)](https://doi.org/10.5281/zenodo.20360320)

Copier template for modern Python packages.

**[→ Full documentation](https://larsrollik.github.io/templatepy)**

## Stack

| Tool | Role |
|---|---|
| uv | dependency management, virtual environments |
| hatchling + hatch-vcs | build backend; version from git tags |
| commitizen | Conventional Commits enforcement; auto bump on merge |
| ruff | linting + formatting |
| mypy | static type checking |
| pytest + pytest-cov | testing with coverage |
| gitleaks | secret scanning |

## Quickstart

```sh
uv tool install copier
copier copy https://git.20172024.xyz/larsrollik/templatepy.git my-new-project
cd my-new-project
git init && git add -A && git commit -m "chore: initial commit from templatepy"
uv sync --extra dev
uv run pre-commit install --hook-type pre-commit --hook-type commit-msg
```

## Update existing project

```sh
cd my-existing-project && copier update
```

## Release flow

```
feature branch  →  PR  →  CI gate (lint + test) must pass
                           merge blocked until green
                               ↓
                           merge to main (merge commit)
                               ↓
                           versioning.yml fires on push to main:
                           → cz bump → tag vX.Y.Z → dispatch release.yml
                               ↓
                           release.yml (on tag / dispatch):
                           → GitHub release (wheel + sdist attached)
                           → PyPI via OIDC trusted publishing (if enable_pypi_publishing)
                           → Zenodo webhook (if enabled)
```

## PyPI setup (one-time per repo)

Only if you answered `enable_pypi_publishing: true` (otherwise `release.yml`
makes the GitHub/Forgejo release but skips the publish step). Uses OIDC trusted
publishing: no API token stored in GitHub secrets.

1. pypi.org → project → Settings → Publishing → Add trusted publisher
2. Owner: `<github-user>`, Repository: `<repo>`, Workflow: `release.yml`
3. Done: the workflow handles authentication automatically.

## Branch protection (optional)

Generated projects ship a stepper that creates the repo, points you through
installing the release-bot App, and installs a `main-protected` ruleset
(require PR + review + the `CI` check, block force-push/deletion):

```sh
bash scripts/setup_repo.sh          # guided: create → App → protect
# or just the ruleset on an existing repo:
bash scripts/setup_branch_protection.sh
```

With `ci_platform` forgejo or both, `scripts/setup_forgejo_repo.sh` does the same
on Forgejo through its API, with the token from the git credential helper: it
creates the repo private, adds the release account (`version_push_user`, a
restricted machine user) as a write collaborator, protects `main` (required
`CI / CI (pull_request)` check, pushes only by that account, applied to admins,
no required approvals) and sets squash-only merges. The `VERSION_PUSH_TOKEN`
secret, a `write:repository` token of the release account, is set by hand on the
repo or once at user or organization level; the script prints the step.

`versioning.yml` is **adaptive**: with the App configured (`CI_BOT_CLIENT_ID`
variable + `CI_BOT_PRIVATE_KEY` secret; `CI_BOT_APP_ID` names the App as the ruleset bypass actor) it pushes the bump as that App (a
ruleset bypass actor), so protection and auto-release coexist; without it, it
falls back to `github-actions[bot]` on an unprotected `main`. The generated
`docs/repository-setup.md` covers the App, its permissions, and the secrets.

## Docs

```sh
uv run mkdocs serve
```

`mkdocs.yml` + the `docs` extra are always generated (build locally as above).
Deploy to GitHub Pages on push to main via `docs.yml` is added only when
`enable_docs_publishing: true`.

## Optional workflows (copier answers)

Three publish/automation extras are off by default; enable per project:

- `enable_pypi_publishing`: PyPI publish step in `release.yml` (+ OIDC `id-token`).
- `enable_docs_publishing`: the GitHub Pages / Forgejo `docs.yml` deploy workflow.
- `enable_llm_pr_review`: the optional LLM PR-review workflow (`pr-review.yml`).

When off, the corresponding workflow file is not generated at all (no
"not configured" placeholder checks).

`enable_renovate` is on by default (GitHub only): a nightly `renovate.yml` plus a
`renovate.json` that extends `renovate_preset` (default
`github>{github_username}/renovate-config`). Renovate authenticates as the GitHub
App named by `ci_app_client_id_secret` / `ci_app_private_key_secret`, so its PRs
run CI.
