#!/usr/bin/env python3
"""Build an enriched Lightwell OSV advisory for publish-remediation.sh.

Enrichment layers:
  1. Upstream GHSA/OSV (api.osv.dev) — severity, aliases, references, details
  2. Curated JVM sink symbols for demo GAVs so rgctl triage gets
     symbol_coverage=explicit (public Lightwell/GHSA omit these)

Writes JSON to --out. Never invents a fake C:H/I:H/A:H CVSS when upstream
has a real vector.
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from typing import Any

OSV_API = "https://api.osv.dev/v1/vulns"

# Demo sink catalog — keyed by Maven name (group:artifact).
# org.json: matches SwiftMessageParser (JSONML.toJSONArray) + CVE-2022-45688
# surface (XML.toJSONObject / JSONML). rgctl expects FQCN.method strings.
SINK_CATALOG: dict[str, dict[str, list[str]]] = {
    "org.json:json": {
        "affected_classes": [
            "org.json.JSONML",
            "org.json.XML",
        ],
        "affected_methods": [
            "org.json.JSONML.toJSONArray",
            "org.json.JSONML.toJSONObject",
            "org.json.XML.toJSONObject",
        ],
    },
}

LIGHTWELL_REF = {
    "url": "https://access.redhat.com/security/updates/lightwell",
    "type": "WEB",
}


def http_get_json(url: str, timeout: float = 30.0) -> dict[str, Any] | None:
    try:
        req = urllib.request.Request(url, headers={"Accept": "application/json"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.load(resp)
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError, json.JSONDecodeError):
        return None


def fetch_upstream(cve_id: str) -> dict[str, Any]:
    """Merge CVE + GHSA records when both exist (GHSA often has richer summary)."""
    primary = http_get_json(f"{OSV_API}/{cve_id}") or {}
    merged: dict[str, Any] = dict(primary)
    aliases = list(primary.get("aliases") or [])
    for alias in aliases:
        if not str(alias).startswith("GHSA-"):
            continue
        ghsa = http_get_json(f"{OSV_API}/{alias}")
        if not ghsa:
            continue
        if not merged.get("summary") and ghsa.get("summary"):
            merged["summary"] = ghsa["summary"]
        if not merged.get("details") and ghsa.get("details"):
            merged["details"] = ghsa["details"]
        if not merged.get("severity") and ghsa.get("severity"):
            merged["severity"] = ghsa["severity"]
        # Prefer GHSA refs when present; keep both sets below.
        merged.setdefault("_ghsa", ghsa)
        break
    return merged


def merge_aliases(cve_id: str, upstream: dict[str, Any]) -> list[str]:
    out: list[str] = []
    for item in [cve_id, *(upstream.get("aliases") or [])]:
        if item and item not in out:
            out.append(item)
    ghsa = upstream.get("_ghsa") or {}
    for item in ghsa.get("aliases") or []:
        if item and item not in out:
            out.append(item)
    if ghsa.get("id") and ghsa["id"] not in out:
        out.append(ghsa["id"])
    return out


def merge_severity(upstream: dict[str, Any]) -> list[dict[str, str]]:
    for source in (upstream, upstream.get("_ghsa") or {}):
        sev = source.get("severity")
        if isinstance(sev, list) and sev:
            cleaned = []
            for entry in sev:
                if not isinstance(entry, dict):
                    continue
                typ = entry.get("type") or "CVSS_V3"
                score = entry.get("score")
                if score:
                    cleaned.append({"type": typ, "score": score})
            if cleaned:
                return cleaned
    # Last resort only when upstream is unreachable — DoS-shaped vector is
    # still better than inventing C:H/I:H/A:H for every advisory.
    return [
        {
            "type": "CVSS_V3",
            "score": "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H",
        }
    ]


def merge_references(upstream: dict[str, Any]) -> list[dict[str, str]]:
    refs: list[dict[str, str]] = [dict(LIGHTWELL_REF)]
    seen = {LIGHTWELL_REF["url"]}
    for source in (upstream, upstream.get("_ghsa") or {}):
        for ref in source.get("references") or []:
            if not isinstance(ref, dict):
                continue
            url = ref.get("url")
            if not url or url in seen:
                continue
            seen.add(url)
            entry: dict[str, str] = {"url": url}
            if ref.get("type"):
                entry["type"] = str(ref["type"])
            refs.append(entry)
    return refs


def sink_ecosystem_specific(package_name: str) -> dict[str, Any] | None:
    sinks = SINK_CATALOG.get(package_name)
    if not sinks:
        return None
    methods = list(sinks.get("affected_methods") or [])
    classes = list(sinks.get("affected_classes") or [])
    if not methods and not classes:
        return None
    # Dual shape: JVM fields rgctl triage normalizes, plus Go-style imports
    # (affected[].ecosystem_specific.imports) from the taint design doc.
    imports: list[dict[str, Any]] = []
    by_class: dict[str, list[str]] = {}
    for method in methods:
        if "." not in method:
            continue
        cls, _, name = method.rpartition(".")
        by_class.setdefault(cls, []).append(name)
    for cls in classes:
        by_class.setdefault(cls, [])
    for cls, symbols in by_class.items():
        imports.append({"path": cls, "symbols": symbols or ["*"]})
    return {
        "affected_methods": methods,
        "affected_classes": classes,
        "imports": imports,
    }


def build_advisory(
    *,
    adv_id: str,
    cve_id: str,
    group_id: str,
    artifact_id: str,
    base_version: str,
    rhlw_version: str,
    description: str,
    published: str,
    modified: str | None = None,
) -> dict[str, Any]:
    package_name = f"{group_id}:{artifact_id}"
    upstream = fetch_upstream(cve_id)
    upstream_summary = (upstream.get("summary") or "").strip()
    upstream_details = (upstream.get("details") or "").strip()
    # Keep Maven coordinate in summary — TPA free-text search + query-tpa
    # need it; upstream titles alone often omit the artifactId.
    summary = f"{description} ({package_name}): Lightwell remediation for {cve_id}"
    if upstream_summary:
        summary = f"{summary} — {upstream_summary}"
    details_parts = [
        f"{package_name} {base_version} is affected by {cve_id}. "
        f"The Lightwell-remediated build {rhlw_version} resolves this "
        f"vulnerability while preserving API compatibility."
    ]
    if upstream_details:
        details_parts.append(upstream_details)
    affected_entry: dict[str, Any] = {
        "package": {
            "ecosystem": "Maven",
            "name": package_name,
            "purl": f"pkg:maven/{group_id}/{artifact_id}",
        },
        "ranges": [
            {
                "type": "ECOSYSTEM",
                "events": [
                    {"introduced": "0"},
                    {"fixed": rhlw_version},
                ],
            }
        ],
    }
    eco = sink_ecosystem_specific(package_name)
    if eco:
        affected_entry["ecosystem_specific"] = eco

    return {
        "schema_version": "1.6.8",
        "id": adv_id,
        "published": published,
        "modified": modified or published,
        "severity": merge_severity(upstream),
        "references": merge_references(upstream),
        "summary": summary,
        "details": "\n\n".join(details_parts),
        "aliases": merge_aliases(cve_id, upstream),
        "affected": [affected_entry],
        "credits": [
            {
                "name": "Red Hat Lightwell",
                "type": "REMEDIATION_DEVELOPER",
            }
        ],
        "database_specific": {
            "lightwell": {
                "source": "pnc-build",
                "backport_base_version": base_version,
                "upstream_fixed": _upstream_fixed(upstream, package_name),
            }
        },
    }


def _upstream_fixed(upstream: dict[str, Any], package_name: str) -> str | None:
    for source in (upstream, upstream.get("_ghsa") or {}):
        for entry in source.get("affected") or []:
            pkg = (entry.get("package") or {}).get("name") or ""
            if pkg != package_name:
                continue
            for rng in entry.get("ranges") or []:
                for event in rng.get("events") or []:
                    if event.get("fixed"):
                        return str(event["fixed"])
    return None


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", required=True, help="Path to write OSV JSON")
    p.add_argument("--adv-id", required=True)
    p.add_argument("--cve-id", required=True)
    p.add_argument("--group-id", required=True)
    p.add_argument("--artifact-id", required=True)
    p.add_argument("--base-version", required=True)
    p.add_argument("--rhlw-version", required=True)
    p.add_argument("--description", required=True)
    p.add_argument("--published", required=True)
    p.add_argument("--modified", default="")
    args = p.parse_args()

    doc = build_advisory(
        adv_id=args.adv_id,
        cve_id=args.cve_id,
        group_id=args.group_id,
        artifact_id=args.artifact_id,
        base_version=args.base_version,
        rhlw_version=args.rhlw_version,
        description=args.description,
        published=args.published,
        modified=args.modified or None,
    )
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")

    sinks = (doc["affected"][0].get("ecosystem_specific") or {}).get(
        "affected_methods"
    ) or []
    sev = (doc.get("severity") or [{}])[0].get("score", "?")
    print(
        f"enriched aliases={','.join(doc.get('aliases') or [])} "
        f"severity={sev} sinks={len(sinks)}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
