"""Colour in `worklog show` / `worklog follow`: same output in every edition, safe, and plain when it should be."""
import os
import re
import shutil
import subprocess
import tempfile
import unittest

from pty_session import UTF8, bash_supported, run

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
EXAMPLE = os.path.join(ROOT, "examples", "amr-survey.log")
with open(EXAMPLE, encoding="utf-8") as _f:
    EXAMPLE_TEXT = _f.read()
ENV = dict(os.environ, LANG=UTF8, LC_ALL=UTF8)
EDITIONS = {
    "zsh": ["zsh", "-f", "-c", 'source "$1"; _wl_paint "$2"', "x", os.path.join(ROOT, "worklog.zsh")],
    "lite": ["zsh", "-f", "-c", 'source "$1"; _wl_paint "$2"', "x", os.path.join(ROOT, "lite", "worklog-lite.zsh")],
    "bash": ["bash", "--norc", "--noprofile", "-i", "-c", 'source "$1"; _wl_paint "$2"', "x", os.path.join(ROOT, "worklog.bash")],
}
SGR = re.compile(r"\x1b\[[0-9;]*m")
HOSTILE = ("=== worklog ON — 2026-12-17 10:00:00 — h — ~ ===\n"
           "10:00:01  $ echo \x1b]0;HACKED\x07 \x1b[2J\u202eevil\n            ↳ EXIT 2 · 0s\n"
           "10:00:02  # note \x1b[31mfake red\x1b[0m\n10:00:03  [nextflow run · ERR · session x]\n")
PARTIAL = ("            -o trim/S14_R1.fq.gz\n            ↳ ok · 3s\n10:00:04  #? q\n10:00:05  #= a\n"
           "10:00:06  $ [private command not logged]\n            ↳ ok · 0s\n10:00:07  $ still running\n")


def usable():
    """Editions this machine can run (bash needs 4.2+; macOS ships 3.2)."""
    return [e for e in EDITIONS if shutil.which(EDITIONS[e][0]) and (e != "bash" or bash_supported())]


def paint(edition, text, hold="1"):
    if not shutil.which(EDITIONS[edition][0]):
        raise unittest.SkipTest(EDITIONS[edition][0] + " not installed")
    if edition == "bash" and not bash_supported():
        raise unittest.SkipTest("worklog.bash needs bash 4.2+")
    p = subprocess.run(EDITIONS[edition] + [hold], input=text.encode(), env=ENV, capture_output=True, timeout=30)
    return p.stdout.decode()


class TestPainter(unittest.TestCase):
    def test_editions_match_byte_for_byte(self):
        example = EXAMPLE_TEXT
        for text in (example, HOSTILE, PARTIAL):
            for hold in ("1", "0"):
                outs = {e: paint(e, text, hold) for e in usable()}
                for e in outs:
                    self.assertEqual(outs["zsh"], outs[e], e + " hold=" + hold)

    def test_text_is_unchanged_apart_from_colour(self):
        example = EXAMPLE_TEXT
        self.assertEqual(SGR.sub("", paint("zsh", example)), example)

    def test_colours_by_meaning(self):
        out = paint("zsh", EXAMPLE_TEXT)

        def line(needle):
            return next(ln for ln in out.splitlines() if needle in ln)

        self.assertIn("\x1b[31mRscript ../../scripts/plot_amr_heatmap.R ../../amr/card_b2.tsv", out)  # failed: red
        self.assertIn("\x1b[1m\x1b[31m            ↳ EXIT 1", out)
        self.assertIn("\x1b[32m            ↳ ok", out)
        self.assertIn("\x1b[1m\x1b[4m## Batch 2", line("## Batch 2"))
        self.assertIn("\x1b[1m\x1b[35m#! ", line("#! Adapter"))
        self.assertIn("\x1b[34m#? ", line("#? Is 16 GB"))
        self.assertIn("\x1b[32m#= ", line("#= Switching"))
        self.assertIn("\x1b[33m# 38 bins", line("# 38 bins"))
        self.assertIn("\x1b[31m[nextflow nostalgic_kare · ERR", out)
        self.assertIn("\x1b[36m[nextflow nostalgic_kare · OK", out)
        self.assertIn("\x1b[2m[git ", line("[git amr-survey main@4c1e9a2]"))

    def test_follow_mode_prints_commands_straight_away(self):
        out = paint("zsh", "10:00:07  $ long job\n", hold="0")
        self.assertIn("long job", out)
        out = paint("zsh", "10:00:07  $ long job\n            ↳ EXIT 1 · 9s\n", hold="0")
        self.assertNotIn("\x1b[31mlong job", out)        # already shown before the result arrived

    def test_hostile_log_cannot_send_escape_codes(self):
        for e in usable():
            out = paint(e, HOSTILE)
            rest = SGR.sub("", out)
            self.assertNotIn("\x1b", rest, e)
            self.assertNotIn("\x07", rest, e)
            self.assertNotIn("\u202e", out, e)
            self.assertNotIn("\x1b[31mfake red", out, e)


