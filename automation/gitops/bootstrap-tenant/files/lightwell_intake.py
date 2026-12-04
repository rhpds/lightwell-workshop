"""One Lightwell rebuild: parent incident, blast radius, Renovate for platform apps.

The EventListener names the PipelineRun from pipeline_run_name(). A second
event for the same artifact and version collides with that name and does not
start another run. This module is the body of that single run.
"""

from __future__ import annotations

import base64
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field


def pipeline_run_name(artifact: str, version: str) -> str:
    """DNS-1123 name. Keep in step with the CEL overlay on the EventListener."""
    art = re.sub(r"[^a-z0-9-]", "-", artifact.lower()).strip("-")[:22].strip("-")
    ver = re.sub(r"[^a-z0-9-]", "-", version.lower()).strip("-")[:30].strip("-")
    name = f"lw-{art}-{ver}".strip("-")
    return name[:63].strip("-")


def event_key(guid: str, group: str, artifact: str, version: str) -> str:
    return f"{guid}:{group}:{artifact}:{version}"


def accept_event(version: str, key: str, existing_keys: set[str]) -> bool:
    if not version or "rhlw-" not in version:
        return False
    return key not in existing_keys


def purl_needle(group: str, artifact: str) -> str:
    return f"pkg:maven/{group}/{artifact}"


def affected_from_packages(packages_by_app: dict[str, str], group: str, artifact: str) -> list[str]:
    """packages_by_app maps an app name to the raw packages response body."""
    needle = purl_needle(group, artifact)
    return [app for app, body in packages_by_app.items() if needle in body]


@dataclass
class AppPolicy:
    name: str
    policy: dict | None
    valid: bool


@dataclass
class IntakePlan:
    ok: bool
    comment: str
    platform: list[AppPolicy] = field(default_factory=list)
    skipped: list[AppPolicy] = field(default_factory=list)
    invalid: list[str] = field(default_factory=list)
    error: str = ""


def plan_apps(found: list[AppPolicy]) -> IntakePlan:
    if not found:
        return IntakePlan(ok=False, comment="No applications in Trusted Profile Analyzer.", error="empty blast radius")
    platform: list[AppPolicy] = []
    skipped: list[AppPolicy] = []
    invalid: list[str] = []
    for app in found:
        if not app.valid or not app.policy:
            invalid.append(app.name)
            continue
        owner = app.policy.get("remediation_owner")
        if owner in ("platform", "ao"):  # ao = legacy alias
            platform.append(app)
        elif owner == "renovate":
            skipped.append(app)
        else:
            invalid.append(app.name)
    lines = ["Platform applications:"]
    if platform:
        for app in platform:
            lines.append(f"- {app.name} approval={app.policy.get('approval', '')}")
    else:
        lines.append("- (none)")
    if skipped:
        lines.append("Skipped Renovate-owned applications:")
        for app in skipped:
            lines.append(f"- {app.name}")
    if invalid:
        lines.append("Policy missing or invalid:")
        for name in invalid:
            lines.append(f"- {name}")
    ok = bool(platform) or (bool(skipped) and not invalid and not platform)
    # A renovate-only hit is a successful skip. Invalid-only, or a mix that
    # produced no platform app and no clean skip, fails the run.
    if invalid and not platform:
        ok = False
    if not platform and not skipped:
        ok = False
    error = "" if ok else "no platform application to remediate"
    return IntakePlan(ok=ok, comment="\n".join(lines), platform=platform, skipped=skipped, invalid=invalid, error=error)


def factory_url(
    factory_base: str,
    gitlab_web: str = "",
    group: str = "",
    app: str = "",
    branch: str = "",
    workspace_name: str = "acme-labs",
    workspace_ns: str = "",
) -> str:
    """Open the pre-warmed Acme Dev Spaces workspace (ADR-077).

    Uses the Che CDE URL for the GitOps DevWorkspace in user-{guid}-devspaces.
    Branch checkout stays a documented command in the MR body.
    """
    base = (factory_base or "").rstrip("/")
    name = (workspace_name or "acme-labs").strip() or "acme-labs"
    guid = ""
    ns = (workspace_ns or "").strip()
    if ns.startswith("user-") and ns.endswith("-devspaces"):
        guid = ns[len("user-") : -len("-devspaces")]
    elif ns.startswith("devspaces-") and len(ns) > 10:
        guid = ns[len("devspaces-") :]
    if not guid and group:
        g = group.strip("/").split("/")[-1]
        if g.startswith("acme-") and len(g) > 5:
            guid = g[5:]
    if not base or not guid or not name:
        return ""
    # Che Code listens on tools/3100; bare /user/.../acme-labs/ does not open the IDE.
    return f"{base}/user-{guid}/{name}/3100/"


