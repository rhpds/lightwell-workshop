{{- define "bootstrap-tenant.nexusNamespace" -}}
{{- printf "lightwell-nexus-%s" .Values.guid -}}
{{- end -}}

{{- define "bootstrap-tenant.jobNamespace" -}}
{{- printf "lightwell-tenant-%s" .Values.guid -}}
{{- end -}}

{{- define "bootstrap-tenant.aapOrg" -}}
{{- end -}}

{{- define "bootstrap-tenant.gitlabHost" -}}
{{- printf "https://gitlab-%s.%s" .Values.gitlab.namespace .Values.deployer.domain -}}
{{- end -}}

{{- define "bootstrap-tenant.keycloakUrl" -}}
{{- .Values.keycloak.url | default (printf "https://sso.%s" .Values.deployer.domain) -}}
{{- end -}}

{{- define "bootstrap-tenant.tpaUrl" -}}
{{- .Values.tpa.url | default (printf "https://tpa-%s.%s" .Values.guid .Values.deployer.domain) -}}
{{- end -}}

{{- define "bootstrap-tenant.gitlabGroup" -}}
{{- .Values.gitlab.group | default (printf "acme-%s" .Values.guid) -}}
{{- end -}}

{{- define "bootstrap-tenant.demoProjectPath" -}}
{{- .Values.gitlab.demoProjectPath | default (printf "%s/wire-transfer-svc" (include "bootstrap-tenant.gitlabGroup" .)) -}}
{{- end -}}

{{- define "bootstrap-tenant.tpaSbomLabel" -}}
{{- .Values.tpa.sbomLabel | default (printf "sdlc-demo-%s" .Values.guid) -}}
{{- end -}}

{{- define "bootstrap-tenant.nexusRepoValidated" -}}
{{- .Values.nexus.repoValidated | default (printf "redhat-packages-validated-%s" .Values.guid) -}}
{{- end -}}

{{- define "bootstrap-tenant.nexusRepoRemediated" -}}
{{- .Values.nexus.repoRemediated | default (printf "redhat-packages-remediated-%s" .Values.guid) -}}
{{- end -}}

{{/*
Repositories the Nexus webhook fires from.

Both the hosted Lightwell repos and the Lightwell Network proxies. The
hosted pair is where publish-remediation.sh actually uploads, and they are
created unconditionally by nexus-reconcile; the proxies only exist when
nexus.lightwellNetwork is populated, and nexus-reconcile drops any it could
not create before registering webhooks.

Listing only the proxies -- which is what this used to do -- meant a tenant
without Lightwell credentials got no webhook at all, so publishing a
remediation fired nothing and the whole agentic path had no entry point.
*/}}
{{- define "bootstrap-tenant.nexusWebhookRepos" -}}
{{- printf "lightwell-validated,lightwell-remediated,%s,%s"
      (include "bootstrap-tenant.nexusRepoValidated" .)
      (include "bootstrap-tenant.nexusRepoRemediated" .) -}}
{{- end -}}

{{- define "bootstrap-tenant.edaProjectName" -}}
{{- end -}}

{{- define "bootstrap-tenant.edaActivationName" -}}
{{- end -}}

{{- define "bootstrap-tenant.nexusRouteUrl" -}}
{{- printf "https://nexus-%s.%s" (include "bootstrap-tenant.nexusNamespace" .) .Values.deployer.domain -}}
{{- end -}}

{{- define "bootstrap-tenant.sdlcNamespace" -}}
{{- .Values.sdlc.namespace | default (printf "sdlc-%s" .Values.guid) -}}
{{- end -}}

{{- define "bootstrap-tenant.devspacesNamespace" -}}
{{- /* Che only lists/opens workspaces in the per-user ns (<username>-devspaces). */ -}}
{{- .Values.sdlc.adaptPlan.devspaces.namespace | default (printf "user-%s-devspaces" .Values.guid) -}}
{{- end -}}

{{- define "bootstrap-tenant.adaptPlanNoteWebhookUrl" -}}
{{- printf "https://adapt-plan-note-%s.%s" .Values.guid .Values.deployer.domain -}}
{{- end -}}

