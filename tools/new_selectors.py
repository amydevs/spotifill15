#!/usr/bin/env python3
"""Find Objective-C selectors an app calls that only exist in a newer SDK.

Usage: new_selectors.py <old-sdk> <new-sdk> <binary> [<binary> ...]

Selectors are collected from the public framework headers of both SDKs
(methods + property getters/setters). A selector counts as "new" if it is
declared somewhere in <new-sdk> and nowhere in <old-sdk>. Each binary's
__objc_methname strings are matched against that set; selectors the binary
also implements itself are reported separately (usually overrides/delegate
methods the system calls, which are harmless on the old OS).
"""
import os
import re
import subprocess
import sys
import tempfile
from collections import defaultdict

CONTAINER = re.compile(r"^\s*@(interface|protocol)\s+(\w+)(?:\s*\(\s*(\w*)\s*\))?")
METHOD_START = re.compile(r"^\s*([-+])\s*\(")
PROPERTY = re.compile(r"^\s*@property\s*(\(([^)]*)\))?(.*?);", re.S)


def strip_comments(src):
    src = re.sub(r"/\*.*?\*/", " ", src, flags=re.S)
    return re.sub(r"//[^\n]*", "", src)


def method_selector(decl):
    """'- (void)foo:(int)a bar:(id)b NS_X(...)' -> 'foo:bar:'"""
    decl = re.sub(r"^\s*[-+]\s*", "", decl)
    # Drop parenthesised types (may nest, e.g. blocks).
    out, depth = [], 0
    for ch in decl:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        elif depth == 0:
            out.append(ch)
    flat = "".join(out)
    parts = re.findall(r"(\w+)\s*:", flat)
    if parts:
        return "".join(p + ":" for p in parts)
    m = re.match(r"\s*(\w+)", flat)
    return m.group(1) if m else None


def property_selectors(attrs, rest):
    attrs = attrs or ""
    name = re.findall(r"(\w+)\s*(?:\b[A-Z_]+\s*(?:\([^)]*\))?\s*)*$", rest.strip())
    toks = re.findall(r"\w+", rest)
    # Property name: last identifier before any trailing ALL_CAPS macros.
    ident = None
    for t in reversed(toks):
        if not re.fullmatch(r"[A-Z0-9_]+", t) and t not in ("ios", "macos", "tvos", "watchos"):
            ident = t
            break
    if not ident:
        return []
    g = re.search(r"getter\s*=\s*(\w+)", attrs)
    s = re.search(r"setter\s*=\s*(\w+:)", attrs)
    sels = [g.group(1) if g else ident]
    if "readonly" not in attrs:
        sels.append(s.group(1) if s else f"set{ident[0].upper()}{ident[1:]}:")
    return sels


def header_selectors(sdk):
    """Return {selector: set('Container (File.h)')}."""
    out = defaultdict(set)
    for root, _, files in os.walk(os.path.join(sdk, "System/Library/Frameworks")):
        for fn in files:
            if not fn.endswith(".h"):
                continue
            path = os.path.join(root, fn)
            if not os.path.isfile(path):
                continue
            fw = re.search(r"/(\w+)\.framework/", path)
            where_fw = fw.group(1) if fw else "?"
            with open(path, encoding="utf-8", errors="replace") as f:
                src = strip_comments(f.read())
            container = "?"
            lines = src.split("\n")
            i = 0
            while i < len(lines):
                line = lines[i]
                cm = CONTAINER.match(line)
                if cm:
                    container = cm.group(2) + (f"({cm.group(3)})" if cm.group(3) else "")
                    if cm.group(1) == "protocol":
                        container = "<" + cm.group(2) + ">"
                if METHOD_START.match(line) or line.lstrip().startswith("@property"):
                    decl = line
                    while ";" not in decl and i + 1 < len(lines):
                        i += 1
                        decl += " " + lines[i]
                    decl = decl.split(";")[0] + ";"
                    if METHOD_START.match(decl):
                        sel = method_selector(decl.rstrip(";"))
                        sels = [sel] if sel else []
                    else:
                        pm = PROPERTY.match(decl)
                        sels = property_selectors(pm.group(2), pm.group(3)) if pm else []
                    for s in sels:
                        out[s].add(f"{where_fw}.{container}")
                i += 1
    return out


def section_strings(binary, seg, sect):
    with tempfile.TemporaryDirectory() as d:
        dst = os.path.join(d, "sect")
        r = subprocess.run(["llvm-objcopy", f"--dump-section={seg},{sect}={dst}", binary, os.path.join(d, "o")],
                           capture_output=True)
        if r.returncode or not os.path.exists(dst):
            return set()
        with open(dst, "rb") as f:
            data = f.read()
    return {s.decode("utf-8", "replace") for s in data.split(b"\0") if s}


def linked_frameworks(binary):
    out = subprocess.run(["llvm-otool", "-L", binary], capture_output=True, text=True).stdout
    return set(re.findall(r"/(\w+)\.framework/", out))


def implemented_selectors(binary):
    """Selectors the binary defines in its own ObjC method lists."""
    out = subprocess.run(["llvm-objdump", "--macho", "--objc-meta-data", binary],
                         capture_output=True, text=True).stdout
    return set(re.findall(r"^\s+name\s+0x[0-9a-f]+\s+(\S+)", out, re.M))


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    old_sdk, new_sdk, binaries = sys.argv[1], sys.argv[2], sys.argv[3:]
    old = header_selectors(old_sdk)
    new = header_selectors(new_sdk)
    added = {s: w for s, w in new.items() if s not in old}
    print(f"# {len(added)} selectors declared in {os.path.basename(new_sdk)} but not {os.path.basename(old_sdk)}\n")
    for binary in binaries:
        used = section_strings(binary, "__TEXT", "__objc_methname")
        impl = implemented_selectors(binary)
        linked = linked_frameworks(binary)
        hits = []
        for s in sorted(used):
            if s not in added:
                continue
            # Keep only declarations from frameworks this binary actually links.
            where = {w for w in added[s] if w.split(".")[0] in linked}
            if where:
                added[s] = where
                hits.append(s)
        # Protocol-only selectors are methods the *system* calls on the app's
        # delegates; an older OS simply never calls them.
        proto = [s for s in hits if all(".<" in w for w in added[s])]
        hits = [s for s in hits if s not in proto]
        called = [s for s in hits if s not in impl]
        overridden = [s for s in hits if s in impl] + proto
        print(f"### {binary}")
        print(f"  {len(used)} selector strings, {len(impl)} implemented by the binary")
        print(f"  {len(called)} new-API selectors called (not implemented locally):")
        for s in called:
            print(f"    CALL  {s:60} {', '.join(sorted(added[s]))}")
        print(f"  {len(overridden)} new-API selectors the binary also implements (delegate/protocol methods or overrides: harmless):")
        for s in overridden:
            print(f"    IMPL  {s:60} {', '.join(sorted(added[s]))}")
        print()


if __name__ == "__main__":
    main()
