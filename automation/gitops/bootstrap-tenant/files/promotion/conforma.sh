#!/usr/bin/env bash
# Conforma gate on PROD (Task hydrate-deployment, step conforma): for each PROD proposal the
# hydration just committed (/work/proposals.json), `ec validate image` checks the image PROD would
# run: signed by Tekton Chains through the cluster's Trusted Artifact Signer (keyless), with its
# attestation. The verdict is a CommitStatus with key conforma on the proposal's commit:
# GitOps Promoter keeps PROD's promotion waiting until it is success.
# Each verdict links to this run (its url), and, for EagleEye (annotation eagleeye.io/links), to the
# build that made the image (the push PipelineRun of the commit the image is tagged with) and to the
# policy applied (ConfigMap conforma-policy-<hash>).
# Environment: NAMESPACE, CONSOLE_URL, RUN_URL, POLICY, POLICY_URL, CHAINS_IDENTITY,
# PIPELINE_IDENTITY, CERT_ISSUER, RHTAS_NAMESPACE.
set -euo pipefail
cd /work
target=$(jq -r .target proposals.json)
if [ "$target" != next ]; then
  echo "target $target: no proposal to check"
  exit 0
fi
proposals=$(jq -c '.proposals[] | select(.env == "prod")' proposals.json)
[ -n "$proposals" ] || { echo "no PROD proposal"; exit 0; }

rhtas="$RHTAS_NAMESPACE.svc"
curl -sfS "http://cli-server.$rhtas:8080/clients/linux/ec-amd64.gz" | gunzip > /work/ec
chmod +x /work/ec
export HOME=/work
curl -sfS "http://tuf.$rhtas/root.json" -o /work/tuf-root.json
/work/ec sigstore initialize --mirror "http://tuf.$rhtas" --root /work/tuf-root.json >/dev/null
printf '%s' "$POLICY" > /work/policy.yaml

cat > /work/required-tasks.json <<'RTEOF'
[{"effective_on":"2024-01-01T00:00:00Z","tasks":["verify-dependency-signatures","attest-dependency-report","run-tests"]}]
RTEOF

mkdir -p /work/custom-policy/release/lightwell_dep_signatures
cat > /work/custom-policy/release/lightwell_dep_signatures/lightwell_dep_signatures.rego <<'REGOEOF'
package lightwell_dep_signatures

import rego.v1

_predicate_type := "https://lightwell.redhat.com/dependency-signatures/v1"

_attestations := [att |
	some att in input.attestations
	att.statement.predicateType == _predicate_type
]

# METADATA
# title: Dependency signature attestation found
# description: >-
#   Confirm a dependency signature attestation with predicate type
#   https://lightwell.redhat.com/dependency-signatures/v1 is attached
#   to the image.
# custom:
#   short_name: attestation_found
#   failure_msg: No dependency signature attestation found on the image
#   solution: >-
#     Ensure the build pipeline includes the verify-dependency-signatures
#     and attest-dependency-report tasks, and that the attestation is
#     signed and attached to the image.
deny contains result if {
	count(_attestations) == 0
	result := {
		"code": "lightwell_dep_signatures.attestation_found",
		"msg": "No dependency signature attestation found on the image",
	}
}

# METADATA
# title: No failed dependency signatures
# description: >-
#   Confirm no dependency in the attestation has status "failed",
#   which indicates a tampered or corrupt artifact.
# custom:
#   short_name: no_failed_signatures
#   failure_msg: "Dependency %s has failed signature verification (type: %s, signature: %s)"
#   solution: >-
#     Investigate the failed dependency. A failed status means the
#     cryptographic signature did not match the artifact, which may
#     indicate tampering or a supply chain attack. Remove or replace
#     the dependency.
deny contains result if {
	some att in _attestations
	some dep in att.statement.predicate.dependencies
	dep.status == "failed"
	result := {
		"code": "lightwell_dep_signatures.no_failed_signatures",
		"msg": sprintf("Dependency %s has failed signature verification (type: %s, signature: %s)", [dep.gav, dep.type, dep.signature]),
	}
}

# METADATA
# title: Missing dependency signatures
# description: >-
#   Warn when a dependency has no signature at all. This does not block
#   promotion but highlights gaps in signature coverage.
# custom:
#   short_name: missing_signatures
#   failure_msg: "Dependency %s has no signature (type: %s)"
#   solution: >-
#     The dependency was not signed by its publisher. Consider using a
#     signed version or adding the dependency to a known-unsigned allowlist.
warn contains result if {
	some att in _attestations
	some dep in att.statement.predicate.dependencies
	dep.status == "missing"
	result := {
		"code": "lightwell_dep_signatures.missing_signatures",
		"msg": sprintf("Dependency %s has no signature (type: %s)", [dep.gav, dep.type]),
	}
}
REGOEOF

# the push build of the commit an image is tagged with, in the console (empty when not found)
build_url() {
  local tag=${1##*:} run
  run=$(oc get pipelineruns -n "$NAMESPACE" -o name \
    -l "pipelinesascode.tekton.dev/sha=$tag,pipelinesascode.tekton.dev/event-type=push" 2>/dev/null | head -1)
  [ -n "$run" ] && echo "$CONSOLE_URL/k8s/ns/$NAMESPACE/tekton.dev~v1~PipelineRun/${run#*/}"
  return 0
}

# status <app> <sha> <phase> <description> [build url]
status() {
  local links="Policy: $POLICY_URL"
  [ -n "${5:-}" ] && links="Build: $5; $links"
  oc apply -f - >/dev/null <<EOF
apiVersion: promoter.argoproj.io/v1alpha1
kind: CommitStatus
metadata:
  name: $1-prod-conforma
  namespace: $NAMESPACE
  labels:
    promoter.argoproj.io/commit-status: conforma
    lightwell/app: $1
  annotations:
    eagleeye.io/links: "$links"
spec:
  gitRepositoryRef: {name: acme-deployment}
  name: conforma
  sha: $2
  phase: $3
  description: "$4"
  url: $RUN_URL
EOF
}

failed=0
while read -r p; do
  app=$(jq -r .app <<<"$p"); sha=$(jq -r .sha <<<"$p"); image=$(jq -r .image <<<"$p")
  build=$(build_url "$image")
  status "$app" "$sha" pending "Conforma: checking $app's image" "$build"
  echo "== $app: $image"
  # ec prints "Component: Unnamed" because we validate a single image, not a
  # Konflux application snapshot (--images/--snapshot) where each component has
  # a name. Suppress it since it adds no information in our per-image loop.
  if /work/ec validate image --image "$image" --policy /work/policy.yaml \
      --extra-rule-data "required-tasks=/work/required-tasks.json" \
      --certificate-identity-regexp "^(${CHAINS_IDENTITY}|${PIPELINE_IDENTITY})$" \
      --certificate-oidc-issuer "$CERT_ISSUER" \
      --rekor-url "http://rekor-server.$rhtas" \
      --show-successes --output text 2>&1 | grep -v "^Component: Unnamed"; test "${PIPESTATUS[0]}" -eq 0; then
    status "$app" "$sha" success "Conforma: signed by Tekton Chains, attestation verified" "$build"
  else
    status "$app" "$sha" failure "Conforma: $app's image fails the policy (see the run)" "$build"
    failed=1
  fi
done <<<"$proposals"
# a failed check holds PROD (its CommitStatus); the run itself still succeeds, QA goes on
[ "$failed" = 0 ] || echo "PROD held for at least one app"