{{- define "bootstrap-tenant.devspacesFactoryBase" -}}
{{- .Values.sdlc.adaptPlan.devspaces.factoryBaseUrl | default (printf "https://devspaces.%s" .Values.deployer.domain) -}}
{{- end -}}

{{- define "bootstrap-tenant.devspacesWorkspaceName" -}}
{{- .Values.sdlc.adaptPlan.devspaces.workspaceName | default "acme-labs" -}}
{{- end -}}

{{/* Che CDE URL for the pre-warmed workspace in user-{guid}-devspaces (ADR-077). */}}
{{- define "bootstrap-tenant.devspacesExistingUrl" -}}
{{- $base := include "bootstrap-tenant.devspacesFactoryBase" . -}}
{{- $name := include "bootstrap-tenant.devspacesWorkspaceName" . -}}
{{- printf "%s/user-%s/%s/3100/" $base .Values.guid $name -}}
{{- end -}}


{{- define "bootstrap-tenant.aapControllerUrl" -}}
{{- end -}}

{{- define "bootstrap-tenant.edaWebhookUrl" -}}
{{- end -}}

{{- define "bootstrap-tenant.edaWebhookRouteUrl" -}}
{{- end -}}

{{- define "bootstrap-tenant.intakeAppNames" -}}
{{- range $i, $app := .Values.gitlab.appSeeds -}}
{{- if $i }},{{ end }}{{ $app.name }}
{{- end -}}
{{- end -}}

{{- define "bootstrap-tenant.intakeWebhookUrl" -}}
{{- printf "http://el-lightwell-intake.build-%s.svc:8080" .Values.guid -}}
{{- end -}}

{{- define "bootstrap-tenant.intakeWebhookRouteUrl" -}}
{{- printf "https://lightwell-intake-%s.%s" .Values.guid .Values.deployer.domain -}}
{{- end -}}

{{- define "bootstrap-tenant.gitlabWebhookTargetUrl" -}}
{{- .Values.sdlc.gitlabWebhookTargetUrl | default (include "bootstrap-tenant.intakeWebhookRouteUrl" .) -}}
{{- end -}}

{{- define "bootstrap-tenant.opencodeBaseUrl" -}}
{{- if .Values.sdlc.opencodeBaseUrl -}}
{{- .Values.sdlc.opencodeBaseUrl -}}
{{- else -}}
{{- printf "http://opencode.%s.svc.cluster.local:4096" (include "bootstrap-tenant.sdlcNamespace" .) -}}
{{- end -}}
{{- end -}}

{{- /* Browser Route for OpenCode SPA (via ui-gate). Deep links: {url}/global/session/{id} */ -}}
{{- define "bootstrap-tenant.opencodeUiUrl" -}}
{{- if .Values.sdlc.opencodeUiUrl -}}
{{- .Values.sdlc.opencodeUiUrl | trimSuffix "/" -}}
{{- else -}}
{{- printf "https://opencode-ui-%s.%s" (include "bootstrap-tenant.sdlcNamespace" .) .Values.deployer.domain -}}
{{- end -}}
{{- end -}}

{{- /* OpenShift GitOps server Route (Argo CD UI). App deep link: {url}/applications/openshift-gitops/acme-apps-{guid} */ -}}
{{- define "bootstrap-tenant.argoCdUrl" -}}
{{- if ((.Values.apps | default dict).argoCdUrl) -}}
{{- .Values.apps.argoCdUrl | trimSuffix "/" -}}
{{- else -}}
{{- printf "https://openshift-gitops-server-openshift-gitops.%s" .Values.deployer.domain -}}
{{- end -}}
{{- end -}}

{{- /* OpenShift web console. Project deep link: {url}/k8s/cluster/projects/{ns} */ -}}
{{- define "bootstrap-tenant.consoleUrl" -}}
{{- if .Values.deployer.consoleUrl -}}
{{- .Values.deployer.consoleUrl | trimSuffix "/" -}}
{{- else -}}
{{- printf "https://console-openshift-console.%s" .Values.deployer.domain -}}
{{- end -}}
{{- end -}}

{{- /* Namespace where Acme apps (Routes) land — Application destination. */ -}}
{{- define "bootstrap-tenant.appsNamespace" -}}
{{- printf "%s-app" .Values.username -}}
{{- end -}}

