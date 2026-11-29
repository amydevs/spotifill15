#!/usr/bin/env python3
"""spotifill: make a decrypted iOS 16+ Spotify IPA installable and launchable on iOS 15.

Usage:
  spotifill.py IN.ipa -o OUT.ipa [--sdk iPhoneOS15.6.sdk] [--dylib build/libspotifill.dylib]
               [--min-os 15.0] [--keep-extensions] [--sign [--ldid PATH]] [--dry-run]

For every Mach-O in the app it:
  * lowers LC_BUILD_VERSION / LC_VERSION_MIN_IPHONEOS minos,
  * rewrites the chained-fixup import table in place:
      - imports the target SDK lacks but libspotifill exports -> bound to libspotifill,
      - imports that moved to another library the binary already loads -> rebound there
        (e.g. NSMachPort: CoreFoundation on iOS 16, Foundation on iOS 15),
      - anything else missing -> marked weak (resolves to NULL instead of aborting dyld),
  * turns strong loads of libraries the SDK lacks into weak loads,
  * adds an LC_LOAD_DYLIB for @executable_path/Frameworks/libspotifill.dylib if needed.
Then it bundles the dylib, sets MinimumOSVersion in every Info.plist, drops app
extensions / the Watch app and repacks the IPA. Signing is optional (--sign uses
ldid and keeps the app's entitlements); TrollStore and sideloaders re-sign anyway.
"""
import argparse
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from missing_symbols import load_sdk  # noqa: E402

THEOS = os.environ.get("THEOS", os.path.expanduser("~/git/theos"))
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
POLYFILL_INSTALL_NAME = "@executable_path/Frameworks/libspotifill.dylib"
PUBLIC_PREFIXES = ("/usr/lib/", "/System/Library/Frameworks/")
# Symbols iOS 15 has, but that must go to libspotifill anyway (it forwards to the
# originals): constrained-existential-aware type lookup and casts.
OVERRIDES = {
    "_swift_dynamicCast",
    "_swift_getTypeByMangledNameInContext",
    "_swift_getTypeByMangledNameInContextInMetadataState",
}

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC, FAT_MAGIC_64 = 0xCAFEBABE, 0xCAFEBABF
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x80000023
DYLIB_CMDS = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB}
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_IPHONEOS = 0x25
LC_DYLD_CHAINED_FIXUPS = 0x80000034
LC_DYLD_INFO, LC_DYLD_INFO_ONLY = 0x22, 0x80000022
ZEROFILL_TYPES = {0x1, 0xC, 0x12}


def encode_version(v):
    parts = [int(x) for x in v.split(".")] + [0, 0]
    return (parts[0] << 16) | (parts[1] << 8) | parts[2]


def decode_version(n):
    return f"{n >> 16}.{(n >> 8) & 0xFF}.{n & 0xFF}"


class Slice:
    """A thin 64-bit Mach-O inside a mutable bytearray."""

    def __init__(self, buf, base):
        self.buf, self.base = buf, base
        magic, _, _, self.filetype, self.ncmds, self.sizeofcmds, _, _ = struct.unpack_from("<8I", buf, base)
        if magic != MH_MAGIC_64:
            raise ValueError("not a 64-bit little-endian Mach-O")
        self._segs = self.segments()

    def u32(self, off):
        return struct.unpack_from("<I", self.buf, self.base + off)[0]

    def put_u32(self, off, v):
        struct.pack_into("<I", self.buf, self.base + off, v)

    def commands(self):
        off = 32
        for _ in range(self.ncmds):
            cmd, size = struct.unpack_from("<II", self.buf, self.base + off)
            yield off, cmd, size
            off += size

    def dylibs(self):
        """[(cmd_offset, cmd, install_name)] in ordinal order (ordinal = index + 1)."""
        out = []
        for off, cmd, size in self.commands():
            if cmd in DYLIB_CMDS:
                name_off = self.u32(off + 8)
                raw = bytes(self.buf[self.base + off + name_off:self.base + off + size])
                out.append((off, cmd, raw.split(b"\0")[0].decode()))
        return out

    def header_room(self):
        """Bytes available after the load commands before the first section's data."""
        first = None
        for off, cmd, _ in self.commands():
            if cmd != LC_SEGMENT_64:
                continue
            nsects = self.u32(off + 64)
            for i in range(nsects):
                s = off + 72 + 80 * i
                sect_off = self.u32(s + 48)
                sect_type = self.u32(s + 64) & 0xFF
                if sect_off and sect_type not in ZEROFILL_TYPES:
                    first = sect_off if first is None else min(first, sect_off)
        return (first or 0) - (32 + self.sizeofcmds)

    def add_dylib(self, name, cmd=LC_LOAD_DYLIB):
        raw = name.encode() + b"\0"
        size = (24 + len(raw) + 7) & ~7
        if self.header_room() < size:
            raise RuntimeError("not enough header padding to add a load command")
        at = self.base + 32 + self.sizeofcmds
        if any(self.buf[at:at + size]):
            raise RuntimeError("header padding is not zero-filled")
        lc = struct.pack("<6I", cmd, size, 24, 2, 0x10000, 0x10000) + raw
        self.buf[at:at + size] = lc.ljust(size, b"\0")
        self.ncmds += 1
        self.sizeofcmds += size
        struct.pack_into("<II", self.buf, self.base + 16, self.ncmds, self.sizeofcmds)
        return len(self.dylibs())  # ordinal of the new library

    def sections(self):
        """{(segname, sectname): (vmaddr, size, fileoff)}"""
        out = {}
        for off, cmd, _ in self.commands():
            if cmd != LC_SEGMENT_64:
                continue
            for i in range(self.u32(off + 64)):
                s = self.base + off + 72 + 80 * i
                sect = bytes(self.buf[s:s + 16]).rstrip(b"\0").decode()
                seg = bytes(self.buf[s + 16:s + 32]).rstrip(b"\0").decode()
                addr, size = struct.unpack_from("<QQ", self.buf, s + 32)
                out[(seg, sect)] = (addr, size, struct.unpack_from("<I", self.buf, s + 48)[0])
        return out

    def segments(self):
        segs = []
        for off, cmd, _ in self.commands():
            if cmd == LC_SEGMENT_64:
                vm, vs, fo, fs = struct.unpack_from("<QQQQ", self.buf, self.base + off + 24)
                segs.append((vm, fo, fs))
        return segs

    def fileoff(self, va):
        for vm, fo, fs in self._segs:
            if vm <= va < vm + fs:
                return self.base + fo + (va - vm)
        raise KeyError(hex(va))

    def chained_fixups(self):
        for off, cmd, _ in self.commands():
            if cmd == LC_DYLD_CHAINED_FIXUPS:
                return self.u32(off + 8)
            if cmd in (LC_DYLD_INFO, LC_DYLD_INFO_ONLY):
                raise NotImplementedError("opcode-based binds (LC_DYLD_INFO) are not supported yet")
        return None


