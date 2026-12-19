"""Unit tests for bin/worklog-render: parsing, page safety, Methods draft."""
import base64
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_loader = importlib.machinery.SourceFileLoader("worklog_render", os.path.join(ROOT, "bin", "worklog-render"))
_spec = importlib.util.spec_from_loader("worklog_render", _loader)
wr = importlib.util.module_from_spec(_spec)
_loader.exec_module(wr)
EXAMPLE = os.path.join(ROOT, "examples", "amr-survey.log")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write(tmp, name, text):
    p = os.path.join(tmp, name)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)
    return p


class TestParse(unittest.TestCase):
    def test_example_counts(self):
        log = wr.parse_log(EXAMPLE)
        self.assertEqual(log["sessions"], 3)
        self.assertEqual(log["commands"], 17)
        self.assertEqual(log["fails"], 2)
        self.assertEqual((log["questions"], log["open_questions"]), (2, 1))
        self.assertEqual((log["first"], log["last"]), ("2026-12-15", "2026-12-17"))
        kinds = {e["kind"] for e in log["events"] if e["t"] == "note"}
        self.assertEqual(kinds, {"note", "heading", "important", "question", "answer"})
        ctx = {e["kind"] for e in log["events"] if e["t"] == "ctx"}
        self.assertEqual(ctx, {"env", "git", "nextflow", "in"})

    def test_answers_close_the_latest_open_question(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = write(tmp, "q.log", "10:00:01  #? first\n10:00:02  #? second\n10:00:03  #= answers second\n"
                                     "10:00:04  #= answers first\n10:00:05  #= nothing left to answer\n10:00:06  #? still open\n")
            log = wr.parse_log(p)
            ev = {e["text"]: e for e in log["events"]}
            self.assertEqual(ev["answers second"]["q"], ev["second"]["i"])
            self.assertEqual(ev["first"]["a"], ev["answers first"]["i"])
            self.assertNotIn("q", ev["nothing left to answer"])
            self.assertNotIn("a", ev["still open"])
            self.assertEqual(log["open_questions"], 1)

    def test_example_answer_is_linked(self):
        ev = wr.parse_log(EXAMPLE)["events"]
        [ans] = [e for e in ev if e.get("kind") == "answer"]
        self.assertTrue(ev[ans["q"]]["text"].startswith("Is 16 GB Kraken DB enough"))

    def test_multiline_command_and_status(self):
        log = wr.parse_log(EXAMPLE)
        loop = [e for e in log["events"] if e["t"] == "cmd" and e["cmd"].startswith("for s in")][0]
        self.assertEqual(loop["cmd"].count("\n"), 3)
        self.assertEqual((loop["rc"], loop["s"]), (0, 698))

    def test_shifted_arrow_line_is_not_a_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = write(tmp, "f.log", "10:00:01  $ cat <<EOF\n             ↳ ok · 0s\n            rm -rf data/\n"
                                     "            EOF\n            ↳ EXIT 1 · 0s\n")
            [cmd] = [e for e in wr.parse_log(p)["events"] if e["t"] == "cmd"]
            self.assertIn("rm -rf data/", cmd["cmd"])
            self.assertEqual(cmd["rc"], 1)

    def test_version1_logs_still_parse(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = write(tmp, "v1.log", "\n=== worklog ON — 2026-12-17 16:48:26 — vm — ~ ===\n16:48:26  # note\n"
                                      "16:48:27  $ ls\n            ↳ ok · 0s\n16:48:28  [in ~/x]\n=== worklog OFF — 2026-12-17 16:48:29 ===\n")
            log = wr.parse_log(p)
            self.assertEqual((log["commands"], log["notes"], log["sessions"]), (1, 1, 1))

    def test_past_midnight_moves_to_next_day(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = write(tmp, "n.log", "=== worklog ON — 2026-12-17 23:59:00 — h — ~ ===\n23:59:30  $ a\n"
                                     "            ↳ ok · 0s\n00:00:10  $ b\n            ↳ ok · 0s\n")
            days = [e["day"] for e in wr.parse_log(p)["events"] if e["t"] == "cmd"]
            self.assertEqual(days, ["2026-12-17", "2026-12-18"])


class TestPageSafety(unittest.TestCase):
    HOSTILE = ("=== worklog ON — 2026-12-17 10:00:00 — h — ~ ===\n"
               "10:00:01  $ echo \"</script><script>alert(1)</script>\" <!--<script> <img src=x onerror=alert(1)>\n"
               "            ↳ ok · 0s\n10:00:02  # </script><b>x</b> \u202eevil\n")

    def test_data_block_cannot_end_the_script(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = wr.render_view(write(tmp, "h.log", self.HOSTILE))
            html = read(out)
            block = re.search(r'<script type="application/json" id="wl-data">(.*?)</script>', html, re.S).group(1)
            for bad in ("<", ">", "&"):
                self.assertNotIn(bad, block)
            self.assertEqual(json.loads(block)["log"][1]["cmd"][:17], 'echo "</script><s')
            self.assertEqual(html.count("<script"), 2)
            self.assertNotIn("\u202e", html)

    def test_csp_hash_matches_the_page_script(self):
        with tempfile.TemporaryDirectory() as tmp:
            html = read(wr.render_view(write(tmp, "h.log", self.HOSTILE)))
            script = re.search(r"<script>(.*?)</script></body>", html, re.S).group(1)
            digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
            self.assertIn("script-src 'sha256-%s'" % digest, html)
            for d in ("default-src 'none'", "connect-src 'none'", "img-src 'none'", "form-action 'none'"):
                self.assertIn(d, html)

    def test_pages_are_private_and_never_written_through_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = write(tmp, "a.log", self.HOSTILE)
            out = wr.render_view(log)
            self.assertEqual(os.stat(out).st_mode & 0o777, 0o600)
            os.remove(out)
            os.symlink(os.path.join(tmp, "victim"), out)
            with self.assertRaises(SystemExit):
                wr.render_view(log)
            self.assertFalse(os.path.exists(os.path.join(tmp, "victim")))
            self.assertEqual([n for n in os.listdir(tmp) if n.startswith(".worklog-")], [])

    def test_index_links_stay_relative(self):
        with tempfile.TemporaryDirectory() as tmp:
            write(tmp, "javascript:alert(1).log", self.HOSTILE)
            html = read(wr.render_index(tmp))
            self.assertIn('"./"+encodeURIComponent(name)', html)


class TestMethods(unittest.TestCase):
    def setUp(self):
        self.md = wr.methods_markdown([wr.parse_log(EXAMPLE)])

    def test_tools_parameters_and_merging(self):
        self.assertIn("Reads were adapter- and quality-trimmed with fastp [version] (`-q 25 -l 50 --detect_adapter_for_pe`)", self.md)
        self.assertIn("Kraken 2 [version] (`--db k2_standard_16gb --paired`)", self.md)
        self.assertIn("identified with ABRicate [version] (`--db card --minid 90 --mincov 80`) and AMRFinderPlus", self.md)
        self.assertIn("nf-core/mag pipeline (revision 3.1.0)", self.md)
        self.assertIn("`--binqc_tool checkm2`", self.md)
        self.assertIn("custom R scripts (`plot_amr_heatmap.R`)", self.md)

    def test_leaves_out_failures_housekeeping_threads_and_files(self):
        self.assertNotIn("--threads", self.md)
        self.assertNotIn("nano", self.md)
        self.assertNotIn("samplesheet_b2.csv", self.md)
        self.assertNotIn("NCBI_API_KEY", self.md)
        self.assertEqual(self.md.count("| Nextflow · nf-core/mag |"), 1)

    def test_provenance(self):
        self.assertIn("Nextflow run: nostalgic_kare · OK", self.md)
        self.assertIn("conda: amr-annot", self.md)
        self.assertIn("main@e51d2f8", self.md)

    def test_wrappers_and_loops(self):
        segs = [wr._strip_prefix(s) for s in wr._split_segments("for s in a b; do srun -n 4 time fastqc -t 8 $s; done")]
        self.assertIn("fastqc", [s[0] for s in segs if s])


if __name__ == "__main__":
    unittest.main()
