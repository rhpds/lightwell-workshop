#!/usr/bin/env bash
# Simulate a supply chain attack by publishing a tampered jackson-databind JAR
# to the tenant's Nexus. The tampered JAR logs a warning on every JSON
# serialization but is otherwise functionally identical.
#
# The original PGP signature (.asc) from Maven Central stays in the proxy cache.
# When the build pipeline verifies the tampered JAR against that signature, GPG
# reports BADSIG → status "failed" → Conforma blocks PROD promotion.
#
# Usage:
#   ./supply-chain-attack.sh publish   # upload tampered JAR to Nexus
#   ./supply-chain-attack.sh cleanup   # remove it; next build uses Central's clean JAR

set -euo pipefail

GROUP_ID="com.fasterxml.jackson.core"
ARTIFACT_ID="jackson-databind"
VERSION="2.13.5"
GROUP_PATH="com/fasterxml/jackson/core"
# Use maven-releases (not lightwell-remediated) to avoid triggering the
# Lightwell intake webhook that starts the remediation demo flow.
# maven-releases is in the maven-public group before maven-central,
# so it shadows Central's JAR without side effects.
NEXUS_REPO="maven-releases"

ACTION="${1:-}"
if [ -z "${ACTION}" ] || { [ "${ACTION}" != "publish" ] && [ "${ACTION}" != "cleanup" ] && [ "${ACTION}" != "trigger-build" ]; }; then
  echo "Usage: $0 {publish|cleanup|trigger-build}"
  echo ""
  echo "  publish       — upload a tampered jackson-databind to the tenant Nexus"
  echo "  cleanup       — remove it so builds pull the clean JAR from Maven Central"
  echo "  trigger-build — push a commit to report-generator-app to start a pipeline"
  exit 1
fi

# Discover tenant GUID
if [ -z "${GUID:-}" ]; then
  WHOAMI=$(oc whoami 2>/dev/null || true)
  case "${WHOAMI}" in
    user-*) GUID="${WHOAMI#user-}" ;;
    "")
      echo "ERROR: not logged in to OpenShift." >&2
      echo "  Run the login command from the workshop first." >&2
      exit 1 ;;
    *)
      echo "ERROR: logged in as '${WHOAMI}', not as your tenant user." >&2
      echo "  Set GUID=<your guid> if you are debugging as cluster-admin." >&2
      exit 1 ;;
  esac
fi

# Discover Nexus
NEXUS_NS="lightwell-nexus-${GUID}"
NEXUS_HOST=$(oc get route nexus -n "${NEXUS_NS}" -o jsonpath='{.spec.host}' 2>/dev/null \
  || oc get route -n "${NEXUS_NS}" -o jsonpath='{.items[0].spec.host}' 2>/dev/null \
  || true)
if [ -z "${NEXUS_HOST}" ]; then
  echo "ERROR: no Nexus route found in namespace ${NEXUS_NS}." >&2
  exit 1
fi
NEXUS_PASS=$(oc get secret nexus-admin-secret -n "${NEXUS_NS}" -o jsonpath='{.data.password}' | base64 -d)
NEXUS_URL="https://${NEXUS_HOST}"

echo ""
echo "=== Supply Chain Attack Simulation ==="
echo ""
echo "  Artifact:  ${GROUP_ID}:${ARTIFACT_ID}:${VERSION}"
echo "  Nexus:     ${NEXUS_HOST}"
echo "  Repo:      ${NEXUS_REPO}"
echo "  Action:    ${ACTION}"
echo ""

ARTIFACT_PATH="${GROUP_PATH}/${ARTIFACT_ID}/${VERSION}/${ARTIFACT_ID}-${VERSION}.jar"