def bound_slot(sl, symbol):
    """Address of the first pointer the chained fixups bind to `symbol`, or None.
    Supports DYLD_CHAINED_PTR_64 / _64_OFFSET (bind bit 63, ordinal in the low 24
    bits, next delta in bits 51..62 in 4-byte strides)."""
    dataoff = sl.chained_fixups()
    if dataoff is None:
        return None
    imports = Imports(sl, dataoff)
    wanted = {i for i, _, _, name in imports if name == symbol}
    if not wanted:
        return None
    h = sl.base + dataoff
    starts = h + struct.unpack_from("<I", sl.buf, h + 4)[0]
    seg_count = struct.unpack_from("<I", sl.buf, starts)[0]
    text_vm = next(vm for vm, fo, fs in sl._segs if fo == 0 and fs > 0)
    for k in range(seg_count):
        seg_off = struct.unpack_from("<I", sl.buf, starts + 4 + 4 * k)[0]
        if not seg_off:
            continue
        si = starts + seg_off
        _, page_size, fmt, segment_offset, _, page_count = struct.unpack_from("<IHHQIH", sl.buf, si)
        if fmt not in (2, 6):
            continue
        for page in range(page_count):
            first = struct.unpack_from("<H", sl.buf, si + 22 + 2 * page)[0]
            if first == 0xFFFF:
                continue
            va = text_vm + segment_offset + page * page_size + first
            while True:
                raw = struct.unpack_from("<Q", sl.buf, sl.fileoff(va))[0]
                if raw >> 63 and (raw & 0xFFFFFF) in wanted:
                    return va
                nxt = (raw >> 51) & 0xFFF
                if not nxt:
                    break
                va += 4 * nxt
    return None


def _arm64_adrp(rd, pc, target):
    imm = (target >> 12) - (pc >> 12)
    return 0x90000000 | ((imm & 3) << 29) | (((imm >> 2) & 0x7FFFF) << 5) | rd


def _arm64_add_lo12(rd, rn, target):
    return 0x91000000 | ((target & 0xFFF) << 10) | (rn << 5) | rd


def _arm64_ldr_lo12(rt, rn, target):
    return 0xF9400000 | (((target & 0xFFF) >> 3) << 10) | (rn << 5) | rt


class Imports:
    """In-place view of a chained-fixups import table."""

    def __init__(self, sl, dataoff):
        self.sl = sl
        h = sl.base + dataoff
        (_, _, imports_off, symbols_off, self.count, self.fmt, sym_fmt) = struct.unpack_from("<7I", sl.buf, h)
        if sym_fmt != 0:
            raise NotImplementedError("compressed chained-fixup symbol table")
        if self.fmt not in (1, 2, 3):
            raise NotImplementedError(f"chained import format {self.fmt}")
        self.table = h + imports_off
        self.symbols = h + symbols_off
        self.stride = {1: 4, 2: 8, 3: 16}[self.fmt]
        self.max_ordinal = 0xEF if self.fmt != 3 else 0xFFEF

    def __iter__(self):
        for i in range(self.count):
            yield i, *self.get(i)

    def get(self, i):
        at = self.table + i * self.stride
        if self.fmt == 3:
            v = struct.unpack_from("<Q", self.sl.buf, at)[0]
            ordinal, weak, name_off = v & 0xFFFF, (v >> 16) & 1, v >> 32
            if ordinal >= 0xFFF0:
                ordinal -= 0x10000
        else:
            v = struct.unpack_from("<I", self.sl.buf, at)[0]
            ordinal, weak, name_off = v & 0xFF, (v >> 8) & 1, v >> 9
            if ordinal >= 0xF0:
                ordinal -= 0x100
        start = self.symbols + name_off
        end = self.sl.buf.index(b"\0", start)
        return ordinal, bool(weak), self.sl.buf[start:end].decode()

    def set(self, i, ordinal=None, weak=None):
        at = self.table + i * self.stride
        if self.fmt == 3:
            v = struct.unpack_from("<Q", self.sl.buf, at)[0]
            if ordinal is not None:
                v = (v & ~0xFFFF) | (ordinal & 0xFFFF)
            if weak is not None:
                v = (v & ~(1 << 16)) | (int(weak) << 16)
            struct.pack_into("<Q", self.sl.buf, at, v)
        else:
            v = struct.unpack_from("<I", self.sl.buf, at)[0]
            if ordinal is not None:
                v = (v & ~0xFF) | (ordinal & 0xFF)
            if weak is not None:
                v = (v & ~(1 << 8)) | (int(weak) << 8)
            struct.pack_into("<I", self.sl.buf, at, v)