def _pr_body(
    risk_class: str,
    approval: str,
    factory: str = "",
    app: str = "",
    branch: str = "{{{branchName}}}",
) -> str:
    """Note Renovate renders once per upgrade.

    prBodyTemplate only inserts named sections (header, notes, footer). The
    upgrade fields are available in prBodyNotes, which is that notes section.
    The risk class is already known from the application policy, so it is
    written literally.
    """
    risk = risk_class or "NONE"
    recorded = approval or "unspecified"
    parts = [
        "Lightwell rebuild of {{{depName}}} from {{{currentVersion}}} to {{{newVersion}}}.\n\n"
        "Renovate changed the dependency version. The pipeline measures that change. "
        "A person merges the request.\n\n"
        "<!-- lw:validation:start -->\n"
        "| Check | Status | Details |\n"
        "|---|---|---|\n"
        f"| Acme Inc. Risk Class | {risk} | Recorded from .lightwell/policy.json ({recorded}). |\n"
        "<!-- lw:validation:end -->\n\n"
        "<!-- lw:action:start -->\n"
        "<!-- lw:action:end -->\n\n"
        "```json\n"
        '{"artifact_id": "{{{depName}}}", "new_version": "{{{newVersion}}}", '
        '"old_version": "{{{currentVersion}}}"}\n'
        "```\n"
    ]
    if factory:
        app_dir = app or "benefits-mgmt-app"
        parts.append(
            "\n## Open in Dev Spaces\n\n"
            f"[Open the pre-warmed Acme workspace]({factory})\n\n"
            "Workspace already has **wire-transfer-svc**, **benefits-mgmt-app**, and "
            "**report-generator-app** on `main` with Java/Maven + OpenCode.\n\n"
            "After it opens, checkout this MR branch:\n\n"
            "```bash\n"
            f"cd /projects/{app_dir} && git fetch origin && git checkout {branch}\n"
            "```\n"
        )
    return "".join(parts)


def renovate_job(
    *,
    app: str,
    gitlab_group: str,
    namespace: str,
    gitlab_endpoint: str,
    nexus_host: str,
    nexus_password: str,
    gav: str,
    risk_class: str = "",
    approval: str = "",
    factory_base: str = "",
    gitlab_web: str = "",
    workspace_name: str = "acme-labs",
    workspace_ns: str = "",
) -> dict:
    """RenovateJob that does not extend the upstream preset's registry URL."""
    factory = factory_url(
        factory_base,
        gitlab_web,
        gitlab_group,
        app,
        workspace_name=workspace_name,
        workspace_ns=workspace_ns,
    )
    config = {
        "onboarding": False,
        "requireConfig": "optional",
        "branchConcurrentLimit": 0,
        "prConcurrentLimit": 0,
        "prHourlyLimit": 0,
        "commitMessagePrefix": "[Lightwell]",
        "commitMessageExtra": "({{{newVersion}}})",
        "hostRules": [
            {
                "matchHost": nexus_host,
                "hostType": "maven",
                "username": "admin",
                "password": nexus_password,
            }
        ],
        "customManagers": [
            {
                "customType": "regex",
                "managerFilePatterns": ["/(^|/)pom\\.xml$/"],
                "matchStringsStrategy": "any",
                "matchStrings": [
                    "<groupId>(?<groupId>[^<]+)</groupId>\\s*<artifactId>(?<artifactId>[^<]+)</artifactId>\\s*<version>(?<currentValue>[^<${}]+)</version>"
                ],
                "depNameTemplate": "{{{groupId}}}:{{{artifactId}}}",
                "datasourceTemplate": "maven",
                "registryUrlTemplate": f"https://{nexus_host}/repository/maven-public",
                # (\.0)* so 20220320 and 20220320.0.0.rhlw-N share compatibility
                # (Renovate will not bump across different compatibility values).
                "versioningTemplate": "regex:^(?<compatibility>.*?)(\\.0)*([.-]rhlw-(?<major>\\d+)(\\.n(?<minor>\\d+))?)?$",
            }
        ],
        "packageRules": [{"matchPackageNames": ["com.acme.*:*"], "enabled": False}],
        "dockerfile": {"enabled": False},
        "github-actions": {"enabled": False},
        "prBodyNotes": [_pr_body(risk_class, approval, factory, app=app, branch="{{{branchName}}}")],
        "prBodyTemplate": "{{{notes}}}",
    }
    encoded = json.dumps(config)
    if "github>lightwell" in encoded or "packages.redhat.com" in encoded:
        raise RuntimeError("Renovate config still points at the upstream registry")
    slug = re.sub(r"[^a-z0-9-]", "-", app.lower()).strip("-")[:40]
    return {
        "apiVersion": "renovate-operator.mogenius.com/v1alpha1",
        "kind": "RenovateJob",
        "metadata": {
            "name": f"lw-{slug}",
            "namespace": namespace,
            "annotations": {"lightwell.intake/gav": gav},
        },
        "spec": {
            "schedule": "*/5 * * * *",
            "parallelism": 1,
            "secretRef": "renovate-token",
            "serviceAccount": {"name": "renovate-runner"},
            "provider": {"name": "gitlab", "endpoint": gitlab_endpoint},
            "discoveryFilters": [f"{gitlab_group}/{app}"],
            "image": "ghcr.io/renovatebot/renovate:44.145.1",
            "renovateConfig": {"fileName": "config.json", "inline": encoded},
        },
    }


