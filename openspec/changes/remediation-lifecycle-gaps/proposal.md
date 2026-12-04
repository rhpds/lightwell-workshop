# Proposal: Remediation lifecycle gaps (benefits MR, SNOW, apply complete, issue close)

## Why

Four demo-breaking gaps showed up on live tenants (`8qwsl`, `2tj57`) after the
AO → Tekton cutover and the adapt-plan junction work:

1. **Benefits (auto_approve) remediation does not open an MR / PaC run.**
2. **SNOW parent/child tickets stay `New` forever** — never commented or Resolved.
3. **`/approve-plan` apply can succeed without the “Adaptation Complete” issue note**
   (regression vs [issue #14 note 195](https://gitlab-gitlab.apps.cluster-v8nml.dyn.redhatworkshops.io/acme-2tj57/wire-transfer-svc/-/issues/14#note_195)).
4. **Plan issues stay open after the Renovate MR merges** (e.g. `acme-8qwsl`
   wire-transfer issue #1 still open while MR !1 is merged).

These are not Showroom content bugs. They are control-plane / runner gaps that
leave Module 3’s green path and adapt-plan happy path incomplete.

## What Changes

- **Benefits kickoff reliability:** make publish → intake → TPA blast →
  RenovateJob → MR → PaC observable and fail-closed when any hop skips; seed
  benefits SBOM + remediated GAV on tenants that run the auto_approve path;
  keep PaC `Repository` params (incl. `build-namespace`) in sync with the chart.
- **SNOW lifecycle without AO:** port merged / build / deploy / finalize
  comments + Resolved close-out onto Tekton (or a slim bridge), using intake’s
  parent/child INC numbers. Retire dependence on dead EDA→AO lifecycle paths.
- **Deterministic apply completion note:** after successful `MODE=apply|tweak`,
  the runner (not the LLM) posts the Adaptation Complete note on the plan issue
  (and a short MR note), matching ADR-079 intent even when the agent idle-exits.
- **Close plan issue on MR merge:** when the Renovate MR linked by the
  `lightwell-adapt:…` marker merges (or after green `build-push-to-main` for
  that MR), close the plan issue with a short resolution note.

## Capabilities

### New Capabilities

- `benefits-renovate-kickoff`: green-path publish/intake/Renovate/MR guarantees
  for `benefits-mgmt-app` (auto_approve).
- `snow-lifecycle-tekton`: SNOW comment + resolve on merge/build/deploy without AO.
- `adapt-apply-completion`: runner-owned completion notes after apply/tweak.
- `plan-issue-close-on-merge`: close adapt-plan issues when the Renovate MR merges.

### Modified Capabilities

- `adapt-plan-agent` / apply runner: completion note is required, not best-effort.
- Intake / PaC Repository chart consumers: `build-namespace` (and peers) must
  match live Repositories after sync.

## Impact

| Area | Change |
|---|---|
| `lw-sdlc-opencode` | `adapt-plan-autonomous.sh` (+ helpers): post completion note; optional issue-close hook |
| `bootstrap-tenant` | SNOW lifecycle Tekton/bridge; PaC Repository sync; intake diagnostics |
| `remediation-helper` | benefits publish/trigger checks (Nexus GAV + TPA SBOM + RenovateJob) |
| `qa-automation` | assert benefits MR, SNOW Resolved, completion note, issue closed |
| Docs | ADR + HANDOFF + PIPELINE-FLOW (AO lifecycle → Tekton) |

## Out of scope

- Reintroducing Ansible Automation Platform / AO canvases.
- Changing adapt-plan deep-look / hard-stop jar fixture behavior.
- Showroom Module 3 rewrite (only note URL/state expectations if needed).
