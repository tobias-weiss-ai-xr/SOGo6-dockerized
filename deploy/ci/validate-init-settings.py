#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Validate sogo6/config/init/*.json against the server's settings schemas.

A fresh server auto-initialises from these files (SOGO_INIT_*_SETTINGS_PATH).
The server rejects the whole file if one key is not a known section or setting
("Unknown settings section or setting name ..."), stays in NOT_CONFIGURED and
answers 412 to every request - the stack is "healthy" but unusable. Nothing in
CI noticed for months because prod was initialised before that validation
existed and the readiness loop swallowed the 412.

This parses the schema classes the way the server does (subparent + NAME =
fields.X) instead of booting Flask, so it runs in seconds without a DB.

    deploy/ci/validate-init-settings.py   (from the repo root)
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMAS = ROOT / "sogo6-server" / "app" / "config" / "settings"
INIT = ROOT / "sogo6" / "config" / "init"

CLASS_RE = re.compile(r"class (\w+)\(SogoSchema\):(.*?)(?=\nclass |\Z)", re.S)
SUBPARENT_RE = re.compile(r'subparent\s*=\s*"([^"]+)"')
FIELD_RE = re.compile(r"^\s+(\w+)\s*=\s*fields\.", re.M)


def load_schemas(path: Path) -> dict[str, set[str]]:
    """section name -> set of setting names, as the server registers them."""
    out: dict[str, set[str]] = {}
    for m in CLASS_RE.finditer(path.read_text()):
        sp = SUBPARENT_RE.search(m.group(2))
        if sp:
            out[sp.group(1)] = set(FIELD_RE.findall(m.group(2)))
    return out


def check(json_path: Path, sections: dict[str, set[str]]) -> list[str]:
    data = json.loads(json_path.read_text())
    if "settings" not in data:
        return [f"{json_path.name}: missing top-level 'settings' key"]
    errors: list[str] = []
    for key, value in data["settings"].items():
        if key not in sections:
            names = list(value) if isinstance(value, dict) else value
            errors.append(
                f"{json_path.name}: unknown section {key!r} "
                f"(known: {sorted(sections)}; it carried {names})"
            )
            continue
        if not isinstance(value, dict):
            continue
        if key == "USER_SOURCE":  # {<source name>: {...}} rather than a flat dict
            flat = {n for sub in value.values() if isinstance(sub, dict) for n in sub}
        else:
            flat = {n for n, v in value.items() if not isinstance(v, dict)}
        unknown = sorted(flat - sections[key])
        if unknown:
            errors.append(f"{json_path.name}: {key}: unknown setting(s) {unknown}")
    return errors


def main() -> int:
    errors = []
    errors += check(INIT / "domain_settings.json", load_schemas(SCHEMAS / "DomainSettings.py"))
    errors += check(INIT / "system_settings.json", load_schemas(SCHEMAS / "SystemSettings.py"))
    for e in errors:
        print(f"ERROR {e}")
    if not errors:
        print("init settings JSON: every section and setting exists in the server schemas")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
