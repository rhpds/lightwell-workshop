# Design

## Context (live evidence, 2026-12-04)

| # | Symptom | Evidence |
|---|---|---|
| 1 | Benefits remediation “triggered” but no MR/PaC | On `8qwsl`, Nexus `lightwell-remediated` has **no** `commons-text` / `flyway-core`. Only RenovateJob is `lw-wire-transfer-svc`. Benefits `pom` still on `commons-text:1.9`. Historical `2tj57` benefits MRs (!1–!5) prove the path once worked when Nexus+intake+Renovate lined up. |
| 2 | SNOW never updates/closes | Intake still creates parent/child (`INC0023249`/`INC0023250` on `8qwsl`) then stops. Tickets remain `New`. `cicd-eda-bridge` ConfigMaps exist but target retired AO/EDA lifecycle; no Tekton consumer comments or PATCHes Resolved. |
| 3 | No Adaptation Complete after approve | `8qwsl` `/approve-plan` → `adapt-apply-4k2h8` **Succeeded**, commit `adapt: fix test expectations…` on Renovate branch, PaC green, MR merged — issue notes stop at “remIQ apply started”. Contrast `2tj57` #14 [note 195](https://gitlab-gitlab.apps.cluster-v8nml.dyn.redhatworkshops.io/acme-2tj57/wire-transfer-svc/-/issues/14#note_195) where the agent posted completion. ADR-079 left completion to the agent; idle-exit (ADR-088) can skip it. |
| 4 | Issue not closed on merge | `acme-8qwsl/wire-transfer-svc` MR !1 **merged**, plan issue #1 still **opened**. No merge→close listener. |

Related landmine (already patched live on some tenants): PaC `Repository` missing `build-namespace` left `{{ build-namespace }}` unsubstituted and blocked adapt-plan auto-kickoff. Chart template already includes the param; live objects can drift until Argo resync.

## Goals / Non-Goals

**Goals**

- Green path (benefits auto_approve): publish → intake → Renovate MR → green PaC → merge → deploy → SNOW Resolved, with clear failure if a hop is skipped.
- Adapt path: after `/approve-plan`, students always see a completion note; after MR merge, the plan issue closes.
- SNOW lifecycle works with Tekton-only control plane (no AO).

**Non-Goals**

- Bringing AO/AAP back.
- Auto-merging `needs_approval` wire-transfer MRs.
- Changing junction hard-stop jar / deep-look semantics.

## Decisions

### D1 — Benefits kickoff is a checklist pipeline, not “hope Renovate runs”

Root cause class: **upstream hop missing** (no Nexus GAV and/or empty TPA blast for benefits) rather than PaC ignoring an MR.

1. `publish-remediation.sh` / trigger helpers for the auto_approve GAV MUST verify Nexus `200` for the jar **and** that TPA returns `benefits-mgmt-app` in blast radius (or seed SBOM first — same class of fix used for wire-transfer on `8qwsl`).
2. Intake MUST log `RenovateJob …/lw-benefits-mgmt-app` (or fail if platform hit expected but job list empty).
3. QA: after trigger, assert open GitLab MR on `benefits-mgmt-app` within Renovate schedule bound, then PaC `build-pull-request` appears.
4. Ensure Argo-applied `Repository` CRs include `build-namespace` (chart already does; add drift check or one-shot reconcile Job if tenants stay stale).

### D2 — SNOW lifecycle moves next to the signals we already have

Intake owns **create**. Lifecycle owns **comment + resolve**:

| Signal | Source today | SNOW action |
|---|---|---|
| MR merged | GitLab webhook or PaC `push` / bridge | child: merged comment; parent rollup |
| `build-push-to-main` terminal | Tekton / bridge | child: build_succeeded/failed |
| Argo `acme-apps-{guid}` Healthy | bridge (keep poller, retarget) | child: deploy Healthy; parent → **Resolved** |

Implementation preference (in order):

1. **Extend `cicd-eda-bridge` → `lifecycle-bridge`**: stop POSTing EDA; call snow-mock + optional GitLab directly (same poll loop, less new machinery).
2. Or small Tekton `Pipeline`s triggered by EventListeners (MR merge hook, pipelinerun, Argo via bridge).

Persist INC mapping: annotate RenovateJob / write a ConfigMap `lightwell-snow-map` at intake (`gav → parent`, `app → child`) so lifecycle does not scrape SNOW by title alone.

### D3 — Completion note is runner-owned

In `adapt-plan-autonomous.sh` after successful push verify for `MODE=apply|tweak`:

1. Collect short summary (changed files from `git diff`, commit SHAs, MR URL).
2. `issue-note` Adaptation Complete (stable heading so demos/tests can grep).
3. `mr-note` one-liner pointing at the issue note.
4. Agent-authored prose remains optional extras; **absence of agent note must not omit the runner note**.

### D4 — Close plan issue when Renovate MR merges

1. On GitLab `Merge Request Hook` `action=merge` (already needed for SNOW), look up open issues labeled `lightwell-adapt-plan` whose description/marker contains `lightwell-adapt:<project>:<mr_iid>:`.
2. Close with note: `Renovate MR !<iid> merged; adapt-plan complete.`
3. Idempotent if already closed.
4. Fallback: `build-push-to-main` Succeeded for that project can close if merge hook missed.

## Flow (target)

```
Nexus publish (benefits GAV)
  → lightwell-intake (SNOW parent/child + RenovateJob + snow-map)
  → Renovate MR (!N)
  → build-pull-request (green)
  → merge (auto or human)
  → lifecycle: SNOW child merged → build → deploy Healthy → parent Resolved
  → (adapt path only) plan issue closed on merge

wire-transfer red path (unchanged junction):
  … → adapt-plan MODE=plan → /approve-plan → MODE=apply
  → runner posts Adaptation Complete
  → green PaC → merge → plan issue close + SNOW lifecycle
```

## Risks / trade-offs

- Retargeting the bridge drops the last EDA dependency for lifecycle — update ADRs that still describe AO Merged/Deploy canvases as current.
- Title-based SNOW lookup is fragile; prefer intake-written map.
- Runner completion notes will be shorter than last night’s LLM essay; that is acceptable if the heading and “pushed to Renovate MR” facts are present.
