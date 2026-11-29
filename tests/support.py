"""Shared paths and helpers for the test suite.

Tests that need the theos toolchain, SDKs or a built libspotifill skip
themselves (with the reason) when those aren't there, so the pure-Python
tests still run anywhere. CI provides everything (see .github/workflows)."""

import functools
import os
import re
import shutil
import subprocess
import sys
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
TOOLS = os.path.join(REPO, "tools")
sys.path.insert(0, TOOLS)

THEOS = os.environ.get("THEOS", os.path.expanduser("~/git/theos"))
TOOLCHAIN = os.path.join(THEOS, "toolchain/linux/iphone")
SDK15 = os.path.join(THEOS, "sdks/iPhoneOS15.6.sdk")
SDK16 = os.path.join(THEOS, "sdks/iPhoneOS16.5.sdk")
DYLIB = os.path.join(REPO, "build/libspotifill.dylib")
WORK = os.path.join(REPO, "build/tests")
FIXTURE_SRC = os.path.join(REPO, "tests/fixture/fixture.swift")


def _missing(paths_or_tools):
    out = []
    for item in paths_or_tools:
        if os.sep in item:
            if not os.path.exists(item):
                out.append(item)
        elif shutil.which(item) is None:
            out.append(item)
    return out


def requires(*items):
    """Skip (saying what's missing) when a tool or path isn't there; with
    SPOTIFILL_REQUIRE_ALL set (CI), fail instead: a broken setup must not
    pass as a green run of skipped tests."""
    missing = _missing(items)
    if not missing:
        return lambda obj: obj
    reason = "missing: " + ", ".join(missing)
    if not os.environ.get("SPOTIFILL_REQUIRE_ALL"):
        return unittest.skip(reason)

    def fail(cls):
        def setUpClass(_):
            raise AssertionError(reason)
        cls.setUpClass = classmethod(setUpClass)
        return cls
    return fail


needs_toolchain = requires(os.path.join(TOOLCHAIN, "bin/swiftc"), SDK15, SDK16, "clang", "llvm-nm", "llvm-objdump")
needs_dylib = requires(DYLIB, SDK15, "llvm-nm", "llvm-otool")


def run(cmd, **kw):
    kw.setdefault("capture_output", True)
    kw.setdefault("text", True)
    res = subprocess.run(cmd, **kw)
    if res.returncode != 0:
        raise AssertionError(f"{cmd[0]} failed ({res.returncode}):\n{res.stdout}\n{res.stderr}")
    return res


def build_fixture(source, out):
    """Compile and link a Swift file as an iOS 16.1 executable the way Spotify
    is built: arm64, chained fixups (ld64.lld; theos' ld64 writes the older
    dyld info, which the patcher doesn't handle)."""
    obj = out + ".o"
    env = dict(os.environ, PATH=os.path.join(TOOLCHAIN, "bin") + os.pathsep + os.environ["PATH"])
    run(["swiftc", "-parse-as-library", "-target", "arm64-apple-ios16.1", "-sdk", SDK16,
         "-resource-dir", os.path.join(TOOLCHAIN, "lib/swift"), "-O", "-module-name", "Fixture",
         "-c", source, "-o", obj], env=env)
    run(["clang", "-target", "arm64-apple-ios16.1", "-isysroot", SDK16, "-fuse-ld=lld",
         "-Wl,-fixup_chains", obj, "-o", out, "-L" + os.path.join(SDK16, "usr/lib/swift"), "-lswiftCore"])
    return out


@functools.lru_cache(maxsize=None)
def fixtures():
    """(constrained build, plain-existential build), built once per run."""
    os.makedirs(WORK, exist_ok=True)
    with open(FIXTURE_SRC) as f:
        src = f.read()
    plain_src = os.path.join(WORK, "plain.swift")
    with open(plain_src, "w") as f:
        f.write(re.sub(r"any P<\w+>", "any P", src))
    return (build_fixture(FIXTURE_SRC, os.path.join(WORK, "Fixture")),
            build_fixture(plain_src, os.path.join(WORK, "Plain")))


def macho_minos(path):
    out = run(["llvm-otool", "-l", path]).stdout
    m = re.search(r"cmd LC_BUILD_VERSION.*?minos (\S+)", out, re.S)
    return m and m.group(1)
