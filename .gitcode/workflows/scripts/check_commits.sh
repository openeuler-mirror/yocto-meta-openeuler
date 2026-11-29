#!/bin/bash
# Check every commit in the pull request with the same rules as the
# Jenkins gate: commit_msg via gitlint and commit_scope (a commit may
# not mix docs/ with other files).
#
# The commit list comes from the PR commits API (the platform's own
# source of truth for the PR range). If that is unavailable, fall back
# to base..HEAD in the PR worktree. Gitlint runs against the trusted
# base checkout's .gitlint so a PR cannot weaken its own rules.

set -euo pipefail

echo "commit check started as $(id -un)"
export PATH="/home/jenkins/.local/bin:$PATH"

REPO_DIR="$(git rev-parse --show-toplevel)"
PR_DIR="${GATE_PR_CODE_DIR:-/tmp/gate-pr-code}"
META_FILE="${GATE_PR_META_FILE:-/tmp/gate-pr-meta.json}"

if [ "$(id -un)" != "jenkins" ]; then
    chown -R jenkins:jenkins "$REPO_DIR" 2>/dev/null || true
    if [ -e "$PR_DIR" ]; then
        chown -R jenkins:jenkins "$PR_DIR" 2>/dev/null || true
    fi
    [ -e "$META_FILE" ] && chown jenkins:jenkins "$META_FILE" 2>/dev/null || true
    exec runuser -u jenkins -- \
        env GATE_PR_CODE_DIR="$PR_DIR" \
            GATE_PR_META_FILE="$META_FILE" \
            ATOMGIT_REPOSITORY="${ATOMGIT_REPOSITORY:-}" \
            ATOMGIT_REPOSITORYURL="${ATOMGIT_REPOSITORYURL:-}" \
            ATOMGIT_API_URL="${ATOMGIT_API_URL:-}" \
            ATOMGIT_RUN_ID="${ATOMGIT_RUN_ID:-}" \
            ATOMGIT_HEAD_REF="${ATOMGIT_HEAD_REF:-}" \
            ATOMGIT_BASE_REF="${ATOMGIT_BASE_REF:-}" \
            ATOMGIT_TOKEN="${ATOMGIT_TOKEN:-}" \
            "PATH=${PATH}" \
        bash "$0" "$@"
fi

git config --global --add safe.directory '*'

if [ ! -e "${PR_DIR}/.git" ]; then
    echo "::error::PR worktree missing at ${PR_DIR}; refusing to skip commit checks"
    exit 1
fi

if [ -z "${ATOMGIT_HEAD_REF:-}" ] && [ ! -s "${META_FILE}" ]; then
    echo "no PR context; skipping commit checks"
    exit 0
fi

python3 - "$REPO_DIR" "$PR_DIR" "$META_FILE" <<'PY'
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

trusted, pr_dir, meta_path = sys.argv[1:4]
repo = os.environ.get("ATOMGIT_REPOSITORY", "")
token = os.environ.get("ATOMGIT_TOKEN", "")
base_ref = os.environ.get("ATOMGIT_BASE_REF", "master") or "master"

try:
    with open(meta_path) as f:
        meta = json.load(f)
except (OSError, ValueError):
    meta = {}

pr = str(meta.get("pr") or "")
head_repo = str(meta.get("head_repo") or "")
base_ref = str(meta.get("base_ref") or base_ref)


