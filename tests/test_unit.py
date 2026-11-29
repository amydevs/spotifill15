"""Pure-Python tests of the patcher's building blocks (no toolchain needed)."""

import io
import os
import plistlib
import struct
import tempfile
import unittest
import zipfile

import support  # noqa: F401  (puts tools/ on sys.path)
import spotifill as sp


def tiny_macho(first_section_offset=0x4000, size=0x8000):
    """A minimal arm64 MH_EXECUTE: one __TEXT segment with one __text section."""
    seg = struct.pack("<II16sQQQQiiII", sp.LC_SEGMENT_64, 72 + 80, b"__TEXT", 0x100000000, size, 0, size,
                      5, 5, 1, 0)
    sect = struct.pack("<16s16sQQIIIIIIII", b"__text", b"__TEXT", 0x100000000 + first_section_offset, 4,
                       first_section_offset, 2, 0, 0, 0x80000400, 0, 0, 0)
    header = struct.pack("<8I", sp.MH_MAGIC_64, 0x0100000C, 0, 2, 1, len(seg) + len(sect), 0, 0)
    buf = bytearray(size)
    buf[:len(header) + len(seg) + len(sect)] = header + seg + sect
    return buf


class VersionTests(unittest.TestCase):
    def test_round_trip(self):
        for v in ("15.0", "16.1", "15.8.8"):
            n = sp.encode_version(v)
            self.assertEqual(sp.encode_version(sp.decode_version(n)), n)

    def test_ordering(self):
        self.assertLess(sp.encode_version("15.0"), sp.encode_version("15.6"))
        self.assertLess(sp.encode_version("15.8.8"), sp.encode_version("16.1"))


class LoadCommandTests(unittest.TestCase):
    def test_add_dylib(self):
        buf = tiny_macho()
        sl = sp.Slice(buf, 0)
        room = sl.header_room()
        ordinal = sl.add_dylib(sp.POLYFILL_INSTALL_NAME)
        self.assertEqual(ordinal, 1)
        self.assertEqual([name for _, _, name in sl.dylibs()], [sp.POLYFILL_INSTALL_NAME])
        reread = sp.Slice(buf, 0)  # the header itself was updated
        self.assertEqual(reread.ncmds, 2)
        self.assertEqual([name for _, _, name in reread.dylibs()], [sp.POLYFILL_INSTALL_NAME])
        self.assertLess(reread.header_room(), room)
        self.assertEqual(reread.header_room() % 8, room % 8)  # commands stay 8-byte sized

    def test_refuses_without_room(self):
        sl = sp.Slice(tiny_macho(first_section_offset=32 + 152 + 16), 0)
        with self.assertRaises(RuntimeError):
            sl.add_dylib(sp.POLYFILL_INSTALL_NAME)

    def test_refuses_non_zero_padding(self):
        buf = tiny_macho()
        buf[32 + 152 + 8] = 0xAA  # something already lives in the padding
        with self.assertRaises(RuntimeError):
            sp.Slice(buf, 0).add_dylib(sp.POLYFILL_INSTALL_NAME)

    def test_not_macho(self):
        self.assertEqual(list(sp.macho_slices(bytearray(b"\0" * 64))), [])


class SubstitutionModelTests(unittest.TestCase):
    """The numbering rule, verified against swiftc 5.8: context symbolic
    references, `Sg` and `G` are numbered; existentials and identifiers aren't."""

    REF = b"\x01\0\0\0\0"

    def nodes(self, name):
        return sp._substitution_nodes(sp._name_tokens(name, 0, len(name)))

    def test_existential_not_numbered(self):
        nodes, ok = self.nodes(self.REF + b"_pSg_ABt")  # (P?, AB = P?)
        self.assertTrue(ok)
        self.assertEqual(len(nodes), 2)  # P, P?
        self.assertIsNone(nodes[1])  # Sg is composite

    def test_bound_generic_numbered(self):
        nodes, ok = self.nodes(b"SDySS" + self.REF + b"_pG")
        self.assertTrue(ok)
        self.assertEqual(len(nodes), 2)  # P, Dictionary<String, P>

    def test_standard_types_not_numbered(self):
        nodes, ok = self.nodes(b"SiSSSgSaySiG")
        self.assertTrue(ok)
        self.assertEqual(len(nodes), 2)  # String?, [Int]

    def test_identifiers_unsupported(self):
        _, ok = self.nodes(b"7Fixture07FailureB0V")
        self.assertFalse(ok)


class IPAFileTests(unittest.TestCase):
    def test_safe_extract_rejects_traversal(self):
        for evil in ("../evil", "Payload/../../evil"):
            data = io.BytesIO()
            with zipfile.ZipFile(data, "w") as zf:
                zf.writestr(evil, b"x")
            with tempfile.TemporaryDirectory() as d, zipfile.ZipFile(data) as zf:
                with self.assertRaises(RuntimeError):
                    sp.safe_extract(zf, os.path.join(d, "work"))

    def test_safe_extract_keeps_modes(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as zf:
            info = zipfile.ZipInfo("Payload/A.app/A")
            info.external_attr = 0o100755 << 16
            zf.writestr(info, b"x")
        with tempfile.TemporaryDirectory() as d, zipfile.ZipFile(data) as zf:
            sp.safe_extract(zf, d)
            self.assertEqual(os.stat(os.path.join(d, "Payload/A.app/A")).st_mode & 0o777, 0o755)

    def test_set_min_os(self):
        for fmt in (plistlib.FMT_BINARY, plistlib.FMT_XML):
            with tempfile.TemporaryDirectory() as d:
                p = os.path.join(d, "Info.plist")
                with open(p, "wb") as f:
                    plistlib.dump({"MinimumOSVersion": "16.1", "Other": 1}, f, fmt=fmt)
                self.assertEqual(sp.set_min_os(p, "15.0"), "16.1")
                with open(p, "rb") as f:
                    raw = f.read()
                self.assertEqual(raw.startswith(b"bplist"), fmt == plistlib.FMT_BINARY)  # format kept
                self.assertEqual(plistlib.loads(raw), {"MinimumOSVersion": "15.0", "Other": 1})
                self.assertIsNone(sp.set_min_os(p, "15.0"))  # never raised, no-op when lower

    def test_repack_creates_output_dir(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "src")
            os.makedirs(os.path.join(src, "Payload/A.app"))
            for name in ("b", "a"):
                with open(os.path.join(src, "Payload/A.app", name), "w") as f:
                    f.write(name)
            out = os.path.join(d, "new/dir/out.ipa")
            sp.repack(src, out)
            with zipfile.ZipFile(out) as zf:
                self.assertIsNone(zf.testzip())
                self.assertEqual(zf.namelist(), ["Payload/A.app/a", "Payload/A.app/b"])
            self.assertFalse(os.path.exists(out + ".tmp"))


if __name__ == "__main__":
    unittest.main()
