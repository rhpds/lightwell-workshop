# Spec Delta: plan-issue-close-on-merge

## Purpose

Close the adapt-plan GitLab issue automatically when its Renovate MR merges
(demo expectation; broken on `8qwsl` issue #1 vs MR !1).

## ADDED Requirements

### Requirement: Close on Renovate MR merge
When a merge request merges, the platform SHALL find open issues labeled
`lightwell-adapt-plan` whose marker matches
`lightwell-adapt:<project_path>:<mr_iid>:` and close them with a short
resolution note referencing the merged MR.

#### Scenario: Adapted MR merges
- **WHEN** Renovate MR `!N` merges and plan issue marker includes `:<N>:`
- **THEN** that plan issue state becomes `closed`

#### Scenario: Unrelated MR merges
- **WHEN** a different MR merges
- **THEN** plan issues for other MR iids remain open

### Requirement: Idempotent
Re-delivery of the merge event SHALL NOT error if the issue is already closed.

#### Scenario: Duplicate merge hook
- **WHEN** the close handler runs twice for the same MR
- **THEN** the second run is a no-op success

### Requirement: Fallback signal
If the merge webhook is missed, a Succeeded `build-push-to-main` for that
project MAY close the matching open plan issue for the merged MR tip.

#### Scenario: Hook missed
- **WHEN** MR is merged and issue still open, then main build Succeeded
- **THEN** the plan issue is closed