def patch_slice(sl, sdk_libs, exported, definers, polyfill_exports, min_os, log):
    stats = {"polyfill": [], "moved": [], "weakened": [], "weak_libs": [], "added_libs": [], "minos": None,
             "xj": (0, 0, [], 0)}

    for off, cmd, _ in sl.commands():
        if cmd == LC_BUILD_VERSION and sl.u32(off + 8) in (2, 7):  # iOS, iOS simulator
            old = sl.u32(off + 12)
            if old > encode_version(min_os):
                sl.put_u32(off + 12, encode_version(min_os))
                stats["minos"] = (decode_version(old), min_os)
        elif cmd == LC_VERSION_MIN_IPHONEOS:
            old = sl.u32(off + 8)
            if old > encode_version(min_os):
                sl.put_u32(off + 8, encode_version(min_os))
                stats["minos"] = (decode_version(old), min_os)

    stats["xj"] = rewrite_extended_existentials(sl, log)

    dataoff = sl.chained_fixups()
    if dataoff is None:
        return stats
    imports = Imports(sl, dataoff)
    dylibs = sl.dylibs()
    names = [name for _, _, name in dylibs]
    system = lambda n: not n.startswith("@")
    polyfill_ordinal = names.index(POLYFILL_INSTALL_NAME) + 1 if POLYFILL_INSTALL_NAME in names else None

    # Libraries this binary loads that the target OS does not have at all.
    absent = {i + 1 for i, n in enumerate(names) if system(n) and n not in sdk_libs and n != POLYFILL_INSTALL_NAME}

    for i, ordinal, weak, sym in list(imports):
        if ordinal <= 0 or ordinal > len(names):
            continue  # self / main executable / flat / weak lookup
        lib = names[ordinal - 1]
        if not system(lib) or lib == POLYFILL_INSTALL_NAME:
            continue
        overridden = sym in OVERRIDES and sym in polyfill_exports and _ExtExistentialRewriter.keep_constrained
        if ordinal not in absent and sym in exported(lib) and not overridden:
            continue
        if sym in polyfill_exports:
            if polyfill_ordinal is None:
                polyfill_ordinal = sl.add_dylib(POLYFILL_INSTALL_NAME)
                names.append(POLYFILL_INSTALL_NAME)
                if polyfill_ordinal > imports.max_ordinal:
                    raise RuntimeError("too many libraries to add libspotifill")
            imports.set(i, ordinal=polyfill_ordinal, weak=False)
            stats["polyfill"].append(sym)
            if overridden:
                stats.setdefault("overridden", []).append(sym)
            continue
        other = next((j + 1 for j, n in enumerate(names)
                      if system(n) and j + 1 not in absent and n != lib and sym in exported(n)), None)
        if not other:
            # Lives in a library this binary doesn't load yet, e.g. Swift Foundation
            # symbols that iOS 17 merged into Foundation.framework but iOS 15 keeps in
            # /usr/lib/swift/libswiftFoundation.dylib. Load that library and bind there.
            cands = sorted(definers.get(sym, ()), key=lambda n: (not n.startswith(PUBLIC_PREFIXES), n))
            if cands:
                if len(names) + 1 > imports.max_ordinal:
                    raise RuntimeError("too many libraries to add " + cands[0])
                other = sl.add_dylib(cands[0])
                names.append(cands[0])
                stats["added_libs"].append(cands[0])
        if other:
            imports.set(i, ordinal=other)
            stats["moved"].append(f"{sym} ({os.path.basename(lib)} -> {os.path.basename(names[other - 1])})")
            continue
        if not weak:
            imports.set(i, weak=True)
            stats["weakened"].append(f"{sym} ({os.path.basename(lib)})")

    for off, cmd, name in dylibs:
        if cmd == LC_LOAD_DYLIB and system(name) and name not in sdk_libs:
            sl.put_u32(off, LC_LOAD_WEAK_DYLIB)
            stats["weak_libs"].append(name)
    return stats


# ---------------------------------------------------------------------------
# Extended existential type names
#
# Swift 5.7 mangles `any P<T>` (and `any ~Copyable`, ...) in type-name strings as
# `<shape-symbolic-ref> <generalization args> Xj`. The iOS 15 runtime demangler
# doesn't know `Xj`, so any metadata lookup by such a name (casts, associated
# types, generic requirements, __swift_instantiateConcreteTypeFromMangledName)
# yields NULL. libspotifill already represents these types as the plain
# existential over the same protocols (identical layout), so we rewrite the names
# the same way: `<proto>_p` / `<proto>_Xl` (class-bound), `+ Xp` for metatypes,
# `yp`/`yXl` with no protocols. The result is always shorter, so it is written
# in place, the rest of the name shifted left (symbolic offsets rebased) and the
# freed bytes NUL-padded. Explicit-length name records ({rel32 name, i32 length},
# used by __swift_instantiateConcreteTypeFromMangledName) are updated too.

SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE = 0x0A, 0x0B


def _token_len(c):
    return 5 if 1 <= c <= 0x17 else 9 if 0x18 <= c <= 0x1F else 1


def _name_tokens(buf, start, end):
    """Split buf[start:end] into tokens: symbolic references (5/9 bytes) or single chars."""
    out, t = [], start
    while t < end:
        n = _token_len(buf[t])
        out.append(bytes(buf[t:t + n]))
        t += n
    return out


def _substitution_nodes(tokens, va=None):
    """Nodes the demangler registers as substitutions, in order, under the model:
    Context symbolic references (0x01/0x02), bound generics ('G'), sugared
    optionals ('Sg'). Each entry is (kind byte, absolute target) for a single
    symbolic reference (copyable; needs `va`, the address of tokens[0]) or None
    for a composite node. Returns (nodes, ok);
    ok is False if the tokens contain constructs the model doesn't cover
    (identifiers, multi-substitutions)."""
    nodes, ok, k = [], True, 0
    offsets = [0]
    for t in tokens:
        offsets.append(offsets[-1] + len(t))
    while k < len(tokens):
        t = tokens[k]
        if len(t) > 1:
            if t[0] in (0x01, 0x02):
                target = None if va is None else va + offsets[k] + 1 + struct.unpack_from("<i", t, 1)[0]
                nodes.append((t[0], target))
        else:
            ch = chr(t[0])
            if ch == "G":
                nodes.append(None)
            elif ch == "S" and k + 1 < len(tokens):
                if tokens[k + 1] == b"g":
                    nodes.append(None)
                k += 1  # standard substitution: S + one char
            elif ch == "A":
                if k + 1 >= len(tokens) or not tokens[k + 1].isupper():
                    ok = False
                k += 1  # substitution reference: no new node
            elif ch.isdigit():
                ok = False  # identifier (may register nominal types / word substitutions)
        k += 1
    return nodes, ok


