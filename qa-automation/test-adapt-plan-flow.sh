#!/usr/bin/env bash
# End-to-end reporter for ADR-070 gated adapt-plan flow (default MODE=plan).
#
# Stages reported (PASS/FAIL/SKIP):
#   1. prerequisites   — Pipeline adapt-plan + SDLC ns + Agent Sandbox CRD
#   2. kickoff         — create adapt-plan PipelineRun with a synthetic bundle
#   3. sandbox         — ephemeral Sandbox CR appears for the run-id
#   4. pipelinerun     — adapt-plan PipelineRun reaches Succeeded|Failed
#   5. issue           — GitLab issue with lightwell-adapt-plan (optional with --skip-gitlab)
#   6. fix-mr          — skipped for MODE=plan (apply/tweak only); optional otherwise
#   7. cleanup         — ephemeral Sandbox gone after the run
#
# Usage:
#   ./test-adapt-plan-flow.sh <guid>
#   ./test-adapt-plan-flow.sh <guid> --project lightwell/wire-transfer-svc-<guid>
#   ./test-adapt-plan-flow.sh <guid> --timeout 1800 --skip-gitlab
#   ./test-adapt-plan-flow.sh <guid> --follow-existing <pipelinerun-name>
#
# Needs oc (cluster-admin or tenant build/sdlc access). GitLab stages need
# the tenant gitlab-root-pat unless --skip-gitlab.
set -uo pipefail

GUID="${1:-}"; shift || true
PROJECT=""
TIMEOUT=1800
SKIP_GITLAB=false
FOLLOW=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$2"; shift ;;
    --timeout) TIMEOUT="$2"; shift ;;
    --skip-gitlab) SKIP_GITLAB=true ;;
    --follow-existing) FOLLOW="$2"; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -n "$GUID" ]] || { echo "usage: $0 <guid> [--project PATH] [--timeout SEC] [--skip-gitlab]" >&2; exit 2; }

