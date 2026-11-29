"""The patcher against real Swift 5.8 output: tests/fixture/fixture.swift
built for iOS 16.1, with `any P<X>` (constrained existentials), and again with
plain `any P` as the reference for what the rewrite must mean."""

import os
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

import support
from support import needs_toolchain, needs_dylib, run
import spotifill as sp
import swiftmeta

SHAPE_REFS = (0x0A, 0x0B)  # (non-)unique extended existential shape


def field_names(image):
    """{(type, field): name va} for the fixture's own types."""
    out = {}
    for type_name, fields in image.fields().items():
        if type_name and type_name.startswith("$s7Fixture"):
            for field, va in fields.items():
                out[(type_name, field)] = va
    return out


def shape_refs_left(image):
    addr, size, _ = image.secs[("__TEXT", "__swift5_typeref")]
    base, n, i = image.sl.fileoff(addr), 0, 0
    while i < size:
        c = image.buf[base + i]
        n += c in SHAPE_REFS
        i += sp._token_len(c)
    return n


def rewrite_copy(src, dst, keep=None):
    """Copy `src` and run the type-name rewrite on it in place. `keep` (name
    vas) stands in for the explicit-length records that select which originals
    are saved: Swift 5.8 puts those caches in __DATA, Spotify's compiler in
    __TEXT,__const (the only place the patcher looks)."""
    with open(src, "rb") as f:
        buf = bytearray(f.read())
    sl = sp.Slice(buf, 0)
    rw = sp._ExtExistentialRewriter(sl)
    if keep is not None:
        rw.whole_name_records = lambda *a: set(keep)
    names, records, skipped = rw.run(lambda *a: None)
    saved = sp.write_originals_blob(sl, rw.originals)
    with open(dst, "wb") as f:
        f.write(buf)
    return names, skipped, saved


def demangling_cache_targets(path, image):
    """Names Swift 5.8's demangling caches (`...MD`, {rel name, -length} in
    __DATA) point at: the ones resolved through swift_getTypeByMangledName."""
    out = run(["llvm-nm", "-m", path]).stdout
    targets = set()
    for line in out.splitlines():
        parts = line.split()
        if parts and parts[-1].endswith("MD") and "(__DATA,__data)" in line:
            va = int(parts[0], 16)
            rel, length = struct.unpack_from("<ii", image.buf, image.sl.fileoff(va))
            if length < 0 and image.byte(va + rel) in SHAPE_REFS:
                targets.add(va + rel)
    return targets