class _ExtExistentialRewriter:
    def __init__(self, sl):
        self.sl, self.buf = sl, sl.buf

    def s32_at(self, va):
        return struct.unpack_from("<i", self.buf, self.sl.fileoff(va))[0]

    def u32_at(self, va):
        return struct.unpack_from("<I", self.buf, self.sl.fileoff(va))[0]

    def cstr_at(self, va, limit=256):
        o = self.sl.fileoff(va)
        raw = bytes(self.buf[o:o + limit])
        return raw[:raw.index(b"\0")] if b"\0" in raw else b""

    def shape(self, va, nonunique):
        """Return (protocol refs [(kind, target)], special_kind, class_bound) or None if not a shape."""
        v = va + (4 if nonunique else 0)
        try:
            flags = self.u32_at(v)
            if flags & ~0x1FFF or (flags & 0xFF) > 3:
                return None
            o = self.sl.fileoff(v + 8)
            nparams, nreqs = struct.unpack_from("<HH", self.buf, o)
            if not (1 <= nparams <= 16 and nreqs <= 32):
                return None
            if not self.cstr_at(v + 4 + self.s32_at(v + 4)).endswith((b"XP", b"Xp")):
                return None
            p = v + 16
            if flags & 0x200:
                p += 4
            if flags & 0x400:
                p += 4
            gparams = 0
            if flags & 0x100:
                gparams = struct.unpack_from("<H", self.buf, self.sl.fileoff(p))[0]
                p += 8
            nbytes = (0 if flags & 0x800 else nparams) + (gparams if flags & 0x100 and not flags & 0x1000 else 0)
            p += (nbytes + 3) & ~3
            self_name = b"qd__" if flags & 0x100 else b"x"
            protos, class_bound = [], (flags & 0xFF) == 1
            for i in range(nreqs):
                r = p + 12 * i
                kind = self.u32_at(r) & 0x1F
                if self.cstr_at(r + 4 + self.s32_at(r + 4)) != self_name:
                    continue
                if kind == 0:  # protocol
                    raw = self.s32_at(r + 8)
                    if raw & 2:
                        return None  # ObjC protocol: not handled
                    protos.append((0x02 if raw & 1 else 0x01, r + 8 + (raw & ~3)))
                elif kind in (2, 0x1F):  # base class / layout(class)
                    class_bound = True
            return protos, flags & 0xFF, class_bound
        except (KeyError, ValueError, struct.error):
            return None

    keep_constrained = True
    STUB_AREA = 0x1800  # bytes below the first section reserved for accessor stubs

    def rewrite_whole_name(self, addr, base, start):
        """Rewrite every extended-existential piece of the name at `start` at once,
        turning each substitution reference (`AA`, `AB`, ...) into a literal copy
        of the node it names, so no renumbering is needed afterwards.

        Substitution numbering (verified against swiftc 5.8 output): Context
        symbolic references, sugared optionals ('Sg') and bound generics ('G')
        get numbers; existentials don't (neither `<proto>_p` nor `<shape>...Xj`),
        and neither do identifiers (including word-substituted ones like
        `07failureB0`). Returns the new length, or None if unsupported."""
        buf = self.buf
        toks = []  # (byte offset in section, token bytes)
        t = start
        while buf[base + t] != 0:
            n = _token_len(buf[base + t])
            toks.append((t, bytes(buf[base + t:base + t + n])))
            t += n
        old_len = t - start

        def target_of(off, tok):
            return addr + off + 1 + struct.unpack_from("<i", tok, 1)[0]

        def text_at(i):
            return chr(toks[i][1][0]) if i < len(toks) and len(toks[i][1]) == 1 else ""

        nodes = []   # ('span', first_tok, end_tok) copyable | ('comp',) not copyable
        pieces = {}  # first_tok -> [end_tok, shape_va, nonunique, replacement tokens]
        refs = {}    # tok index of 'A' -> node index
        last = None  # token span of the last complete type, if known
        open_piece = None
        k = 0
        while k < len(toks):
            off, tok = toks[k]
            if len(tok) > 1:
                c = tok[0]
                if c in (0x01, 0x02):
                    nodes.append(("span", k, k + 1))
                    last = (k, k + 1)
                elif c in (SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE):
                    if open_piece is not None:
                        return None  # nested
                    open_piece = (k, target_of(off, tok), c == SYMREF_SHAPE_NONUNIQUE)
                elif len(tok) != 5:
                    return None
                k += 1
                continue
            ch, nxt = text_at(k), text_at(k + 1)
            if ch == "X" and nxt == "j":
                if open_piece is None:
                    return None
                first, shape_va, nonunique = open_piece
                pieces[first] = [k + 2, shape_va, nonunique, None]
                last = (first, k + 2)
                open_piece = None
                k += 2
            elif ch == "S" and nxt == "g":
                if last is None:
                    nodes.append(("comp",))
                else:
                    nodes.append(("span", last[0], k + 2))
                    last = (last[0], k + 2)
                k += 2
            elif ch == "S":
                last = (k, k + 2)  # standard type (Sb, SS, Si, ...)
                k += 2
            elif ch == "G":
                nodes.append(("comp",))
                last = None
                k += 1
            elif ch == "A":
                if not nxt.isupper():
                    return None
                refs[k] = ord(nxt) - ord("A")
                last = (k, k + 2)
                k += 2
            elif ch == "q":
                k += 1
                while text_at(k).isdigit():
                    k += 1
                if text_at(k) != "_":
                    return None
                k += 1
                last = None
            elif ch.isdigit():
                # identifier (Demangler::demangleIdentifier); '0' prefix = word substitutions
                word_substs = False
                if ch == "0":
                    k += 1
                    if text_at(k) == "0":
                        return None  # punycode
                    word_substs = True
                while True:
                    while word_substs and text_at(k).isalpha():
                        if text_at(k).isupper():
                            word_substs = False
                        k += 1
                    if text_at(k) == "0":
                        k += 1
                        break
                    num = ""
                    while text_at(k).isdigit():
                        num += text_at(k)
                        k += 1
                    if not num or int(num) <= 0:
                        return None
                    for _ in range(int(num)):
                        if len(toks[k][1]) != 1:
                            return None
                        k += 1
                    if not word_substs:
                        break
                if text_at(k) in ("V", "C", "O", "P", "a"):
                    return None  # nominal type by name: would get a number
            else:
                last = None  # some other operator: type extent no longer tracked
                k += 1
        if open_piece is not None or not pieces:
            return None

        def plain_tokens(piece):
            info = self.shape(piece[1], piece[2])
            if info is None:
                return None
            protos, special, class_bound = info
            out = []
            for n, (kind, tgt) in enumerate(protos):
                out.append((kind, tgt))
                if n == 0:
                    out.append(b"_")
            if not protos:
                out.append(b"y")
            out += [b"X", b"l"] if class_bound else [b"p"]
            if special == 2:
                out += [b"X", b"p"]
            return out

        def emit(k0, k1, depth=0):
            if depth > 8:
                return None
            out = []
            k = k0
            while k < k1:
                if k in pieces:
                    out += pieces[k][3]
                    k = pieces[k][0]
                    continue
                if k in refs:
                    idx = refs[k]
                    if idx >= len(nodes) or nodes[idx][0] != "span":
                        return None  # composite or out of range: can't copy safely
                    sub = emit(nodes[idx][1], nodes[idx][2], depth + 1)
                    if sub is None:
                        return None
                    out += sub
                    k += 2
                    continue
                off, tok = toks[k]
                out.append((tok[0], target_of(off, tok)) if len(tok) == 5 else tok)
                k += 1
            return out

        new = None
        for use_stubs in (False, True):
            ok = True
            for first, p in pieces.items():
                if use_stubs:
                    stub = self.accessor_stub(p[1], p[2])
                    p[3] = [(0x09, stub)] if stub is not None else None
                else:
                    p[3] = plain_tokens(p)
                if p[3] is None:
                    ok = False
            out = emit(0, len(toks)) if ok else None
            if out is None:
                continue
            enc = bytearray()
            for tk in out:
                if isinstance(tk, tuple):
                    kind, tgt = tk
                    enc += bytes([kind]) + struct.pack("<i", tgt - (addr + start + len(enc) + 1))
                else:
                    enc += tk
            if len(enc) <= old_len:
                new = enc
                break
        if new is None:
            return None
        buf[base + start:base + start + old_len] = new + b"\0" * (old_len - len(new))
        return len(new)

    def accessor_stub(self, shape_va, nonunique):
        """Emit (once per shape) a stub in the header padding that returns the
        plain existential's metadata for an accessor-function reference (0x09):

        - if the binary imports swift_getExtendedExistentialTypeMetadata (bound
          to libspotifill, which returns the plain existential for NULL args):
              adrp x0, shape ; add x0, x0, :lo12:shape ; mov x1, #0
              adrp x16, slot ; ldr x16, [x16, :lo12:slot] ; br x16
        - otherwise, through swift_getTypeByMangledNameInContext with the plain
          name (`<p1>_<p2>...p`) stored just before the code:
              adr x0, name ; mov x1, #len ; mov x2, #0 ; mov x3, #0
              adrp x16, slot ; ldr x16, [x16, :lo12:slot] ; br x16"""
        if shape_va in self.stubs:
            return self.stubs[shape_va]
        if self.ext_slot is None and self.name_slot is None:
            return None
        text_vm = next(vm for vm, fo, fs in self.sl._segs if fo == 0 and fs > 0)
        header_end = 32 + self.sl.sizeofcmds
        first = header_end + self.sl.header_room()
        area = (first - self.STUB_AREA) & ~15
        if area < header_end + 0x1000:
            return None
        off = area + self.stub_cursor
        if self.ext_slot is not None:
            pc = text_vm + off
            shape = shape_va if nonunique else shape_va - 4  # the entry point skips the UniqueCache word
            code = [
                _arm64_adrp(0, pc, shape),
                _arm64_add_lo12(0, 0, shape),
                0xD2800001,  # mov x1, #0
                _arm64_adrp(16, pc + 12, self.ext_slot),
                _arm64_ldr_lo12(16, 16, self.ext_slot),
                0xD61F0200,  # br x16
            ]
            blob = struct.pack("<6I", *code)
            entry = pc
        else:
            info = self.shape(shape_va, nonunique)
            if info is None:
                return None
            protos, special, class_bound = info
            name_va = text_vm + off
            name = bytearray()
            for n, (kind, tgt) in enumerate(protos):
                name += bytes([kind]) + struct.pack("<i", tgt - (name_va + len(name) + 1))
                if n == 0:
                    name += b"_"
            if not protos:
                name += b"y"
            name += b"Xl" if class_bound else b"p"
            if special == 2:
                name += b"Xp"
            code_off = (len(name) + 1 + 3) & ~3  # NUL-terminated, code 4-aligned
            pc = name_va + code_off
            imm = name_va - pc
            code = [
                0x10000000 | ((imm & 3) << 29) | (((imm >> 2) & 0x7FFFF) << 5),  # adr x0, name
                0xD2800001 | (len(name) << 5),  # mov x1, #len
                0xD2800002,  # mov x2, #0
                0xD2800003,  # mov x3, #0
                _arm64_adrp(16, pc + 16, self.name_slot),
                _arm64_ldr_lo12(16, 16, self.name_slot),
                0xD61F0200,  # br x16
            ]
            blob = bytes(name).ljust(code_off, b"\0") + struct.pack("<7I", *code)
            entry = pc
        size = (len(blob) + 15) & ~15
        if self.stub_cursor + size > self.STUB_AREA - 0x800:
            return None
        o = self.sl.base + off
        if any(self.buf[o:o + size]):
            return None
        self.buf[o:o + len(blob)] = blob
        self.stub_cursor += size
        self.stubs[shape_va] = entry
        return entry

    def whole_name_records(self, secs, addr, size, base):
        """Names `<shape> <args> Xj [Sg]` referenced by explicit-length records.

        These are resolved through swift_getTypeByMangledNameInContext, which
        libspotifill overrides to build constrained-existential metadata that
        keeps the generalization args (so casts stay correct); leave them as is."""
        keep = set()
        if not self.keep_constrained or ("__TEXT", "__const") not in secs:
            return keep
        caddr, csize, _ = secs[("__TEXT", "__const")]
        cbase = self.sl.fileoff(caddr)
        words = memoryview(self.buf)[cbase:cbase + csize - csize % 4].cast("i")
        for w in range(len(words) - 1):
            target = caddr + 4 * w + words[w]
            length = words[w + 1]
            if not (addr <= target < addr + size) or not (7 <= length < 512):
                continue
            o = base + (target - addr)
            if self.buf[o] not in (SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE):
                continue
            name = bytes(self.buf[o:o + length])
            if not (name.endswith(b"Xj") or name.endswith(b"XjSg")):
                continue
            t = 0  # token walk must land exactly on the end, with one shape ref
            shapes = 0
            while t < length:
                shapes += self.buf[o + t] in (SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE)
                t += _token_len(self.buf[o + t])
            if t == length and shapes == 1 and self.buf[o + length] == 0:
                keep.add(target)
        words.release()
        return keep

    def run(self, log):
        secs = self.sl.sections()
        if ("__TEXT", "__swift5_typeref") not in secs:
            return 0, 0, []
        addr, size, _ = secs[("__TEXT", "__swift5_typeref")]
        base = self.sl.fileoff(addr)
        keep = self.whole_name_records(secs, addr, size, base)
        self.kept = len(keep)
        self.ext_slot = bound_slot(self.sl, "_swift_getExtendedExistentialTypeMetadata")
        self.name_slot = bound_slot(self.sl, "_swift_getTypeByMangledNameInContext")
        self.stubs = {}
        self.stub_cursor = 0
        self.via_stub = 0
        self.originals = {}  # name va -> original tokens (bytes, or (kind, absolute target))
        rewritten = {}  # name start va -> (old_len, new_len)
        skipped = []
        i, start = 0, 0
        while i < size:
            c = self.buf[base + i]
            if c == 0:
                i += 1
                start = i
                continue
            if c not in (SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE):
                i += _token_len(c)
                continue
            ref_va = addr + i
            shape_va = ref_va + 1 + self.s32_at(ref_va + 1)
            info = self.shape(shape_va, c == SYMREF_SHAPE_NONUNIQUE)
            if info is None:
                i += 1  # not a real reference (binary data in the section)
                continue
            if addr + start in keep and start == i and (addr + start) not in self.originals:
                # Save the original `<shape> <args> Xj [Sg]` before rewriting it, for
                # libspotifill's lookup override (see write_originals_blob).
                k = i
                while self.buf[base + k] != 0:
                    k += _token_len(self.buf[base + k])
                toks = []
                t = i
                while t < k:
                    n = _token_len(self.buf[base + t])
                    if n == 5:
                        toks.append((self.buf[base + t], addr + t + 1 + struct.unpack_from("<i", self.buf, base + t + 1)[0]))
                    else:
                        toks.append(bytes(self.buf[base + t:base + t + n]))
                    t += n
                self.originals[addr + start] = toks
            # find the matching Xj; give up on nested extended existentials
            j, nested = i + 5, False
            while j + 1 < size and not (self.buf[base + j] == 0x58 and self.buf[base + j + 1] == 0x6A):
                cj = self.buf[base + j]
                if cj == 0:
                    break
                nested |= cj in (SYMREF_SHAPE_UNIQUE, SYMREF_SHAPE_NONUNIQUE)
                j += _token_len(cj)
            if j + 1 >= size or self.buf[base + j] != 0x58 or nested:
                skipped.append(ref_va)
                i += 5
                continue
            sub_end = j + 2  # offset just past "Xj"
            protos, special, class_bound = info
            # name extent (token-aware) for the length bookkeeping
            k = sub_end
            while self.buf[base + k] != 0:
                k += _token_len(self.buf[base + k])
            name_end = k
            # build the replacement with offsets relative to its final position
            out = bytearray()
            for n, (kind, target) in enumerate(protos):
                pos = addr + i + len(out)
                out += bytes([kind]) + struct.pack("<i", target - (pos + 1))
                if n == 0:
                    out += b"_"
            if not protos:
                out += b"y"
            out += b"Xl" if class_bound else b"p"
            if special == 2:
                out += b"Xp"
            if len(out) > sub_end - i:
                # Doesn't fit: use an accessor-function symbolic reference (0x09) to
                # a stub returning the plain existential's metadata, if nothing later
                # in the name refers back into this piece.
                stub = self.accessor_stub(shape_va, c == SYMREF_SHAPE_NONUNIQUE)
                tail_refs = any(tt == b"A" for tt in _name_tokens(self.buf, base + sub_end, base + name_end))
                if stub is None or tail_refs:
                    skipped.append(ref_va)
                    i += 5
                    continue
                out = bytearray(b"\x09") + struct.pack("<i", stub - (addr + i + 1))
                protos = []  # the stub replaces the protocol references
                self.via_stub += 1
            # Substitution references (`AA`, `AB`, ...) in the tail index nodes by
            # position, so removing the generalization args and adding protocol refs
            # renumbers them. Refs to nodes after the piece shift by
            # (new_inside - old_inside); refs to nodes inside it (the dropped args)
            # become literal copies of that node.
            tail_tokens = _name_tokens(self.buf, base + sub_end, base + name_end)
            has_subst = any(tt == b"A" for tt in tail_tokens)
            remap = None
            if has_subst:
                prefix_nodes, ok1 = _substitution_nodes(_name_tokens(self.buf, base + start, base + i))
                inside_nodes, ok2 = _substitution_nodes(_name_tokens(self.buf, base + i + 5, base + j),
                                                        va=addr + i + 5)
                new_inside = len(protos)
                _, ok3 = _substitution_nodes(tail_tokens)
                remap = (len(prefix_nodes), inside_nodes, new_inside) if ok1 and ok2 and ok3 else None
                if remap is None:
                    new_len = self.rewrite_whole_name(addr, base, start)
                    if new_len is None:
                        skipped.append(ref_va)
                        i += 5
                        continue
                    k = start  # original extent, for the length records
                    start_va = addr + start
                    prev = rewritten.get(start_va)
                    old_len = prev[0] if prev else name_end - start
                    rewritten[start_va] = (old_len, new_len)
                    i = start + new_len
                    continue
            # rebuild the tail at its new position
            tail = bytearray()
            pos_base = addr + i + len(out)
            inserted = 0
            k = 0
            failed = False
            while k < len(tail_tokens):
                tt = tail_tokens[k]
                if len(tt) == 5:
                    old_ref = addr + sub_end + sum(len(x) for x in tail_tokens[:k]) + 1
                    target = old_ref + struct.unpack_from("<i", tt, 1)[0]
                    new_ref = pos_base + len(tail) + 1
                    tail += tt[:1] + struct.pack("<i", target - new_ref)
                elif tt == b"A" and remap is not None:
                    s0, inside_nodes, new_inside = remap
                    idx = tail_tokens[k + 1][0] - ord("A")
                    if idx < s0:
                        tail += b"A" + bytes([ord("A") + idx])
                    elif idx < s0 + len(inside_nodes):
                        lit = inside_nodes[idx - s0]
                        if lit is None:
                            failed = True
                            break
                        # literal copy of a dropped symbolic reference, rebased
                        kind, lit_target = lit
                        new_ref = pos_base + len(tail) + 1
                        tail += bytes([kind]) + struct.pack("<i", lit_target - new_ref)
                        inserted += 1
                    else:
                        if inserted:
                            failed = True  # would need exact positions of tail nodes
                            break
                        new_idx = idx - len(inside_nodes) + new_inside
                        if not 0 <= new_idx < 26:
                            failed = True
                            break
                        tail += b"A" + bytes([ord("A") + new_idx])
                    k += 1  # consumed the index letter
                else:
                    tail += tt
                k += 1
            if failed:
                skipped.append(ref_va)
                i += 5
                continue
            new = out + tail
            old_len = name_end - i
            self.buf[base + i:base + name_end] = new + b"\0" * (old_len - len(new))
            start_va = addr + start
            prev = rewritten.get(start_va, (name_end - start, name_end - start))
            rewritten[start_va] = (prev[0], (i - start) + len(new))
            i += len(out)  # keep scanning in the (shifted) tail for further pieces
        # update explicit-length records in __TEXT,__const
        fixed = 0
        if rewritten and ("__TEXT", "__const") in secs:
            caddr, csize, _ = secs[("__TEXT", "__const")]
            cbase = self.sl.fileoff(caddr)
            words = memoryview(self.buf)[cbase:cbase + csize - csize % 4].cast("i")
            for w in range(0, len(words) - 1):
                target = caddr + 4 * w + words[w]
                hit = rewritten.get(target)
                if hit and words[w + 1] == hit[0]:
                    words[w + 1] = hit[1]
                    fixed += 1
            words.release()
        return len(rewritten), fixed, skipped


