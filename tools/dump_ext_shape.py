#!/usr/bin/env python3
"""Decode NonUniqueExtendedExistentialTypeShape records in a thin arm64 Mach-O.

Usage: dump_ext_shape.py <binary> <vmaddr> [<vmaddr> ...]
"""
import struct
import sys

KINDS = {0: "Protocol", 1: "SameType", 2: "BaseClass", 3: "SameConformance",
         4: "SameShape", 5: "InvertedProtocols", 0x1F: "Layout"}
SPECIAL = {0: "None", 1: "Class", 2: "Metatype", 3: "ExplicitLayout"}


def main():
    path, addrs = sys.argv[1], [int(a, 16) for a in sys.argv[2:]]
    d = open(path, "rb").read()
    # vmaddr -> file offset via __TEXT (assumes __TEXT fileoff 0, true for app binaries)
    ncmds = struct.unpack_from("<I", d, 16)[0]
    off, base = 32, 0
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", d, off)
        if cmd == 0x19 and d[off + 8:off + 24].rstrip(b"\0") == b"__TEXT":
            base = struct.unpack_from("<Q", d, off + 24)[0]
        off += size
    globals()['base'] = base
    f = lambda va: va - base
    s32 = lambda o: struct.unpack_from("<i", d, o)[0]
    rel = lambda o: o + s32(o)
    cstr = lambda o: d[o:d.index(b"\0", o)]

    def reqs(o, n):
        for _ in range(n):
            flags = struct.unpack_from("<I", d, o)[0]
            kind = KINDS.get(flags & 0x1F, hex(flags & 0x1F))
            param = cstr(rel(o + 4))
            val = s32(o + 8)
            extra = ""
            if kind == "Protocol":
                tgt = o + 8 + (val & ~3)
                extra = f"proto @{tgt + base:#x} indirect={val & 1} objc={(val >> 1) & 1}"
            elif kind == "SameType":
                extra = f"type={cstr(rel(o + 8))!r}"
            elif kind == "InvertedProtocols":
                extra = f"param={val & 0xffff} inverted={val >> 16:#x}"
            else:
                extra = f"value={val:#x}"
            print(f"      {kind:18} flags={flags:#x} param={param!r} {extra}")
            o += 12
        return o

    for va in addrs:
        o = f(va)
        flags = struct.unpack_from("<I", d, o + 4)[0]
        print(f"== shape @ {va:#x}: flags={flags:#x} special={SPECIAL.get(flags & 0xff)} "
              f"gensig={bool(flags & 0x100)} typeexpr={bool(flags & 0x200)} "
              f"vwt={bool(flags & 0x400)} implReq={bool(flags & 0x800)} implGen={bool(flags & 0x1000)}")
        print(f"   existential type: {cstr(rel(o + 8))!r}")
        p = o + 12
        np_, nr, nk, _ = struct.unpack_from("<HHHH", d, p); p += 8
        print(f"   req sig: params={np_} reqs={nr} keyargs={nk}")
        # Trailing objects, in order: TypeExpression, SuggestedValueWitnesses,
        # GenSigHeader, params (req sig then gen sig), requirements (req then gen).
        if flags & 0x200:
            print(f"   type expression: {cstr(rel(p))!r}"); p += 4
        if flags & 0x400:
            p += 4
        gp = gr = 0
        if flags & 0x100:
            gp, gr, gk, _ = struct.unpack_from("<HHHH", d, p); p += 8
            print(f"   gen sig: params={gp} reqs={gr} keyargs={gk}")
        nparams = (0 if flags & 0x800 else np_) + (gp if flags & 0x100 and not flags & 0x1000 else 0)
        p += (nparams + 3) & ~3
        print("   req sig requirements:")
        p = reqs(p, nr)
        if gr:
            print("   gen sig requirements:")
            reqs(p, gr)

if __name__ == "__main__":
    main()
