#!/usr/bin/env bash
# Fail-loud checks after publishing a remediation that should open a Renovate MR.
# OpenSpec: benefits-renovate-kickoff
#
# Usage:
#   ./verify-remediation-kickoff.sh <guid> <group:artifact:rhlwVersion> <expected-app>
# Example:
#   ./verify-remediation-kickoff.sh 8qwsl org.apache.commons:commons-text:1.9.rhlw-00006 benefits-mgmt-app
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:${PATH:-}"

GUID="${1:?guid}"
GAV="${2:?group:artifact:version}"
EXPECT_APP="${3:?expected-app e.g. benefits-mgmt-app}"

GROUP=$(echo "$GAV" | cut -d: -f1)
ARTIFACT=$(echo "$GAV" | cut -d: -f2)
VERSION=$(echo "$GAV" | cut -d: -f3)
GROUP_PATH=$(echo "$GROUP" | tr '.' '/')

NEXUS_HOST=$(oc get route nexus -n "lightwell-nexus-${GUID}" -o jsonpath='{.spec.host}')
PASS=$(oc get secret nexus-admin-secret -n "lightwell-nexus-${GUID}" -o jsonpath='{.data.password}' | base64 -d)
JAR_URL="https://${NEXUS_HOST}/repository/lightwell-remediated/${GROUP_PATH}/${ARTIFACT}/${VERSION}/${ARTIFACT}-${VERSION}.jar"

echo "=== verify kickoff guid=${GUID} gav=${GAV} expect=${EXPECT_APP} ==="
HTTP=$(curl -sk -u "admin:${PASS}" -o /dev/null -w '%{http_code}' "$JAR_URL")
echo "Nexus jar HTTP ${HTTP}"
if [ "$HTTP" != "200" ]; then
  echo "ERROR: remediated jar missing in Nexus — publish first" >&2
  echo "  ${JAR_URL}" >&2
  exit 2
fi

APPS_DOMAIN=$(echo "${NEXUS_HOST}" | sed "s/^nexus-lightwell-nexus-${GUID}\\.//")
TPA_HOST=$(oc get route -n "tpa-${GUID}" -l app.kubernetes.io/name=server \
  -o jsonpath='{.items[0].spec.host}' 2>/dev/null || true)
if [ -z "${TPA_HOST}" ]; then
  TPA_HOST=$(oc get route -n "tpa-${GUID}" -o jsonpath='{range .items[*]}{.spec.host}{"\n"}{end}' \
    | grep -E '^server-' | head -1 || true)
fi
if [ -z "${TPA_HOST}" ]; then
  TPA_HOST="server-tpa-${GUID}.${APPS_DOMAIN}"
fi
OIDC=$(oc get secret oidc-cli -n "tpa-${GUID}" -o jsonpath='{.data.client-secret}' | base64 -d)
KC_URL="https://sso.${APPS_DOMAIN}/realms/sso/protocol/openid-connect/token"
TOKEN=$(curl -sk -X POST "${KC_URL}" \
  -d "grant_type=client_credentials&client_id=tpa-cli&client_secret=${OIDC}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("access_token",""))')
if [ -z "${TOKEN}" ]; then
  echo "ERROR: could not obtain TPA token" >&2
  exit 3
fi

APPS=$(
  TOKEN="${TOKEN}" TPA="https://${TPA_HOST}" GROUP="${GROUP}" ARTIFACT="${ARTIFACT}" \
  EXPECT="${EXPECT_APP}" python3 - <<'PY'
import json, os, urllib.parse, urllib.request, ssl, sys

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
token = os.environ["TOKEN"]
tpa = os.environ["TPA"].rstrip("/")
group = os.environ["GROUP"]
artifact = os.environ["ARTIFACT"]
expect = os.environ["EXPECT"]
hdr = {"Authorization": f"Bearer {token}"}

def get(url):
    req = urllib.request.Request(url, headers=hdr)
    with urllib.request.urlopen(req, context=ctx, timeout=60) as resp:
        return json.loads(resp.read().decode())

data = get(f"{tpa}/api/v3/sbom?limit=100")
items = data.get("items") or data.get("result") or []
found = []
for s in items:
    name = str(s.get("name") or "")
    sid = s.get("id") or s.get("sbom_id") or ""
    if not sid:
        continue
    q = urllib.parse.urlencode({"q": artifact})
    try:
        pkg = get(f"{tpa}/api/v3/sbom/{sid}/packages?{q}")
    except Exception:
        continue
    blob = json.dumps(pkg)
    if group not in blob or artifact not in blob:
        continue
    for app in ("benefits-mgmt-app", "wire-transfer-svc", "report-generator-app"):
        if app in name or app in str(sid):
            found.append(app)
found = sorted(set(found))
print(",".join(found) if found else "(none)")
if expect not in found:
    sys.exit(3)
PY
) || {
  echo "ERROR: TPA blast radius does not include ${EXPECT_APP} for ${GROUP}:${ARTIFACT}" >&2
  echo "       Seed/upload an SBOM for ${EXPECT_APP} that lists that coordinate, then re-publish/intake." >&2
  exit 3
}
echo "TPA apps with package: ${APPS}"

JOB="lw-$(echo "${EXPECT_APP}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g' | cut -c1-40)"
if oc get renovatejob "${JOB}" -n "user-${GUID}-renovate" >/dev/null 2>&1; then
  echo "RenovateJob ${JOB}: present"
else
  echo "WARN: RenovateJob ${JOB} not present yet — wait for lightwell-intake Succeeded"
fi

echo "OK: Nexus + TPA checks passed for ${EXPECT_APP}"
