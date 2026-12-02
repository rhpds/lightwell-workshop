# Pipeline flow — Tekton remediation control plane

How a Lightwell `.rhlw` publish becomes a running pod when
`sdlc.drive: tekton` (chart default). Three Tekton pipelines, three different
triggers. They share namespace `build-{guid}`.

Related: [HANDOFF.md](HANDOFF.md),
[ADR-069](ADR.md#adr-069--tekton-runs-are-the-remediation-control-plane),
[ADR-070](ADR.md#adr-070--build-pull-request-failure-adapt-plan-junction),
[`openspec/changes/build-failure-adapt-plan/`](openspec/changes/build-failure-adapt-plan/),
tenant chart [`automation/gitops/bootstrap-tenant/templates/intake/`](automation/gitops/bootstrap-tenant/templates/intake/).

**Automation Orchestrator is not on this path.** With Tekton drive, remediation
is Nexus → intake → Renovate → PaC → (optional adapt-plan) → merge → push → Argo.

---

## Intake is not an application

**Intake is a Tekton pipeline and task — not an application.**

| Name | Kind | Where |
|------|------|--------|
| `lightwell-intake` | `Pipeline` (+ EventListener, TriggerBinding, TriggerTemplate, Route) | `build-{guid}` |
| `intake` | Single task inside that pipeline | runs `lightwell_intake.py` |

The Acme **applications** remain: `benefits-mgmt-app`, `wire-transfer-svc`,
`report-generator-app`. Argo CD Applications such as `lightwell-tenant-{guid}`
or `acme-apps-{guid}` are GitOps wrappers — also not “intake”.

---

## End-to-end stages

```mermaid
flowchart TD
  A[Nexus component CREATED<br/>.rhlw-*] --> B[1. lightwell-intake]
  B --> C[Renovate opens MR]
  C --> D[2. build-pull-request]
  D -->|green| E[Person merges]
  D -->|not green| F[adapt-plan plan<br/>then /approve|/tweak]
  F --> G[Fix MR]
  G --> D
  E --> H[3. build-push-to-main]
  H --> I[Argo CD deploys<br/>acme-apps-guid]
```

| Pipeline | Trigger | Author of the change |
|----------|---------|----------------------|
| `lightwell-intake` | Nexus webhook → Route/EL `lightwell-intake-{guid}` | none (orchestration only) |
| `build-pull-request` | GitLab MR event (Pipelines as Code) | Renovate (+ adapt-plan plan → approve/tweak → fix MR; Dev Spaces on re-fail) |
| `build-push-to-main` | GitLab push to `main` (Pipelines as Code) | merge commit |

Path 1 (`report-generator-app`, `remediation_owner=renovate`): intake skips
RenovateJob; Module 2 still uses Renovate polling. Path 2 apps use
`remediation_owner=platform` (intake creates a RenovateJob). Legacy alias `ao`
is still accepted by intake.

---

## 1. `lightwell-intake`

**Defined in** the tenant chart (`templates/intake/intake.yaml`).  
**Params:** `group`, `artifact`, `version` (from the Nexus webhook body).  
**Tasks:** one task `intake` → `lightwell_intake.py`.

```mermaid
flowchart TD
  N[Nexus webhook<br/>group / artifact / version] --> EL[Route / EventListener<br/>lightwell-intake-guid]
  EL --> PR[PipelineRun lightwell-intake]
  PR --> S1[Accept only rhlw-* versions<br/>dedupe by guid + GAV]
  S1 --> S2[Open SNOW parent incident]
  S2 --> S3[Query TPA<br/>which app SBOMs contain the GAV]
  S3 --> S4[Fetch each hit's<br/>.lightwell/policy.json from GitLab]
  S4 -->   S5{remediation_owner?}
  S5 -->|platform| S6[Create RenovateJob]
  S5 -->|renovate| S7[Skip job / comment<br/>Module 2 path]
  S6 --> S8[Comment on SNOW parent<br/>child incidents as designed]
  S7 --> S8
```

No clone of an application repository happens in this pipeline.

| # | Step | Detail |
|---|------|--------|
| 1 | Gate + dedupe | Only `rhlw-*`; same guid/GAV does not start a second useful run |
| 2 | SNOW parent | ServiceNow mock parent incident |
| 3 | **TPA query** | Blast radius: apps whose SBOMs contain the Maven GAV |
| 4 | Policy | `.lightwell/policy.json` per hit from GitLab |
| 5 | Classify | `platform` → RenovateJob; `renovate` → skip |
| 6 | Audit | Comments / child incidents on SNOW |

---

## 2. `build-pull-request`

**Defined in** each Acme app’s Pipelines as Code config (`.tekton/` in the app
repo), not in the tenant chart.  
**Trigger:** merge request opened or updated.  
**GitLab UI:** external stage `Pipelines as Code CI / build-pull-request` —
this is the merge gate.

### Green path

```mermaid
flowchart TD
  MR[GitLab MR opened / updated] --> PaC[Pipelines as Code]
  PaC --> T1[fetch-source<br/>clone MR branch]
  T1 --> T2[run-tests<br/>mvn verify + CycloneDX SBOM]
  T2 --> T3[baseline-tests<br/>same tests on base pom.xml]
  T3 --> T4[report-validation<br/>fill MR validation table]
  T4 --> G{All measured<br/>rows Passed?}
  G -->|yes| OK[PipelineRun Succeeded<br/>Merge enabled]
  G -->|no| FJ[Failure junction<br/>see below]
```

| # | Task | What it does |
|---|------|----------------|
| 1 | `fetch-source` | Clone the MR branch |
| 2 | `run-tests` | `mvn verify` + CycloneDX SBOM against the bumped dependency |
| 3 | `baseline-tests` | Same tests against the base branch `pom.xml`; count differing outcomes |
| 4 | `report-validation` | Writes the MR validation table; fails the run unless every **measured** row Passed |

### Validation table (written by `report-validation`)

| Check | Measured? |
|-------|-----------|
| Acme Inc. Risk Class | No — `riskClass` from policy (classification only) |
| Binary signature verification | Yes |
| SBOM integrity | Yes |
| Unit tests | Yes |
| Integration tests | Yes |
| Dependency compatibility | Yes |
| Regression scan | Yes |
| License compliance | Yes |

### Failure junction — `adapt-plan` (ADR-070, ADR-072)

When measured validation is **not** green. `build-pull-request` still ends
**Failed** (merge stays blocked). First failure opens a **plan-only** issue.
Implementation waits for `/approve-plan` or `/tweak-plan` on that issue.
A second failure on an adapt fix branch opens Dev Spaces instead of re-planning.

```mermaid
flowchart TD
  RV[report-validation<br/>not green] --> BR{branch lightwell/adapt-*?}
  BR -->|no — first failure| B[Write failure bundle]
  B --> K[PipelineRun adapt-plan<br/>mode=plan]
  K --> F[build-pull-request Failed]
  K --> SB[Sandbox/adapt-*]
  SB --> I[GitLab issue<br/>Proposal + Tasks]
  I --> H{issue comment}
  H -->|/approve-plan| AP[PipelineRun mode=apply]
  H -->|/tweak-plan …| TW[PipelineRun mode=tweak]
  AP --> X[Implement + fix MR<br/>Closes #issue]
  TW --> X
  X -.->|PaC on fix branch| RV2[build-pull-request again]
  BR -->|yes — re-fail| DS[Create DevWorkspace<br/>in devspaces-guid]
  DS --> L[Comment factory URL<br/>on issue / MR]
```

E2E reporter: `qa-automation/test-adapt-plan-flow.sh <guid>` (plan mode).  
Spec: [`openspec/changes/build-failure-adapt-plan/`](openspec/changes/build-failure-adapt-plan/).

---

## 3. `build-push-to-main`

**Defined in** each Acme app’s PaC config.  
**Trigger:** push to the default branch after merge.

```mermaid
flowchart TD
  M[Push to main<br/>after merge] --> PaC[Pipelines as Code]
  PaC --> T1[maven-build]
  T1 --> T2[build-image<br/>push to registry]
  T2 --> CH[Tekton Chains signs<br/>PipelineRun]
  T2 --> T3[generate-upload-sbom<br/>CycloneDX → TPA]
  T3 --> T4[promote-to-deployment-repo<br/>commit image tag in acme-deployment]
  T4 --> ARGO[Argo CD reconciles<br/>acme-apps-guid]
  ARGO --> T5[wait-for-argo<br/>Synced + Healthy]
  T5 --> DONE[Rollout complete<br/>SNOW close-out]
```

| # | Task | What it does |
|---|------|----------------|
| 1 | `maven-build` | Compile against the remediated dependency |
| 2 | `build-image` | Build and push the image. **Tekton Chains** signs after the run |
| 3 | `generate-upload-sbom` | Upload CycloneDX SBOM to TPA |
| 4 | `promote-to-deployment-repo` | Commit the image tag in `acme-deployment` |
| 5 | `wait-for-argo` | Wait until `acme-apps-{guid}` is Synced and Healthy |

The pipeline does not deploy pods itself. Promote commits a file; Argo CD
reconciles; `wait-for-argo` is what tells the incident the rollout finished.

> **Note:** Some seeded app repos may embed a push graph without
> `wait-for-argo`. Prefer the task list above as the contract.

---

## Outcomes by stage

| Stage | Success looks like |
|-------|--------------------|
| `lightwell-intake` | PipelineRun Succeeded; SNOW parent open; **TPA** blast radius resolved; RenovateJob(s) for platform-owned (`remediation_owner=platform`) hits |
| Renovate | MR(s) with dependency bump (and policy/risk text on Path 2) |
| `build-pull-request` | Green: validation table filled; Merge enabled. Not green: async adapt-plan `mode=plan` (ADR-070); apply after `/approve-plan`/`/tweak-plan`; re-fail → Dev Spaces (ADR-072); Merge stays blocked |
| Person merges | A human merges the bump MR (and the fix MR when the failure junction ran) |
| `build-push-to-main` | Image in Nexus OCI; SBOM in TPA; promote commit on `acme-deployment`; Argo Healthy |
| Close-out | Child/parent SNOW resolved when rollout is healthy; failed wait leaves child open with a comment |

---

## Where to watch on cluster

| What | Where |
|------|--------|
| Intake runs | OpenShift → Pipelines → PipelineRuns → project `build-{guid}` → `lightwell-intake` / `lw-*` |
| Intake webhook | Route `lightwell-intake-{guid}` |
| TPA (blast radius) | Queried by `lightwell-intake` (`TPA_URL` / OIDC); which app SBOMs contain the GAV |
| MR / main CI | Same `build-{guid}` project; PaC PipelineRuns named from the app (`benefits-mgmt-app-*`, etc.) |
| OpenCode (long-lived) | `Sandbox/opencode` in `sdlc-{guid}`; UI Route `opencode-ui-sdlc-{guid}` |
| Adapt-plan (ADR-070) | PipelineRun `adapt-*` in `build-{guid}`; ephemeral `Sandbox/adapt-*` in `sdlc-{guid}` |
| Deploy | Argo CD Application `acme-apps-{guid}` |
| Incidents | ServiceNow mock Route `snow-mock-snow-{guid}` |

---

## Operator entry (Path 2)

Publish a remediated GAV so Nexus fires the intake webhook:

```bash
cd remediation-helper
./reset-demo-repos.sh <guid>
GUID=<guid> ./publish-remediation.sh <group:artifact:version> rhlw-XXXXX "<label>"
```

That upload is what fires Nexus → `lightwell-intake`. Do not use
`trigger-nexus-webhook.sh` for demos; it is testing-only when Nexus→webhook
wiring is broken.