ORIGINALS_MAGIC = b"SPFLXJ01"


def write_originals_blob(sl, originals):
    """Store original extended-existential names in the Mach-O header padding.

    Layout (8-aligned, placed at the end of the padding so later load commands
    don't collide): magic, u32 count, u32 pad, then per entry
    {i32 rel->rewritten name, i32 rel->original copy, u32 original length},
    followed by the copies (NUL-terminated, symbolic refs rebased). libspotifill
    finds it by scanning the padding for the magic."""
    if not originals:
        return 0
    text_vm = next(vm for vm, fo, fs in sl._segs if fo == 0 and fs > 0)  # __TEXT, not __PAGEZERO
    header_end = 32 + sl.sizeofcmds
    first = header_end + sl.header_room()  # first section's file offset
    entries = sorted(originals.items())
    copies_size = sum(sum(len(t) if isinstance(t, bytes) else 5 for t in toks) + 1 for _, toks in entries)
    size = (16 + 12 * len(entries) + copies_size + 7) & ~7
    start = (first - size) & ~7
    if start < header_end + 0x1000 or start < first - _ExtExistentialRewriter.STUB_AREA + 0x800:
        raise RuntimeError("not enough header padding for the extended-existential table")
    blob_va = text_vm + start
    out = bytearray(ORIGINALS_MAGIC + struct.pack("<II", len(entries), 0))
    copy_va = blob_va + 16 + 12 * len(entries)
    copies = bytearray()
    for name_va, toks in entries:
        entry_va = blob_va + len(out)
        this_copy_va = copy_va + len(copies)
        length = 0
        for t in toks:
            if isinstance(t, bytes):
                copies += t
                length += len(t)
            else:
                kind, target = t
                ref_va = copy_va + len(copies) + 1
                copies += bytes([kind]) + struct.pack("<i", target - ref_va)
                length += 5
        copies += b"\0"
        out += struct.pack("<iiI", name_va - entry_va, this_copy_va - (entry_va + 4), length)
    out += copies
    o = sl.base + start
    if any(sl.buf[o:o + size]):
        raise RuntimeError("header padding is not zero-filled")
    sl.buf[o:o + len(out)] = out
    return len(entries)