def _request(method: str, url: str, body: dict | None = None, headers: dict | None = None, form: str | None = None):
    data = None
    hdrs = dict(headers or {})
    if form is not None:
        data = form.encode()
        hdrs.setdefault("Content-Type", "application/x-www-form-urlencoded")
    elif body is not None:
        data = json.dumps(body).encode()
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
    ctx = ssl._create_unverified_context()
    try:
        with urllib.request.urlopen(req, context=ctx, timeout=60) as resp:
            raw = resp.read().decode()
            return resp.status, raw
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode()


def gitlab_policy(gitlab_url: str, token: str, project_path: str) -> tuple[dict | None, bool]:
    enc = urllib.parse.quote(project_path, safe="")
    file_enc = urllib.parse.quote(".lightwell/policy.json", safe="")
    url = f"{gitlab_url.rstrip('/')}/api/v4/projects/{enc}/repository/files/{file_enc}/raw?ref=main"
    status, raw = _request("GET", url, headers={"PRIVATE-TOKEN": token})
    if status == 404:
        return None, False
    if status != 200:
        return None, False
    try:
        return json.loads(raw), True
    except json.JSONDecodeError:
        return None, False


def tpa_access_token(token_url: str, client_id: str, client_secret: str) -> str:
    form = urllib.parse.urlencode(
        {"grant_type": "client_credentials", "client_id": client_id, "client_secret": client_secret}
    )
    status, raw = _request("POST", token_url, form=form)
    if status != 200:
        raise RuntimeError(f"TPA token request failed: HTTP {status}")
    token = json.loads(raw).get("access_token") or ""
    if not token:
        raise RuntimeError("TPA token response had no access_token")
    return token


def tpa_affected(tpa_url: str, token: str, group: str, artifact: str, app_names: list[str]) -> list[str]:
    headers = {"Authorization": f"Bearer {token}"}
    bodies: dict[str, str] = {}
    for app in app_names:
        query = urllib.parse.urlencode({"q": f"name={app}", "sort": "ingested:desc", "limit": "1"})
        status, raw = _request("GET", f"{tpa_url.rstrip('/')}/api/v3/sbom?{query}", headers=headers)
        if status != 200:
            continue
        payload = json.loads(raw)
        items = payload.get("items") or payload.get("result") or []
        if isinstance(items, dict):
            items = items.get("items") or []
        if not items:
            continue
        sbom_id = items[0].get("id") or items[0].get("sbom_id")
        if not sbom_id:
            continue
        pkg_q = urllib.parse.urlencode({"q": artifact})
        pstatus, praw = _request(
            "GET",
            f"{tpa_url.rstrip('/')}/api/v3/sbom/{sbom_id}/packages?{pkg_q}",
            headers=headers,
        )
        if pstatus == 200:
            bodies[app] = praw
    return affected_from_packages(bodies, group, artifact)


def snow_create(snow_url: str, payload: dict) -> str:
    status, raw = _request("POST", f"{snow_url.rstrip('/')}/api/v1/incidents", payload)
    if status not in (200, 201):
        raise RuntimeError(f"snow create failed: HTTP {status} {raw}")
    return json.loads(raw)["result"]["number"]


