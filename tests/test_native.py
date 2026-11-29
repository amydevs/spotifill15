"""libspotifill C code that can run natively (no iOS runtime involved)."""

import os
import shutil
import unittest

import support
from support import run


@unittest.skipIf(shutil.which("cc") is None, "missing: cc")
class OriginalsScanTests(unittest.TestCase):
    def test_originals_scan(self):
        """src/originals_scan.h on fake images that end at a guard page,
        including a shared-cache library (the launch crash)."""
        os.makedirs(support.WORK, exist_ok=True)
        exe = os.path.join(support.WORK, "test_originals_scan")
        run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-g", "-fsanitize=address,undefined",
             os.path.join(support.REPO, "tests/c/test_originals_scan.c"), "-o", exe])
        run([exe])
