"""Both shells must redact the same things, and leave ordinary commands alone."""
import os
import shutil
import subprocess
import unittest

from pty_session import UTF8, bash_supported

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CASES = []
with open(os.path.join(HERE, "redact_cases.tsv"), encoding="utf-8") as f:
    for line in f:
        if line.startswith("#") or not line.strip():
            continue
        src, want = line.rstrip("\n").split("\t")
        CASES.append((src, src if want == "-" else want))

LOOP = {
    "zsh": ["zsh", "-f", "-c", 'source "$1"; while IFS= read -r l; do _wl_redact "$l"; print -r -- "$REPLY"; done', "x",
            os.path.join(ROOT, "worklog.zsh")],
    "zsh-lite": ["zsh", "-f", "-c", 'source "$1"; while IFS= read -r l; do _wl_redact "$l"; print -r -- "$REPLY"; done', "x",
                 os.path.join(ROOT, "lite", "worklog-lite.zsh")],
    # bash only defines worklog in interactive shells, hence -i
    "bash": ["bash", "--norc", "--noprofile", "-i", "-c",
             'source "$1"; while IFS= read -r l; do _wl_redact "$l"; printf "%s\\n" "$REPLY"; done', "x",
             os.path.join(ROOT, "worklog.bash")],
}


class TestRedaction(unittest.TestCase):
    def check(self, shell):
        if not shutil.which(LOOP[shell][0]):
            self.skipTest(shell + " not installed")
        if shell == "bash" and not bash_supported():
            self.skipTest("worklog.bash needs bash 4.2+")
        env = dict(os.environ, LANG=UTF8, LC_ALL=UTF8)
        p = subprocess.run(LOOP[shell], input="\n".join(c[0] for c in CASES) + "\n", env=env,
                           capture_output=True, text=True, timeout=30)
        got = p.stdout.splitlines()
        self.assertEqual(len(got), len(CASES), p.stderr)
        for (src, want), g in zip(CASES, got):
            self.assertEqual(g, want, "%s: %r" % (shell, src))

    def test_zsh(self):
        self.check("zsh")

    def test_bash(self):
        self.check("bash")

    def test_zsh_lite(self):
        self.check("zsh-lite")


if __name__ == "__main__":
    unittest.main()
