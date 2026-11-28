#!/usr/bin/env python3
"""List the symbols a Mach-O binary imports that a given iOS SDK does not export.

Usage: missing_symbols.py <sdk-dir> <binary> [<binary> ...]

<sdk-dir> is an iPhoneOS*.sdk containing .tbd stubs (e.g. from theos/sdks).
Imports are read with `llvm-nm -m -u`. Libraries referenced via @rpath /
@executable_path / @loader_path are app-internal and skipped.
"""
import os
import re
import subprocess
import sys
from collections import defaultdict

ARCH = "arm64-ios"
SYMBOL_KEYS = ("symbols", "weak-symbols", "thread-local-symbols",
               "objc-classes", "objc-eh-types", "objc-ivars")


def _parse_list(text, start):
    """Parse a YAML flow list `[ a, b, ... ]` beginning at text[start] == '['."""
    end = text.index("]", start)
    body = text[start + 1:end]
    return [s.strip().strip("'\"") for s in body.split(",") if s.strip()], end


def parse_tbd(path):
    """Yield (install_name, reexported_libs, symbols) for every document in a .tbd."""
    with open(path, encoding="utf-8", errors="replace") as f:
        data = f.read()
    for doc in re.split(r"^--- ", data, flags=re.M):
        m = re.search(r"^install-name:\s*'?([^'\n]+)'?", doc, re.M)
        if not m:
            continue
        install = m.group(1).strip()
        reexp, syms = set(), set()
        # Walk every "- targets: [...]" entry and the keys that follow it.
        for tm in re.finditer(r"targets:\s*\[", doc):
            targets, pos = _parse_list(doc, tm.end() - 1)
            pos += 1  # skip the closing bracket
            nxt = re.search(r"targets:\s*\[|^\S", doc[pos:], re.M)
            block = doc[pos:pos + nxt.start()] if nxt else doc[pos:]
            if ARCH not in targets:
                continue
            for km in re.finditer(r"([a-z-]+):\s*\[", block):
                key = km.group(1)
                items, _ = _parse_list(block, km.end() - 1)
                if key == "libraries":
                    reexp.update(items)
                elif key in ("objc-classes",):
                    for c in items:
                        syms.update((f"_OBJC_CLASS_$_{c}", f"_OBJC_METACLASS_$_{c}"))
                elif key == "objc-eh-types":
                    syms.update(f"_OBJC_EHTYPE_$_{c}" for c in items)
                elif key == "objc-ivars":
                    syms.update(f"_OBJC_IVAR_$_{c}" for c in items)
                elif key in SYMBOL_KEYS:
                    syms.update(items)
        yield install, reexp, syms


def load_sdk(sdk):
    libs, reexports = {}, {}
    for root, _, files in os.walk(sdk):
        for fn in files:
            if fn.endswith(".tbd") and os.path.isfile(os.path.join(root, fn)):
                for install, reexp, syms in parse_tbd(os.path.join(root, fn)):
                    libs.setdefault(install, set()).update(syms)
                    reexports.setdefault(install, set()).update(reexp)
    cache = {}

    def exported(install):
        if install in cache:
            return cache[install]
        cache[install] = set()  # cycle guard
        out = set(libs.get(install, ()))
        for r in reexports.get(install, ()):
            out |= exported(r)
        cache[install] = out
        return out

    return libs, exported


def imports(binary):
    """Return {install_name: [(symbol, weak)]} using the binary's load commands."""
    otool = subprocess.run(["llvm-otool", "-L", binary], capture_output=True, text=True).stdout
    names = [l.strip().split(" (")[0] for l in otool.splitlines()[1:] if l.strip()]
    by_short = {}
    for n in names:
        short = os.path.basename(n)
        short = re.sub(r"\.dylib$", "", short)
        short = re.sub(r"\.[A-Z]$|\.\d+$", "", short)  # libobjc.A, libz.1
        by_short[short] = n
    nm = subprocess.run(["llvm-nm", "-m", "-u", binary], capture_output=True, text=True).stdout
    out = defaultdict(list)
    for line in nm.splitlines():
        m = re.match(r"\s*\(undefined\) (weak )?external (\S+) \(from ([^)]+)\)", line)
        if m:
            lib = by_short.get(m.group(3), m.group(3))
            out[lib].append((m.group(2), bool(m.group(1))))
    return names, out


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    sdk, binaries = sys.argv[1], sys.argv[2:]
    libs, exported = load_sdk(sdk)
    for binary in binaries:
        names, imps = imports(binary)
        print(f"### {binary}")
        absent = [n for n in names if not n.startswith("@") and n not in libs]
        for n in absent:
            print(f"  library missing on target OS: {n} ({len(imps.get(n, []))} symbols used)")
        total = 0
        for lib in sorted(imps):
            if lib.startswith("@") or lib not in libs and lib not in absent:
                continue
            have = exported(lib)
            miss = sorted((s, w) for s, w in imps[lib] if s not in have)
            if not miss:
                continue
            strong = [s for s, w in miss if not w]
            weak = [s for s, w in miss if w]
            total += len(strong)
            print(f"  {lib}: {len(strong)} strong, {len(weak)} weak missing")
            for s in strong:
                print(f"    STRONG {s}")
            for s in weak:
                print(f"    weak   {s}")
        print(f"  => {total} strong missing symbols (crash at launch)\n")


if __name__ == "__main__":
    main()
