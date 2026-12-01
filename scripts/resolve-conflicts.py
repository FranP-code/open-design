#!/usr/bin/env python3
"""Resolve cherry-pick conflicts of the fork patch onto a new upstream release.

Run inside the repo while a cherry-pick is stopped on conflicts. The patch only ADDS
things (i18n keys, an import, a component next to <AppInner />), so every conflict is
resolved by keeping both sides: upstream (ours) first, then the patch's lines (theirs).

Special case: when the patch's side re-states an upstream line it wraps or sits next to
(e.g. `<AppInner />` while upstream changed that line), the patch's copy of the
re-stated line is dropped, so upstream's version wins and the patch's additions stay.

Exits 1 (and leaves the files untouched) when a conflict is a delete/modify or binary
conflict, or when markers remain: those need a person.
"""
import re
import subprocess
import sys

status = subprocess.check_output(["git", "status", "--porcelain"], text=True).splitlines()
unmerged = [l for l in status if l[:2] in ("UU", "AA", "DU", "UD", "AU", "UA", "DD")]
if any(l[:2] != "UU" for l in unmerged):
    sys.exit("non-content conflict (delete/modify or add/add): " + ", ".join(unmerged))

pat = re.compile(r"^<<<<<<< [^\n]*\n(.*?)^=======\n(.*?)^>>>>>>> [^\n]*\n", re.S | re.M)
JSX_TAG = re.compile(r"<([A-Z][A-Za-z0-9]*)\b")

def merge(m):
    ours, theirs = m.group(1), m.group(2)
    ours_tags = set(JSX_TAG.findall(ours))
    keep = []
    for line in theirs.splitlines(True):
        tags = JSX_TAG.findall(line)
        # a patch line that only re-states an upstream JSX element (upstream changed it)
        if tags and all(t in ours_tags for t in tags) and "Fork patch" not in line:
            continue
        keep.append(line)
    return ours + "".join(keep)

files = [l[3:] for l in unmerged]
new = {}
for f in files:
    try:
        src = open(f, encoding="utf-8").read()
    except UnicodeDecodeError:
        sys.exit(f"binary conflict: {f}")
    out, n = pat.subn(merge, src)
    if "<<<<<<<" in out or ">>>>>>>" in out:
        sys.exit(f"unresolved markers left in {f}")
    new[f] = (out, n)
for f, (out, n) in new.items():
    open(f, "w", encoding="utf-8").write(out)
    print(f"resolved {n} hunk(s): {f}")
