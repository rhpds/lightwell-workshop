# Remediation helper

Operator tools for the **Tekton** remediation path
([PIPELINE-FLOW.md](../PIPELINE-FLOW.md), [ADR-069](../ADR.md#adr-069--tekton-runs-are-the-remediation-control-plane)).

Formerly named `ao-trigger-helper`. Automation Orchestrator and AAP are **not**
part of this path.

| Script | Purpose |
|--------|---------|
| [`publish-remediation.sh`](publish-remediation.sh) | Upload a `.rhlw` GAV to Nexus (fires `lightwell-intake`) |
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
  rhlw-00003 \
  "org.json CVE-2022-45688 nesting depth"
```

(Public demo jar: `…/java/remediated/org/json/json/20220320.0.0.rhlw-00003/`.)