if [ "${ACTION}" = "publish" ]; then
  # Download the tampered JAR from the tenant GitLab rhlw-seed repo.
  # The JAR lives under supply-chain-attack/ (not the Lightwell remediation
  # directory org/) to keep it separate from legitimate remediations.
  APPS_DOMAIN=$(echo "${NEXUS_HOST}" | sed "s/^nexus-lightwell-nexus-${GUID}\.//")
  GITLAB_RAW_HOST="gitlab-gitlab.${APPS_DOMAIN}"
  GITLAB_GROUP="acme-${GUID}"
  SEED_JAR_PATH="supply-chain-attack/${GROUP_PATH}/${ARTIFACT_ID}/${VERSION}/${ARTIFACT_ID}-${VERSION}.jar"
  SEED_URL="https://${GITLAB_RAW_HOST}/${GITLAB_GROUP}/rhlw-seed/-/raw/main/${SEED_JAR_PATH}"

  TAMPERED_JAR=$(mktemp)
  echo "--- Downloading tampered JAR from rhlw-seed repo ---"
  echo "  URL: ${SEED_URL}"
  if ! curl -sSfk --max-time 120 -o "${TAMPERED_JAR}" "${SEED_URL}" || [ ! -s "${TAMPERED_JAR}" ]; then
    echo "ERROR: failed to download tampered JAR." >&2
    echo "  Expected: ${SEED_JAR_PATH} in ${GITLAB_GROUP}/rhlw-seed" >&2
    rm -f "${TAMPERED_JAR}"
    exit 1
  fi
  echo "  Downloaded ($(stat -c%s "${TAMPERED_JAR}") bytes)"

  echo "--- Uploading tampered JAR ---"
  echo "  Source: ${TAMPERED_JAR}"
  HTTP_CODE=$(curl -sSk -o /dev/null -w '%{http_code}' \
    -u "admin:${NEXUS_PASS}" \
    --upload-file "${TAMPERED_JAR}" \
    "${NEXUS_URL}/repository/${NEXUS_REPO}/${ARTIFACT_PATH}")

  if [ "${HTTP_CODE}" -ge 200 ] && [ "${HTTP_CODE}" -lt 300 ]; then
    echo "  Uploaded successfully (HTTP ${HTTP_CODE})"
  else
    echo "  ERROR: upload failed (HTTP ${HTTP_CODE})" >&2
    exit 1
  fi

  echo ""
  echo "Done. The next build of report-generator-app will use the tampered JAR."
  echo "The dependency signature check will report 'failed' for jackson-databind."
  echo ""
  echo "To trigger a build, push a commit to the report-generator-app repo in GitLab."
  echo "To undo this, run: $0 cleanup"

elif [ "${ACTION}" = "cleanup" ]; then
  echo "--- Removing tampered JAR from Nexus ---"
  HTTP_CODE=$(curl -sSk -o /dev/null -w '%{http_code}' \
    -u "admin:${NEXUS_PASS}" \
    -X DELETE \
    "${NEXUS_URL}/repository/${NEXUS_REPO}/${ARTIFACT_PATH}")

  if [ "${HTTP_CODE}" -ge 200 ] && [ "${HTTP_CODE}" -lt 300 ]; then
    echo "  Removed (HTTP ${HTTP_CODE})"
  elif [ "${HTTP_CODE}" = "404" ]; then
    echo "  Already absent (HTTP 404)"
  else
    echo "  WARNING: unexpected response (HTTP ${HTTP_CODE})" >&2
  fi

  echo ""
  echo "Done. The next build will download the clean JAR from Maven Central."