{{- define "bootstrap-tenant.opencodeServerPassword" -}}
{{- .Values.sdlc.opencodeServerPassword | default .Values.password -}}
{{- end -}}

{{- /*
  Build sandbox for the MR verifier. Per-tenant: the agent writes this
  tenant's GitLab PAT into it as Secret gitlab-pat, and keys verify-Job
  idempotency on mr-iid -- which restarts at 1 per project. A cluster-wide
  namespace therefore leaks credentials between tenants and lets one
  tenant's lookup find (and delete) another's Job.
*/ -}}
{{- define "bootstrap-tenant.sandboxNamespace" -}}
{{- printf "sdlc-sandboxes-%s" .Values.guid -}}
{{- end -}}

{{- /*
  Prefix for the ephemeral per-MR test namespaces. Same collision reason:
  two tenants both verifying !1 would otherwise both want pr-test-mr-1.
*/ -}}
{{- define "bootstrap-tenant.ephemeralNsPrefix" -}}
{{- printf "pr-test-mr-%s" .Values.guid -}}
{{- end -}}

{{/*
Rulebook for the EDA activation.

sdlc-remediation.yml makes EDA a sensor and hands the flow to the Automation
Orchestrator; its first job template POSTs to the AO webhook and asserts on
ao_base_url/ao_client_id/ao_client_secret/ao_webhook_path. With no AO reachable
that assert fails on the first Nexus event, so the tenant looks healthy and
remediation never runs. Default to the legacy rulebook unless AO is configured.
*/}}
{{- define "bootstrap-tenant.rulebookName" -}}
{{- include "bootstrap-tenant.edaRulebookName" . -}}
{{- end -}}

{{- define "bootstrap-tenant.snowNamespace" -}}
{{- printf "snow-%s" .Values.guid -}}
{{- end -}}

{{- /* Public Route URL for snow-mock (edge TLS). Override with snow.url if needed. */ -}}
{{- define "bootstrap-tenant.snowUrl" -}}
{{- if ((.Values.snow | default dict).url) -}}
{{- .Values.snow.url -}}
{{- else -}}
{{- printf "https://snow-mock-%s.%s" (include "bootstrap-tenant.snowNamespace" .) .Values.deployer.domain -}}
{{- end -}}
{{- end -}}

{{- /* In-cluster Service URL for AAP / AO job templates. */ -}}
{{- define "bootstrap-tenant.snowSvcUrl" -}}
{{- printf "http://snow-mock.%s.svc:8080" (include "bootstrap-tenant.snowNamespace" .) -}}
{{- end -}}

{{- define "bootstrap-tenant.renovateNamespace" -}}
{{- printf "%s-renovate" .Values.username -}}
{{- end -}}

{{- define "bootstrap-tenant.lightwellNetworkSecretName" -}}
{{- .Values.nexus.lightwellNetwork.existingSecret | default "redhat-packages-credentials" -}}
{{- end -}}

{{- define "bootstrap-tenant.opencodeLlmSecretName" -}}
{{- .Values.sdlc.llm.existingSecret | default "opencode-llm" -}}
{{- end -}}

{{- define "bootstrap-tenant.drive" -}}
{{- $d := .Values.sdlc.drive | default "tekton" -}}
{{- if ne $d "tekton" -}}
{{- fail (printf "sdlc.drive must be tekton (AO/AAP removed); got %q" $d) -}}
{{- end -}}
{{- $d -}}
{{- end -}}

