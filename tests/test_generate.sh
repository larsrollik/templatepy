#!/usr/bin/env bash
# Smoke-test the copier template end-to-end:
#   1. generate a project with dummy answers via `uvx copier`
#   2. assert generation succeeds
#   3. assert content is rendered (slug present, no literal Jinja tokens)
#   4. assert generated CI workflow is valid YAML
#   5. (best effort) assert the generated project imports
#
# Usage: bash tests/test_generate.sh [OUT_DIR]
# Run from the template repo root.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$(mktemp -d)/generated}"
SLUG="dummy_project"
# A colon, double quotes, an apostrophe and a backslash: each one broke a generated
# YAML or TOML file at some point when rendered without escaping.
DESCRIPTION='Smoke test: parse "raw" data, it'"'"'s fast \ simple'

echo "==> Repo:   $REPO_ROOT"
echo "==> Output: $OUT"
rm -rf "$OUT"

# Copier reads a git source from its last commit, ignoring uncommitted working-
# tree changes. To smoke-test what is *currently on disk* (the state about to be
# committed, and the checked-out state in CI), generate from a .git-less copy.
SRC="$(mktemp -d)/template"
cp -r "$REPO_ROOT" "$SRC"
rm -rf "$SRC/.git"
trap 'rm -rf "$(dirname "$SRC")"' EXIT

echo "==> Generating project with copier (from working-tree copy)..."
uvx copier copy --defaults --trust \
  --data project_name="Dummy Project" \
  --data project_slug="$SLUG" \
  --data project_description="$DESCRIPTION" \
  --data author_name="Test Author" \
  --data author_email="test@example.com" \
  --data github_username="testuser" \
  --data python_requires="3.12" \
  --data license_type="noncommercial" \
  --data private_repo_deps=false \
  "$SRC" "$OUT"

echo "==> Asserting generation produced expected files..."
test -f "$OUT/pyproject.toml"            || { echo "FAIL: pyproject.toml missing"; exit 1; }
test -d "$OUT/src/$SLUG"                 || { echo "FAIL: src/$SLUG missing (slug not rendered into path)"; exit 1; }
test -f "$OUT/.github/workflows/ci.yml"  || { echo "FAIL: ci.yml missing"; exit 1; }

echo "==> Asserting pyproject.toml content was rendered..."
grep -q "name = \"$SLUG\"" "$OUT/pyproject.toml" \
  || { echo "FAIL: rendered slug not found in pyproject.toml"; cat "$OUT/pyproject.toml"; exit 1; }

echo "==> Asserting no unrendered Jinja tokens leaked into generated project..."
# The only legitimate occurrences are bash [[ ... ]] inside the generated
# ci.yml aggregate gate. Exclude that one file and assert nothing else has
# [[ or [% tokens.
if grep -RInE '\[\[|\[%' "$OUT" \
      --exclude-dir=.git \
      | grep -v '/.github/workflows/ci.yml:' \
      | grep -v '/.forgejo/workflows/ci.yml:' ; then
  echo "FAIL: found unrendered Jinja tokens (above) in generated project"
  exit 1
fi

# Also catch STANDARD Jinja {{ }}/{% %} leaks. These arise when a copier.yaml
# `default:` is written with {{ }} instead of [[ ]]: under this template's
# _envops it passes through literally (e.g. a literal "{{ project_slug | ... }}"
# in URLs, or "{{ '%Y' | strftime }}" in LICENSE). github_repo and year are
# deliberately NOT passed above so their defaults are exercised here.
# Exclude legitimate GitHub Actions ${{ }} and the workflow dirs.
echo "==> Asserting no standard {{ }} Jinja leaks (broken copier.yaml defaults)..."
if grep -RInE '\{\{|\{%' "$OUT" \
      --exclude-dir=.git \
      | grep -v '\${{' \
      | grep -vE '/(\.github|\.forgejo)/workflows/' ; then
  echo "FAIL: found unrendered {{ }} tokens (above); likely a {{ }} default in copier.yaml"
  exit 1
fi

