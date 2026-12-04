# Remediation fixtures

## `org.json-json-20220320.0.0.rhlw-00003.jar`

Chuck / Lightwell nesting hard-stop build for the adapt-plan junction
([ADR-073](../../ADR.md#adr-073--wire-transfer-orgjson-adapt-plan-junction-fixture),
[ADR-087](../../ADR.md#adr-087--orgjson-junction-gav-must-be-the-hard-stop-jar)).

`publish-remediation.sh` uses this file (unless `REMEDIATED_JAR` or a matching
`~/.m2` artifact is set) and verifies `JSONML.class` contains
`Maximum nesting depth` before upload. Do **not** replace it with a
restamped upstream `json-20220320.jar`.
