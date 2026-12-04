# Spec Delta: snow-lifecycle-tekton

## Purpose

Restores ServiceNow mock lifecycle (comments + Resolved) on the Tekton-only
control plane after AO/EDA lifecycle canvases were removed.

## ADDED Requirements

### Requirement: Intake persists INC mapping
`lightwell-intake` SHALL persist parent and per-app child incident numbers for
the GAV (ConfigMap or equivalent) so later signals do not rely on title search
alone.

#### Scenario: After intake Succeeded
- **WHEN** intake creates parent + child incidents
- **THEN** the map records `parent`, each `children[app]`, and `gav`

### Requirement: Merge / build / deploy update SNOW
Lifecycle handling SHALL comment the child incident on MR merge and on
`build-push-to-main` terminal status, and on Argo Healthy for that app SHALL
comment the child and PATCH the parent to `Resolved`.

#### Scenario: Deploy healthy
- **WHEN** `acme-apps-{guid}` is Synced+Healthy after a promote for an app with
  a mapped child
- **THEN** the child has a deploy comment and the parent state is `Resolved`

#### Scenario: No AO required
- **WHEN** AO/EDA workflows are absent
- **THEN** SNOW lifecycle still completes via Tekton/bridge only

### Requirement: Untouched apps stay quiet
Promote of an app without a mapped child SHALL NOT invent SNOW comments or
fail finalize (same intent as ADR-049).

#### Scenario: Unmapped promote
- **WHEN** Argo goes Healthy for a promote of an app with no snow-map child
- **THEN** no erroneous parent Resolved and no hard failure
