"""Read Swift field metadata out of a Mach-O and turn mangled type names into
text swift-demangle understands, by expanding symbolic references (0x01 direct
/ 0x02 indirect context descriptor) into the mangled name of their target.

Test-only: an independent reader (llvm-nm / llvm-objdump for symbols and
binds), so it doesn't share bugs with tools/spotifill.py."""

import os
import re
import struct
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
from spotifill import Slice  # noqa: E402  (only the load-command walker)


def _defined_symbols(path):
    out = subprocess.run(["llvm-nm", "--defined-only", path], capture_output=True, text=True, check=True).stdout
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms.setdefault(int(parts[0], 16), parts[2])
    return syms


def _binds(path):
    out = subprocess.run(["llvm-objdump", "--macho", "--dyld-info", path],
                         capture_output=True, text=True, check=True).stdout
    binds = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 7 and parts[4] == "bind":
            binds[int(parts[2], 16)] = parts[-1]
    return binds


def descriptor_to_mangling(sym):
    """`_$s7Fixture3BoxVMn` -> `7Fixture3BoxV`; `_$sSiMn` -> `Si`;
    protocol descriptors `_$s7Fixture1PMp` -> `7Fixture1PP`."""
    m = re.fullmatch(r"_\$s(.+)M([np])", sym)
    if not m:
        raise ValueError(f"not a context descriptor symbol: {sym}")
    return m.group(1) + ("P" if m.group(2) == "p" else "")


class SwiftImage:
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            self.buf = bytearray(f.read())
        self.sl = Slice(self.buf, 0)
        self.secs = self.sl.sections()
        self.syms = _defined_symbols(path)
        self.binds = _binds(path)

    def s32(self, va):
        return struct.unpack_from("<i", self.buf, self.sl.fileoff(va))[0]

    def u32(self, va):
        return struct.unpack_from("<I", self.buf, self.sl.fileoff(va))[0]

    def byte(self, va):
        return self.buf[self.sl.fileoff(va)]

    def raw_name(self, va):
        """Bytes of a mangled name, symbolic references kept as (kind, target)."""
        parts, p = [], va
        while True:
            c = self.byte(p)
            if c == 0:
                return parts
            if 1 <= c <= 0x17:
                target = p + 1 + self.s32(p + 1)
                parts.append((c, target))
                p += 5
            elif 0x18 <= c <= 0x1F:
                raise ValueError("absolute symbolic references are not used on arm64")
            else:
                parts.append(chr(c))
                p += 1

    def expand(self, va):
        """Mangled name with symbolic references spelled out ('$s' prefixed),
        or None if it contains a reference that can't be (e.g. 0x09 accessor)."""
        out = []
        for part in self.raw_name(va):
            if isinstance(part, str):
                out.append(part)
                continue
            kind, target = part
            if kind == 0x01:
                sym = self.syms.get(target)
            elif kind == 0x02:
                sym = self.binds.get(target) or self.syms.get(target)
            else:
                return None
            if sym is None:
                raise KeyError(f"symbolic reference to unknown address {target:#x}")
            out.append(descriptor_to_mangling(sym))
        return "$s" + "".join(out)

    def fields(self):
        """{type mangling: {field name: field type name va}} from __swift5_fieldmd."""
        addr, size, _ = self.secs[("__TEXT", "__swift5_fieldmd")]
        result, p = {}, addr
        while p < addr + size:
            type_name = p + self.s32(p)
            rec_size = struct.unpack_from("<H", self.buf, self.sl.fileoff(p + 10))[0]
            n = self.u32(p + 12)
            fields = {}
            for i in range(n):
                r = p + 16 + i * rec_size
                fname = r + 8 + self.s32(r + 8)
                tname = r + 4 + self.s32(r + 4)
                name = bytes(self.buf[self.sl.fileoff(fname):].split(b"\0", 1)[0]).decode()
                fields[name] = tname
            result[self.expand(type_name)] = fields
            p += 16 + n * rec_size
        return result


class Unsupported(ValueError):
    pass


def decode(image, va):
    """Decode a mangled type name into a tree with every substitution reference
    (`AA`, `AbD`, ...) replaced by a copy of the node it names, so two names
    that mean the same type compare equal however they were spelled.

    Covers the subset of the grammar that type-reference names use here, with
    the numbering rule verified against swiftc 5.8: symbolic context
    references, `Sg` and bound generics (`G`) are numbered; standard types,
    existentials, tuples, metatypes and functions are not. Independent of
    tools/spotifill.py on purpose. Raises Unsupported for anything else."""
    stack, subs = [], []
    MARK = object()

    def pop_list():
        items = []
        while stack and stack[-1] is not MARK:
            items.append(stack.pop())
        if not stack:
            raise Unsupported("list without a start marker")
        stack.pop()
        return tuple(reversed(items))

    parts = image.raw_name(va)
    k = 0
    while k < len(parts):
        part = parts[k]
        nxt = parts[k + 1] if k + 1 < len(parts) else None
        if not isinstance(part, str):
            kind, target = part
            if kind == 0x01:
                node = ("ref", image.syms.get(target, hex(target)))
            elif kind == 0x02:
                node = ("ref", image.binds.get(target) or image.syms.get(target, hex(target)))
            elif kind == 0x09:
                node = ("accessor", hex(target))
            else:
                raise Unsupported(f"symbolic reference kind {kind:#x}")
            stack.append(node)
            if kind in (0x01, 0x02):
                subs.append(node)
        elif part == "S":
            if nxt == "g":
                node = ("optional", stack.pop())
                stack.append(node)
                subs.append(node)
            elif isinstance(nxt, str) and nxt.isalpha():
                stack.append(("std", "S" + nxt))
            else:
                raise Unsupported(f"S{nxt!r}")
            k += 1
        elif part == "A":
            k += 1
            while True:
                if k >= len(parts) or not isinstance(parts[k], str) or not parts[k].isalpha():
                    raise Unsupported("substitution reference")
                c = parts[k]
                idx = ord(c.lower()) - ord("a")
                if idx >= len(subs):
                    raise Unsupported(f"substitution #{idx} of {len(subs)}")
                stack.append(subs[idx])
                if c.isupper():
                    break
                k += 1
        elif part == "y":
            stack.append(MARK)
        elif part == "_":
            if nxt == "p":  # existential: protocol list, opened by `_` after the first entry
                top = stack.pop()
                stack.append(MARK)
                stack.append(top)
                stack.append(("existential", pop_list()))
                k += 1
            else:  # list separator: the list started before the element below
                top = stack.pop()
                stack.append(MARK)
                stack.append(top)
        elif part == "t":
            stack.append(("tuple", pop_list()))
        elif part == "G":
            args = pop_list()
            node = ("generic", stack.pop(), args)
            stack.append(node)
            subs.append(node)
        elif part == "m":
            stack.append(("metatype", stack.pop()))
        elif part == "c":
            result = stack.pop()
            stack.append(("function", stack.pop(), result))
        elif part == "x":
            stack.append(("param", 0, 0))
        else:
            raise Unsupported(f"operator {part!r}")
        k += 1
    if len(stack) != 1 or stack[0] is MARK:
        raise Unsupported(f"{len(stack)} nodes left")
    return stack[0]
