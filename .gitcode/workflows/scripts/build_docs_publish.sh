#!/bin/bash
# Build the multi-version documentation and publish it to the
# gitee_pages branch when the docs source changed since the last run.
#
# Mirrors .oebuild/workflows/jenkinsfile_docs: sphinx-multiversion over
# master and the openEuler-* release branches, the same HTML fix and
# root index redirect, and a full replacement of docs/build/html on the
# pages branch (so every branch keeps its own directory).
#
# The publish state is recorded in the pages commit message as a JSON
# block. A scheduled run reads it back and skips the build when the
# docs tree of every branch, the docs requirements and this script are
# unchanged.

set -euo pipefail

echo "docs publish started as $(id -un)"
export PATH="/home/jenkins/.local/bin:$PATH"

SCRIPT_PATH="$(readlink -f "$0")"
REPO_DIR="$(git rev-parse --show-toplevel)"

# Steps run as root; the checkout must be writable by the jenkins user
# the CI image was built for. The pod is ephemeral, so changing the
# ownership of the checkout is safe.
if [ "$(id -un)" != "jenkins" ]; then
    chown -R jenkins:jenkins "$REPO_DIR"
    exec runuser -u jenkins -- \
        env GATE_DOCS_DRY_RUN="${GATE_DOCS_DRY_RUN:-}" \
            GATE_DOCS_FORCE="${GATE_DOCS_FORCE:-}" \
            DOCS_PUSH_TOKEN="${DOCS_PUSH_TOKEN:-}" \
            DOCS_PUSH_BRANCH="${DOCS_PUSH_BRANCH:-gitee_pages}" \
            DOCS_PUSH_USER="${DOCS_PUSH_USER:-}" \
            DOCS_PUSH_EMAIL="${DOCS_PUSH_EMAIL:-}" \
            ATOMGIT_REPOSITORY="${ATOMGIT_REPOSITORY:-}" \
            ATOMGIT_REPOSITORYURL="${ATOMGIT_REPOSITORYURL:-}" \
            ATOMGIT_RUN_ID="${ATOMGIT_RUN_ID:-}" \
            ATOMGIT_REF="${ATOMGIT_REF:-}" \
            "PATH=${PATH}" \
        bash "$SCRIPT_PATH" "$@"
fi

git config --global --add safe.directory '*'
cd "$REPO_DIR"

case "${ATOMGIT_REF:-}" in
    ""|refs/heads/master) ;;
    *)
        echo "::error::docs publish runs from master (got ${ATOMGIT_REF})"
        exit 1
        ;;
esac

case "${GATE_DOCS_DRY_RUN:-0}" in
    1|true|True|TRUE) DRY_RUN=1 ;;
    *) DRY_RUN=0 ;;
esac
case "${GATE_DOCS_FORCE:-0}" in
    1|true|True|TRUE) FORCE=1 ;;
    *) FORCE=0 ;;
esac

BRANCH="${DOCS_PUSH_BRANCH:-gitee_pages}"
REMOTE_URL="${ATOMGIT_REPOSITORYURL:-}"
if [ -z "$REMOTE_URL" ]; then
    echo "::error::ATOMGIT_REPOSITORYURL is not set"
    exit 1
fi

PAGES_WT="/tmp/docs-publish-pages"
CURRENT_JSON="$(mktemp)"

# Fetch the tips of the branches that make up the docs versions and the
# pages branch from the remote repository, not from the triggering
# checkout.
git remote remove upstream 2>/dev/null || true
git remote add upstream "$REMOTE_URL"
git fetch --depth=1 --no-tags upstream \
    '+refs/heads/master:refs/remotes/upstream/master' \
    '+refs/heads/openEuler-*:refs/remotes/upstream/openEuler-*'
git fetch --depth=1 --no-tags upstream \
    "+refs/heads/${BRANCH}:refs/remotes/upstream/${BRANCH}" 2>/dev/null || true

# Current state: the docs tree of every version branch plus the docs
# toolchain and this script.
python3 - "$CURRENT_JSON" <<'PY'
import json
import re
import subprocess
import sys

out = sys.argv[1]
pattern = re.compile(
    r'^(master|openEuler-[0-9]+\.[0-9]+(-LTS)?(-SP[0-9]+)?)$')
refs = subprocess.check_output(
    ["git", "for-each-ref", "--format=%(refname:short)",
     "refs/remotes/upstream"], text=True).splitlines()
docs = {}
for ref in refs:
    name = ref[len("upstream/"):] if ref.startswith("upstream/") else ref
    if not pattern.match(name):
        continue
    tree = subprocess.run(
        ["git", "rev-parse", "{}:docs".format(ref)],
        capture_output=True, text=True)
    if tree.returncode == 0:
        docs[name] = tree.stdout.strip()

state = {
    "version": 1,
    "docs": docs,
    "requirements": subprocess.check_output(
        ["git", "rev-parse", "upstream/master:scripts/requirements-doc.txt"],
        text=True).strip(),
    "script": subprocess.check_output(
        ["git", "hash-object",
         ".gitcode/workflows/scripts/build_docs_publish.sh"],
        text=True).strip(),
}
with open(out, "w") as f:
    json.dump(state, f, indent=2, sort_keys=True)
PY

# The previous state is the docs-publish-state block of the last pages
# commit. A missing block means the pages branch was written by another
# tool (or this is the first run), so rebuild once.
STATE_JSON=""
if git rev-parse --verify "refs/remotes/upstream/${BRANCH}" >/dev/null 2>&1; then
    STATE_JSON="$(git log -1 --format=%B "refs/remotes/upstream/${BRANCH}" \
        | sed -n '/^docs-publish-state:$/,$p' | tail -n +2)"
