"""Live-session tests: the same scenario typed into zsh and bash.

Run:  python3 -m unittest discover -s tests -v
Needs zsh and/or bash, plus git. A shell that isn't installed is skipped.
"""
import os
import re
import shutil
import subprocess
import tempfile
import unittest

from pty_session import UTF8, bash_supported, run

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAKEBIN = os.path.join(ROOT, "tests", "fakebin")

SHELLS = {
    "zsh": (["zsh", "-f", "-i"], "PROMPT='%~ %# '; source " + os.path.join(ROOT, "worklog.zsh")),
    "bash": (["bash", "--norc", "--noprofile", "-i"], "PS1='\\w \\$ '; source " + os.path.join(ROOT, "worklog.bash")),
}

SCENARIO = [
    "worklog on t",
    "# plain note",
    "",
    "## Section A",
    "#! important thing",
    "#? question thing",
    "#= the answer",
    "#? still open",
    " # private note SHOULD-NOT-APPEAR",
    "echo hello",
    "false",
    " echo PRIVATE-CMD-SHOULD-NOT-APPEAR",
    "export NCBI_API_KEY=abc123secret",
    "curl -u alice:hunter2 https://example.invalid 2>/dev/null; true",
    "export CONDA_DEFAULT_ENV=amr",
    "cd proj",
    "echo hi > f.txt && git add f.txt && git commit -qm second",
    "nextflow run nf-core/demo -r 1.0.0 -profile docker",
    ("sleep 2", 2.6),
    "echo same && echo same",
    "echo same && echo same",
    "worklog note via the command",
    "worklog status",
    "worklog off",
    "echo AFTER-OFF-SHOULD-NOT-APPEAR",
    "# after off SHOULD-NOT-APPEAR",
    "echo PROMPT-CHECK",
]


class SessionMixin:
    shell = None

    @classmethod
    def setUpClass(cls):
        if cls.shell not in SHELLS:
            raise unittest.SkipTest(cls.shell + " not configured")
        argv, rc = SHELLS[cls.shell]
        if not shutil.which(argv[0]):
            raise unittest.SkipTest(argv[0] + " not installed")
        if argv[0] == "bash" and not bash_supported():
            raise unittest.SkipTest("worklog.bash needs bash 4.2+")
        cls.tmp = tempfile.mkdtemp(prefix="wl-" + cls.shell + "-")
        proj = os.path.join(cls.tmp, "proj")
        os.makedirs(proj)
        env = {
            "HOME": cls.tmp, "PATH": FAKEBIN + os.pathsep + os.environ["PATH"], "TERM": "xterm-256color",
            "LANG": UTF8, "LC_ALL": UTF8, "WORKLOG_DIR": os.path.join(cls.tmp, "logs"),
            "DISPLAY": ":99", "COLUMNS": "70",
            "WL_TEST_NOTIFY": os.path.join(cls.tmp, "notify.txt"), "WL_TEST_OPEN": os.path.join(cls.tmp, "open.txt"),
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t",
            "GIT_CONFIG_NOSYSTEM": "1", "HISTCONTROL": "ignoreboth", "HISTFILE": os.path.join(cls.tmp, ".hist"),
        }

        def git(*a):
            subprocess.run(["git"] + list(a), cwd=proj, env=env, check=True, capture_output=True)

        git("init", "-q", "-b", "main")
        git("commit", "-q", "--allow-empty", "-m", "first")
        cls.out = run(argv, env, [rc] + SCENARIO + [
            ("worklog view t", 2.0), ("worklog index", 2.5), ("worklog methods t > " + os.path.join(cls.tmp, "methods.md"), 2.0),
        ], cwd=cls.tmp)
        with open(os.path.join(cls.tmp, "logs", "t.log"), encoding="utf-8") as f:
            cls.log = f.read()
        cls.notify = open(env["WL_TEST_NOTIFY"]).read() if os.path.exists(env["WL_TEST_NOTIFY"]) else ""
        cls.env = env

    def test_notes_by_kind(self):
        for pat in [r"\d\d:\d\d:\d\d  # plain note\n", r"  ## Section A\n", r"  #! important thing\n",
                    r"  #\? question thing\n", r"  #= the answer\n", r"  # via the command\n"]:
            self.assertRegex(self.log, pat)

    def test_commands_and_results(self):
        self.assertRegex(self.log, r"\$ echo hello\n {12}↳ ok · \d+s\n")
        self.assertRegex(self.log, r"\$ false\n {12}↳ EXIT 1 · \d+s\n")
        self.assertRegex(self.log, r"\$ sleep 2\n {12}↳ ok · [23]s\n")

    def test_repeated_command_logged_twice(self):
        self.assertEqual(self.log.count("$ echo same && echo same"), 2)

    def test_private_and_redacted(self):
        self.assertNotIn("SHOULD-NOT-APPEAR", self.log)
        self.assertEqual(self.log.count("$ [private command not logged]"), 1, self.log)
        self.assertIn("NCBI_API_KEY=[REDACTED]", self.log)
        self.assertIn("alice:[REDACTED]", self.log)
        self.assertNotIn("abc123secret", self.log)
        self.assertNotIn("hunter2", self.log)

    def test_context_lines(self):
        self.assertRegex(self.log, r"\[env conda: amr\]\n\d\d:\d\d:\d\d  \[in ~/proj\]|\[in ~/proj\]")
        self.assertIn("[env conda: amr]", self.log)
        shas = re.findall(r"\[git proj main@([0-9a-f]{7,})\]", self.log)
        self.assertGreaterEqual(len(shas), 2, self.log)      # on entering the repo, and after the commit
        self.assertNotEqual(shas[0], shas[-1])

    def test_nextflow_run_captured(self):
        self.assertRegex(self.log, r"\[nextflow happy_turing · OK · session 11111111-2222-3333-4444-555555555555\]")

    def test_answer_logged_and_linked_to_question(self):
        self.assertRegex(self.log, r"  #\? question thing\n\d\d:\d\d:\d\d  #= the answer\n")
        self.assertIn("answers: question thing", self.out)

    def test_never_sends_notifications(self):
        # a desktop session is present and a 2 s command ran: nothing may call a notifier
        self.assertEqual(self.notify, "")

    def test_session_framing_and_prompt_restored(self):
        self.assertEqual(self.log.count("=== worklog ON"), 1)
        self.assertEqual(self.log.count("=== worklog OFF"), 1)
        self.assertIn("● REC", self.out)
        tail = self.out[self.out.rindex("PROMPT-CHECK"):]
        self.assertNotIn("● REC", tail)

    def test_files_private(self):
        logs = os.path.join(self.tmp, "logs")
        self.assertEqual(os.stat(logs).st_mode & 0o777, 0o700)
        for n in ("t.log", "t.html", "index.html"):
            self.assertEqual(os.stat(os.path.join(logs, n)).st_mode & 0o777, 0o600, n)

    def test_pages_and_methods_made(self):
        with open(os.path.join(self.tmp, "methods.md")) as f:
            md = f.read()
        self.assertIn("nf-core/demo pipeline (revision 1.0.0)", md)
        self.assertIn("happy_turing", md)


