# rhpds.lightwell_workshop

Ansible collection embedded in the Lightwell workshop repository. One repo
carries the Showroom content, the GitOps charts, and this automation, so a
lab and the checks that gate it cannot drift apart.

## Roles

### readiness_gate

A provisioning gate for Showroom-based catalog items. It polls the Showroom
runner's `/stream/qa/healthcheck` endpoint — the same `qa-automation/healthcheck.yml`
run behind the Nookbag "Healthcheck" button — and fails the provisioning run
when the seat never reports a clean, complete healthcheck run (PLAY RECAP
`failed=0`). Fail-closed: a truncated or crashed stream never produces a
recap, so it cannot pass. Skips itself on destroy.

The Showroom it gates must run with `ocp4_workload_showroom_runtime_automation_enable: true`
and a content repo carrying both `runtime-automation/` and `qa-automation/`.

Install as a subdirectory collection:

```yaml
collections:
  - name: https://github.com/rhpds/lightwell-workshop.git#/automation/ansible
    type: git
    version: v2-main
```