@needs_toolchain
class TypeNameRewriteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fixture, cls.plain_path = support.fixtures()
        cls.patched_path = os.path.join(support.WORK, "Fixture.rewritten")
        cls.names, cls.skipped, _ = rewrite_copy(cls.fixture, cls.patched_path)
        cls.original = swiftmeta.SwiftImage(cls.fixture)
        cls.patched = swiftmeta.SwiftImage(cls.patched_path)
        cls.plain = swiftmeta.SwiftImage(cls.plain_path)

    def test_fixture_uses_constrained_existentials(self):
        self.assertGreater(shape_refs_left(self.original), 0)

    def test_every_name_rewritten(self):
        self.assertGreater(self.names, 0)
        self.assertEqual(self.skipped, [])
        self.assertEqual(shape_refs_left(self.patched), 0)

    def test_rewritten_types_match_plain_existentials(self):
        patched, plain = field_names(self.patched), field_names(self.plain)
        self.assertEqual(patched.keys(), plain.keys())
        self.assertGreaterEqual(len(plain), 13)
        for key in plain:
            with self.subTest(field=key[1]):
                self.assertEqual(swiftmeta.decode(self.patched, patched[key]),
                                 swiftmeta.decode(self.plain, plain[key]))

    def test_comparison_catches_wrong_substitution(self):
        """A rewrite that keeps `AA` where it must become `AB` (the bug the
        numbering rule fixed) has to fail the comparison above."""
        key = next(k for k in field_names(self.patched) if k[1] == "tuple")
        va = field_names(self.patched)[key]
        buf = bytearray(self.patched.buf)
        o = self.patched.sl.fileoff(va)
        end = buf.index(b"\0", o)
        at = buf.index(b"_ABt", o, end)
        buf[at:at + 4] = b"_AAt"
        with tempfile.NamedTemporaryFile(dir=support.WORK, delete=False) as f:
            f.write(buf)
        try:
            broken = swiftmeta.SwiftImage(f.name)
            plain_va = field_names(self.plain)[key]
            self.assertNotEqual(swiftmeta.decode(broken, va), swiftmeta.decode(self.plain, plain_va))
        finally:
            os.unlink(f.name)

    def test_originals_table(self):
        """Saved originals: found the way libspotifill finds them (magic in the
        header padding), each pointing at a rewritten name and holding a copy
        of the original bytes with symbolic references still resolving."""
        keep = demangling_cache_targets(self.fixture, self.original)
        self.assertGreater(len(keep), 0)
        path = os.path.join(support.WORK, "Fixture.originals")
        _, _, saved = rewrite_copy(self.fixture, path, keep)
        self.assertEqual(saved, len(keep))
        image = swiftmeta.SwiftImage(path)
        sl = image.sl

        header_end = 32 + sl.sizeofcmds
        first_section = header_end + sl.header_room()
        start = (header_end + 7) & ~7
        blob = bytes(image.buf[start:first_section]).find(b"SPFLXJ01")
        self.assertGreaterEqual(blob, 0)
        blob += start
        self.assertEqual(blob % 8, 0)
        count = struct.unpack_from("<I", image.buf, blob + 8)[0]
        self.assertEqual(count, saved)
        text_vm = 0x100000000
        for i in range(count):
            e = blob + 16 + 12 * i
            name_rel, orig_rel, length = struct.unpack_from("<iiI", image.buf, e)
            name_va = text_vm + e + name_rel
            orig_va = text_vm + e + 4 + orig_rel
            self.assertIn(name_va, keep)
            self.assertLessEqual(e + 4 + orig_rel + length, first_section)  # copy inside the padding
            self.assertEqual(image.byte(orig_va + length), 0)
            # The copy equals the original name, references to the same targets.
            self.assertEqual(image.raw_name(orig_va), self.original.raw_name(name_va))
            # And the name in place was rewritten to the plain form.
            kinds = [p[0] for p in image.raw_name(name_va) if isinstance(p, tuple)]
            self.assertFalse(set(kinds) & set(SHAPE_REFS))


def decode_arm64(word, pc):
    """The handful of instructions accessor stubs use, decoded independently
    of the patcher's encoders: returns (op, register, value)."""
    rd = word & 0x1F
    if word & 0x9F000000 in (0x10000000, 0x90000000):  # adr / adrp
        imm = ((word >> 5) & 0x7FFFF) << 2 | (word >> 29) & 3
        imm -= (1 << 21) if imm & (1 << 20) else 0
        if word & 0x80000000:
            return "adrp", rd, (pc & ~0xFFF) + (imm << 12)
        return "adr", rd, pc + imm
    if word & 0xFFC00000 == 0x91000000:  # add xd, xn, #imm
        return "add", rd, ((word >> 10) & 0xFFF, (word >> 5) & 0x1F)
    if word & 0xFFC00000 == 0xF9400000:  # ldr xt, [xn, #imm]
        return "ldr", rd, (((word >> 10) & 0xFFF) * 8, (word >> 5) & 0x1F)
    if word & 0xFFE00000 == 0xD2800000:  # movz xd, #imm
        return "mov", rd, (word >> 5) & 0xFFFF
    if word & 0xFFFFFC1F == 0xD61F0000:  # br xn
        return "br", (word >> 5) & 0x1F, None
    raise AssertionError(f"unexpected instruction {word:#010x} at {pc:#x}")


