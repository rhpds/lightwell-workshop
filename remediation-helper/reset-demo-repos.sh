#!/usr/bin/env bash
# Reset a tenant for another Tekton remediation demo.
#   1. Re-seed acme-<guid>/* from GitHub (policy inject, close MRs, prune branches)
#   2. Delete RenovateJobs so leftover schedules do not open new MRs
#   3. Wipe Tekton PipelineRuns/TaskRuns in build-<guid>
#   4. Reset Snow mock to seed fixtures (drop Lightwell tickets)
#
# Usage:
#   ./reset-demo-repos.sh <guid>
#   ./reset-demo-repos.sh <guid> --dry-run
#   ./reset-demo-repos.sh <guid> --app wire-transfer-svc   # one app only
#
# Requires: oc, curl, git, python3; cluster-admin (or GitLab root PAT access).
# Does NOT touch the upstream GitHub repos — only re-seeds acme-<guid>/* on
# the shared cluster GitLab.

set -euo pipefail

GUID=""
DRY_RUN=false
ONLY_APP=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --dry-run) DRY_RUN=true ;;
    --app)
      shift
      ONLY_APP="${1:?--app requires a name}"
      ;;
    -*)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
    *)
      if [[ -z "${GUID}" ]]; then
        GUID="$1"
      else
        echo "Unexpected argument: $1" >&2
        exit 1
      fi
      ;;
  esac
  shift
done

if [[ -z "${GUID}" ]]; then
  echo "Usage: $0 <guid> [--dry-run] [--app NAME]" >&2
  exit 1
fi

for cmd in oc curl git python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: ${cmd} required on PATH" >&2
    exit 1
  fi
done

GITLAB_NS="${GITLAB_NAMESPACE:-gitlab}"
GROUP="acme-${GUID}"
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"

# name|sourceRepo|sourceRef|policy_json
# sourceRef matches bootstrap-tenant gitlab.appSeeds (ADR-074). remediation_owner
# platform|ao are both accepted by lightwell_intake.py (ao = legacy alias).
APPS=(
  "wire-transfer-svc|https://github.com/redhat-ads-tech/wire-transfer-svc.git|v2-main|{\"remediation_owner\":\"platform\",\"approval\":\"needs_approval\",\"riskClass\":\"HIGH\",\"riskRationale\":\"Payment-critical / PCI-scoped system — requires human review\"}"
  "benefits-mgmt-app|https://github.com/redhat-ads-tech/benefits-mgmt-app.git|v2-main|{\"remediation_owner\":\"platform\",\"approval\":\"auto_approve\",\"riskClass\":\"LOW\",\"riskRationale\":\"Internal HR application — no regulated data\"}"
  "report-generator-app|https://github.com/redhat-ads-tech/report-generator-app.git|v2-main|{\"remediation_owner\":\"renovate\",\"riskClass\":\"LOW\",\"riskRationale\":\"Internal reporting tool — no regulated data\"}"
)

GITLAB_HOST="$(oc get route gitlab -n "${GITLAB_NS}" -o jsonpath='{.spec.host}' 2>/dev/null || true)"
if [[ -z "${GITLAB_HOST}" ]]; then
  GITLAB_HOST="$(oc get route -n "${GITLAB_NS}" -o jsonpath='{.items[0].spec.host}' 2>/dev/null || true)"
fi
if [[ -z "${GITLAB_HOST}" ]]; then
  echo "ERROR: could not find GitLab route in ${GITLAB_NS}" >&2
  exit 1
fi
[[ "${GITLAB_HOST}" == http* ]] || GITLAB_HOST="https://${GITLAB_HOST}"

ROOT_TOKEN="$(oc get secret root-user-personal-token -n "${GITLAB_NS}" -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)"
if [[ -z "${ROOT_TOKEN}" ]]; then
  echo "ERROR: secret root-user-personal-token not found in ${GITLAB_NS}" >&2
  exit 1
fi

api() {
  local method="$1" path="$2"
  shift 2
  curl -sk -H "PRIVATE-TOKEN: ${ROOT_TOKEN}" -H "Content-Type: application/json" \
    -X "${method}" "${GITLAB_HOST}/api/v4${path}" "$@"
}

enc_path() {
  python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$1"
}

project_id() {
  local path="$1" enc id
  enc="$(enc_path "${path}")"
  id="$(api GET "/projects/${enc}" | python3 -c "import json,sys; print(json.load(sys.stdin).get('id',''))" 2>/dev/null || true)"
  echo "${id}"
}