def run(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


hosts = []
api = os.environ.get("ATOMGIT_API_URL", "")
if api.startswith("http"):
    hosts.append(api.rstrip("/"))
repo_url = os.environ.get("ATOMGIT_REPOSITORYURL", "")
if repo_url.startswith("http"):
    host = "/".join(repo_url.split("/")[:3])
    if host not in hosts:
        hosts.append(host)


def fetch_json(host, path, tok):
    req = urllib.request.Request(host + path)
    if tok:
        req.add_header("Authorization", "Bearer {}".format(tok))
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.load(resp)


def api_call(path):
    last = None
    for attempt in range(3):
        for tok in (None, token or None):
            for host in hosts:
                try:
                    return fetch_json(host, path, tok)
                except Exception as exc:
                    last = exc
        if attempt < 2:
            time.sleep(1)
    raise last or RuntimeError("no api host")


commits = []
api_failed = False
if pr:
    try:
        page = 1
        while page <= 20:
            items = api_call(
                "/api/v5/repos/{}/pulls/{}/commits?per_page=100&page={}"
                .format(repo, pr, page))
            if not items:
                break
            commits.extend(items)
            if len(items) < 100:
                break
            page += 1
    except Exception as exc:
        print("::warning::PR commits API failed ({}); falling back to git"
              .format(exc))
        api_failed = True
else:
    api_failed = True

if api_failed or not commits:
    if pr:
        print("::warning::no commits from the PR API; using {}..HEAD"
              .format(base_ref))
    base = "refs/heads/{}".format(base_ref)
    if run(["git", "-C", pr_dir, "rev-parse", "--verify", base]).returncode != 0:
        print("::error::cannot resolve {}; commit checks cannot run"
              .format(base))
        sys.exit(1)
    hashes = run(
        ["git", "-C", pr_dir, "rev-list", "--reverse",
         "{}..HEAD".format(base)]).stdout.split()
    commits = []
    for sha in hashes:
        msg = run(["git", "-C", pr_dir, "show", "-s", "--format=%B",
                   sha]).stdout
        parents = run(
            ["git", "-C", pr_dir, "rev-list", "--parents", "-n", "1", sha]
        ).stdout.split()[1:]
        commits.append({"sha": sha, "commit": {"message": msg},
                        "parents": {"shas": parents}})

if not commits:
    print("::error::no commits found for the pull request")
    sys.exit(1)

print("checking {} commit(s) from {}".format(len(commits), pr or base_ref))
failed = 0
for item in commits:
    sha = item.get("sha") or ""
    if not sha:
        continue
    parents = ((item.get("parents") or {}).get("shas") or [])
    short = sha[:12]

    available = run(["git", "-C", pr_dir, "cat-file", "-e",
                     sha + "^{commit}"]).returncode == 0
    if not available:
        source = head_repo if head_repo.startswith("http") else "origin"
        fetch = run(["git", "-C", pr_dir, "fetch", "--depth=1",
                     source, sha])
        available = run(["git", "-C", pr_dir, "cat-file", "-e",
                         sha + "^{commit}"]).returncode == 0
        if not available:
            print("::error::commit {} is not available locally ({})"
                  .format(short, fetch.stderr.strip()))
            failed = 1
            continue

    lint = run(["gitlint", "--commit", sha, "-C",
                os.path.join(trusted, ".gitlint")], cwd=trusted)
    if lint.returncode != 0:
        print("::error::commit {} fails commit_msg".format(short))
        output = (lint.stdout + lint.stderr).strip()
        if output:
            print(output)
        failed = 1

    if len(parents) > 1:
        print("commit {}: merge commit; skipping commit_scope".format(short))
        continue

    diff = run(["git", "-C", pr_dir, "diff-tree", "--no-commit-id",
                "--name-status", "-r", "--root", "--no-renames", sha])
    files = []
    for line in diff.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) >= 2:
            files.append(fields[1])
    if not files:
        print("::error::commit {} changes no files".format(short))
        failed = 1
        continue
    docs = [name for name in files if name.startswith("docs/")]
    others = [name for name in files if not name.startswith("docs/")]

    def summarize(items):
        shown = ", ".join(items[:20])
        if len(items) > 20:
            shown += " ... ({} total)".format(len(items))
        return shown

    if docs and others:
        print("::error::commit {} mixes docs/ and non-docs files"
              .format(short))
        print("  docs:  {}".format(summarize(docs)))
        print("  other: {}".format(summarize(others)))
        failed = 1

if failed:
    sys.exit(1)
print("commit checks passed for {} commit(s)".format(len(commits)))
PY