def snow_comment(snow_url: str, number: str, text: str) -> None:
    status, raw = _request(
        "POST",
        f"{snow_url.rstrip('/')}/api/v1/incidents/{number}/comments",
        {"comment": text, "created_by": "lightwell-intake"},
    )
    if status not in (200, 201):
        raise RuntimeError(f"snow comment failed: HTTP {status} {raw}")


def brief_configmap_key(group: str, artifact: str, version: str) -> str:
    """ConfigMap data key for a publish-time backport brief (ADR-091)."""
    return f"{group}_{artifact}_{version}.md"


def kube_read_backport_brief(namespace: str, key: str) -> str | None:
    base = os.environ.get("KUBERNETES_API", "https://kubernetes.default.svc")
    url = f"{base}/api/v1/namespaces/{namespace}/configmaps/lightwell-backport-briefs"
    status, raw = _kube("GET", url)
    if status != 200:
        return None
    try:
        data = (json.loads(raw).get("data") or {})
    except (json.JSONDecodeError, TypeError, AttributeError):
        return None
    text = data.get(key)
    return text if isinstance(text, str) and text.strip() else None


def snow_list_attachments(snow_url: str, number: str) -> list[dict]:
    status, raw = _request(
        "GET", f"{snow_url.rstrip('/')}/api/v1/incidents/{number}/attachments"
    )
    if status != 200:
        return []
    try:
        result = json.loads(raw).get("result") or []
    except (json.JSONDecodeError, TypeError, AttributeError):
        return []
    return result if isinstance(result, list) else []


def snow_attach_file(
    snow_url: str,
    number: str,
    *,
    file_name: str,
    content: str,
    content_type: str = "text/markdown",
    uploaded_by: str = "lightwell.ao",
) -> str | None:
    """Upload (or reuse) an attachment; return sys_id."""
    for item in snow_list_attachments(snow_url, number):
        if isinstance(item, dict) and item.get("file_name") == file_name and item.get("sys_id"):
            return str(item["sys_id"])
    payload = {
        "file_name": file_name,
        "content_type": content_type,
        "data": base64.b64encode(content.encode("utf-8")).decode("ascii"),
        "uploaded_by": uploaded_by,
    }
    status, raw = _request(
        "POST",
        f"{snow_url.rstrip('/')}/api/v1/incidents/{number}/attachments",
        payload,
    )
    if status not in (200, 201):
        print(f"WARN: snow attach failed: HTTP {status} {raw}", file=sys.stderr)
        return None
    try:
        return str(json.loads(raw)["result"]["sys_id"])
    except (json.JSONDecodeError, KeyError, TypeError) as exc:
        print(f"WARN: snow attach response parse failed: {exc}", file=sys.stderr)
        return None


def snow_attach_brief_with_comment(
    snow_url: str,
    number: str,
    *,
    file_name: str,
    content: str,
    created_by: str = "lightwell-intake",
) -> bool:
    sys_id = snow_attach_file(
        snow_url,
        number,
        file_name=file_name,
        content=content,
        uploaded_by=created_by,
    )
    if not sys_id:
        return False
    link = f"/api/v1/incidents/{number}/attachments/{sys_id}"
    snow_comment(
        snow_url,
        number,
        f"Backport brief attached: [{file_name}]({link})",
    )
    return True


def _kube(method: str, url: str, body: dict | None = None) -> tuple[int, str]:
    token_path = "/var/run/secrets/kubernetes.io/serviceaccount/token"
    ca = "/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
    with open(token_path, encoding="utf-8") as fh:
        token = fh.read().strip()
    ctx = ssl.create_default_context(cafile=ca) if os.path.exists(ca) else ssl._create_unverified_context()
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, context=ctx, timeout=60) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode()


def kube_secret(namespace: str, name: str, key: str) -> str:
    base = os.environ.get("KUBERNETES_API", "https://kubernetes.default.svc")
    status, raw = _kube("GET", f"{base}/api/v1/namespaces/{namespace}/secrets/{name}")
    if status != 200:
        raise RuntimeError(f"secret {namespace}/{name} failed: HTTP {status}")
    encoded = json.loads(raw)["data"][key]
    return base64.b64decode(encoded).decode()