close_open_mrs() {
  local pid="$1"
  local mrs
  mrs="$(api GET "/projects/${pid}/merge_requests?state=opened&per_page=50")"
  RESET_DRY_RUN="$([[ "${DRY_RUN}" == true ]] && echo 1 || echo 0)" \
  python3 -c '
import json,sys,urllib.request,ssl,os
pid,token,host=sys.argv[1:4]
mrs=json.load(sys.stdin)
ctx=ssl._create_unverified_context()
for m in mrs:
  iid=m["iid"]
  br=m.get("source_branch") or ""
  print(f"  closing MR !{iid} ({br})")
  if os.environ.get("RESET_DRY_RUN")=="1":
    continue
  req=urllib.request.Request(
    f"{host}/api/v4/projects/{pid}/merge_requests/{iid}",
    data=json.dumps({"state_event":"close"}).encode(),
    headers={"PRIVATE-TOKEN":token,"Content-Type":"application/json"},
    method="PUT",
  )
  with urllib.request.urlopen(req, context=ctx, timeout=30) as r:
    r.read()
' "${pid}" "${ROOT_TOKEN}" "${GITLAB_HOST}" <<<"${mrs}"
}

delete_remediation_branches() {
  local pid="$1"
  local branches
  branches="$(api GET "/projects/${pid}/repository/branches?per_page=100")"
  RESET_DRY_RUN="$([[ "${DRY_RUN}" == true ]] && echo 1 || echo 0)" \
  python3 -c '
import json,sys,urllib.request,ssl,os,urllib.parse
pid,token,host=sys.argv[1:4]
branches=json.load(sys.stdin)
ctx=ssl._create_unverified_context()
for b in branches:
  name=b.get("name") or ""
  if not (name.startswith("update-artifact-") or name.startswith("remediate-")):
    continue
  print(f"  deleting branch {name}")
  if os.environ.get("RESET_DRY_RUN")=="1":
    continue
  enc=urllib.parse.quote(name, safe="")
  req=urllib.request.Request(
    f"{host}/api/v4/projects/{pid}/repository/branches/{enc}",
    headers={"PRIVATE-TOKEN":token},
    method="DELETE",
  )
  try:
    with urllib.request.urlopen(req, context=ctx, timeout=30) as r:
      r.read()
  except Exception as e:
    print(f"    WARN: {e}")
' "${pid}" "${ROOT_TOKEN}" "${GITLAB_HOST}" <<<"${branches}"
}

reset_app() {
  local name="$1" source_repo="$2" source_ref="$3" policy_json="$4"
  local project_path="${GROUP}/${name}"
  local pid work push_url push_auth

  echo ""
  echo "════════════════════════════════════════════════════════════"
  echo " Reset ${project_path}"
  echo " From:  ${source_repo} @ ${source_ref}"
  echo "════════════════════════════════════════════════════════════"

  pid="$(project_id "${project_path}")"
  if [[ -z "${pid}" ]]; then
    echo "ERROR: GitLab project ${project_path} not found" >&2
    return 1
  fi
  echo "  project id=${pid}"

  echo "  closing open MRs…"
  close_open_mrs "${pid}"

  echo "  deleting remediation branches…"
  delete_remediation_branches "${pid}"

  if [[ "${DRY_RUN}" == true ]]; then
    echo "  (dry-run — skip clone/force-push)"
    return 0
  fi

  # Unprotect main for force-push (same as bootstrap seed).
  api DELETE "/projects/${pid}/protected_branches/${DEFAULT_BRANCH}" -o /dev/null || true

  work="$(mktemp -d)"
  echo "  cloning ${source_repo} (${source_ref})…"
  # Full clone — GitLab rejects force-push of a shallow history ("shallow update not allowed").
  git -c http.sslVerify=false clone --branch "${source_ref}" "${source_repo}" "${work}/src"
  (
    cd "${work}/src"
    git checkout -B "${DEFAULT_BRANCH}"
    git config user.email "lightwell-seed@example.com"
    git config user.name "lightwell-tenant-seed"

    mkdir -p .lightwell
    printf '%s\n' "${policy_json}" > .lightwell/policy.json
    git add .lightwell/policy.json
    if ! git diff --cached --quiet; then
      # Demo helper: never block on local GPG pinentry.
      git -c commit.gpgsign=false commit -m "Add .lightwell/policy.json for Lightwell remediation routing"
    fi

    push_url="${GITLAB_HOST}/${project_path}.git"
    push_auth="$(echo "${push_url}" | sed "s#https://#https://oauth2:${ROOT_TOKEN}@#" | sed "s#http://#http://oauth2:${ROOT_TOKEN}@#")"
    git remote add gitlab "${push_auth}"
    echo "  force-pushing ${DEFAULT_BRANCH} → ${project_path}…"
    git -c http.sslVerify=false push gitlab "${DEFAULT_BRANCH}" --force
  )
  rm -rf "${work}"

  api POST "/projects/${pid}/protected_branches" \
    -d "{\"name\":\"${DEFAULT_BRANCH}\",\"push_access_level\":40,\"merge_access_level\":40}" \
    -o /dev/null || true

  echo "  OK — ${project_path} reset to upstream ${source_ref}"
}

BUILD_NS="build-${GUID}"
SNOW_NS="snow-${GUID}"
RENOVATE_NS="user-${GUID}-renovate"