BUILD_NS="build-${GUID}"
SDLC_NS="sdlc-${GUID}"
PROJECT="${PROJECT:-acme-${GUID}/wire-transfer-svc}"
RUN_ID="e2e-$(date +%s)-${RANDOM}"
PR_NAME="adapt-${RUN_ID}"
PR_NAME=$(echo "$PR_NAME" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g' | cut -c1-63 | sed 's/-$//')

TMP="/tmp/lw-adapt-${GUID}"; mkdir -p "$TMP"
REPORT=()
FAILS=0

stage() { # stage <name> <PASS|FAIL|SKIP> <detail>
  local name="$1" status="$2" detail="${3:-}"
  REPORT+=("$status|$name|$detail")
  printf '[%-4s] %-14s %s\n' "$status" "$name" "$detail"
  [[ "$status" == FAIL ]] && FAILS=$((FAILS + 1))
}

need_oc() {
  command -v oc >/dev/null || { stage prerequisites FAIL "oc not on PATH"; return 1; }
  oc whoami >/dev/null 2>&1 || { stage prerequisites FAIL "oc not logged in"; return 1; }
  return 0
}

# --- 1. prerequisites --------------------------------------------------------
if need_oc; then
  ok=true
  detail=""
  if ! oc get pipeline adapt-plan -n "$BUILD_NS" >/dev/null 2>&1; then
    ok=false; detail+="missing Pipeline/adapt-plan in ${BUILD_NS}; "
  fi
  if ! oc get ns "$SDLC_NS" >/dev/null 2>&1; then
    ok=false; detail+="missing ns ${SDLC_NS}; "
  fi
  if ! oc get crd sandboxes.agents.x-k8s.io >/dev/null 2>&1; then
    ok=false; detail+="Agent Sandbox CRD (sandboxes.agents.x-k8s.io) missing; "
  fi
  if $ok; then
    stage prerequisites PASS "pipeline+ns+Sandbox CRD ready"
  else
    stage prerequisites FAIL "${detail%%; }"
  fi
fi

# --- 2–4. kickoff / sandbox / pipelinerun ------------------------------------
BUNDLE=$(cat <<EOF
{
  "project_path": "${PROJECT}",
  "mr_iid": 0,
  "pipeline_run": "e2e-synthetic",
  "failing": [{"check": "Unit tests", "status": "failed"}],
  "results": {"unit_tests": {"status": "failed", "details": "e2e synthetic"}},
  "marker": "lightwell-adapt:${PROJECT}:0:${RUN_ID}",
  "generated_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "e2e": true
}
EOF
)

if [[ -n "$FOLLOW" ]]; then
  PR_NAME="$FOLLOW"
  stage kickoff SKIP "following existing PipelineRun/${PR_NAME}"
else
  if [[ "${REPORT[*]}" == *"FAIL|prerequisites|"* ]]; then
    stage kickoff SKIP "prerequisites failed"
    stage sandbox SKIP "prerequisites failed"
    stage pipelinerun SKIP "prerequisites failed"
  else
    # Escape bundle for JSON embedding in PipelineRun
    BUNDLE_ESC=$(printf '%s' "$BUNDLE" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')
    cat > "$TMP/pr.yaml" <<EOF
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  name: ${PR_NAME}
  namespace: ${BUILD_NS}
  labels:
    app: adapt-plan
    lightwell.flow: adapt-plan
    lightwell.e2e: "true"
spec:
  pipelineRef:
    name: adapt-plan
  params:
    - name: bundle-json
      value: ${BUNDLE_ESC}
    - name: run-id
      value: "${RUN_ID}"
    - name: mode
      value: "plan"
  taskRunTemplate:
    serviceAccountName: pipeline
EOF
    if oc apply -f "$TMP/pr.yaml" >/dev/null; then
      stage kickoff PASS "PipelineRun/${PR_NAME} created (run-id=${RUN_ID})"
    else
      stage kickoff FAIL "could not create PipelineRun/${PR_NAME}"
    fi
  fi
fi

# Wait for Sandbox appearance (independent of PipelineRun success)
if [[ "${REPORT[*]}" != *"FAIL|kickoff|"* ]] && [[ "${REPORT[*]}" != *"SKIP|kickoff|"* || -n "$FOLLOW" ]]; then
  deadline=$(( $(date +%s) + 180 ))
  saw_sb=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    saw_sb=$(oc get sandboxes -n "$SDLC_NS" -l "lightwell.adapt-run=${RUN_ID}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
    [[ -n "$saw_sb" ]] && break
    # When following an existing run, discover run-id from labels if possible
    if [[ -n "$FOLLOW" && -z "$saw_sb" ]]; then
      saw_sb=$(oc get sandboxes -n "$SDLC_NS" -l app=adapt-plan --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null || true)
      [[ -n "$saw_sb" ]] && break
    fi
    # Pipeline may already be terminal before we poll
    reason=$(oc get pipelinerun "$PR_NAME" -n "$BUILD_NS" -o jsonpath='{.status.conditions[?(@.type=="Succeeded")].reason}' 2>/dev/null || true)
    [[ "$reason" == "Succeeded" || "$reason" == "Failed" ]] && break
    sleep 3
  done
  if [[ -n "$saw_sb" ]]; then
    stage sandbox PASS "Sandbox/${saw_sb}"
  else
    # Still PASS-with-note if PipelineRun finished without lingering Sandbox (fast cleanup)
    reason=$(oc get pipelinerun "$PR_NAME" -n "$BUILD_NS" -o jsonpath='{.status.conditions[?(@.type=="Succeeded")].reason}' 2>/dev/null || true)
    if [[ "$reason" == "Succeeded" ]]; then
      stage sandbox PASS "Sandbox already cleaned (PipelineRun Succeeded)"
    else
      stage sandbox FAIL "no Sandbox with lightwell.adapt-run=${RUN_ID} within 180s"
    fi
  fi

  # Wait for PipelineRun terminal
  deadline=$(( $(date +%s) + TIMEOUT ))
  reason=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    reason=$(oc get pipelinerun "$PR_NAME" -n "$BUILD_NS" -o jsonpath='{.status.conditions[?(@.type=="Succeeded")].reason}' 2>/dev/null || true)
    [[ "$reason" == "Succeeded" || "$reason" == "Failed" ]] && break
    sleep 5
  done
  if [[ "$reason" == "Succeeded" ]]; then
    stage pipelinerun PASS "PipelineRun/${PR_NAME} Succeeded"
  elif [[ "$reason" == "Failed" ]]; then
    stage pipelinerun FAIL "PipelineRun/${PR_NAME} Failed — check task logs"
    oc logs -n "$BUILD_NS" -l "tekton.dev/pipelineRun=${PR_NAME}" --tail=80 2>/dev/null || true
  else
    stage pipelinerun FAIL "PipelineRun/${PR_NAME} not terminal after ${TIMEOUT}s (reason=${reason:-none})"
  fi
else
  stage sandbox SKIP "kickoff skipped/failed"
  stage pipelinerun SKIP "kickoff skipped/failed"
fi

# --- 5–6. GitLab issue / fix MR ----------------------------------------------
if $SKIP_GITLAB; then
  stage issue SKIP "--skip-gitlab"
  stage fix-mr SKIP "--skip-gitlab"
else
  GL_URL=$(oc get secret gitlab-credentials -n "$SDLC_NS" -o jsonpath='{.data.url}' 2>/dev/null | base64 -d 2>/dev/null || true)
  GL_TOK=$(oc get secret gitlab-root-pat -n "$SDLC_NS" -o jsonpath='{.data.token}' 2>/dev/null | base64 -d 2>/dev/null || true)
  if [[ -z "$GL_URL" || -z "$GL_TOK" ]]; then
    stage issue FAIL "missing gitlab-credentials or gitlab-root-pat in ${SDLC_NS}"
    stage fix-mr SKIP "no gitlab token"
  else
    API="${GL_URL%/}/api/v4"
    ENC=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$PROJECT")
    MARKER="lightwell-adapt:${PROJECT}:0:${RUN_ID}"
    # Search open issues for marker (agent may use that exact marker)
    ISSUES=$(curl -sk --header "PRIVATE-TOKEN: ${GL_TOK}" \
      "${API}/projects/${ENC}/issues?state=opened&per_page=50&labels=lightwell-adapt-plan" 2>/dev/null || echo '[]')
    HIT=$(printf '%s' "$ISSUES" | MARKER="$MARKER" python3 -c '
import json,os,sys
marker=os.environ["MARKER"]
try: issues=json.load(sys.stdin)
except Exception: issues=[]
for i in issues:
  body=(i.get("description") or "") + "\n" + (i.get("title") or "")
  if marker in body or "e2e synthetic" in body or marker.split(":")[-1] in body:
    print(i.get("iid","")); break
' 2>/dev/null || true)
    if [[ -n "$HIT" ]]; then
      stage issue PASS "issue !${HIT} (label lightwell-adapt-plan)"
      MRS=$(curl -sk --header "PRIVATE-TOKEN: ${GL_TOK}" \
        "${API}/projects/${ENC}/merge_requests?state=opened&per_page=20" 2>/dev/null || echo '[]')
      MRHIT=$(printf '%s' "$MRS" | IID="$HIT" python3 -c '
import json,os,sys
iid=os.environ["IID"]
try: mrs=json.load(sys.stdin)
except Exception: mrs=[]
for m in mrs:
  body=(m.get("description") or "")
  if f"Closes #{iid}" in body or f"closes #{iid}" in body.lower():
    print(m.get("iid","")); break
' 2>/dev/null || true)
      if [[ -n "$MRHIT" ]]; then
        stage fix-mr PASS "MR !${MRHIT} closes #${HIT}"
      else
        # MODE=plan (default E2E) must not open a fix MR — issue alone is success.
        LABELS=$(curl -sk --header "PRIVATE-TOKEN: ${GL_TOK}" \
          "${API}/projects/${ENC}/issues/${HIT}" 2>/dev/null \
          | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join(d.get("labels") or []))' 2>/dev/null || true)
        if [[ ",${LABELS}," == *",lightwell-adapt-applied,"* ]]; then
          stage fix-mr PASS "no MR; issue #${HIT} labeled lightwell-adapt-applied (findings path)"
        elif [[ "${REPORT[*]}" == *"PASS|pipelinerun|"* ]]; then
          stage fix-mr SKIP "MODE=plan: issue only; fix MR waits for /approve-plan|/tweak-plan"
# After a live /approve-plan apply, operators can assert Adaptation Complete:
#   curl …/issues/$IID/notes | grep -F 'Adaptation Complete'
# Plan-issue close after Renovate MR merge: issue state=closed (ADR-090).
        else
          stage fix-mr SKIP "pipeline did not succeed; fix MR not expected"
        fi
      fi
    else
      if [[ "${REPORT[*]}" == *"PASS|pipelinerun|"* ]]; then
        stage issue FAIL "no lightwell-adapt-plan issue with marker ${MARKER}"
        stage fix-mr SKIP "no issue"
      else
        stage issue SKIP "pipeline did not succeed; issue not expected yet"
        stage fix-mr SKIP "pipeline did not succeed"
      fi
    fi
  fi
fi

# --- 7. cleanup --------------------------------------------------------------
left=$(oc get sandboxes -n "$SDLC_NS" -l "lightwell.adapt-run=${RUN_ID}" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)
if [[ -z "$left" ]]; then
  stage cleanup PASS "no leftover Sandbox for run-id ${RUN_ID}"
else
  stage cleanup FAIL "Sandbox still present: ${left}"
fi

# --- summary table -----------------------------------------------------------
echo
echo "=== adapt-plan flow report (guid=${GUID}) ==="
printf '%-6s %-14s %s\n' "STATUS" "STAGE" "DETAIL"
printf '%-6s %-14s %s\n' "------" "--------------" "------"
for row in "${REPORT[@]}"; do
  IFS='|' read -r st name detail <<<"$row"
  printf '%-6s %-14s %s\n' "$st" "$name" "$detail"
done
echo
if [[ $FAILS -gt 0 ]]; then
  echo "RESULT: FAIL (${FAILS} stage(s))"
  exit 1
fi
echo "RESULT: PASS"
exit 0
