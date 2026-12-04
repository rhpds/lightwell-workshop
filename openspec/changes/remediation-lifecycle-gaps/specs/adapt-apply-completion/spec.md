# Spec Delta: adapt-apply-completion

## Purpose

Make the post-`/approve-plan` completion message durable and independent of
LLM turn-taking (regression vs successful note 195 on `2tj57` #14).

## ADDED Requirements

### Requirement: Runner posts Adaptation Complete
After `MODE=apply` or `MODE=tweak` verifies commits on the Renovate MR branch,
the adapt-plan runner SHALL post an issue note whose heading contains
`Adaptation Complete`, including at least: Renovate MR reference, commit SHAs
or count, and that `pom.xml` was not agent-edited.

#### Scenario: Agent idle-exits after commits
- **WHEN** the sandbox reaches idle with `commits_ahead>=1` and push verifies
- **THEN** the plan issue receives an Adaptation Complete note even if the
  agent did not post a summary

#### Scenario: Pipeline success without note is a bug
- **WHEN** apply PipelineRun Succeeded
- **THEN** QA can find an Adaptation Complete note on the plan issue

### Requirement: MR pointer note
The runner SHALL also leave a short note on the Renovate MR pointing at the
plan issue completion note.

#### Scenario: After apply
- **WHEN** Adaptation Complete is posted on the issue
- **THEN** the Renovate MR has a note referencing that completion