echo "==> Asserting github_repo default rendered into pyproject URLs..."
grep -q "github.com/testuser/dummy-project" "$OUT/pyproject.toml" \
  || { echo "FAIL: github_repo default not rendered in pyproject.toml URLs"; exit 1; }

echo "==> Asserting .copier-answers.yml was written (needed for 'copier update')..."
test -f "$OUT/.copier-answers.yml" \
  || { echo "FAIL: .copier-answers.yml missing: template needs 'template/[[ _copier_conf.answers_file ]]'"; exit 1; }

# Use `uv run --with pyyaml` so the check works on runners without a system
# pyyaml (e.g. act's container image): bare `python` lacks it there.
echo "==> Asserting generated ci.yml is valid YAML..."
uv run --with pyyaml python -c "import yaml; yaml.safe_load(open('$OUT/.github/workflows/ci.yml'))" \
  || { echo "FAIL: generated ci.yml is not valid YAML"; exit 1; }

echo "==> Asserting free-text answers survive YAML/TOML/CFF parsing unchanged..."
uv run --with pyyaml python - "$OUT" "$DESCRIPTION" <<'PY' \
  || { echo "FAIL: description not parsed back intact from mkdocs.yml / pyproject.toml"; exit 1; }
import sys, tomllib, yaml
out, desc = sys.argv[1], sys.argv[2]
assert yaml.safe_load(open(f"{out}/mkdocs.yml"))["site_description"] == desc
assert tomllib.load(open(f"{out}/pyproject.toml", "rb"))["project"]["description"] == desc
yaml.safe_load(open(f"{out}/CITATION.cff"))
PY

echo "==> Asserting every generated file ends with exactly one newline..."
# end-of-file-fixer rewrites a file with a missing or doubled final newline, which
# makes the first `make check` of a fresh project fail. A template that ends with a
# block tag needs `-%]` on it to drop the extra newline.
bad=0
while IFS= read -r -d '' f; do
  [ -s "$f" ] || continue
  if [ "$(tail -c 1 "$f" | od -An -c | tr -d ' ')" != '\n' ] \
     || [ "$(tail -c 2 "$f" | od -An -c | tr -d ' ')" = '\n\n' ]; then
    echo "  bad final newline: ${f#"$OUT"/}"; bad=1
  fi
done < <(find "$OUT" -type f -not -path '*/.git/*' -not -path '*/.venv/*' -not -name '*.pyc' -print0)
[ "$bad" = 0 ] || { echo "FAIL: generated files with a missing or extra final newline (above)"; exit 1; }

