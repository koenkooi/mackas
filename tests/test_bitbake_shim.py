#!/usr/bin/env python3
#
# Tests for mackas-uibridge/bitbake -- the shim mounted at OE-core's
# untracked scripts/bitbake (#156). Runs it as a real subprocess against a
# fake bitbake tree laid out like the real one (bin/bitbake + lib/bb/ui), with
# PATH ordered the way oe-buildenv-internal orders it.
#
# Copyright (C) 2026 Koen Kooi <koen@dominion.thruhere.net>
# SPDX-License-Identifier: GPL-3.0-or-later

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHIM = os.path.join(REPO, "mackas-uibridge", "bitbake")

# Stands in for bin/bitbake: reports what the shim set up, then exits with
# the status given as its last argument.
FAKE_BITBAKE = """#!/usr/bin/env python3
import json, os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "lib"))
import bb.ui
if __name__ == "__main__":
    print(json.dumps({
        "file": os.path.realpath(__file__),
        "argv": sys.argv,
        "ui": os.environ.get("BITBAKE_UI"),
        "bb_ui_file": os.path.realpath(bb.ui.__file__),
    }))
    sys.exit(int(sys.argv[-1]))
"""


class ShimTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.oe_scripts = os.path.join(self.tmp, "openembedded-core", "scripts")
        self.bb_bin = os.path.join(self.tmp, "bitbake", "bin")
        ui = os.path.join(self.tmp, "bitbake", "lib", "bb", "ui")
        os.makedirs(self.oe_scripts)
        os.makedirs(self.bb_bin)
        os.makedirs(ui)
        for d in (os.path.dirname(ui), ui):
            open(os.path.join(d, "__init__.py"), "w").close()
        self.real = os.path.join(self.bb_bin, "bitbake")
        with open(self.real, "w") as f:
            f.write(FAKE_BITBAKE)
        os.chmod(self.real, 0o755)
        shim = os.path.join(self.oe_scripts, "bitbake")
        shutil.copy(SHIM, shim)
        os.chmod(shim, 0o755)
        self.shim = shim

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_shim(self, *args, env_extra=None, path=None):
        env = {k: v for k, v in os.environ.items() if k != "BITBAKE_UI"}
        env["PATH"] = path if path is not None else os.pathsep.join(
            [self.oe_scripts, self.bb_bin, os.path.dirname(sys.executable), "/usr/bin", "/bin"])
        env.pop("PYTHONPATH", None)
        env.update(env_extra or {})
        return subprocess.run([sys.executable, self.shim, *args], env=env,
                              capture_output=True, text=True)

    def report(self, proc):
        return json.loads(proc.stdout.strip().splitlines()[-1])

    def test_runs_the_real_bitbake_with_the_bridge_ui(self):
        p = self.run_shim("core-image-minimal", "0")
        self.assertEqual(p.returncode, 0, p.stderr)
        r = self.report(p)
        self.assertEqual(r["file"], os.path.realpath(self.real))
        self.assertEqual(r["argv"], [os.path.realpath(self.real), "core-image-minimal", "0"])
        self.assertEqual(r["ui"], "mackasjson")
        # bb came from the real checkout's lib/, not from anywhere else.
        self.assertTrue(r["bb_ui_file"].startswith(os.path.realpath(
            os.path.join(self.tmp, "bitbake", "lib"))), r["bb_ui_file"])

    def test_user_ui_choice_wins(self):
        p = self.run_shim("x", "0", env_extra={"BITBAKE_UI": "taskexp"})
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.report(p)["ui"], "taskexp")

    def test_exit_status_passes_through(self):
        p = self.run_shim("x", "3")
        self.assertEqual(p.returncode, 3, p.stderr)

    def test_no_real_bitbake_fails_loudly(self):
        p = self.run_shim("x", "0", path=os.pathsep.join([self.oe_scripts, "/usr/bin", "/bin"]))
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("no real bitbake on PATH", p.stderr)


if __name__ == "__main__":
    unittest.main()
