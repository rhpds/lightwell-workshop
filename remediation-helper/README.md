# Remediation helper

Operator tools for the **Tekton** remediation path
([PIPELINE-FLOW.md](../PIPELINE-FLOW.md), [ADR-069](../ADR.md#adr-069--tekton-runs-are-the-remediation-control-plane)).

Formerly named `ao-trigger-helper`. Automation Orchestrator and AAP are **not**
part of this path.

| Script | Purpose |
|--------|---------|
| [`publish-remediation.sh`](publish-remediation.sh) | Upload a `.rhlw` GAV to Nexus (fires `lightwell-intake`) and publish enriched OSV to TPA |
| [`build-osv-advisory.py`](build-osv-advisory.py) | GHSA/OSV enrichment + curated sinks used by `publish-remediation.sh` (embedded copy for `curl\|bash`) |
| [`reset-demo-repos.sh`](reset-demo-repos.sh) | Full demo reset: re-seed GitLab apps, clear RenovateJobs, wipe Tekton runs, restore Snow seed tickets |
| [`trigger-nexus-webhook.sh`](trigger-nexus-webhook.sh) | **Testing only** — synthetic CREATED when Nexus→webhook wiring is broken |

## Start a remediation

```bash
cd remediation-helper
./reset-demo-repos.sh <guid>   # repos + RenovateJobs + Tekton runs + Snow
GUID=<guid> ./publish-remediation.sh <group:artifact:version> rhlw-XXXXX "<label>"
```

`reset-demo-repos.sh` force-pushes GitHub `v2-main` into each app’s GitLab
`main`, then clears `build-<guid>` PipelineRuns/TaskRuns (after a short wait
for PaC webhooks), deletes RenovateJobs in `user-<guid>-renovate`, and resets
Snow mock state so only seed incidents remain.

That upload is what fires Nexus → `lightwell-intake` (TPA blast radius →
RenovateJob → PaC). See [PIPELINE-FLOW.md](../PIPELINE-FLOW.md).

Adapt-plan junction fixture ([ADR-073](../ADR.md#adr-073--wire-transfer-orgjson-adapt-plan-junction-fixture)) — publishes the org.json nesting hard-stop that turns `SwiftMessageParserIT` red on `wire-transfer-svc`:

```bash
GUID=<guid> ./publish-remediation.sh \
  org.json:json:20220320 \
  0.0.rhlw-00003 \
  "org.json CVE-2022-45688 nesting depth" \
  CVE-2022-45688
```

Use suffix `0.0.rhlw-00003` (not `rhlw-00003`) so the GAV is
`20220320.0.0.rhlw-00003`. That GAV **must** use the nesting hard-stop
binary ([ADR-087](../ADR.md#adr-087--orgjson-junction-gav-must-be-the-hard-stop-jar)):
the script loads `fixtures/org.json-json-20220320.0.0.rhlw-00003.jar`
(or `REMEDIATED_JAR` / `~/.m2`) and refuses to restamp upstream — a
restamp leaves `SwiftMessageParserIT` green. Pass `CVE-2022-45688`
explicitly: TPA `q=json` matches jackson CVEs.

OSV advisories are enriched from `api.osv.dev` (real CVSS, GHSA aliases,
references) and, for `org.json:json`, include curated
`affected_methods` / `affected_classes` (`JSONML.toJSONArray`, …) so adapt-plan
rgctl triage can resolve sinks. Re-publish the same GAV to refresh an existing
`RHLW-*` advisory after a script upgrade ([ADR-085](../ADR.md#adr-085--publish-remediation-osv-enrichment--demo-sinks)).