def kube_apply_renovate_job(manifest: dict) -> None:
    ns = manifest["metadata"]["namespace"]
    name = manifest["metadata"]["name"]
    base = os.environ.get("KUBERNETES_API", "https://kubernetes.default.svc")
    root = f"{base}/apis/renovate-operator.mogenius.com/v1alpha1/namespaces/{ns}/renovatejobs"
    status, existing = _kube("GET", f"{root}/{name}")
    method, url = ("POST", root)
    if status == 200:
        manifest.setdefault("metadata", {})["resourceVersion"] = json.loads(existing)["metadata"]["resourceVersion"]
        method, url = "PUT", f"{root}/{name}"
    applied, detail = _kube(method, url, manifest)
    if applied not in (200, 201):
        raise RuntimeError(f"RenovateJob apply failed: HTTP {applied} {detail}")


def kube_write_snow_map(
    *,
    namespace: str,
    guid: str,
    gav: str,
    parent: str,
    children: dict[str, str],
) -> None:
    """Persist parent/child INC numbers for the lifecycle bridge (ADR-090)."""
    base = os.environ.get("KUBERNETES_API", "https://kubernetes.default.svc")
    name = "lightwell-snow-map"
    url = f"{base}/api/v1/namespaces/{namespace}/configmaps/{name}"
    status, existing = _kube("GET", url)
    payload: dict = {
        "guid": guid,
        "parent": parent,
        "children": children,
        "gav": gav,
        "gavs": {},
    }
    if status == 200:
        try:
            prev = json.loads(
                (json.loads(existing).get("data") or {}).get("map.json") or "{}"
            )
            if isinstance(prev, dict):
                gavs = prev.get("gavs") if isinstance(prev.get("gavs"), dict) else {}
                payload["gavs"] = dict(gavs)
        except (json.JSONDecodeError, TypeError, AttributeError):
            pass
    payload["gavs"][gav] = {"parent": parent, "children": children}
    body = {
        "apiVersion": "v1",
        "kind": "ConfigMap",
        "metadata": {
            "name": name,
            "namespace": namespace,
            "labels": {"app.kubernetes.io/name": "lightwell-snow-map"},
        },
        "data": {"map.json": json.dumps(payload, separators=(",", ":"))},
    }
    if status == 200:
        body["metadata"]["resourceVersion"] = json.loads(existing)["metadata"][
            "resourceVersion"
        ]
        applied, detail = _kube("PUT", url, body)
    else:
        applied, detail = _kube(
            "POST", f"{base}/api/v1/namespaces/{namespace}/configmaps", body
        )
    if applied not in (200, 201):
        raise RuntimeError(f"snow-map ConfigMap apply failed: HTTP {applied} {detail}")
    print(f"snow-map {namespace}/{name} parent={parent} children={children}")


@dataclass
class IntakeResult:
    ok: bool
    parent: str
    children: dict[str, str]
    jobs: list[dict]
    comment: str
    error: str = ""