class TestShowAndFollow(unittest.TestCase):
    SHELLS = {
        "zsh": (["zsh", "-f", "-i"], "source " + os.path.join(ROOT, "worklog.zsh")),
        "lite": (["zsh", "-f", "-i"], "source " + os.path.join(ROOT, "lite", "worklog-lite.zsh")),
        "bash": (["bash", "--norc", "--noprofile", "-i"], "source " + os.path.join(ROOT, "worklog.bash")),
    }

    def session(self, name, lines, setup=None):
        argv, rc = self.SHELLS[name]
        if not shutil.which(argv[0]):
            self.skipTest(argv[0] + " not installed")
        if name == "bash" and not bash_supported():
            self.skipTest("worklog.bash needs bash 4.2+")
        tmp = tempfile.mkdtemp()
        logs = os.path.join(tmp, "logs")
        os.makedirs(logs)
        shutil.copy(EXAMPLE, os.path.join(logs, "amr.log"))
        env = {"HOME": tmp, "PATH": os.environ["PATH"], "TERM": "xterm-256color", "LANG": UTF8,
               "WORKLOG_DIR": logs}
        return tmp, run(argv, env, [rc] + lines, tmp)

    def test_show_colour_on_terminal_plain_when_piped_or_no_color(self):
        for name in self.SHELLS:
            _, out = self.session(name, ["echo M1", "worklog show amr 12", "echo M2", "worklog show amr 12 | cat",
                                         "echo M3", "NO_COLOR=1 worklog show amr 12", "echo M4"])
            tty = out[out.rindex("M1"):out.rindex("M2")]
            piped = out[out.rindex("M2"):out.rindex("M3")]
            nocolor = out[out.rindex("M3"):out.rindex("M4")]
            self.assertIn("\x1b[32m            ↳ ok", tty, name)
            self.assertIn("13:50:16  [git amr-survey main@e51d2f8]", piped, name)
            for part in (piped, nocolor):
                self.assertIn("13:50:16  [git amr-survey main@e51d2f8]", part, name)
                self.assertIn("            ↳ ok", part, name)
                for code in ("\x1b[32m", "\x1b[31m", "\x1b[33m", "\x1b[34m", "\x1b[35m", "\x1b[36m", "\x1b[2m"):
                    self.assertNotIn(code, part, name)

    def test_follow_shows_new_lines_live_and_ctrl_c_returns(self):
        for name, (argv, rc) in self.SHELLS.items():
            if not shutil.which(argv[0]) or (name == "bash" and not bash_supported()):
                continue
            tmp = tempfile.mkdtemp()
            logs = os.path.join(tmp, "logs")
            os.makedirs(logs)
            log_path = os.path.join(logs, "amr.log")
            shutil.copy(EXAMPLE, log_path)

            def append(path=log_path):
                with open(path, "a", encoding="utf-8") as f:
                    f.write("22:00:00  #? appended while following\n")

            env = {"HOME": tmp, "PATH": os.environ["PATH"], "TERM": "xterm-256color", "LANG": UTF8,
                   "WORKLOG_DIR": logs}
            out = run(argv, env, [rc, ("worklog follow amr", 1.5), append, ("", 2.5), (b"\x03", 1.0),
                                  "echo BACK-AT-PROMPT"], tmp)
            self.assertIn("\x1b[34m#? appended while following", out, name)
            self.assertIn("following amr.log", SGR.sub("", out), name)
            self.assertIn("BACK-AT-PROMPT\r\n", out[out.index("appended while following"):], name)

if __name__ == "__main__":
    unittest.main()