echo "==> Asserting all generated workflows are valid YAML..."
for wf in "$OUT"/.github/workflows/*.yml; do
  uv run --with pyyaml python -c "import yaml; yaml.safe_load(open('$wf'))" \
    || { echo "FAIL: $wf is not valid YAML"; exit 1; }
done

echo "==> Asserting Renovate workflow and config are generated by default..."
test -f "$OUT/.github/workflows/renovate.yml" || { echo "FAIL: renovate.yml missing"; exit 1; }
grep -q 'secrets.CI_APP_CLIENT_ID' "$OUT/.github/workflows/renovate.yml" \
  || { echo "FAIL: renovate.yml does not use the ci_app_client_id_secret answer"; exit 1; }
python3 -c "import json; c = json.load(open('$OUT/renovate.json')); assert c['extends'] == ['github>testuser/renovate-config'], c" \
  || { echo "FAIL: renovate.json missing, invalid or not extending the default preset"; exit 1; }

echo "==> (best effort) Installing generated project and importing it..."
if ( cd "$OUT" && git init -q && git add -A \
     && uv sync --extra dev >/dev/null \
     && uv run python -c "import $SLUG; print('import OK:', $SLUG.__name__)" ); then
  echo "==> Install + import OK"
else
  echo "WARN: install/import step failed or was skipped (non-fatal)"
fi

echo "==> Asserting license_type=none generates no licence..."
NONE_OUT="$(dirname "$SRC")/generated-none"
uvx copier copy --defaults --trust \
  --data project_name="Dummy Project" \
  --data project_slug="$SLUG" \
  --data project_description="A dummy project for smoke testing" \
  --data author_name="Test Author" \
  --data author_email="test@example.com" \
  --data github_username="testuser" \
  --data python_requires="3.12" \
  --data license_type="none" \
  --data private_repo_deps=false \
  --data enable_renovate=false \
  "$SRC" "$NONE_OUT" >/dev/null
test ! -e "$NONE_OUT/renovate.json" && test ! -e "$NONE_OUT/.github/workflows/renovate.yml" \
  || { echo "FAIL: Renovate files generated with enable_renovate=false"; exit 1; }
test ! -e "$NONE_OUT/LICENSE" || { echo "FAIL: LICENSE generated for license_type=none"; exit 1; }
if grep -nE '^license|LICENSE' "$NONE_OUT/CITATION.cff" "$NONE_OUT/pyproject.toml" "$NONE_OUT/README.md"; then
  echo "FAIL: licence metadata generated for license_type=none (above)"
  exit 1
fi
uv run --with pyyaml python -c "import yaml; yaml.safe_load(open('$NONE_OUT/CITATION.cff'))" \
  || { echo "FAIL: CITATION.cff is not valid YAML for license_type=none"; exit 1; }

echo "==> Asserting git_host sets every repository URL..."
HOST_OUT="$(dirname "$SRC")/generated-host"
uvx copier copy --defaults --trust \
  --data project_name="Dummy Project" \
  --data project_slug="$SLUG" \
  --data project_description="A dummy project for smoke testing" \
  --data author_name="Test Author" \
  --data author_email="test@example.com" \
  --data git_host="forgejo.example.org" \
  --data github_username="testuser" \
  --data ci_platform="forgejo" \
  "$SRC" "$HOST_OUT" >/dev/null
if grep -RnE 'github\.(com|io)/?testuser|testuser\.github\.io' "$HOST_OUT" --exclude-dir=.git; then
  echo "FAIL: GitHub repository URLs generated with git_host set (above)"; exit 1
fi
grep -q 'Homepage = "https://forgejo.example.org/testuser/dummy-project"' "$HOST_OUT/pyproject.toml" \
  || { echo "FAIL: git_host not rendered into pyproject.toml URLs"; exit 1; }
grep -q 'license-url: https://forgejo.example.org/testuser/dummy-project/src/branch/main/LICENSE' "$HOST_OUT/CITATION.cff" \
  || { echo "FAIL: CITATION.cff licence URL not in Forgejo form"; exit 1; }
! grep -q '^site_url:' "$HOST_OUT/mkdocs.yml" \
  || { echo "FAIL: GitHub Pages site_url generated for a non-GitHub host"; exit 1; }

echo "==> Asserting ci_platform=forgejo ships the Forgejo setup script only..."
test -x "$HOST_OUT/scripts/setup_forgejo_repo.sh" \
  || { echo "FAIL: setup_forgejo_repo.sh missing or not executable"; exit 1; }
bash -n "$HOST_OUT/scripts/setup_forgejo_repo.sh" \
  || { echo "FAIL: setup_forgejo_repo.sh has a syntax error"; exit 1; }
grep -q '^DEFAULT_HOST="forgejo.example.org"$' "$HOST_OUT/scripts/setup_forgejo_repo.sh" \
  || { echo "FAIL: git_host not rendered as the Forgejo setup default host"; exit 1; }
test ! -e "$HOST_OUT/scripts/setup_repo.sh" && test ! -e "$HOST_OUT/scripts/setup_branch_protection.sh" \
  || { echo "FAIL: GitHub setup scripts generated for ci_platform=forgejo"; exit 1; }
grep -q '^DEFAULT_PUSH_USER=""$' "$HOST_OUT/scripts/setup_forgejo_repo.sh" \
  || { echo "FAIL: empty version_push_user not rendered as the push user default"; exit 1; }
grep -q '^version_push_user: '"''"'$' "$HOST_OUT/.copier-answers.yml" \
  || { echo "FAIL: version_push_user not stored in .copier-answers.yml"; exit 1; }

echo "==> SMOKE TEST PASSED"