{{- /* Retired AO/AAP helpers — empty stubs so old includes are harmless. */ -}}
{{- define "bootstrap-tenant.orchestratorEnabled" -}}
{{- false -}}
{{- end -}}
{{- define "bootstrap-tenant.edaRulebookName" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoSecretName" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoBaseUrl" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoProjectName" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoStartWebhookPath" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoMergedWebhookPath" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoResumeWebhookPath" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoBuildWebhookPath" -}}
{{- end -}}
{{- define "bootstrap-tenant.aoDeployWebhookPath" -}}
{{- end -}}

{{- /*
  OpenCode image pull ref.
  - sdlc.opencodeImage set → use as-is (external registry override).
  - empty → shared ImageStream in the OpenShift integrated registry
    (bootstrap-infra BuildConfig → lightwell-images/sdlc-opencode):
    image-registry.openshift-image-registry.svc:5000/<ns>/<name>:<tag>
*/ -}}
{{- define "bootstrap-tenant.opencodeImage" -}}
{{- if .Values.sdlc.opencodeImage -}}
{{- .Values.sdlc.opencodeImage -}}
{{- else -}}
{{- $ns := .Values.sdlc.opencodeImageNamespace | default "lightwell-images" -}}
{{- $name := .Values.sdlc.opencodeImageName | default "sdlc-opencode" -}}
{{- $tag := .Values.sdlc.opencodeImageTag | default "v2-main" -}}
{{- printf "image-registry.openshift-image-registry.svc:5000/%s/%s:%s" $ns $name $tag -}}
{{- end -}}
{{- end -}}

{{/*
Per-app risk classification as a JSON object keyed by app name, e.g.
  {"wire-transfer-svc":{"riskClass":"HIGH","riskRationale":"Payment-critical ..."}}

Consumed by the OpenCode agents (APP_RISK_METADATA) to fill the Acme Inc. Risk
Class row in the remediation MR and to decide whether human review is required.
Apps without a riskClass default to MEDIUM at the agent, not here, so a missing
entry is visible rather than silently benign.
*/}}
{{- define "bootstrap-tenant.appRiskMetadata" -}}
{{- $m := dict -}}
{{- range (.Values.gitlab.appSeeds | default list) -}}
{{- if .riskClass -}}
{{- $_ := set $m .name (dict "riskClass" (.riskClass | upper) "riskRationale" (.riskRationale | default "")) -}}
{{- end -}}
{{- end -}}
{{- $m | toJson -}}
{{- end -}}

{{/* Shared env for lightwell-intake Pipeline taskSpecs (ADR-093). */}}
{{- define "bootstrap-tenant.intakeCommonEnv" -}}
- name: GUID
  value: {{ .Values.guid | quote }}
- name: GROUP
  value: $(params.group)
- name: ARTIFACT
  value: $(params.artifact)
- name: VERSION
  value: $(params.version)
- name: STATE_DIR
  value: /workspace/state
- name: APP_NAMES
  value: {{ include "bootstrap-tenant.intakeAppNames" . | quote }}
- name: GITLAB_GROUP
  value: {{ include "bootstrap-tenant.gitlabGroup" . | quote }}
- name: GITLAB_URL
  value: {{ include "bootstrap-tenant.gitlabHost" . | quote }}
- name: GITLAB_ENDPOINT
  value: {{ printf "%s/api/v4" (include "bootstrap-tenant.gitlabHost" .) | quote }}
- name: GITLAB_TOKEN
  valueFrom:
    secretKeyRef:
      name: gitlab-pac-token
      key: token
- name: TPA_URL
  value: {{ include "bootstrap-tenant.tpaUrl" . | quote }}
- name: TPA_CLIENT_ID
  value: {{ .Values.tpa.oidc.cliClientId | quote }}
- name: TPA_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: oidc-cli
      key: client-secret
- name: KC_TOKEN_URL
  value: {{ printf "%s/realms/%s/protocol/openid-connect/token" (include "bootstrap-tenant.keycloakUrl" .) .Values.keycloak.realm | quote }}
- name: SNOW_URL
  value: {{ include "bootstrap-tenant.snowSvcUrl" . | quote }}
- name: RENOVATE_NAMESPACE
  value: {{ include "bootstrap-tenant.renovateNamespace" . | quote }}
- name: NEXUS_HOST
  value: {{ include "bootstrap-tenant.nexusRouteUrl" . | trimPrefix "https://" | quote }}
- name: NEXUS_SECRET_NAMESPACE
  value: {{ include "bootstrap-tenant.nexusNamespace" . | quote }}
- name: FACTORY_BASE
  value: {{ include "bootstrap-tenant.devspacesFactoryBase" . | quote }}
- name: WORKSPACE_NAME
  value: {{ include "bootstrap-tenant.devspacesWorkspaceName" . | quote }}
- name: DEVSPACES_NS
  value: {{ include "bootstrap-tenant.devspacesNamespace" . | quote }}
{{- end -}}
