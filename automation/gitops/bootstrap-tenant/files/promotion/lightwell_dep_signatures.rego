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
