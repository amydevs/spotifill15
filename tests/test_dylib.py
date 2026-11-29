"""The built libspotifill.dylib: loadable on iOS 15 and exporting what the
patcher binds to it. (Its runtime behaviour needs a device; see README.)"""

import os
import re
import sys
import unittest

import support
from support import needs_dylib, run
import spotifill as sp


@needs_dylib
class DylibTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.exports = sp.polyfill_symbols(support.DYLIB)

    def test_no_strong_imports_missing_on_ios15(self):
        out = run([sys.executable, os.path.join(support.TOOLS, "missing_symbols.py"), support.SDK15,
                   support.DYLIB]).stdout
        m = re.search(r"=> (\d+) strong missing symbols", out)
        self.assertIsNotNone(m, out)
        self.assertEqual(m.group(1), "0", out)

    def test_intended_exports_present(self):
        run([os.path.join(support.TOOLS, "check_exports.sh"), support.DYLIB], cwd=support.REPO)

    def test_targets_ios15(self):
        self.assertEqual(support.macho_minos(support.DYLIB), "15.0")

    def test_install_name(self):
        out = run(["llvm-otool", "-D", support.DYLIB]).stdout
        self.assertEqual(out.split()[-1], sp.POLYFILL_INSTALL_NAME)

    def test_runtime_overrides_exported(self):
        for sym in sorted(sp.OVERRIDES) + ["_swift_getExtendedExistentialTypeMetadata",
                                            "_swift_getExtendedExistentialTypeMetadata_unique"]:
            with self.subTest(sym=sym):
                self.assertIn(sym, self.exports)

    def test_nothing_exported_twice_under_sdk_names(self):
        """Exports that iOS 15.6 already has would shadow the system's copy
        for patched binaries; only the deliberate overrides may."""
        from missing_symbols import load_sdk
        libs, _ = load_sdk(support.SDK15)
        system = set().union(*libs.values())
        shadowing = sorted(s for s in self.exports & system if s not in sp.OVERRIDES)
        self.assertEqual(shadowing, [])


if __name__ == "__main__":
    unittest.main()
