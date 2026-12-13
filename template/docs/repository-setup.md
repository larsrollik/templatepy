# Repository setup

Getting a generated project onto its host with a protected `main` and automated
releases. Run these **after** `copier copy`.
[% if ci_platform in ['github','both'] %]
## GitHub

Run these in order. The guided script `scripts/setup_repo.sh` walks the same
sequence; this section is the reference for the one manual step (installing the
App).

Protection is entirely optional: skip it and the repo works out of the box with
`github-actions[bot]` pushing bumps to an unprotected `main`. The moment you add
the App below, `versioning.yml` uses it automatically (no file change).

### 1. Create the repo

```sh
gh repo create [[ github_username ]]/[[ github_repo ]] --public --source=. --remote=origin --push
```

### 2. Install the release-bot App

Protection blocks direct pushes to `main`, but `versioning.yml` still needs to
push the auto-bump commit + tag. A **GitHub App** solves this: it is an
identifiable actor the ruleset can add as a bypass, and (unlike
`github-actions[bot]`) its tag push triggers `release.yml`.

Use **one App per account/org**, owned by the same account/org as the repo, and
install it on every repo that needs it: do not create one App per repo.

1. **Create the App** (once per account/org):
   `https://github.com/settings/apps/new` (personal) or the org's
   *Settings → Developer settings → GitHub Apps → New*.
   - Homepage URL: any (e.g. the repo URL).
   - Uncheck **Webhook → Active**.
   - **Repository permissions:**
     - **Contents: Read and write**: push the bump commit/tag.
     - **Administration: Read and write**: only if you want the App to also be
       able to manage rulesets; not required just to bypass one.
     - **Metadata: Read-only** (mandatory, auto-selected).
     - **Contents: Read-only on dependency repos**: only if `private_repo_deps`.
   - Create, then **Generate a private key** (downloads a `.pem`).
   - Note the **App ID** and the **Client ID** (both shown on the App's page).

2. **Install it** on this repo: the App page → *Install App* → pick the
   account/org → select this repository (or *All repositories*).

3. **Set the credentials** on the repo (or at org level to share across repos):

   ```sh
   gh variable set CI_BOT_CLIENT_ID --repo [[ github_username ]]/[[ github_repo ]] --body "<CLIENT_ID>"
   gh variable set CI_BOT_APP_ID    --repo [[ github_username ]]/[[ github_repo ]] --body "<APP_ID>"
   gh secret   set CI_BOT_PRIVATE_KEY --repo [[ github_username ]]/[[ github_repo ]] < path/to/app.private-key.pem
   ```

   `versioning.yml` keys off the `CI_BOT_CLIENT_ID` **variable**: present → push as
   the App (the token is minted by client ID; `app-id` is deprecated); absent → fall
   back to `github.token`. `CI_BOT_APP_ID` is still needed by
   `scripts/setup_branch_protection.sh` to name the App as the ruleset bypass actor.

### 3. Install branch protection

```sh
bash scripts/setup_branch_protection.sh
```

This installs the `main-protected` ruleset: require a PR + 1 approving review +
the `CI` status check on the default branch, block force-pushes and deletion,
and bypass **repository admins** and **the App**. It resolves the App id from the
`CI_BOT_APP_ID` variable; re-running updates in place.

For a solo repo you approve/merge via your admin bypass; with collaborators the
review requirement is real. Tune with `--reviews N` / `--check <job-name>`.
[% if enable_renovate and ci_platform in ['github','both'] %]
### 4. Renovate

`.github/workflows/renovate.yml` runs Renovate nightly (and on manual dispatch)
against this repo only, with `renovate.json`, which extends
`[[ renovate_preset ]]`. It authenticates as a GitHub App rather than
`GITHUB_TOKEN`: a PR opened with `GITHUB_TOKEN` triggers no workflows, so CI
would never run on Renovate's PRs and their merges would not trigger
`versioning.yml`.

Store the App's Client ID and private key in these secrets (repo or org level):

```sh
gh secret set [[ ci_app_client_id_secret ]] --repo [[ github_username ]]/[[ github_repo ]] --body "<CLIENT_ID>"
gh secret set [[ ci_app_private_key_secret ]] --repo [[ github_username ]]/[[ github_repo ]] < path/to/app.private-key.pem
```

The App needs, on this repo: Contents, Pull requests, Issues (dependency
dashboard) and Commit statuses (`minimumReleaseAge`) as read and write, plus
Workflows read and write if the preset updates GitHub Actions versions.
[% endif %]
### How the pieces fit

| Actor | Role |
|-------|------|
| `GITHUB_TOKEN` (`github-actions[bot]`) | Runs CI; `contents: write` lets it push bumps on an **unprotected** repo. Cannot bypass a ruleset, and its tag pushes cannot trigger `release.yml`. |
| Release-bot **App** | Bypass actor on the ruleset; pushes the bump + tag to **protected** `main`; its tag push triggers `release.yml` directly. |
| Repository **admin** (you) | Bypass actor (PR mode) so you can merge; still goes through PRs. |

`versioning.yml` is adaptive: it uses the App when `CI_BOT_APP_ID` is set and
falls back to `github.token` otherwise, so the same file serves both an
unprotected fresh repo and a protected one: no re-generation needed.
[% endif %]
[%- if ci_platform in ['forgejo','both'] %]
## Forgejo

`scripts/setup_forgejo_repo.sh` sets the repository up through the Forgejo API,
with the token the git credential helper holds for the host (`git credential
fill`, the one `git push` uses; store it once with a push or `tea login add`).
Every step is idempotent, so re-running it reapplies the settings.

```sh
bash scripts/setup_forgejo_repo.sh[% if git_host == 'github.com' %] --host <forgejo-host>[% endif %]
```

### The release account

Forgejo has no App model: `release.yml` commits the version bump through the
contents API with the token in the `VERSION_PUSH_TOKEN` secret, so a real account
pushes to `main`. Make that a dedicated machine account, not a person:

- a **restricted** user without admin rights (*Site administration, User
  accounts*, tick *Restricted*), so it sees only the repos it is added to;
- a **collaborator with write permission** on this repo, the least access the
  push whitelist accepts (the script grants it);
- the **only entry on `main`'s push whitelist**, so every person, admins
  included, goes through a pull request;
- its token has the scope `write:repository` only.
[% if version_push_user %]
This project names `[[ version_push_user ]]` as that account (the
`version_push_user` answer). Create it before running the script.
[% else %]
This project leaves the `version_push_user` answer empty, so the script
whitelists the account that runs it. To switch to a release account, pass
`--push-user <account>` or set the answer with `copier update`.
[% endif %]
### What the script does

1. **Creates the repo private** under `[[ github_username ]]`: `POST /user/repos`
   when that is the token's own account, `POST /orgs/[[ github_username ]]/repos`
   when it is an organization. An existing repo is reused. Without an `origin`
   remote it also commits, adds `origin` and pushes `main`.
2. **Adds the release account as a collaborator** with write permission
   (`PUT /repos/{owner}/{repo}/collaborators/{user}`), after checking it exists
   (`GET /users/{user}`; a missing account stops the script with a message). The
   same call works for a user and an organization owner. Skipped when the
   release account is the caller or the owner. Forgejo refuses a push whitelist
   entry without write access, so this comes before the rule.
3. **Protects `main`** (`POST /repos/{owner}/{repo}/branch_protections`, or
   `PATCH` on an existing rule):
   - status check required: `CI / CI (pull_request)`, the context Forgejo
     Actions reports for the aggregate `CI` job of `ci.yml` on pull requests;
   - pushes allowed only for the release account (push whitelist): the
     `version_push_user` answer, else the account running the script; override
     with `--push-user`;
   - applied to admins, so nobody pushes to `main` past the rule;
   - no required approvals: a solo owner cannot approve their own PR.
4. **Sets the merge settings** (`PATCH /repos/{owner}/{repo}`): squash merge only
   (merge commits, rebase and rebase-merge off, default style squash), branch
   deleted after merge, Actions enabled.
5. **Prints the manual step**: the `VERSION_PUSH_TOKEN` secret.

### The VERSION_PUSH_TOKEN secret

Signed in as the release account, create an access token (*Settings,
Applications*) with the scope `write:repository` only. Store it as the Actions
secret `VERSION_PUSH_TOKEN`, in one of two places:

- on this repo: *Settings, Actions, Secrets*;
- once on the owning account, shared by all its repos: a user level secret
  (*user Settings, Actions, Secrets*) for a personal owner, or an organization
  level secret (*organization Settings, Actions, Secrets*) for an organization.

Without it `release.yml` fails on every push to `main`: the automatic Actions
token cannot commit through the contents API.
[% if enable_pypi_publishing %]
PyPI publishing also needs the `UV_PUBLISH_TOKEN` secret (a project-scoped PyPI
API token): PyPI trusted publishing does not accept Forgejo as an OIDC issuer.
[% endif %]
Options: `--host`, `--repo owner/name`, `--push-user`, `--check <context>`,
`--skip-create` (protect and configure an existing repo only).
[% endif -%]
