#!/usr/bin/env python3
"""Explain a "jumped to NULL" crash of a spotifill-patched app.

Usage: crash_lookup.py CRASH.ips BINARY

BINARY is the app's main executable (patched or original: code addresses are
the same). When the faulting thread has pc == 0, the call that jumped there is
the instruction before lr; this follows it through the linker's branch
trampolines and __stubs to the GOT slot and prints the imported symbol.
Otherwise it prints the backtrace frames that fall inside BINARY.
"""
import json
import os
import re
import shutil
import subprocess
import sys

THEOS = os.environ.get("THEOS", os.path.expanduser("~/git/theos"))


def disasm(binary, start, count=1):
    out = subprocess.run(["llvm-objdump", "-d", "--no-show-raw-insn", f"--start-address={start:#x}",
                          f"--stop-address={start + 4 * count:#x}", binary], capture_output=True, text=True).stdout
    return [l.split(":", 1)[1].strip() for l in out.splitlines() if re.match(r"\s*[0-9a-f]+:\s", l)]


def text_vmaddr(binary):
    out = subprocess.run(["llvm-otool", "-l", binary], capture_output=True, text=True).stdout
    m = re.search(r"segname __TEXT\n\s+vmaddr (0x[0-9a-f]+)", out)
    return int(m.group(1), 16)


def got_slot(binary, addr):
    """Follow bl/b trampolines to a stub and return the GOT address it loads."""
    for _ in range(4):
        ins = disasm(binary, addr, 3)
        if ins and re.match(r"b\s+0x", ins[0]):
            addr = int(ins[0].split()[1], 16)
            continue
        m1 = re.match(r"adrp\s+x16, (0x[0-9a-f]+)", ins[0]) if ins else None
        m2 = re.search(r"ldr\s+x16, \[x16, #(0x[0-9a-f]+)\]", ins[1]) if len(ins) > 1 else None
        if m1 and m2:
            return int(m1.group(1), 16) + int(m2.group(1), 16)
        return None
    return None


def bind_for(binary, got):
    out = subprocess.run(["llvm-objdump", "--macho", "--dyld-info", binary], capture_output=True, text=True).stdout
    key = f"{got:#X}".replace("0X", "0x")
    for line in out.splitlines():
        p = line.split()
        if len(p) > 5 and p[2].lower() == key.lower():
            sym = next((t for t in reversed(p) if t.startswith("_")), p[-1])
            return p[6], sym
    return None, None


def demangle(sym):
    tool = shutil.which("swift-demangle") or os.path.join(THEOS, "toolchain/linux/iphone/bin/swift-demangle")
    if sym.startswith("_$s") and os.path.exists(tool):
        r = subprocess.run([tool, "--simplified", sym[1:]], capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout.strip().split(" ---> ")[-1]
    return sym


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    ips, binary = sys.argv[1:]
    raw = open(ips).read()
    body = json.loads(raw.split("\n", 1)[1])
    name = os.path.basename(binary)
    image = next(i for i in body["usedImages"] if i.get("name") == name)
    slide_base = image["base"]
    vm = text_vmaddr(binary)
    thread = body["threads"][body["faultingThread"]]
    st = thread["threadState"]
    exc = body.get("exception", {})
    print(f"{exc.get('type')} {exc.get('subtype', '')}")

    def to_vm(runtime):
        return runtime - slide_base + vm

    pc, lr = st["pc"]["value"], st["lr"]["value"]
    if pc == 0 and slide_base <= lr < slide_base + image.get("size", 1 << 40):
        call = to_vm(lr) - 4
        ins = disasm(binary, call)[0]
        print(f"jumped to NULL from {call:#x}: {ins}")
        got = None
        if ins.startswith("bl"):
            got = got_slot(binary, int(ins.split()[1], 16))
        elif ins.startswith("blr"):
            prev = disasm(binary, call - 8, 2)
            m1 = re.match(r"adrp\s+(x\d+), (0x[0-9a-f]+)", prev[0])
            m2 = re.search(r"ldr\s+x\d+, \[x\d+, #(0x[0-9a-f]+)\]", prev[1])
            if m1 and m2:
                got = int(m1.group(2), 16) + int(m2.group(1), 16)
        if got:
            lib, sym = bind_for(binary, got)
            print(f"GOT {got:#x} -> {lib}: {sym}\n  {demangle(sym)}")
        else:
            print("could not resolve the call target to an import")
        return
    print("not a NULL call; frames in", name)
    for i, f in enumerate(thread["frames"][:25]):
        if f["imageIndex"] < len(body["usedImages"]) and body["usedImages"][f["imageIndex"]].get("name") == name:
            print(f"  {i:2} {vm + f['imageOffset']:#x}")


if __name__ == "__main__":
    main()