@needs_toolchain
class AccessorStubTests(unittest.TestCase):
    """Accessor-function stubs (0x09 references) for names the plain form
    doesn't fit in place. Swift 5.8 can't write those names (`any P & Q<X>`),
    so emit a stub for one of the fixture's shapes directly."""

    def setUp(self):
        fixture, _ = support.fixtures()
        with open(fixture, "rb") as f:
            self.buf = bytearray(f.read())
        self.sl = sp.Slice(self.buf, 0)
        self.rw = sp._ExtExistentialRewriter(self.sl)
        self.rw.stubs, self.rw.stub_cursor = {}, 0
        self.rw.name_slot = sp.bound_slot(self.sl, "_swift_getTypeByMangledNameInContext")
        self.rw.ext_slot = sp.bound_slot(self.sl, "_swift_getExtendedExistentialTypeMetadata")
        image = swiftmeta.SwiftImage(fixture)
        self.shape = next(p[1] for va in field_names(image).values() for p in image.raw_name(va)
                          if isinstance(p, tuple) and p[0] == 0x0B)
        self.path = os.path.join(support.WORK, "Fixture.stub")

    def code(self, entry, count):
        out = []
        for i in range(count):
            pc = entry + 4 * i
            out.append(decode_arm64(struct.unpack_from("<I", self.buf, self.sl.fileoff(pc))[0], pc))
        return out

    def assert_tail_call(self, ops, slot):
        (op1, r1, page), (op2, r2, (lo, base)), (op3, r3, _) = ops
        self.assertEqual((op1, r1, op2, r2, base, op3, r3), ("adrp", 16, "ldr", 16, 16, "br", 16))
        self.assertEqual(page + lo, slot)

    def test_name_stub_without_ext_metadata_import(self):
        """Spotify 9.0.58 doesn't import swift_getExtendedExistentialTypeMetadata:
        the stub must pass a plain name to swift_getTypeByMangledNameInContext."""
        self.rw.ext_slot = None  # as in 9.0.58
        self.assertIsNotNone(self.rw.name_slot)
        entry = self.rw.accessor_stub(self.shape, True)
        self.assertIsNotNone(entry)
        self.assertLess(self.sl.fileoff(entry), 32 + self.sl.sizeofcmds + self.sl.header_room())  # header padding
        ops = self.code(entry, 7)
        (op, reg, name_va), (_, r1, length), (_, r2, z2), (_, r3, z3) = ops[:4]
        self.assertEqual((op, reg, r1, r2, z2, r3, z3), ("adr", 0, 1, 2, 0, 3, 0))
        self.assert_tail_call(ops[4:], self.rw.name_slot)
        with open(self.path, "wb") as f:
            f.write(self.buf)
        image = swiftmeta.SwiftImage(self.path)
        self.assertEqual(image.byte(name_va + length), 0)
        self.assertEqual(swiftmeta.decode(image, name_va), ("existential", (("ref", "_$s7Fixture1PMp"),)))

    def test_ext_metadata_stub(self):
        """With the import (9.1.x): pass the shape and NULL arguments to
        swift_getExtendedExistentialTypeMetadata (libspotifill)."""
        self.assertIsNotNone(self.rw.ext_slot)  # the fixture imports it (generic `any P<T>`)
        entry = self.rw.accessor_stub(self.shape, True)
        ops = self.code(entry, 6)
        (op1, r1, page), (op2, r2, (lo, base)), (op3, r3, zero) = ops[:3]
        self.assertEqual((op1, r1, op2, r2, base, op3, r3, zero), ("adrp", 0, "add", 0, 0, "mov", 1, 0))
        self.assertEqual(page + lo, self.shape)
        self.assert_tail_call(ops[3:], self.rw.ext_slot)

    def test_one_stub_per_shape(self):
        first = self.rw.accessor_stub(self.shape, True)
        self.assertEqual(self.rw.accessor_stub(self.shape, True), first)


