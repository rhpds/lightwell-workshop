#!/usr/bin/env bash
# Publish a Lightwell remediation to the tenant's Nexus and TPA.
# Reproduces the publication flow of the Lightwell Network:
#   1. Uploads a remediated Maven artifact to Nexus (lightwell-remediated repo)
#   2. Publishes OSV advisories to TPA so the base version shows vulnerabilities
#      that are resolved by the remediated version
#
# Usage: ./publish-remediation.sh <groupId:artifactId:version> <rhlw-suffix> [description]
#
# Example:
#   ./publish-remediation.sh com.fasterxml.jackson.core:jackson-databind:2.13.5 rhlw-00001 "Jackson Databind"

set -euo pipefail

if [ $# -lt 2 ]; then
  echo "Usage: $0 <groupId:artifactId:version> <rhlw-suffix> [description]"
  echo ""
  echo "Example:"
  echo "  $0 com.fasterxml.jackson.core:jackson-databind:2.13.5 rhlw-00001 \"Jackson Databind\""
  exit 1
fi

GAV="$1"
RHLW_SUFFIX="$2"
DESCRIPTION="${3:-Lightwell-remediated build}"

# Parse GAV
GROUP_ID=$(echo "${GAV}" | cut -d: -f1)
ARTIFACT_ID=$(echo "${GAV}" | cut -d: -f2)
BASE_VERSION=$(echo "${GAV}" | cut -d: -f3)
RHLW_VERSION="${BASE_VERSION}.${RHLW_SUFFIX}"
GROUP_PATH=$(echo "${GROUP_ID}" | tr '.' '/')

echo "=== Publishing Lightwell Remediation ==="
echo ""
echo "  Package:     ${GROUP_ID}:${ARTIFACT_ID}"
echo "  Base version: ${BASE_VERSION}"
echo "  LW version:  ${RHLW_VERSION}"
echo "  Description: ${DESCRIPTION}"
echo ""

# Discover tenant GUID
# Derived from the logged-in user, which is right in the Showroom terminal.
# Overridable because anyone debugging as cluster-admin would otherwise get
# GUID=admin and every namespace lookup would miss.
#
# Without an `oc login` the terminal falls back to the Showroom pod's own
# service account, which can read nothing outside its namespace. That used to
# produce GUID=system:serviceaccount:... and a namespace lookup that failed
# with its error on /dev/null, so the script died right after "Discovering
# Nexus" with no explanation. Say what is wrong instead.
if [ -z "${GUID:-}" ]; then
  WHOAMI=$(oc whoami 2>/dev/null || true)
  case "${WHOAMI}" in
    user-*) GUID="${WHOAMI#user-}" ;;
    "")
      echo "ERROR: not logged in to OpenShift." >&2
      echo "  Run the login command from Module 2 first:" >&2
      echo "    oc login -u user-<GUID> -p <password> https://kubernetes.default.svc:443 --insecure-skip-tls-verify" >&2
      exit 1 ;;
    *)
      echo "ERROR: logged in as '${WHOAMI}', not as your tenant user." >&2
      echo "  That identity cannot reach your artifact manager. If this says" >&2
      echo "  'system:serviceaccount:...' the terminal never logged in at all." >&2
      echo "  Run the login command from Module 2:" >&2
      echo "    oc login -u user-<GUID> -p <password> https://kubernetes.default.svc:443 --insecure-skip-tls-verify" >&2
      echo "  (or set GUID=<your guid> if you are debugging as cluster-admin)" >&2
      exit 1 ;;
  esac
fi
USERNAME="user-${GUID}"

# ---------------------------------------------------------------------------
# Part 1: Nexus — upload remediated artifact
# ---------------------------------------------------------------------------
echo "--- Discovering Nexus ---"
NEXUS_NS="lightwell-nexus-${GUID}"
NEXUS_HOST=$(oc get route nexus -n "${NEXUS_NS}" -o jsonpath='{.spec.host}' 2>/dev/null \
  || oc get route -n "${NEXUS_NS}" -o jsonpath='{.items[0].spec.host}' 2>/dev/null \
  || true)
if [ -z "${NEXUS_HOST}" ]; then
  echo "ERROR: no route found in namespace ${NEXUS_NS}." >&2
  echo "  Check that you are logged in as user-${GUID} (oc whoami)." >&2
  exit 1
