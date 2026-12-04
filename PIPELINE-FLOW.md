# Pipeline flow — Tekton remediation control plane

How a Lightwell `.rhlw` publish becomes a running pod when
`sdlc.drive: tekton` (chart default). Three Tekton pipelines, three different
triggers. They share namespace `build-{guid}`.

Related: [HANDOFF.md](HANDOFF.md),
[ADR-069](ADR.md#adr-069--tekton-runs-are-the-remediation-control-plane),
[ADR-070](ADR.md#adr-070--build-pull-request-failure-adapt-plan-junction),
[ADR-072](ADR.md#adr-072--dev-spaces-on-adapt-plan-re-failure),
[ADR-073](ADR.md#adr-073--wire-transfer-orgjson-adapt-plan-junction-fixture),
[`openspec/changes/build-failure-adapt-plan/`](openspec/changes/build-failure-adapt-plan/),
tenant chart [`automation/gitops/bootstrap-tenant/`](automation/gitops/bootstrap-tenant/).

**Automation Orchestrator is not on this path.** With Tekton drive, remediation
is Nexus → intake → Renovate → PaC → (optional adapt-plan gate) → merge → push → Argo.

Lab walkthrough after a Nexus publish:
[Student path after Nexus remediation trigger](#student-path-after-nexus-remediation-trigger).

## Contents

1. [Intake is not an application](#intake-is-not-an-application)
2. [End-to-end stages](#end-to-end-stages)
3. [`lightwell-intake`](#1-lightwell-intake)
4. [`build-pull-request`](#2-build-pull-request)
   - [Green path](#green-path)
   - [Validation table](#validation-table-written-by-report-validation)
   - [Failure junction — adapt-plan](#failure-junction--adapt-plan-adr-070-adr-072-adr-073)
5. [`build-push-to-main`](#3-build-push-to-main)
6. [Outcomes by stage](#outcomes-by-stage)
7. [Where to watch on cluster](#where-to-watch-on-cluster)
8. [Operator entry (Path 2)](#operator-entry-path-2)
9. [Student path after Nexus remediation trigger](#student-path-after-nexus-remediation-trigger)
10. [Useful commands](#useful-commands)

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
  D -->|not green<br/>first failure| F[adapt-plan mode=plan<br/>issue + MR link comment]
  F --> Hgate{issue comment only}
  Hgate -->|/approve-plan<br/>or /tweak-plan| G[adapt-plan apply/tweak<br/>push onto Renovate MR]
  G --> D
  D -->|not green<br/>after adapt applied| DS[Dev Spaces workspace<br/>+ comment link]
  E --> H[3. build-push-to-main]
  H --> I[Argo CD deploys<br/>acme-apps-guid]
```

| Pipeline | Trigger | Author of the change |
|----------|---------|----------------------|
| `lightwell-intake` | Nexus webhook → Route/EL `lightwell-intake-{guid}` | none (orchestration only) |
| `build-pull-request` | GitLab MR event (Pipelines as Code) | Renovate; adapt-plan pushes onto that MR after approve/tweak |
| `adapt-plan` | Fire-and-forget from `report-validation`, or issue Note Hook | OpenCode agent (apply/tweak only) |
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

### Failure junction — `adapt-plan` (ADR-070, ADR-072, ADR-073)

**Fixture (ADR-073):** `wire-transfer-svc` + `org.json:json:20220320` →
Lightwell `20220320.0.0.rhlw-00003` (CVE-2022-45688 nesting hard-stop).
`SwiftMessageParserIT` pathological depth fails after the Renovate bump;
adapt-plan then changes `src/main` / `src/test` only.

When measured validation is **not** green, `build-pull-request` still ends
**Failed** (merge stays blocked). What happens next depends on the branch.

| Case | Detection | Action |
|------|-----------|--------|
| First failure | No `lightwell-adapt-applied` issue for this MR (and not legacy `lightwell/adapt-*`) | Async `adapt-plan` with `mode=plan` → GitLab issue + MR comment (approve on issue **or** fix in Dev Spaces) |
| Human gate | (same issue) | Comment `/approve-plan` or `/tweak-plan …` **on the issue only** → `mode=apply` / `mode=tweak` |
| Re-failure | Legacy `lightwell/adapt-*` **or** Renovate MR with linked `lightwell-adapt-applied` issue | Create DevWorkspace + comment factory URL; **no** new plan run |

```mermaid
flowchart TD
  RV[report-validation<br/>not green] --> BR{adapt already applied?}
  BR -->|no — first failure| B[Write failure bundle]
  B --> K[PipelineRun adapt-plan<br/>mode=plan]
  K --> F[build-pull-request Failed<br/>Merge blocked]
  K --> SB[Sandbox/adapt-* in sdlc-guid]
  SB --> I[Deterministic issue-create<br/>Proposal + Tasks + marker<br/>label lightwell-adapt-plan]
  I --> MRLINK[mr-note: approve on issue<br/>or fix in Dev Spaces]
  I --> NOTE[issue-note: how to<br/>/approve-plan or /tweak-plan]
  NOTE --> H{GitLab issue<br/>Note Hook}
  H -->|/approve-plan| AP[EL → PipelineRun<br/>mode=apply]
  H -->|/tweak-plan …| TW[EL → PipelineRun<br/>mode=tweak]
  AP --> AG[OpenCode adapt-plan agent]
  TW --> AG
  AG --> X[Implement src/main, src/test,<br/>REMEDIATION.md — never pom.xml]
  X --> V{mvn verify<br/>green?}
  V -->|yes| FIX[Push onto Renovate MR<br/>label lightwell-adapt-applied]
  V -->|no after rounds| FIND[issue-note + mr-note findings]
  FIX -.->|PaC on same MR| RV2[build-pull-request again]
  BR -->|yes — re-fail| DS[DevWorkspace in<br/>devspaces-guid]
  DS --> L[Comment Dev Spaces<br/>factory URL on issue / MR]
```

#### Modes (`Pipeline/adapt-plan` params)

| `mode` | How it starts | What runs |
|--------|---------------|-----------|
| `plan` | `report-validation` kickoff | Runner clones MR head, fetches TPA OSV (best-effort), runs rgctl deep-look, creates remIQ issue, comments link on Renovate MR. Stops (no code changes). |
| `apply` | Issue comment `/approve-plan` → EventListener `adapt-plan-issue-note` | Ephemeral Sandbox + OpenCode agent implements the plan, pushes onto the Renovate MR |
| `tweak` | Issue comment `/tweak-plan …` → same EL | Agent revises Proposal/Tasks from the comment, then implements on that same MR |

Params: `bundle-json`, `run-id`, `mode` (default `plan`), `issue-iid`, `comment-body`.

#### Chart / cluster pieces

| Piece | Where |
|-------|--------|
| Pipeline + RBAC | `bootstrap-tenant` → `templates/build/adapt-plan-pipeline.yaml` |
| Issue Note Hook EL + Route | `templates/build/adapt-plan-issue-listener.yaml` → `adapt-plan-note-{guid}.{domain}` |
| Tenant Dev Spaces ns + RBAC + LLM sync | `templates/build/adapt-plan-devspaces.yaml` → `devspaces-{guid}` |
| GitLab OAuth for Dev Spaces | `templates/build/devspaces-gitlab-oauth-job.yaml` → `openshift-devspaces/gitlab-oauth-{guid}` |
| Note webhooks on seed apps | `templates/gitlab/job-create.yaml` (`note_events`) |
| Dev Spaces operator + CheCluster | `automation/gitops/cluster/devspaces` (infra Application) |
| Pre-warmed Dev Spaces (ADR-077) | `DevWorkspace/acme-labs` (3 apps on main); MR links `?existing=acme-labs` + checkout snippet |
| Runner / agent | `lw-sdlc-opencode` — `scripts/adapt-plan-autonomous.sh`, agent `adapt-plan` |

E2E reporter: `qa-automation/test-adapt-plan-flow.sh <guid>` (defaults to `mode=plan`).  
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
| `build-pull-request` | Always: factory URL in description + `devspaces/open` status (ADR-077). Green: validation table filled; Merge enabled. Not green on a bump MR: async `mode=plan` issue + MR link (ADR-070 / ADR-082). Not green after adapt applied: eager DevWorkspace (ADR-072). Merge stays blocked |
| Human gate | `/approve-plan` or `/tweak-plan …` on the plan issue only → apply/tweak → push onto Renovate MR |
| Person merges | A human merges the (one) Renovate MR once green |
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
| Adapt-plan plan/apply | PipelineRun `adapt-*` in `build-{guid}`; ephemeral `Sandbox/adapt-*` in `sdlc-{guid}` |
| Adapt-plan comment gate | Route `adapt-plan-note-{guid}`; EventListener `adapt-plan-issue-note`; GitLab issue notes |
| Dev Spaces (ADR-072) | CheCluster in `openshift-devspaces`; tenant workspaces in `devspaces-{guid}`; factory host `devspaces.{domain}` |
| Deploy | Argo CD Application `acme-apps-{guid}` |
| Incidents | ServiceNow mock Route `snow-mock-snow-{guid}` |

---

## Operator entry (Path 2)

Reset the tenant, then publish a remediated GAV so Nexus fires
`lightwell-intake`. Full command reference and examples:
[Useful commands](#useful-commands).

```bash
cd remediation-helper
./reset-demo-repos.sh <guid>
GUID=<guid> ./publish-remediation.sh <group:artifact:version> rhlw-XXXXX "<label>"
```

Prefer the **real** Lightwell jar for the ADR-073 junction
(`20220320.0.0.rhlw-00003` from the public demo repo) in `lightwell-remediated`
so the pathological-depth IT fails. A restamped upstream jar will not exercise
the nesting hard-stop.

---

## Student path after Nexus remediation trigger

What a student does **after** a `.rhlw` artifact lands in Nexus and intake has
started. Platform step (0) is automatic; student steps start at (1). Each row
lists the action and where to look.

Fixture for the red path: [ADR-073](ADR.md#adr-073--wire-transfer-orgjson-adapt-plan-junction-fixture)
(`wire-transfer-svc` + `org.json` nesting hard-stop).

| # | Student action | Where |
|---|---------------|--------|
| **0** | *(Platform — no student action)* Nexus publish → `lightwell-intake` Succeeded → SNOW parent/child → RenovateJob | — |
| **1** | Confirm intake Succeeded; open SNOW parent and the `wire-transfer-svc` child | OpenShift Pipelines → `build-{guid}`; Snow mock |
| **2** | Wait for the Renovate MR (pom bump only; can take a few minutes on the `*/5` schedule) | GitLab → `acme-{guid}/wire-transfer-svc` |
| **3** | Open that MR; watch `build-pull-request` go **red** (validation table: failed ITs / nesting 512). Do **not** merge | GitLab MR + Pipelines `build-{guid}` |
| **4** | From the red Renovate MR, follow the remIQ comment to the adapt-plan issue (Proposal + Tasks, label `lightwell-adapt-plan`) | GitLab MR → Issues |
| **5** | On the **issue** (not the MR), comment **`/approve-plan`** (or `/tweak-plan …`) | GitLab issue note |
| **6** | Wait for adapt commits on the **same Renovate MR** (`src/main` / `src/test` only) and its PaC re-run | GitLab MR + Pipelines |
| **7** | Check evidence: green validation table — or, if that MR fails again after adapt, open the Dev Spaces factory link on the issue/MR | GitLab MR / Dev Spaces |
| **8** | Merge the **one Renovate MR** (dependency bump + adaptations) | GitLab |
| **9** | Watch `build-push-to-main` Succeeded → Argo `acme-apps-{guid}` Healthy → SNOW child/parent resolve | Pipelines + Argo CD + Snow |

Green bumps (e.g. benefits) skip steps **4–7**: red never happens → merge after green PaC → same step **9**.

### Where the student looks

| Step | UI |
|------|-----|
| Intake / PaC / adapt-plan runs | OpenShift → Pipelines → project `build-{guid}` |
| Incidents | Snow mock → `snow-mock-snow-{guid}` |
| MRs and plan issue | GitLab → `acme-{guid}/wire-transfer-svc` |
| Adapt apply/tweak Sandbox | `Sandbox/adapt-*` in `sdlc-{guid}` (ephemeral) |
| Re-fail IDE | Dev Spaces factory URL commented on the issue / MR |
| Deploy | Argo CD → `acme-apps-{guid}` |

---

## Useful commands

Scripts live in [`remediation-helper/`](remediation-helper/). Run them from that
directory with a kube context that can reach the tenant namespaces. Set
`GUID` (or pass `<guid>`) to the tenant id (e.g. `2tj57`).

### `reset-demo-repos.sh` — full demo reset

Re-seeds `acme-<guid>/{wire-transfer-svc,benefits-mgmt-app,report-generator-app}`
from GitHub `v2-main` (injects `.lightwell/policy.json`), closes open MRs,
prunes remediation branches, deletes RenovateJobs in `user-<guid>-renovate`,
wipes PipelineRuns/TaskRuns in `build-<guid>` (after a short wait for PaC
webhooks from the force-push), and resets Snow mock to seed fixtures (no
leftover Lightwell incidents).

```bash
cd remediation-helper

# All three Acme apps + Tekton runs + Snow
./reset-demo-repos.sh 2tj57

# One app only
./reset-demo-repos.sh 2tj57 --app benefits-mgmt-app

# Print actions without mutating
./reset-demo-repos.sh 2tj57 --dry-run
```

### `publish-remediation.sh` — kick off a remediation

Uploads a Lightwell `.rhlw` GAV into the tenant Nexus `lightwell-remediated`
repo (and publishes OSV advisories to TPA). A Nexus `component CREATED`
webhook should start `lightwell-intake`. Requires `oc` login; pass
`GUID=<guid>` when running as cluster-admin.

```bash
cd remediation-helper

# Green path — benefits-mgmt-app (commons-text on pom, auto_approve)
GUID=2tj57 ./publish-remediation.sh \
  org.apache.commons:commons-text:1.9 \
  rhlw-00001 \
  "Apache Commons Text"

# Red path / adapt-plan junction — wire-transfer-svc (ADR-073)
# Suffix must be 0.0.rhlw-00003 (hard-stop GAV). Pass CVE explicitly —
# TPA q=json matches jackson. Prefer the public hard-stop jar in Nexus.
GUID=2tj57 ./publish-remediation.sh \
  org.json:json:20220320 \
  0.0.rhlw-00003 \
  "org.json CVE-2022-45688 nesting depth" \
  CVE-2022-45688

# Same junction via alias (operator or Showroom after oc login):
GUID=2tj57 ./publish-remediation.sh adapt-plan
```

**Showroom student one-liner** (script + hard-stop jar are Antora
attachments; after Module 2 `oc login`):

```bash
curl -sSL https://showroom-<user>-showroom.<domain>/modules/_attachments/publish-remediation.sh \
  | bash -s -- adapt-plan
```

The piped script discovers `user-<guid>-showroom`’s Route and downloads
`org.json-json-20220320.0.0.rhlw-00003.jar` from `_attachments/` (never
restamps upstream).

Typical operator sequence:

```bash
cd remediation-helper
./reset-demo-repos.sh 2tj57
GUID=2tj57 ./publish-remediation.sh \
  org.apache.commons:commons-text:1.9 \
  rhlw-00001 \
  "Apache Commons Text"
```

Do **not** use `trigger-nexus-webhook.sh` for demos; it is testing-only when
Nexus→intake webhook wiring is broken.