@needs_toolchain
@needs_dylib
class PatchIPATests(unittest.TestCase):
    """spotifill.py end to end on an IPA wrapping the fixture."""

    @classmethod
    def setUpClass(cls):
        fixture, _ = support.fixtures()
        cls.tmp = tempfile.mkdtemp(dir=support.WORK)
        app = os.path.join(cls.tmp, "in/Payload/Fixture.app")
        os.makedirs(os.path.join(app, "PlugIns/Widget.appex"))
        os.makedirs(os.path.join(app, "Watch/Watch.app"))
        with open(os.path.join(app, "PlugIns/Widget.appex/Info.plist"), "wb") as f:
            plistlib.dump({"MinimumOSVersion": "16.1"}, f)
        shutil.copy(fixture, os.path.join(app, "Fixture"))
        with open(os.path.join(app, "Info.plist"), "wb") as f:
            plistlib.dump({"CFBundleExecutable": "Fixture", "CFBundleIdentifier": "test.fixture",
                           "CFBundleShortVersionString": "1.0", "MinimumOSVersion": "16.1"},
                          f, fmt=plistlib.FMT_BINARY)
        cls.ipa = os.path.join(cls.tmp, "in.ipa")
        sp.repack(os.path.join(cls.tmp, "in"), cls.ipa)

        cls.out = os.path.join(cls.tmp, "out/Fixture-patched.ipa")
        cls.log = run([sys.executable, os.path.join(support.TOOLS, "spotifill.py"), cls.ipa, "-o", cls.out,
                       "--file-sharing"], cwd=cls.tmp).stdout
        cls.app = os.path.join(cls.tmp, "x/Payload/Fixture.app")
        with zipfile.ZipFile(cls.out) as zf:
            assert zf.testzip() is None
            zf.extractall(os.path.join(cls.tmp, "x"))
        cls.binds = {}
        out = run(["llvm-objdump", "--macho", "--dyld-info", os.path.join(cls.app, "Fixture")]).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 7 and parts[4] == "bind":
                cls.binds[parts[-1]] = parts[-2]

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_nothing_weakened(self):
        self.assertNotIn("WEAKENED", self.log)
        self.assertNotIn("left as-is", self.log)

    def test_extensions_and_watch_removed(self):
        self.assertFalse(os.path.exists(os.path.join(self.app, "PlugIns")))
        self.assertFalse(os.path.exists(os.path.join(self.app, "Watch")))

    def test_info_plist(self):
        with open(os.path.join(self.app, "Info.plist"), "rb") as f:
            raw = f.read()
        self.assertTrue(raw.startswith(b"bplist"))  # format kept
        info = plistlib.loads(raw)
        self.assertEqual(info["MinimumOSVersion"], "15.0")
        self.assertIs(info["UIFileSharingEnabled"], True)
        self.assertIs(info["LSSupportsOpeningDocumentsInPlace"], True)

    def test_dylib_bundled(self):
        with open(os.path.join(self.app, "Frameworks/libspotifill.dylib"), "rb") as a, open(support.DYLIB, "rb") as b:
            self.assertEqual(a.read(), b.read())

    def test_binary_load_commands(self):
        exe = os.path.join(self.app, "Fixture")
        self.assertEqual(support.macho_minos(exe), "15.0")
        libs = run(["llvm-otool", "-L", exe]).stdout
        self.assertIn(sp.POLYFILL_INSTALL_NAME, libs)

    def test_polyfilled_imports_bound_to_libspotifill(self):
        for sym in ("_$ss15ContinuousClockV3nowAB7InstantVvg", "_$ss15ContinuousClockVMa",
                    "_$ss15ContinuousClockVABycfC"):
            with self.subTest(sym=sym):
                self.assertEqual(self.binds.get(sym), "libspotifill")

    def test_runtime_overrides_bound_to_libspotifill(self):
        for sym in ("_swift_dynamicCast", "_swift_getTypeByMangledNameInContext"):
            with self.subTest(sym=sym):
                self.assertEqual(self.binds.get(sym), "libspotifill")

    def test_other_imports_untouched(self):
        self.assertEqual(self.binds.get("_swift_release"), "libswiftCore")

    def test_dry_run_writes_nothing(self):
        out = os.path.join(self.tmp, "dry.ipa")
        log = run([sys.executable, os.path.join(support.TOOLS, "spotifill.py"), self.ipa, "-o", out,
                   "--dry-run"]).stdout
        self.assertIn("dry run: 0 imports would be weakened", log)
        self.assertFalse(os.path.exists(out))


if __name__ == "__main__":
    unittest.main()
