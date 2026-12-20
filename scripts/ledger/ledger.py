#!/usr/bin/env python3
"""Validate and render the ledger (ledger/ledger.yaml), and list closable entries.

  ledger.py validate [LEDGER]
  ledger.py render [LEDGER] --out FILE.html
  ledger.py closable [LEDGER] --patches PATCHES_TSV...
  ledger.py close [LEDGER] --id ID... --reason TEXT [--date YYYY-MM-DD]

An entry is closable when every patch it names is recorded as "merged" in a
patches.tsv written by scripts/build/prepare.sh (the patch reverse-applies,
so upstream has it). PR-based entries are checked by the watch, which then
runs `close`: it sets status to closed and adds closed/closed_reason, editing
the lines in place so the comments in the file stay.

SPDX-License-Identifier: MIT
"""

import argparse
import datetime
import html
import json
import sys
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    sys.exit("ledger.py needs PyYAML (python3-yaml)")

ROOT = Path(__file__).resolve().parents[2]
DEFAULT = ROOT / "ledger" / "ledger.yaml"
TIERS = {0, 1, 2, 3, 4, "own"}
KINDS = {"tree", "feed", "patch", "config", "device"}
STATUSES = {"open", "closed"}
REQUIRED = ("id", "tier", "kind", "source", "used_by", "reason", "upstream",
            "upstream_check", "drop_when", "status", "opened")


def load(path):
    data = yaml.safe_load(Path(path).read_text(encoding="utf-8")) or {}
    entries = data.get("entries")
    if not isinstance(entries, list):
        raise ValueError(f"{path}: 'entries' must be a list")
    return entries


def validate(entries, root=ROOT):
    errors = []
    seen = set()
    builds = {p.name for p in (root / "builds").iterdir()
              if p.is_dir() and not p.name.startswith("_")} if (root / "builds").is_dir() else set()
    for n, e in enumerate(entries, 1):
        where = f"entry {n} ({e.get('id', '?')})"
        for key in REQUIRED:
            if key not in e or e[key] in (None, "", []):
                errors.append(f"{where}: missing {key}")
        if e.get("id") in seen:
            errors.append(f"{where}: duplicate id")
        seen.add(e.get("id"))
        if e.get("tier") not in TIERS:
            errors.append(f"{where}: tier must be one of 0-4 or own")
        if e.get("kind") not in KINDS:
            errors.append(f"{where}: kind must be one of {sorted(KINDS)}")
        if e.get("status") not in STATUSES:
            errors.append(f"{where}: status must be open or closed")
        if not isinstance(e.get("opened"), datetime.date):
            errors.append(f"{where}: opened must be a date (YYYY-MM-DD)")
        src = e.get("source") or {}
        if not isinstance(src, dict) or not (src.get("repo") or src.get("patch")):
            errors.append(f"{where}: source needs repo or patch")
        if isinstance(src, dict) and src.get("patch") and not (root / src["patch"]).is_file():
            errors.append(f"{where}: patch {src['patch']} does not exist")
        for b in e.get("used_by") or []:
            if builds and b not in builds:
                errors.append(f"{where}: used_by names unknown build {b}")
        if e.get("status") == "closed" and not isinstance(e.get("closed"), datetime.date):
            errors.append(f"{where}: a closed entry needs closed (YYYY-MM-DD)")
        check = str(e.get("upstream_check", ""))
        if not (check == "manual" or check.startswith("pr: https://") or check.startswith("patch: ")):
            errors.append(f"{where}: upstream_check must be manual, 'pr: URL' or 'patch: PATH'")
    return errors


def closable(entries, patch_files):
    merged = set()
    for f in patch_files:
        for line in Path(f).read_text(encoding="utf-8").splitlines():
            parts = line.split("\t")
            if len(parts) == 2 and parts[1] == "merged":
                merged.add(parts[0])
    out = []
    for e in entries:
        if e.get("status") != "open":
            continue
        check = str(e.get("upstream_check", ""))
        if check.startswith("patch: ") and check[len("patch: "):] in merged:
            out.append(e["id"])
    return out


def close(path, ids, reason, date):
    """Close entries by editing their lines; returns the ids it closed."""
    lines = Path(path).read_text(encoding="utf-8").splitlines(keepends=True)
    out, current, closed = [], None, []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("- id:"):
            current = stripped[len("- id:"):].strip()
        if current in ids and stripped == "status: open":
            indent = line[: len(line) - len(line.lstrip())]
            out.append(f"{indent}status: closed\n")
            out.append(f"{indent}closed: {date}\n")
            out.append(f"{indent}closed_reason: {json.dumps(reason, ensure_ascii=False)}\n")
            closed.append(current)
            continue
        out.append(line)
    Path(path).write_text("".join(out), encoding="utf-8")
    return closed


def render(entries):
    cols = ("id", "tier", "kind", "used_by", "reason", "upstream", "drop_when", "status", "opened")
    rows = []
    for e in entries:
        cells = []
        for c in cols:
            v = e.get(c, "")
            if isinstance(v, list):
                v = ", ".join(map(str, v))
            cells.append(f"<td>{html.escape(str(v))}</td>")
        rows.append("<tr>" + "".join(cells) + "</tr>")
    open_count = sum(1 for e in entries if e.get("status") == "open")
    return (
        "<!DOCTYPE html>\n<html lang=\"ja\"><head><meta charset=\"utf-8\"><title>ledger</title></head><body>\n"
        f"<h1>台帳</h1><p>開いている取り込み: {open_count}</p>\n<table border=\"1\">\n<tr>"
        + "".join(f"<th>{c}</th>" for c in cols) + "</tr>\n" + "\n".join(rows)
        + "\n</table></body></html>\n"
    )


def main(argv=None):
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("validate", "render", "closable", "close"):
        p = sub.add_parser(name)
        p.add_argument("ledger", nargs="?", default=str(DEFAULT))
        if name == "render":
            p.add_argument("--out", required=True)
        if name == "closable":
            p.add_argument("--patches", nargs="+", required=True)
        if name == "close":
            p.add_argument("--id", nargs="+", required=True)
            p.add_argument("--reason", required=True)
            p.add_argument("--date", default=datetime.date.today().isoformat())
    args = ap.parse_args(argv)
    entries = load(args.ledger)
    errors = validate(entries)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    if args.cmd == "validate":
        print(f"ledger ok: {len(entries)} entries, "
              f"{sum(1 for e in entries if e['status'] == 'open')} open")
    elif args.cmd == "render":
        Path(args.out).write_text(render(entries), encoding="utf-8")
    elif args.cmd == "closable":
        for i in closable(entries, args.patches):
            print(i)
    elif args.cmd == "close":
        unknown = set(args.id) - {e["id"] for e in entries if e["status"] == "open"}
        if unknown:
            print(f"not open entries: {' '.join(sorted(unknown))}", file=sys.stderr)
            return 1
        for i in close(args.ledger, set(args.id), args.reason, args.date):
            print(i)
        errors = validate(load(args.ledger))
        if errors:
            print("\n".join(errors), file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