fi

changed=0
if [ "$FORCE" = "1" ]; then
    changed=1
    echo "force publish requested"
elif [ -z "$STATE_JSON" ]; then
    changed=1
    echo "no publish state on ${BRANCH}; building"
elif ! python3 - "$STATE_JSON" "$CURRENT_JSON" <<'PY'
import json
import sys

old = json.loads(sys.argv[1])
new = json.load(open(sys.argv[2]))
same = (old.get("docs") == new.get("docs")
        and old.get("requirements") == new.get("requirements")
        and old.get("script") == new.get("script"))
sys.exit(0 if same else 1)
PY
then
    changed=1
    echo "docs source changed; building"
fi

if [ "$changed" = "0" ]; then
    echo "docs unchanged since the last publish; nothing to do"
    rm -f "$CURRENT_JSON"
    exit 0
fi

# Build every version from the fetched upstream refs, exactly as the
# Jenkins docs pipeline does.
git checkout --detach upstream/master
python3 -c 'import sphinx, sphinxcontrib.mermaid, myst_parser, sphinx_tabs, sphinx_multiversion' >/dev/null 2>&1 || \
    pip3 install -q -r scripts/requirements-doc.txt \
        -i https://pypi.tuna.tsinghua.edu.cn/simple

pushd docs >/dev/null
rm -rf build/html
sphinx-multiversion \
    -D smv_remote_whitelist='^upstream$' \
    -D smv_branch_whitelist='^(master|openEuler-[0-9]+\.[0-9]+(-LTS)?(-SP[0-9]+)?)$' \
    -D smv_tag_whitelist='^$' \
    -D smv_prefer_remote_refs=1 \
    source build/html

python3 - <<'PY'
from pathlib import Path

old = 'data-toggle="rst-current-version">'
old_fallback = ('data-toggle="rst-current-version" onclick="this.parentElement.'
                'classList.toggle(\'shift-up\'); return false;">')
new = ('data-toggle="rst-current-version" onclick="event.stopPropagation(); '
       'this.parentElement.classList.toggle(\'shift-up\'); return false;">')

for html in Path('build/html').rglob('*.html'):
    text = html.read_text(encoding='utf-8')
    updated = text.replace(old_fallback, new).replace(old, new)
    if updated != text:
        html.write_text(updated, encoding='utf-8')
PY

rm -f build/html/index.html
cat > build/html/index.html <<'EOF'
<!DOCTYPE html>
<html class="writer-html5" lang="zh-CN">
    <head>
        <meta charset="utf-8">
        <meta http-equiv="refresh" content="0.1;url=https://pages.openeuler.openatom.cn/embedded/docs/build/html/master/index.html">
    </head>
</html>
EOF
popd >/dev/null

if [ "$DRY_RUN" = "1" ]; then
    echo "dry run: docs build passed; skipping the ${BRANCH} push"
    rm -f "$CURRENT_JSON"
    exit 0
fi

# Replace the complete docs/build/html tree so every branch keeps its
# own directory and removed versions disappear.
rm -rf "$PAGES_WT"
git worktree prune
if git rev-parse --verify "refs/remotes/upstream/${BRANCH}" >/dev/null 2>&1; then
    git worktree add --detach "$PAGES_WT" "refs/remotes/upstream/${BRANCH}"
else
    echo "::warning::${BRANCH} does not exist; creating it"
    empty_tree="$(git hash-object -t tree /dev/null)"
    empty_commit="$(git commit-tree "$empty_tree" -m "init ${BRANCH}")"
    git worktree add --detach "$PAGES_WT" "$empty_commit"
fi

rm -rf "$PAGES_WT/docs/build/html"
mkdir -p "$PAGES_WT/docs/build"
cp -a docs/build/html "$PAGES_WT/docs/build/"

cd "$PAGES_WT"
git add -A docs/build/html
if git diff --cached --quiet; then
    echo "published tree is unchanged; nothing to commit"
    cd "$REPO_DIR"
    git worktree remove --force "$PAGES_WT"
    rm -f "$CURRENT_JSON"
    exit 0
fi

STATE_PRETTY="$(python3 - "$CURRENT_JSON" "${ATOMGIT_RUN_ID:-unknown}" <<'PY'
import datetime
import json
import sys

state = json.load(open(sys.argv[1]))
state["published_at"] = (
    datetime.datetime.now(datetime.timezone.utc)
    .replace(microsecond=0).isoformat().replace("+00:00", "Z"))
state["run_id"] = sys.argv[2]
print(json.dumps(state, indent=2, sort_keys=True))
PY
)"

git config user.name "${DOCS_PUSH_USER:-openEuler Embedded CI}"
git config user.email "${DOCS_PUSH_EMAIL:-embedded-ci@openeuler.org}"
git commit -m "docs: publish ${ATOMGIT_RUN_ID:-manual run}" \
    -m "docs-publish-state:" \
    -m "$STATE_PRETTY"

if [ -z "${DOCS_PUSH_TOKEN:-}" ]; then
    echo "::error::DOCS_PUSH_TOKEN is not configured; cannot push ${BRANCH}"
    exit 1
fi
git -c credential.helper='!f() { echo "username=oauth2"; echo "password=$DOCS_PUSH_TOKEN"; }; f' \
    push upstream "HEAD:${BRANCH}"

cd "$REPO_DIR"
git worktree remove --force "$PAGES_WT"
rm -f "$CURRENT_JSON"
echo "docs published to ${BRANCH}"