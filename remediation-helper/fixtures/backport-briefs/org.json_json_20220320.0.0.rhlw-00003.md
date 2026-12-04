# Backport brief — org.json:json:20220320.0.0.rhlw-00003

Library-level note for Lightwell rebuild of `org.json:json:20220320`
(CVE-2022-45688 / GHSA-pfh2-hfmq-phg5). Written once at publish time; every
affected app reuses this brief (call-site map / adapt-plan / ServiceNow).

## Coordinates

| Field | Value |
|-------|-------|
| Upstream | `org.json:json:20220320` |
| Remediated | `org.json:json:20220320.0.0.rhlw-00003` |
| CVE | CVE-2022-45688 |
| Advisory | GHSA-pfh2-hfmq-phg5 |
| Failure mode fixed | Stack overflow DoS via crafted XML/JSON |

## What changed

- New nesting limit: `DEFAULT_MAXIMUM_NESTING_DEPTH = 512`
- `JSONML.parse` (and related XML/JSONML entry points) track depth while parsing
- Pathological nesting no longer blows the stack; it fails closed at the limit

## Methods / surfaces to re-check

Primary sinks (apps that call these must be reviewed against the new limit):

- `org.json.JSONML.toJSONArray`
- `org.json.JSONML.toJSONObject`
- `org.json.XML.toJSONObject`

Public API surface is otherwise unchanged. Optional overloads may accept an
explicit nesting-depth config; callers that omit it get the default of 512.

## Inputs that parse differently

- Deeply nested XML/JSONML that previously parsed (or threw `StackOverflowError`)
  now fails when depth exceeds 512
- Realistic partner payloads well under the limit continue to parse

## New exception / limit

On overflow of the nesting budget the library raises:

```text
org.json.JSONException: Maximum nesting depth of 512 reached
```

instead of an unbounded `StackOverflowError`.

## App impact

Call sites that assumed unbounded nesting will break. Automated tests that
assert “600 levels of nesting still parse” are asserting **unsafe** behaviour
and must be flipped to expect rejection (or capped input) when pinning the
remediated GAV.

## How to use this brief

1. Map app call sites against the methods above
2. Confirm inputs cannot exceed depth 512 (or catch `JSONException` at the boundary)
3. Update integration tests that encoded the old “must still parse” contract