# Strip Tekton finalizers then delete so Chains/Results cannot hang the wipe.
clean_tekton_runs() {
  local kind name
  echo ""
  echo "════════════════════════════════════════════════════════════"
  echo " Clean Tekton runs in ${BUILD_NS}"
  echo "════════════════════════════════════════════════════════════"
  if ! oc get ns "${BUILD_NS}" >/dev/null 2>&1; then
    echo "  WARN: namespace ${BUILD_NS} missing — skip"
    return 0
  fi
  if [[ "${DRY_RUN}" == true ]]; then
    echo "  (dry-run) would delete:"
    oc get pipelinerun,taskrun -n "${BUILD_NS}" --no-headers 2>/dev/null || echo "  (none)"
    return 0
  fi
  for kind in pipelinerun taskrun; do
    while read -r name; do
      [[ -z "${name}" ]] && continue
      oc patch "${kind}" "${name}" -n "${BUILD_NS}" --type=json \
        -p='[{"op":"remove","path":"/metadata/finalizers"}]' >/dev/null 2>&1 || true
    done < <(oc get "${kind}" -n "${BUILD_NS}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  done
  oc delete pipelinerun,taskrun --all -n "${BUILD_NS}" --force --grace-period=0 >/dev/null 2>&1 || true
  echo "  OK — PipelineRuns/TaskRuns cleared in ${BUILD_NS}"
}

clean_renovate_jobs() {
  echo ""
  echo "════════════════════════════════════════════════════════════"
  echo " Clean RenovateJobs in ${RENOVATE_NS}"
  echo "════════════════════════════════════════════════════════════"
  if ! oc get ns "${RENOVATE_NS}" >/dev/null 2>&1; then
    echo "  WARN: namespace ${RENOVATE_NS} missing — skip"
    return 0
  fi
  if [[ "${DRY_RUN}" == true ]]; then
    echo "  (dry-run) would delete:"
    oc get renovatejob -n "${RENOVATE_NS}" --no-headers 2>/dev/null || echo "  (none)"
    return 0
  fi
  oc delete renovatejob --all -n "${RENOVATE_NS}" --wait=false >/dev/null 2>&1 || true
  oc delete pod --all -n "${RENOVATE_NS}" --force --grace-period=0 >/dev/null 2>&1 || true
  echo "  OK — RenovateJobs cleared in ${RENOVATE_NS}"
}

# Drop persisted incidents so snow-mock reloads in-code seed fixtures (no Lightwell tickets).
clean_snow() {
  local pod
  echo ""
  echo "════════════════════════════════════════════════════════════"
  echo " Reset Snow mock in ${SNOW_NS}"
  echo "════════════════════════════════════════════════════════════"
  if ! oc get ns "${SNOW_NS}" >/dev/null 2>&1; then
    echo "  WARN: namespace ${SNOW_NS} missing — skip"
    return 0
  fi
  if [[ "${DRY_RUN}" == true ]]; then
    echo "  (dry-run) would rm /data/state.json and restart snow-mock"
    return 0
  fi
  pod="$(oc get pod -n "${SNOW_NS}" -l app=snow-mock -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [[ -z "${pod}" ]]; then
    echo "  WARN: no snow-mock pod — skip"
    return 0
  fi
  oc exec -n "${SNOW_NS}" "${pod}" -- sh -c 'rm -f /data/state.json /data/state.json.tmp' >/dev/null 2>&1 || true
  oc delete pod -n "${SNOW_NS}" -l app=snow-mock --wait=true >/dev/null
  oc wait -n "${SNOW_NS}" --for=condition=ready pod -l app=snow-mock --timeout=120s >/dev/null
  echo "  OK — Snow state cleared; seed fixtures restored"
}

echo "Tenant guid: ${GUID}"
echo "GitLab:      ${GITLAB_HOST}"
echo "Group:       ${GROUP}"
[[ "${DRY_RUN}" == true ]] && echo "Mode:        DRY-RUN"

# Drop leftover Renovate schedules before re-seeding so they cannot race a new MR.
clean_renovate_jobs

for entry in "${APPS[@]}"; do
  IFS='|' read -r name repo ref policy <<<"${entry}"
  if [[ -n "${ONLY_APP}" && "${name}" != "${ONLY_APP}" ]]; then
    continue
  fi
  reset_app "${name}" "${repo}" "${ref}" "${policy}"
done

# Force-push often retriggers PaC; wait briefly then wipe runs (and any late jobs).
if [[ "${DRY_RUN}" != true ]]; then
  echo ""
  echo "Waiting for webhook-triggered PipelineRuns to appear…"
  sleep 8
fi
clean_tekton_runs
clean_renovate_jobs
clean_snow

echo ""
echo "Done. Repos + Tekton runs + Snow are reset for a fresh remediation demo."
echo "Start again with:"
echo "  GUID=${GUID} ./publish-remediation.sh <group:artifact:version> rhlw-XXXXX \"<label>\""
