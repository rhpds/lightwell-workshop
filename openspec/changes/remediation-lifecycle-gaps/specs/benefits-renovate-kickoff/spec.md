# Spec Delta: benefits-renovate-kickoff

## Purpose

Guarantees the Module 3 **auto_approve / benefits-mgmt-app** green path opens a
Renovate MR and starts PaC after a remediation publish.

## ADDED Requirements

### Requirement: Publish is not success without Nexus + blast radius
Triggering benefits remediation SHALL fail the helper (non-zero) unless the
remediated GAV is fetchable from the tenant Nexus remediated repo **and** TPA
blast radius for that GAV includes `benefits-mgmt-app`.

#### Scenario: Missing Nexus artifact
- **WHEN** publish/trigger runs but Nexus returns non-200 for the jar
- **THEN** the helper exits non-zero and does not claim remediation was triggered

#### Scenario: Empty TPA blast
- **WHEN** Nexus has the GAV but TPA returns no `benefits-mgmt-app`
- **THEN** the helper exits non-zero and instructs to seed/upload the benefits SBOM

### Requirement: Intake creates a benefits RenovateJob
When intake classifies `benefits-mgmt-app` as a platform-owned hit, it SHALL
apply `RenovateJob` `lw-benefits-mgmt-app` in `user-{guid}-renovate` and log
that name.

#### Scenario: Platform hit
- **WHEN** policy is `remediation_owner=platform` for benefits and TPA lists it
- **THEN** `RenovateJob/lw-benefits-mgmt-app` exists after intake Succeeded

### Requirement: MR and PaC appear
Within the Renovate schedule bound after a successful intake for a new GAV,
GitLab SHALL show an open Lightwell MR on `benefits-mgmt-app` and PaC SHALL
create a `build-pull-request` PipelineRun for that MR.

#### Scenario: Happy path
- **WHEN** Nexus + TPA + intake Succeeded for a new remediated benefits GAV
- **THEN** an MR opens and a PaC pull_request PipelineRun is observed