def rewrite_extended_existentials(sl, log=print):
    rw = _ExtExistentialRewriter(sl)
    names, records, skipped = rw.run(log)
    saved = write_originals_blob(sl, getattr(rw, "originals", {}))
    if getattr(rw, "via_stub", 0):
        log(f"  {rw.via_stub} extended-existential names resolved through accessor stubs")
    return names, records, skipped, saved


def macho_slices(buf):
    magic = struct.unpack_from(">I", buf, 0)[0]
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        n = struct.unpack_from(">I", buf, 4)[0]
        for k in range(n):
            if magic == FAT_MAGIC:
                cputype, _, offset, _, _ = struct.unpack_from(">5I", buf, 8 + 20 * k)
            else:
                cputype, _, offset, _, _, _ = struct.unpack_from(">IIQQII", buf, 8 + 32 * k)
            if cputype == 0x0100000C:  # arm64
                yield Slice(buf, offset)
    elif struct.unpack_from("<I", buf, 0)[0] == MH_MAGIC_64:
        yield Slice(buf, 0)


def is_macho(path):
    try:
        with open(path, "rb") as f:
            head = f.read(4)
    except OSError:
        return False
    return len(head) == 4 and (struct.unpack("<I", head)[0] == MH_MAGIC_64 or
                               struct.unpack(">I", head)[0] in (FAT_MAGIC, FAT_MAGIC_64))


