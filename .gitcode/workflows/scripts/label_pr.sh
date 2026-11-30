#!/bin/bash
# Apply ci_successful / ci_failed to the pull request after every gate
# job finished. The PR number is resolved once by checkout_pr.sh in the
# other jobs and reaches this job through job outputs; this job runs in
# its own pod and cannot read /tmp/gate-pr-meta.json. The runner token
# cannot write PR labels through the v5 API, so a personal token is
# taken from GATE_LABEL_TOKEN, falling back to DOCS_PUSH_TOKEN.
#
# Labels are best effort for API/token failures, but a PR event with no
# PR number fails closed: silently skipping would leave a stale label
# on the pull request.

set -euo pipefail

echo "label check started as $(id -un)"

python3 - <<'PY'
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

repo = os.environ.get("ATOMGIT_REPOSITORY", "")
run_id = os.environ.get("ATOMGIT_RUN_ID", "")
results = [item.strip() for item in
           os.environ.get("GATE_JOB_RESULTS", "").split(",") if item.strip()]
token = os.environ.get("GATE_LABEL_TOKEN") or os.environ.get("DOCS_PUSH_TOKEN", "")
event = os.environ.get("ATOMGIT_EVENT_NAME", "")
pr = os.environ.get("GATE_PR_NUMBER", "").strip()
fallback_pr = os.environ.get("GATE_PR_NUMBER_FALLBACK", "").strip()
if not pr:
    pr = fallback_pr


def warn(message):
    print("::warning::{}".format(message))


if not token:
    warn("GATE_LABEL_TOKEN/DOCS_PUSH_TOKEN is empty; skipping labels")
    sys.exit(0)

hosts = []
api = os.environ.get("ATOMGIT_API_URL", "")
if api.startswith("http"):
    hosts.append(api.rstrip("/"))
repo_url = os.environ.get("ATOMGIT_REPOSITORYURL", "")
if repo_url.startswith("http"):
    host = "/".join(repo_url.split("/")[:3])
    if host not in hosts:
        hosts.append(host)
if not hosts:
    warn("no API host in the runner context; skipping labels")
    sys.exit(0)

print("label check: repo={} run={} event={} pr={} results={}".format(
    repo, run_id, event or "<none>", pr or "<none>",
    ",".join(results) or "<none>"))

# Manual dispatch (and a push) has no pull request by design. A PR
# event must carry a number: without it the label cannot be applied,
# and a silent skip would leave the previous result label in place.
if not pr:
    if event in ("Manual", "Push"):
        print("no PR context (event={}); skipping labels".format(event))
        sys.exit(0)
    print("::error::PR event ({}) carries no PR number from the gate jobs;"
          " failing closed instead of skipping labels"
          .format(event or "<unknown>"))
    sys.exit(1)

if not results:
    warn("no job results in the environment; defaulting to ci_failed")
    failed = True
else:
    failed = any(result not in ("success", "skipped") for result in results)

target = "ci_failed" if failed else "ci_successful"
opposite = "ci_successful" if failed else "ci_failed"
base = "/api/v5/repos/{}/pulls/{}/labels".format(repo, pr)


def call(method, path, payload=None, tok=""):
    last = None
    for host in hosts:
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(host + path, data=data, method=method)
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        if tok:
            req.add_header("Authorization", "Bearer {}".format(tok))
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                return resp.status, resp.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as exc:
            last = (exc.code, exc.read(300).decode("utf-8", "replace"))
        except Exception as exc:
            last = (-1, str(exc))
    return last or (-1, "no api host")


status, body = call(
    "DELETE", "{}/{}".format(base, urllib.parse.quote(opposite)), tok=token)
if status not in (200, 204, 404):
    warn("remove {} failed: HTTP {} {}".format(opposite, status, body[:120]))

status, body = call("POST", base, [target], tok=token)
if status in (200, 201):
    print("applied label {} to PR !{}".format(target, pr))
else:
    warn("add {} failed: HTTP {} {} (does the label exist?)"
         .format(target, status, body[:120]))
PY