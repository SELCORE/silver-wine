#!/usr/bin/env python3
"""Checks patches/ without a wine source or a mac. CI runs it on every push.

- every patch file parses (git apply --numstat)
- no added line calls plain setjmp/longjmp: on macos they change the signal mask of every thread, use _setjmp/_longjmp
- the edit lists in the build scripts and the exported files in patches/ are the same edits in the same order,
  so a new edit can't be pushed without exporting it. (only names: a changed edit still needs a new export)
- every edit has its entry in docs/PATCHES.md

  runtime/check-patches.py [folder of another checkout]
"""
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
errors = []


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
        return f.read()


def names(script, var):
    m = re.search(rf'^{var}="\n(.*?)^"', read(script), re.M | re.S)
    if not m:
        errors.append(f"{script}: no {var} list, was it renamed?")
        return []
    return [re.split(r"[ |]", line)[0] for line in m.group(1).split("\n") if line.strip()]


patches = sorted(glob.glob(os.path.join(ROOT, "patches", "**", "*.patch"), recursive=True))
if not patches:
    errors.append("patches/: nothing there")
for path in patches:
    rel = os.path.relpath(path, ROOT)
    r = subprocess.run(["git", "apply", "--numstat", path], cwd=ROOT, capture_output=True, text=True)
    if r.returncode or not r.stdout.strip():
        errors.append(f"{rel}: not a whole patch: {r.stderr.strip() or 'no changes in it'}")
    for no, line in enumerate(read(rel).split("\n"), 1):
        code = re.sub(r"/\*.*?(\*/|$)|//.*", "", line)
        if re.match(r"\+(?!\+\+ )(?!\s*\*)", line) and re.search(r"(?<![\w])(?:setjmp|longjmp)\s*\(", code):
            errors.append(f"{rel}:{no}: use _setjmp/_longjmp, the plain ones change every thread's signal mask on macos")

X86, ARM = "runtime/build-wine.sh", "runtime/build-wine-arm64.sh"
wine, dxmt = names(X86, "SILVER_EDITS"), names(X86, "SILVER_DXMT_EDITS")
arm_wine = names(ARM, "ARM64_EDITS") + names(ARM, "ARM64_FIXUPS")
arm_dxmt = names(ARM, "ARM64_DXMT_EDITS")
for folder, edits in (("x86_64/wine", wine), ("x86_64/dxmt", dxmt), ("arm64/wine", arm_wine), ("arm64/dxmt", arm_dxmt)):
    want = [f"{n:04d}-{e.removeprefix('silver_').replace('_', '-')}.patch" for n, e in enumerate(edits, 1)]
    have = sorted(os.path.basename(p) for p in patches if os.path.dirname(p) == os.path.join(ROOT, "patches", folder))
    for f in want:
        if f not in have:
            errors.append(f"patches/{folder}/{f}: missing, export again (patches/README.md)")
    for f in have:
        if f not in want:
            errors.append(f"patches/{folder}/{f}: no such edit in the script at this place, export again (patches/README.md)")
docs = read("docs/PATCHES.md")
for e in dict.fromkeys(wine + dxmt + arm_wine + arm_dxmt):
    if not re.search(rf"\b{e}\b", docs):
        errors.append(f"docs/PATCHES.md: nothing about {e}")

# A changed file outside a module's folder (a header, a library) needs a line in ARM64_ALSO_BUILT that says which
# modules built from it are packaged. The build dies without it, but only on the mac and after the fetch.
also = re.search(r'^ARM64_ALSO_BUILT="(.*?)"', read(ARM), re.M | re.S)
also = dict(line.split()[:2] for line in also.group(1).split("\n") if line.strip()) if also else {}
shared = {}
for kind in ("upstream", "own"):
    for path in sorted(p for p in patches if os.path.dirname(p) == os.path.join(ROOT, "patches", "arm64", kind, "wine")):
        for f, new in re.findall(r"^diff --git a/\S+ b/(\S+)\n(?:(?:new|old|deleted) .*\n)*index \w+\.\.(\w+)", read(os.path.relpath(path, ROOT)), re.M):
            if not re.match(r"(?:dlls|programs)/[^/]+/|server/", f):
                shared[f] = (new, os.path.relpath(path, ROOT))
for f, (new, rel) in sorted(shared.items()):
    if not also.get(f, "").startswith(new):
        errors.append(f"{rel}: changes {f}, ARM64_ALSO_BUILT in {ARM} has {also.get(f, 'no line')} for it and the patch makes {new}")

print("\n".join(errors) if errors else f"ok: {len(patches)} patches, {len(wine + dxmt)} x86_64 edits, {len(arm_wine + arm_dxmt)} arm64 edits")
sys.exit(1 if errors else 0)