def polyfill_symbols(dylib):
    out = subprocess.run(["llvm-nm", "-gU", "--defined-only", dylib], capture_output=True, text=True, check=True)
    return {line.split()[-1] for line in out.stdout.splitlines() if line.strip()}


def safe_extract(zf, dest):
    modes = {}
    for info in zf.infolist():
        target = os.path.realpath(os.path.join(dest, info.filename))
        if not target.startswith(os.path.realpath(dest) + os.sep):
            raise RuntimeError(f"refusing to extract {info.filename!r} outside the work dir")
        modes[target] = info.external_attr >> 16
    zf.extractall(dest)
    for path, mode in modes.items():
        if mode and os.path.isfile(path):
            os.chmod(path, mode & 0o7777)


def repack(src_dir, out_path):
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    tmp = out_path + ".tmp"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for root, dirs, files in os.walk(src_dir):
            dirs.sort()
            for fn in sorted(files):
                full = os.path.join(root, fn)
                rel = os.path.relpath(full, src_dir)
                info = zipfile.ZipInfo.from_file(full, rel)
                info.compress_type = zipfile.ZIP_DEFLATED
                with open(full, "rb") as f:
                    zf.writestr(info, f.read())
    os.replace(tmp, out_path)


def set_min_os(plist_path, min_os):
    with open(plist_path, "rb") as f:
        raw = f.read()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    data = plistlib.loads(raw)
    old = data.get("MinimumOSVersion")
    if old and encode_version(old) > encode_version(min_os):
        data["MinimumOSVersion"] = min_os
        with open(plist_path, "wb") as f:
            plistlib.dump(data, f, fmt=fmt)
        return old
    return None


