# Remediation helper

Operator tools for the **Tekton** remediation path
([PIPELINE-FLOW.md](../PIPELINE-FLOW.md), [ADR-069](../ADR.md#adr-069--tekton-runs-are-the-remediation-control-plane)).

Formerly named `ao-trigger-helper`. Automation Orchestrator and AAP are **not**
part of this path.

| Script | Purpose |
|--------|---------|
| [`publish-remediation.sh`](publish-remediation.sh) | Upload a `.rhlw` GAV to Nexus (fires `lightwell-intake`) |
| [`reset-demo-repos.sh`](reset-demo-repos.sh) | Re-seed `acme-<guid>/*` from GitHub + policy |
| [`trigger-nexus-webhook.sh`](trigger-nexus-webhook.sh) | **Testing only** — synthetic CREATED when Nexus→webhook wiring is broken |

## Start a remediation

```bash
cd remediation-helper
./reset-demo-repos.sh <guid>
GUID=<guid> ./publish-remediation.sh <group:artifact:version> rhlw-XXXXX "<label>"
```

That upload is what fires Nexus → `lightwell-intake` (TPA blast radius →
RenovateJob → PaC). See [PIPELINE-FLOW.md](../PIPELINE-FLOW.md).
