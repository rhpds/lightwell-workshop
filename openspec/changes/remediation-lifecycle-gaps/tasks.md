# Tasks

## 0. Prove / instrument (half day)

- [x] 0.1 Captured on `8qwsl`: benefits Nexus empty; only wire RenovateJob; SNOW stuck New; apply Succeeded without Adaptation Complete; issue #1 open after MR !1 merge
- [x] 0.2 Documented TPA/SBOM requirement in verify-remediation-kickoff.sh
- [x] 0.3 Chart already has `build-namespace`; live drift patched earlier on 8qwsl/hdqjz/pgjjs

## 1. Benefits Renovate kickoff (`benefits-renovate-kickoff`)

- [x] 1.1 `remediation-helper/verify-remediation-kickoff.sh` + trigger hook
- [x] 1.2 Intake WARN on zero RenovateJobs
- [ ] 1.3 Live prove benefits MR on a tenant after publish+SBOM (00al)
- [x] 1.4 QA note in `test-adapt-plan-flow.sh` / verify helper
- [ ] 1.5 Full live prove on v8nml (00al)

## 2. SNOW lifecycle without AO (`snow-lifecycle-tekton`)

- [x] 2.1 Intake writes `lightwell-snow-map`
- [x] 2.2 Bridge retargeted: merge / build / deploy → SNOW; templates for tekton drive
- [x] 2.3 EDA POSTs default off
- [x] 2.4 Catch-up on 8qwsl: INC0023249 Resolved + comments
- [x] 2.5 ADR-090 + HANDOFF

## 3. Apply completion note (`adapt-apply-completion`)

- [x] 3.1 `adapt-plan-autonomous.sh` posts Adaptation Complete after verified push
- [ ] 3.2 Rebuild/push `sdlc-opencode` image (push to `lw-sdlc-opencode` v2-main; await BC)
- [ ] 3.3 Re-run `/approve-plan` on fixture tenant after image roll
- [x] 3.4 QA note for Adaptation Complete grep

## 4. Plan issue close on MR merge (`plan-issue-close-on-merge`)

- [x] 4.1 Bridge polls merged MRs + closes by marker
- [x] 4.2 Fallback on push PipelineRun Succeeded
- [x] 4.3 Idempotent design (prime + annotation)
- [x] 4.4 Live catch-up: `acme-8qwsl` issue #1 closed
- [x] 4.5 QA note

## 5. Docs / handoff

- [x] 5.1 ADR-090
- [x] 5.2 HANDOFF Recently done + 00al
- [x] 5.3 OpenSpec change kept under `openspec/changes/remediation-lifecycle-gaps/`

## Dependency order

`0 → 1` and `0 → 3` can parallelize. `2` and `4` share the merge webhook/bridge — implement map + merge handler once, then SNOW comments (2) and issue close (4) as two sinks.