class TestZsh(SessionMixin, unittest.TestCase):
    shell = "zsh"


class TestBash(SessionMixin, unittest.TestCase):
    shell = "bash"


SHELLS["zsh-lite"] = (["zsh", "-f", "-i"], "PROMPT='%~ %# '; source " + os.path.join(ROOT, "lite", "worklog-lite.zsh"))


class TestZshLite(SessionMixin, unittest.TestCase):
    """The lite edition: same log for commands and notes, none of the extras."""
    shell = "zsh-lite"

    def test_context_lines(self):
        self.assertIn("[in ~/proj]", self.log)
        self.assertNotRegex(self.log, r"\[(env|git|nextflow) ")

    def test_nextflow_run_captured(self):
        self.assertNotIn("[nextflow", self.log)

    def test_answer_logged_and_linked_to_question(self):
        self.assertRegex(self.log, r"  #\? question thing\n\d\d:\d\d:\d\d  #= the answer\n")

    def test_files_private(self):
        logs = os.path.join(self.tmp, "logs")
        self.assertEqual(os.stat(logs).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(os.path.join(logs, "t.log")).st_mode & 0o777, 0o600)

    def test_pages_and_methods_made(self):
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "logs", "t.html")))   # lite makes no pages

    def test_lite_log_renders_with_full_renderer(self):
        import importlib.machinery
        import importlib.util
        ld = importlib.machinery.SourceFileLoader("wr", os.path.join(ROOT, "bin", "worklog-render"))
        wr = importlib.util.module_from_spec(importlib.util.spec_from_loader("wr", ld))
        ld.exec_module(wr)
        log = wr.parse_log(os.path.join(self.tmp, "logs", "t.log"))
        self.assertEqual(log["open_questions"], 1)
        self.assertGreaterEqual(log["commands"], 8)


# Optional: the bash-preexec integration (used by Starship, Atuin, ...).
# Run with  BASH_PREEXEC=/path/to/bash-preexec.sh python3 -m unittest discover -s tests
BP = os.environ.get("BASH_PREEXEC")
if BP:
    SHELLS["bash-preexec"] = (["bash", "--norc", "--noprofile", "-i"],
                              "PS1='\\w \\$ '; source " + BP + "; source " + os.path.join(ROOT, "worklog.bash"))


@unittest.skipUnless(BP, "set BASH_PREEXEC=/path/to/bash-preexec.sh to run")
class TestBashWithPreexec(SessionMixin, unittest.TestCase):
    shell = "bash-preexec"


if __name__ == "__main__":
    unittest.main()
