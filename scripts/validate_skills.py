#!/usr/bin/env python3
"""Check every skills/*/SKILL.md has valid frontmatter (name matches folder, description present)."""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent / "skills"
errors = []
for d in sorted(p for p in root.iterdir() if p.is_dir()):
    f = d / "SKILL.md"
    if not f.exists():
        errors.append(f"{d.name}: missing SKILL.md"); continue
    m = re.match(r"^---\n(.*?)\n---\n", f.read_text(), re.S)
    if not m:
        errors.append(f"{d.name}: no frontmatter"); continue
    fm = dict(line.split(":", 1) for line in m.group(1).splitlines() if ":" in line)
    name, desc = fm.get("name", "").strip(), fm.get("description", "").strip()
    if name != d.name: errors.append(f"{d.name}: name '{name}' != folder")
    if not re.fullmatch(r"[a-z0-9-]{1,64}", name): errors.append(f"{d.name}: bad name")
    if not desc or len(desc) > 1024: errors.append(f"{d.name}: description missing or > 1024 chars")
    print(f"ok  {d.name}  ({len(desc)} chars)") if not any(e.startswith(d.name) for e in errors) else None
if errors:
    print("\n".join(errors)); sys.exit(1)
print(f"{len(list(root.iterdir()))} skills valid")