elif [ "${ACTION}" = "trigger-build" ]; then
  # Push a commit to report-generator-app via the GitLab Commits API.
  # GitLab uses the same username/password as OpenShift (HTTP Basic auth).
  APPS_DOMAIN=$(echo "${NEXUS_HOST}" | sed "s/^nexus-lightwell-nexus-${GUID}\.//")
  GITLAB_HOST="https://gitlab-gitlab.${APPS_DOMAIN}"
  GITLAB_GROUP="acme-${GUID}"
  USERNAME="user-${GUID}"

  # Password must be passed via GITLAB_PASS env var (same as OpenShift login).
  # In the showroom terminal: export GITLAB_PASS=<your password>
  if [ -z "${GITLAB_PASS:-}" ]; then
    echo "ERROR: GITLAB_PASS not set." >&2
    echo "  Export your OpenShift password first (same credentials):" >&2
    echo "    export GITLAB_PASS=<your password>" >&2
    exit 1
  fi

  # Obtain a GitLab OAuth token (password grant — same credentials as OpenShift)
  GITLAB_TOKEN=$(curl -sSk "${GITLAB_HOST}/oauth/token" \
    --form-string "grant_type=password" \
    --form-string "username=${USERNAME}" \
    --form-string "password=${GITLAB_PASS}" \
    2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get('access_token',''))" 2>/dev/null || true)
  if [ -z "${GITLAB_TOKEN}" ]; then
    echo "ERROR: could not obtain GitLab token for ${USERNAME}." >&2
    echo "  Check your password (same as OpenShift login)." >&2
    exit 1
  fi

  # Find the project ID
  PROJECT_ID=$(curl -sSk -H "Authorization: Bearer ${GITLAB_TOKEN}" \
    "${GITLAB_HOST}/api/v4/projects/${GITLAB_GROUP}%2Freport-generator-app" \
    2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get('id',''))" 2>/dev/null)
  if [ -z "${PROJECT_ID}" ]; then
    echo "ERROR: could not find report-generator-app project in ${GITLAB_GROUP}." >&2
    exit 1
  fi

  echo "--- Triggering build ---"
  echo "  GitLab project: ${GITLAB_GROUP}/report-generator-app (ID: ${PROJECT_ID})"

  # Push a commit that updates .build-trigger (creates it if missing)
  TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  HTTP_CODE=$(curl -sSk -o /tmp/trigger-response.txt -w '%{http_code}' \
    -H "Authorization: Bearer ${GITLAB_TOKEN}" -X POST \
    "${GITLAB_HOST}/api/v4/projects/${PROJECT_ID}/repository/commits" \
    -H "Content-Type: application/json" \
    -d "{
      \"branch\": \"main\",
      \"commit_message\": \"trigger: rebuild with current dependencies (${TIMESTAMP})\",
      \"actions\": [{
        \"action\": \"update\",
        \"file_path\": \".build-trigger\",
        \"content\": \"supply-chain-attack-demo ${TIMESTAMP}\"
      }]
    }")

  if [ "${HTTP_CODE}" = "400" ]; then
    # File doesn't exist yet — create it
    HTTP_CODE=$(curl -sSk -o /tmp/trigger-response.txt -w '%{http_code}' \
      -H "Authorization: Bearer ${GITLAB_TOKEN}" -X POST \
      "${GITLAB_HOST}/api/v4/projects/${PROJECT_ID}/repository/commits" \
      -H "Content-Type: application/json" \
      -d "{
        \"branch\": \"main\",
        \"commit_message\": \"trigger: rebuild with current dependencies (${TIMESTAMP})\",
        \"actions\": [{
          \"action\": \"create\",
          \"file_path\": \".build-trigger\",
          \"content\": \"supply-chain-attack-demo ${TIMESTAMP}\"
        }]
      }")
  fi

  if [ "${HTTP_CODE}" = "201" ]; then
    COMMIT_SHA=$(python3 -c "import json; print(json.load(open('/tmp/trigger-response.txt')).get('id','')[:12])" 2>/dev/null || true)
    echo "  Commit pushed: ${COMMIT_SHA}"
    echo ""
    echo "A build pipeline should start shortly. Watch it with:"
    echo "  oc get pipelineruns -n build-${GUID} --watch"
  else
    echo "  ERROR: commit failed (HTTP ${HTTP_CODE})" >&2
    cat /tmp/trigger-response.txt 2>/dev/null >&2
    exit 1
  fi
fi