fi
NEXUS_PASS=$(oc get secret nexus-admin-secret -n "${NEXUS_NS}" -o jsonpath='{.data.password}' | base64 -d)
echo "  Nexus host: ${NEXUS_HOST}"
echo "  Nexus namespace: ${NEXUS_NS}"
echo ""

# Create POM
echo "--- Creating POM ---"
POM_FILE=$(mktemp)

# Carry the upstream licence into the remediated POM. A real Lightwell rebuild
# keeps the original licence; a POM that declares none reads as "the licence
# was removed" to anything comparing the two, which is exactly what the
# merge request's License compliance check does.
# Most artifacts declare no <licenses> of their own: commons-text inherits
# Apache-2.0 from commons-parent -> org.apache:apache. Reading only the
# artifact's own POM finds nothing, publishes a licence-less artifact, and
# leaves License compliance stuck on "the remediated POM declares no licence".
# So follow <parent> the way Maven does.
LICENSE_BLOCK=$(python3 -c "
import re, ssl, sys, urllib.request
base, group_path, artifact, version = sys.argv[1:5]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE

def pom_for(gpath, art, ver):
    url = '%s/%s/%s/%s/%s-%s.pom' % (base, gpath, art, ver, art, ver)
    try:
        with urllib.request.urlopen(url, context=ctx, timeout=30) as f:
            return f.read().decode('utf-8', 'replace')
    except Exception:
        return None

for _ in range(4):
    pom = pom_for(group_path, artifact, version)
    if pom is None:
        break
    m = re.search(r'<licenses>.*?</licenses>', pom, re.S)
    if m:
        print('    ' + m.group(0).strip())
        break
    par = re.search(r'<parent>(.*?)</parent>', pom, re.S)
    if not par:
        break
    def tag(name):
        t = re.search(r'<%s>([^<]+)</%s>' % (name, name), par.group(1))
        return t.group(1).strip() if t else None
    g, a, v = tag('groupId'), tag('artifactId'), tag('version')
    if not (g and a and v):
        break
    group_path, artifact, version = g.replace('.', '/'), a, v
" "https://${NEXUS_HOST}/repository/maven-public" "${GROUP_PATH}" "${ARTIFACT_ID}" "${BASE_VERSION}" 2>/dev/null || true)
if [ -n "${LICENSE_BLOCK}" ]; then
  echo "  Carrying upstream licence through"
else
  echo "  WARN: no <licenses> found upstream for ${ARTIFACT_ID} ${BASE_VERSION}"
fi

cat > "${POM_FILE}" <<POMEOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0"
         xsi:schemaLocation="http://maven.apache.org/POM/4.0.0 http://maven.apache.org/xsd/maven-4.0.0.xsd"
         xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
    <modelVersion>4.0.0</modelVersion>
    <groupId>${GROUP_ID}</groupId>
    <artifactId>${ARTIFACT_ID}</artifactId>
    <version>${RHLW_VERSION}</version>
    <name>${DESCRIPTION}</name>
    <description>Lightwell-remediated build of ${ARTIFACT_ID} ${BASE_VERSION}</description>
${LICENSE_BLOCK}
</project>
POMEOF
echo "  POM created"

# Build the remediated JAR from the real upstream artifact.
#
# This used to publish a placeholder containing a single text file. That is
# enough to make Maven resolve the bumped version, but the classes are not
# there, so anything that actually runs the dependency fails -- the
# integration tests in these apps go straight to "Failed to load H2 driver".
# A Lightwell rebuild is the real library with a patch applied, so republish
# the upstream jar under the .rhlw version and mark it.
echo "--- Creating JAR ---"
JAR_FILE=$(mktemp)
UPSTREAM_JAR="https://${NEXUS_HOST}/repository/maven-public/${GROUP_PATH}/${ARTIFACT_ID}/${BASE_VERSION}/${ARTIFACT_ID}-${BASE_VERSION}.jar"
if curl -sfk --max-time 120 -o "${JAR_FILE}" "${UPSTREAM_JAR}" && [ -s "${JAR_FILE}" ]; then
  echo "  Rebuilt from upstream ${ARTIFACT_ID} ${BASE_VERSION} ($(wc -c < "${JAR_FILE}" | tr -d ' ') bytes)"
  # Stamp it so the remediated build is distinguishable from the original.
  # mktemp, not a fixed path: the fleet test drives several tenants from one
  # machine at once, and a shared name lets one tenant's version string end
  # up stamped into another tenant's jar.
  STAMP_FILE=$(mktemp)
  printf 'Lightwell-Remediation: %s\nLightwell-Base-Version: %s\n' \
    "${RHLW_VERSION}" "${BASE_VERSION}" > "${STAMP_FILE}"
  python3 - "${JAR_FILE}" "${GROUP_ID}" "${ARTIFACT_ID}" "${RHLW_VERSION}" "${STAMP_FILE}" <<'PYEOF' || true
import sys, zipfile, io
jar_path, group_id, artifact_id, rhlw_version, stamp_path = sys.argv[1:6]
props_path = f"META-INF/maven/{group_id}/{artifact_id}/pom.properties"
with zipfile.ZipFile(jar_path, "r") as zin:
    entries = {i.filename: zin.read(i) for i in zin.infolist()}
# Update pom.properties to reflect the rhlw version
if props_path in entries:
    old = entries[props_path].decode("utf-8", "replace")
    new = "\n".join(
        f"version={rhlw_version}" if line.startswith("version=") else line
        for line in old.splitlines()
    ) + "\n"
    entries[props_path] = new.encode("utf-8")
# Also update the embedded pom.xml if present
pom_path = f"META-INF/maven/{group_id}/{artifact_id}/pom.xml"
if pom_path in entries:
    old = entries[pom_path].decode("utf-8", "replace")
    import re
    new = re.sub(r"<version>[^<]+</version>", f"<version>{rhlw_version}</version>", old, count=1)
    entries[pom_path] = new.encode("utf-8")
entries["META-INF/lightwell-remediation.txt"] = open(stamp_path, "rb").read()
with zipfile.ZipFile(jar_path, "w", zipfile.ZIP_DEFLATED) as zout:
    for name, data in entries.items():
        zout.writestr(name, data)
PYEOF
else
  # No upstream jar to rebuild from. Fall back to a placeholder, but say so:
  # the dependency will resolve and then fail at runtime.
  echo "  WARN: could not fetch ${UPSTREAM_JAR}"
  echo "        falling back to a placeholder -- the remediated dependency"
  echo "        will resolve but will not run"
  PLACEHOLDER_FILE=$(mktemp)
  echo "remediated-${RHLW_VERSION}" > "${PLACEHOLDER_FILE}"
  jar cf "${JAR_FILE}" "${PLACEHOLDER_FILE}" 2>/dev/null \
    || python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.write(sys.argv[2],'lw-placeholder.txt'); z.close()" "${JAR_FILE}" "${PLACEHOLDER_FILE}"
fi
echo "  JAR created"

# Create maven-metadata.xml
echo "--- Creating Maven metadata ---"
META_FILE=$(mktemp)
cat > "${META_FILE}" <<METAEOF
<?xml version="1.0" encoding="UTF-8"?>
<metadata>
  <groupId>${GROUP_ID}</groupId>
  <artifactId>${ARTIFACT_ID}</artifactId>
  <versioning>
    <latest>${RHLW_VERSION}</latest>
    <release>${RHLW_VERSION}</release>
    <versions>
      <version>${RHLW_VERSION}</version>
    </versions>
  </versioning>
</metadata>
METAEOF
echo "  Metadata created"

# Upload to Nexus
REPO="lightwell-remediated"
BASE_URL="https://${NEXUS_HOST}/repository/${REPO}/${GROUP_PATH}/${ARTIFACT_ID}"

echo ""
echo "--- Publishing to Nexus (${REPO}) ---"

echo -n "  Uploading POM... "
HTTP=$(curl -sk -u "admin:${NEXUS_PASS}" -X PUT \
  "${BASE_URL}/${RHLW_VERSION}/${ARTIFACT_ID}-${RHLW_VERSION}.pom" \
  -H "Content-Type: application/xml" --data-binary @"${POM_FILE}" -o /dev/null -w "%{http_code}")
echo "HTTP ${HTTP}"

echo -n "  Uploading JAR... "
HTTP=$(curl -sk -u "admin:${NEXUS_PASS}" -X PUT \
  "${BASE_URL}/${RHLW_VERSION}/${ARTIFACT_ID}-${RHLW_VERSION}.jar" \
  -H "Content-Type: application/java-archive" --data-binary @"${JAR_FILE}" -o /dev/null -w "%{http_code}")
echo "HTTP ${HTTP}"

echo -n "  Uploading metadata... "
HTTP=$(curl -sk -u "admin:${NEXUS_PASS}" -X PUT \
  "${BASE_URL}/maven-metadata.xml" \
  -H "Content-Type: application/xml" --data-binary @"${META_FILE}" -o /dev/null -w "%{http_code}")
echo "HTTP ${HTTP}"

rm -f "${POM_FILE}" "${JAR_FILE}" "${META_FILE}" "${STAMP_FILE:-}" "${PLACEHOLDER_FILE:-}"

echo ""
echo "  ${GROUP_ID}:${ARTIFACT_ID}:${RHLW_VERSION}"
echo "  is now available in https://${NEXUS_HOST}/repository/${REPO}"

# ---------------------------------------------------------------------------
# Part 2: TPA — publish OSV advisories
# ---------------------------------------------------------------------------
echo ""
echo "--- Discovering TPA ---"
TPA_NS="tpa-${GUID}"

# Derive TPA and SSO hostnames from the Nexus hostname
# Nexus:  nexus-lightwell-nexus-{guid}.apps.{cluster}
# TPA:    tpa-{guid}.apps.{cluster}
# SSO:    sso.apps.{cluster}
APPS_DOMAIN=$(echo "${NEXUS_HOST}" | sed "s/^nexus-lightwell-nexus-${GUID}\.//")
# Prefer the real server Route. tpa-{guid} is the tpa-short-url Route, which
# serves the UI redirect but not /api, so every API call against it returns
# nothing and the script dies on pipefail with no message.
TPA_HOST=$(oc get route -n "tpa-${GUID}" -l app.kubernetes.io/name=server \
  -o jsonpath='{.items[0].spec.host}' 2>/dev/null || true)
if [ -z "${TPA_HOST}" ]; then
  TPA_HOST=$(oc get route -n "tpa-${GUID}" -o jsonpath='{range .items[*]}{.spec.host}{"\n"}{end}' 2>/dev/null \
    | grep -E "^server-" | head -1 || true)
fi
if [ -z "${TPA_HOST}" ]; then
  TPA_HOST="server-tpa-${GUID}.${APPS_DOMAIN}"
fi
KC_HOST="sso.${APPS_DOMAIN}"

echo "  TPA host: ${TPA_HOST}"
echo "  Keycloak: ${KC_HOST}"

# Get the OIDC client secret for TPA
OIDC_SECRET=$(oc get secret oidc-cli -n "${TPA_NS}" -o jsonpath='{.data.client-secret}' 2>/dev/null | base64 -d 2>/dev/null)
if [ -z "${OIDC_SECRET}" ]; then
  echo ""
  echo "  ERROR: Cannot read the TPA OIDC secret (oidc-cli) in namespace ${TPA_NS}."
  echo "  Your user may not have permission to read secrets in that namespace."
  echo "  Ask your cluster administrator to grant read access, or run this script"
  echo "  as a cluster admin."
  echo ""
  echo "  Nexus remediation was published successfully — only TPA advisories were skipped."
  echo ""
  echo "=== Remediation published (Nexus only) ==="
  exit 0
fi

echo -n "  Acquiring token... "
# Not piped straight into python: an unreachable Keycloak returns an empty
# body, python raises, and set -o pipefail turns that into a bare exit 1 with
# nothing printed -- the failure path below never gets a chance to run.
TOKEN_RAW=$(curl -sk --max-time 60 -X POST \
  "https://${KC_HOST}/realms/sso/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=tpa-cli" \
  -d "client_secret=${OIDC_SECRET}" \
  -d "scope=create:document read:document" || true)
TPA_TOKEN=$(printf '%s' "${TOKEN_RAW}" | python3 -c "
import sys, json
try:
    print(json.load(sys.stdin).get('access_token',''))
except Exception:
    print('')
" 2>/dev/null || true)

if [ -z "${TPA_TOKEN}" ]; then
  echo "FAILED"
  echo ""
  echo "  ERROR: Could not acquire an OIDC token from Keycloak."
  echo "  Check that the Keycloak server is reachable at https://${KC_HOST}"
  echo "  and that the tpa-cli client is configured in the sso realm."
  echo ""
  echo "  Nexus remediation was published successfully — only TPA advisories were skipped."
  echo ""
  echo "=== Remediation published (Nexus only) ==="
  exit 0
fi
echo "OK"

# Query TPA for existing vulnerabilities affecting this package.
#
# Strategy (most precise first):
#   1. POST /api/v3/vulnerability/analyze with the full purl — this is the
#      most reliable method because it queries by package identity, not by
#      text matching on advisory titles. It returns every CVE that TPA has
#      linked to this exact package version.
#   2. GET  /api/v3/vulnerability?q=<artifactId> — free-text search on
#      vulnerability titles. Works when the Maven artifactId happens to
#      appear verbatim in CVE titles (e.g. "jackson-databind"), but misses
#      packages whose titles use a different product name (e.g.
#      "tomcat-embed-core" → titles say "Apache Tomcat").
#   3. GET  /api/v3/vulnerability?q=<description> — retry the free-text
#      search with the human-readable DESCRIPTION argument, which typically
#      matches the product name used in CVE titles.

PURL="pkg:maven/${GROUP_ID}/${ARTIFACT_ID}@${BASE_VERSION}"
CVE_META_FILE=$(mktemp)
echo "  Querying by purl: ${PURL}"
ANALYZE_RAW=$(curl -sk --max-time 60 -w '\n%{http_code}' -X POST \
  "https://${TPA_HOST}/api/v3/vulnerability/analyze" \
  -H "Authorization: Bearer ${TPA_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{\"purls\":[\"${PURL}\"]}" || true)
ANALYZE_CODE=$(printf '%s' "${ANALYZE_RAW}" | tail -1)
if [ "${ANALYZE_CODE}" = "200" ]; then
  VULN_IDS=$(printf '%s' "${ANALYZE_RAW}" | sed '$d' | python3 -c "
import sys, json
data = json.load(sys.stdin)
# The response is keyed by purl; each entry has a 'details' list.
# Also write a metadata file with title and CVSS for each CVE.
# CVSS lives in purl_statuses[].scores[], not in the top-level base_score
# (which is usually null). Prefer scores from the original GHSA/NVD advisory
# over our own RHLW advisories which use a placeholder CVSS vector.
meta = {}
for key, val in data.items():
    ids = []
    for v in val.get('details', []):
        cve = v.get('identifier', '')
        if not cve.startswith('CVE-'):
            continue
        ids.append(cve)
        best_score = None
        best_severity = ''
        for ps in v.get('purl_statuses', []):
            adv_id = (ps.get('advisory') or {}).get('identifier', '')
            if adv_id.startswith('RHLW-'):
                continue
            for s in sorted(ps.get('scores', []), key=lambda x: x.get('type',''), reverse=True):
                if s.get('value') is not None:
                    best_score = s['value']
                    best_severity = s.get('severity', '')
                    break
            if best_score is not None:
                break
        meta[cve] = {
            'title': (v.get('title') or '')[:80],
            'severity': best_severity,
            'score': best_score,
        }
    print(' '.join(ids))
    break
with open('${CVE_META_FILE}', 'w') as f:
    json.dump(meta, f)
")
  if [ -n "${VULN_IDS}" ]; then
    echo "  Found CVEs via purl analyze"
  fi
fi

if [ -z "${VULN_IDS:-}" ]; then
  echo "  No results from purl analyze — falling back to title search on '${ARTIFACT_ID}'..."
  VULN_RAW=$(curl -sk --max-time 60 -w '\n%{http_code}' \
    "https://${TPA_HOST}/api/v3/vulnerability?q=${ARTIFACT_ID}&limit=100" \
    -H "Authorization: Bearer ${TPA_TOKEN}" || true)
  VULN_CODE=$(printf '%s' "${VULN_RAW}" | tail -1)
  if [ "${VULN_CODE}" != "200" ]; then
    echo ""
    echo "  ERROR: TPA vulnerability query returned HTTP ${VULN_CODE:-000}"
    echo "  URL: https://${TPA_HOST}/api/v3/vulnerability"
    echo "  The Nexus upload above succeeded; only advisory publication is affected."
    exit 1
  fi
  VULN_IDS=$(printf '%s' "${VULN_RAW}" | sed '$d' | python3 -c "
import sys, json
data = json.load(sys.stdin)
ids = [v['identifier'] for v in data.get('items', []) if v.get('identifier','').startswith('CVE-')]
print(' '.join(ids))
")
fi

# TPA free-text search matches the advisory's product name, not the Maven
# artifactId, so hyphenated ids miss: 'commons-text' returns nothing while
# 'Apache Commons Text' returns CVE-2022-42889. 'h2' and 'jackson-databind'
# happen to appear verbatim in their advisories, which is why this was not
# noticed earlier. Retry with the human-readable DESCRIPTION before giving up.
if [ -z "${VULN_IDS}" ] && [ -n "${DESCRIPTION}" ] \
   && [ "${DESCRIPTION}" != "Lightwell-remediated build" ]; then
  echo "  No match on '${ARTIFACT_ID}' — retrying as '${DESCRIPTION}'..."
  DESC_Q=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "${DESCRIPTION}")
  VULN_RETRY=$(curl -sk --max-time 60 -w '\n%{http_code}' \
    "https://${TPA_HOST}/api/v3/vulnerability?q=${DESC_Q}&limit=100" \
    -H "Authorization: Bearer ${TPA_TOKEN}" || true)
  if [ "$(printf '%s' "${VULN_RETRY}" | tail -1)" = "200" ]; then
    VULN_IDS=$(printf '%s' "${VULN_RETRY}" | sed '$d' | python3 -c "
import sys, json
data = json.load(sys.stdin)
ids = [v['identifier'] for v in data.get('items', []) if v.get('identifier','').startswith('CVE-')]
print(' '.join(ids))
")
  fi
fi

if [ -z "${VULN_IDS}" ]; then
  echo ""
  echo "  No CVEs found for ${ARTIFACT_ID} in TPA — skipping advisory publication."
  echo ""
  echo "=== Remediation published (Nexus only) ==="
  exit 0
fi

read -ra CVE_ARRAY <<< "${VULN_IDS}"
CVE_COUNT=${#CVE_ARRAY[@]}

NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
GAV_HASH=$(echo -n "${GAV}" | sha256sum | cut -c1-10)
NUM_BASE=$(printf "%d" "0x${GAV_HASH:0:5}")
YEAR=$(date +%Y)

echo ""
echo ""
echo "--- Publishing Lightwell OSV advisories ---"
echo ""

TERM_WIDTH=$(tput cols 2>/dev/null || echo 120)
FIXED_COLS=55  # 2 indent + 18 advisory + 1 sp + 16 cve + 1 sp + 15 cvss + 2 sp
TITLE_WIDTH=$((TERM_WIDTH - FIXED_COLS))
if [ "${TITLE_WIDTH}" -lt 20 ]; then TITLE_WIDTH=20; fi

printf "  %-18s %-16s %-15s %s\n" "ADVISORY" "CVE" "CVSS" "TITLE"
# Build the rule from a literal instead of `tr ' ' '─'`. tr is byte-oriented
# outside a UTF-8 locale (LC_ALL=C is normal for non-interactive shells), so it
# maps each blank to the first byte of '─' (0xE2) and the line stops being
# valid UTF-8. The e2e run then dies on ansible-core refusing the module
# result ("Refusing to deserialize an invalid UTF8 string value"), not on a
# real failure: the advisory table must stay encodable whatever the locale.
printf -v TITLE_RULE '%*s' "${TITLE_WIDTH}" ''
TITLE_RULE=${TITLE_RULE// /─}
printf "  %-18s %-16s %-15s %s\n" "──────────────────" "────────────────" "───────────────" "${TITLE_RULE}"

PUBLISHED=0
SKIPPED=0

for i in $(seq 0 $((CVE_COUNT - 1))); do
  CVE_ID="${CVE_ARRAY[$i]}"
  ADV_ID="RHLW-${YEAR}-$((NUM_BASE + i))"

  # Look up CVSS and title from the metadata captured during the purl query
  CVE_INFO=$(python3 -c "
import json, sys
try:
    with open('${CVE_META_FILE}') as f:
        meta = json.load(f)
    info = meta.get('${CVE_ID}', {})
    sev = info.get('severity', '')
    score = info.get('score')
    score_s = ('%.1f' % score) if score else '—'
    label = '%s (%s)' % (sev.capitalize(), score_s) if sev else score_s
    print(label + '\t' + info.get('title', ''))
except Exception:
    print('—\t')
" 2>/dev/null || echo "—	")
  CVE_CVSS=$(printf '%s' "${CVE_INFO}" | cut -f1)
  CVE_TITLE=$(printf '%s' "${CVE_INFO}" | cut -f2-)

  OSV_FILE=$(mktemp)
  # NB: comments must stay out here — anything inside the heredoc below is
  # emitted verbatim into the JSON and TPA rejects it with JsonParse.

  cat > "${OSV_FILE}" <<OSVEOF
{
  "schema_version": "1.6.8",
  "id": "${ADV_ID}",
  "published": "${NOW}",
  "modified": "${NOW}",
  "severity": [
    {
      "type": "CVSS_V3",
      "score": "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H"
    }
  ],
  "references": [
    {
      "url": "https://access.redhat.com/security/updates/lightwell",
      "type": "WEB"
    }
  ],
  "summary": "${DESCRIPTION} (${GROUP_ID}:${ARTIFACT_ID}): Lightwell remediation for ${CVE_ID}",
  "details": "${GROUP_ID}:${ARTIFACT_ID} ${BASE_VERSION} is affected by ${CVE_ID}. The Lightwell-remediated build ${RHLW_VERSION} resolves this vulnerability while preserving API compatibility.",
  "aliases": ["${CVE_ID}"],
  "affected": [
    {
      "package": {
        "ecosystem": "Maven",
        "name": "${GROUP_ID}:${ARTIFACT_ID}"
      },
      "ranges": [
        {
          "type": "ECOSYSTEM",
          "events": [
            {
              "introduced": "0"
            },
            {
              "fixed": "${RHLW_VERSION}"
            }
          ]
        }
      ]
    }
  ],
  "credits": [
    {
      "name": "Red Hat Lightwell",
      "type": "REMEDIATION_DEVELOPER"
    }
  ],
  "database_specific": {
    "lightwell": {
      "source": "pnc-build",
      "backport_base_version": "${BASE_VERSION}"
    }
  }
}
OSVEOF

  HTTP=$(curl -sk -X POST "https://${TPA_HOST}/api/v3/advisory" \
    -H "Authorization: Bearer ${TPA_TOKEN}" \
    -H "Content-Type: application/json" \
    --data-binary @"${OSV_FILE}" -o /dev/null -w "%{http_code}")

  # Truncate title to fit terminal width
  if [ ${#CVE_TITLE} -gt ${TITLE_WIDTH} ]; then
    CVE_TITLE="${CVE_TITLE:0:$((TITLE_WIDTH - 3))}..."
  fi

  if [ "${HTTP}" = "201" ] || [ "${HTTP}" = "200" ]; then
    printf "  %-18s %-16s %-15s %s\n" "${ADV_ID}" "${CVE_ID}" "${CVE_CVSS}" "${CVE_TITLE}"
    PUBLISHED=$((PUBLISHED + 1))
  else
    printf "  %-18s %-16s %-15s %s\n" "${ADV_ID}" "${CVE_ID}" "HTTP ${HTTP}" "(failed)"
    SKIPPED=$((SKIPPED + 1))
  fi

  rm -f "${OSV_FILE}"
done

rm -f "${CVE_META_FILE}"

echo ""
echo "=== Remediation published ==="
echo ""
echo "  Nexus:  ${GROUP_ID}:${ARTIFACT_ID}:${RHLW_VERSION}"
echo "          https://${NEXUS_HOST}/repository/${REPO}"
echo ""
echo "  TPA:    ${PUBLISHED} advisories published, ${SKIPPED} failed"
echo "          https://${TPA_HOST}"
echo ""