def run_intake(
    *,
    guid: str,
    group: str,
    artifact: str,
    version: str,
    app_names: list[str],
    gitlab_group: str,
    gitlab_url: str,
    gitlab_token: str,
    tpa_url: str,
    tpa_token: str,
    snow_url: str,
    renovate_namespace: str,
    gitlab_endpoint: str,
    nexus_host: str,
    nexus_password: str,
    factory_base: str = "",
    workspace_name: str = "acme-labs",
    workspace_ns: str = "",
) -> IntakeResult:
    gav = f"{group}:{artifact}:{version}"
    parent = snow_create(
        snow_url,
        {
            "short_description": f"[Lightwell] {gav}",
            "description": f"Lightwell rebuild {gav} for tenant {guid}",
            "caller_id": "lightwell-intake",
            "guid": guid,
            "cmdb_ci": artifact,
        },
    )
    affected = tpa_affected(tpa_url, tpa_token, group, artifact, app_names)
    found: list[AppPolicy] = []
    for app in affected:
        policy, valid = gitlab_policy(gitlab_url, gitlab_token, f"{gitlab_group}/{app}")
        found.append(AppPolicy(app, policy, valid))
    decision = plan_apps(found)
    snow_comment(snow_url, parent, decision.comment)
    brief_key = brief_configmap_key(group, artifact, version)
    brief_body = kube_read_backport_brief(f"build-{guid}", brief_key)
    if brief_body:
        try:
            snow_attach_brief_with_comment(
                snow_url, parent, file_name=brief_key, content=brief_body
            )
            print(f"attached backport brief {brief_key} → {parent}")
        except Exception as exc:  # noqa: BLE001 — ticket must still proceed
            print(f"WARN: brief attach on parent failed: {exc}", file=sys.stderr)
    else:
        print(
            f"WARN: no backport brief at build-{guid}/lightwell-backport-briefs "
            f"key={brief_key} (publish should store it)",
            file=sys.stderr,
        )
    if not decision.ok:
        return IntakeResult(False, parent, {}, [], decision.comment, decision.error)
    children: dict[str, str] = {}
    jobs: list[dict] = []
    for app in decision.platform:
        number = snow_create(
            snow_url,
            {
                "short_description": f"[Lightwell] {app.name} {gav}",
                "description": f"Remediate {app.name} for {gav}",
                "caller_id": "lightwell-intake",
                "guid": guid,
                "cmdb_ci": app.name,
                "parent_incident": parent,
            },
        )
        children[app.name] = number
        if brief_body:
            try:
                snow_attach_brief_with_comment(
                    snow_url, number, file_name=brief_key, content=brief_body
                )
            except Exception as exc:  # noqa: BLE001
                print(
                    f"WARN: brief attach on child {number} failed: {exc}",
                    file=sys.stderr,
                )
        jobs.append(
            renovate_job(
                app=app.name,
                gitlab_group=gitlab_group,
                namespace=renovate_namespace,
                gitlab_endpoint=gitlab_endpoint,
                nexus_host=nexus_host,
                nexus_password=nexus_password,
                gav=gav,
                risk_class=str((app.policy or {}).get("riskClass") or ""),
                approval=str((app.policy or {}).get("approval") or ""),
                factory_base=factory_base,
                gitlab_web=gitlab_url,
                workspace_name=workspace_name,
                workspace_ns=workspace_ns,
            )
        )
    return IntakeResult(True, parent, children, jobs, decision.comment)


def main() -> None:
    version = os.environ["VERSION"]
    guid = os.environ["GUID"]
    group = os.environ["GROUP"]
    artifact = os.environ["ARTIFACT"]
    key = event_key(guid, group, artifact, version)
    if not accept_event(version, key, set()):
        print(f"ignore event {key}")
        return
    token = tpa_access_token(
        os.environ["KC_TOKEN_URL"],
        os.environ["TPA_CLIENT_ID"],
        os.environ["TPA_CLIENT_SECRET"],
    )
    result = run_intake(
        guid=guid,
        group=group,
        artifact=artifact,
        version=version,
        app_names=[a for a in os.environ["APP_NAMES"].split(",") if a],
        gitlab_group=os.environ["GITLAB_GROUP"],
        gitlab_url=os.environ["GITLAB_URL"],
        gitlab_token=os.environ["GITLAB_TOKEN"],
        tpa_url=os.environ["TPA_URL"],
        tpa_token=token,
        snow_url=os.environ["SNOW_URL"],
        renovate_namespace=os.environ["RENOVATE_NAMESPACE"],
        gitlab_endpoint=os.environ["GITLAB_ENDPOINT"],
        nexus_host=os.environ["NEXUS_HOST"],
        nexus_password=os.environ.get("NEXUS_ADMIN_PASSWORD")
        or kube_secret(os.environ["NEXUS_SECRET_NAMESPACE"], "nexus-admin-secret", "password"),
        factory_base=os.environ.get("FACTORY_BASE", ""),
        workspace_name=os.environ.get("WORKSPACE_NAME", "acme-labs"),
        workspace_ns=os.environ.get("DEVSPACES_NS", ""),
    )
    for job in result.jobs:
        kube_apply_renovate_job(job)
        print(f"RenovateJob {job['metadata']['namespace']}/{job['metadata']['name']}")
    if result.ok and result.parent:
        try:
            kube_write_snow_map(
                namespace=f"build-{guid}",
                guid=guid,
                gav=f"{group}:{artifact}:{version}",
                parent=result.parent,
                children=result.children,
            )
        except Exception as exc:  # noqa: BLE001 — map is best-effort for lifecycle
            print(f"WARN: snow-map write failed: {exc}", file=sys.stderr)
    if result.ok and not result.jobs:
        print(
            "WARN: intake Succeeded with zero RenovateJobs — "
            "check TPA blast radius / .lightwell/policy.json "
            "(platform hits should create lw-<app> jobs)",
            file=sys.stderr,
        )
    print(result.comment)
    if not result.ok:
        print(result.error, file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