def find_ldid(explicit):
    for cand in (explicit, os.path.join(THEOS, "toolchain/linux/iphone/bin/ldid"), shutil.which("ldid")):
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ipa")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--sdk", default=os.path.join(THEOS, "sdks/iPhoneOS15.6.sdk"))
    ap.add_argument("--dylib", default=os.path.join(REPO, "build/libspotifill.dylib"))
    ap.add_argument("--min-os", default="15.0")
    ap.add_argument("--keep-extensions", action="store_true")
    ap.add_argument("--sign", action="store_true", help="re-sign patched binaries with ldid")
    ap.add_argument("--ldid", help="ldid binary to use with --sign")
    ap.add_argument("--dry-run", action="store_true", help="report what would change, write nothing")
    ap.add_argument("--file-sharing", action="store_true",
                    help="expose the app's Documents folder in the Files app (to read spotifill.log)")
    ap.add_argument("--no-constrained-casts", action="store_true",
                    help="treat `any P<X>` as plain `any P` everywhere (no lookup/cast overrides); "
                         "casts to constrained existentials then ignore X")
    args = ap.parse_args()

    if args.no_constrained_casts:
        _ExtExistentialRewriter.keep_constrained = False
    if not os.path.isfile(args.dylib):
        sys.exit(f"{args.dylib} not found; run `make` first")
    ldid = find_ldid(args.ldid) if args.sign else None
    if args.sign and not args.dry_run and not ldid:
        sys.exit("ldid not found (pass --ldid PATH, or drop --sign)")

    print(f"loading SDK symbols from {args.sdk} ...")
    sdk_libs, exported = load_sdk(args.sdk)
    definers = {}  # symbol -> libraries that define it directly
    for lib, syms in sdk_libs.items():
        for sym in syms:
            definers.setdefault(sym, []).append(lib)
    poly = polyfill_symbols(args.dylib)
    print(f"  {len(sdk_libs)} libraries; libspotifill exports {len(poly)} symbols")

    with tempfile.TemporaryDirectory(prefix="spotifill-") as work:
        with zipfile.ZipFile(args.ipa) as zf:
            safe_extract(zf, work)
        payload = os.path.join(work, "Payload")
        apps = [d for d in os.listdir(payload) if d.endswith(".app")]
        if len(apps) != 1:
            sys.exit(f"expected one .app in Payload, found {apps}")
        app = os.path.join(payload, apps[0])
        with open(os.path.join(app, "Info.plist"), "rb") as f:
            info = plistlib.load(f)
        main_exe = os.path.join(app, info["CFBundleExecutable"])
        print(f"app: {info.get('CFBundleIdentifier')} {info.get('CFBundleShortVersionString')} "
              f"(MinimumOSVersion {info.get('MinimumOSVersion')})")

        if not args.keep_extensions:
            for sub in ("PlugIns", "Extensions", "Watch"):
                path = os.path.join(app, sub)
                if os.path.isdir(path):
                    print(f"removing {sub}/: {', '.join(sorted(os.listdir(path)))}")
                    shutil.rmtree(path)

        entitlements = None
        if ldid:
            ent = subprocess.run([ldid, "-e", main_exe], capture_output=True).stdout
            if ent.strip():
                entitlements = os.path.join(work, "entitlements.plist")
                with open(entitlements, "wb") as f:
                    f.write(ent)

        machos = sorted(os.path.join(r, fn) for r, _, fs in os.walk(app) for fn in fs
                        if is_macho(os.path.join(r, fn)))
        total_weakened = 0
        for path in machos:
            with open(path, "rb") as f:
                buf = bytearray(f.read())
            rel = os.path.relpath(path, app)
            for sl in macho_slices(buf):
                st = patch_slice(sl, sdk_libs, exported, definers, poly, args.min_os, print)
                print(f"\n[{rel}]")
                if st["minos"]:
                    print(f"  minos {st['minos'][0]} -> {st['minos'][1]}")
                if st["polyfill"]:
                    print(f"  {len(st['polyfill'])} imports -> libspotifill"
                          + (f" ({len(st['overridden'])} runtime overrides)" if st.get("overridden") else ""))
                names_rw, records, xj_skipped, kept = st["xj"]
                if names_rw or xj_skipped or kept:
                    print(f"  rewrote {names_rw} extended-existential type names ({records} length records)"
                          + (f"; {kept} originals saved for libspotifill's lookup override" if kept else "")
                          + (f"; {len(xj_skipped)} left as-is" if xj_skipped else ""))
                for lib in st["added_libs"]:
                    print(f"  added load of {lib}")
                moved = {}
                for m in st["moved"]:
                    route = m[m.index("(") + 1:-1]
                    moved[route] = moved.get(route, 0) + 1
                for route, n in sorted(moved.items(), key=lambda kv: -kv[1]):
                    print(f"  rebound {n} imports {route}")
                for lib in st["weak_libs"]:
                    print(f"  weak-linked {lib}")
                for w in st["weakened"]:
                    print(f"  WEAKENED (no polyfill; NULL at runtime) {w}")
                total_weakened += len(st["weakened"])
            if not args.dry_run:
                with open(path, "wb") as f:
                    f.write(buf)

        for root, _, files in os.walk(app):
            if "Info.plist" in files:
                p = os.path.join(root, "Info.plist")
                if not args.dry_run:
                    old = set_min_os(p, args.min_os)
                    if old:
                        print(f"MinimumOSVersion {old} -> {args.min_os} in {os.path.relpath(p, app)}")

        if args.dry_run:
            print(f"\ndry run: {total_weakened} imports would be weakened without a polyfill")
            return

        if args.file_sharing:
            plist_path = os.path.join(app, "Info.plist")
            with open(plist_path, "rb") as f:
                raw = f.read()
            fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
            data = plistlib.loads(raw)
            data["UIFileSharingEnabled"] = True
            data["LSSupportsOpeningDocumentsInPlace"] = True
            with open(plist_path, "wb") as f:
                plistlib.dump(data, f, fmt=fmt)
            print("enabled file sharing (Files app -> On My iPhone -> Spotify)")

        fw = os.path.join(app, "Frameworks")
        os.makedirs(fw, exist_ok=True)
        shutil.copy2(args.dylib, os.path.join(fw, "libspotifill.dylib"))

        if ldid:
            # Inner code first, main executable last with the app's entitlements.
            targets = [p for p in machos if p != main_exe] + [os.path.join(fw, "libspotifill.dylib")]
            for p in targets:
                subprocess.run([ldid, "-S", p], check=True)
            subprocess.run([ldid, f"-S{entitlements}" if entitlements else "-S", main_exe], check=True)
            print(f"\nsigned {len(targets) + 1} binaries with {ldid}"
                  + (" (app entitlements preserved)" if entitlements else ""))

        repack(work, args.output)
        print(f"wrote {args.output}")
        if total_weakened:
            print(f"note: {total_weakened} imports had no polyfill and were weakened; "
                  "code that uses them will crash if reached")


if __name__ == "__main__":
    main()
