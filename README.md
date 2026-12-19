# terminal-worklog

**A lab notebook for your terminal.** The command is `worklog`. Type `worklog on` and every command you run goes into a plain-text log: when it ran, how long it took, and whether it worked. Lines starting with `#` become notes. A red **● REC** badge stays in your prompt until you type `worklog off`.

When you're done, `worklog view` turns the log into a timeline page and `worklog index` shows every log on one page with a calendar and search. `worklog methods` drafts a Methods section from the tools you actually ran.

![The terminal while recording](docs/terminal.png)

- **Small footprint.** One file sourced into your shell; no daemon, no installs, nothing leaves your machine. In zsh, ordinary commands start **no** extra processes; in bash, about 1–2 tiny subshells each (measured with `strace`).
- **Readable in the terminal too.** `worklog show` and `worklog follow` print a log in colour, by meaning.
- **Notes as you go.** `# note`, `## section`, `#! important`, `#? question` and `#= answer`. Answers link to their question, so you can see what's still open.
- **Context for reproducibility.** Records your conda/venv environment, the git commit you're on, and each Nextflow run's name, status and session ID.
- **Private by default.** Logs are readable only by you. Common secrets are redacted. Start a line with a space to keep it out of the log entirely.
- **Works in zsh and bash.** zsh on your Mac, bash on the cluster; same log format and pages.
- **Or go minimal.** A [lite edition](#lite-edition) is one small zsh file: commands and notes, nothing else.

## Quick start

```sh
git clone https://github.com/<you>/terminal-worklog ~/tools/terminal-worklog
~/tools/terminal-worklog/install.sh          # adds one `source` line to ~/.zshrc or ~/.bashrc
```

Open a new terminal tab, then:

```console
% worklog on amr-survey
 ● RECORDING   → /Users/you/worklog/amr-survey.log
% ## Batch 2: read QC
% fastqc -t 8 -o qc/raw raw/batch2/*.fastq.gz
% #! adapter content high in S14–S19, trim with stricter settings
%  export NCBI_API_KEY=...          ← leading space: not logged
% worklog off
% worklog view                      ← opens the timeline in your browser
```

## Lite edition

If you only want the log, use [`lite/worklog-lite.zsh`](lite/worklog-lite.zsh): a single file with no dependencies that starts no extra processes per command. It includes the coloured `show` and `follow`.

```sh
~/tools/terminal-worklog/install.sh --lite         # zsh only
```

| | Full | Lite |
|---|---|---|
| Commands, results, durations, `#` notes (all five kinds), private leading space | ✓ | ✓ |
| Coloured `worklog show` and `worklog follow` | ✓ | ✓ |
| Secret redaction, private files, symlink and forgery protection | ✓ | ✓ |
| ● REC badge and window title | with timer and count | plain |
| Result line after each command, iTerm2 red tab | ✓ | – |
| Context lines: conda/venv, git, Nextflow | ✓ | – |
| `worklog view`, `index`, `methods` | ✓ | – |
| zsh / bash | both | zsh |
| Size | ~480 lines + renderer | ~270 lines |

Both editions write the same log format, so you can switch at any time: run `./install.sh --uninstall`, then install the other one. A lite log can still become a timeline page later with `bin/worklog-render view your.log`. Load one edition or the other, not both: they share the `worklog` command.

## Requirements

| | Needs |
|---|---|
| Recording, zsh (full or lite) | zsh 5.0+ (the macOS default) |
| Recording, bash | bash 4.2+ (macOS's built-in bash is 3.2: use zsh on the Mac) |
| `view`, `index`, `methods` | Python 3.6+, standard library only. On a Mac this comes with Apple's Command Line Tools (the same install that gives you `git`) |
| Context lines | `git` for the git line; nothing extra for conda/venv or Nextflow |

## Commands

| Command | What it does |
|---|---|
| `worklog on [name\|path]` | Start recording. Default `~/worklog/YYYY-MM-DD.log`; a bare name goes to `~/worklog/name.log` |
| `worklog off` | Stop recording and put your prompt back |
| `# text` | Note |
| `## text` | Section heading |
| `#! text` | Important (put a space after `#!`) |
| `#? text` | Question or to-do |
| `#= text` | Answer to the most recent open question |
| ` command` | A **leading space** runs the command without logging it (a placeholder line marks that something ran) |
| `worklog note TEXT` | Add a note from a script or an alias |
| `worklog status` | Recording? Where to? Current environment and git |
| `worklog show [name] [n]` | Last *n* lines of a log, in colour (default: the current or most recent log, 30 lines) |
| `worklog follow [name]` | Watch a log live, in colour. Run it in a second pane; Ctrl-C to stop |
| `worklog view [name\|path]` | Timeline page for a log (default: the current or most recent one) |
| `worklog index` | One page for every log in `~/worklog` |
| `worklog methods [name...]` | Draft Methods section, as Markdown, on stdout |
| `worklog open` | Open the current log in your text editor |

While recording you also get a thin line after each command showing the result and how long it took (`──── ✓ 3m12s ──`, red if it failed). The window title shows **● REC**, and in iTerm2 the tab turns red.

## Reading a log in the terminal

`worklog show` prints the end of a log in colour: failed commands and their results in red, results that worked in green, notes in yellow, important notes in bold magenta, questions in blue, answers in green, section headings bold and underlined, and context lines dimmed.

![worklog show in a dark and a light terminal](docs/show.png)

`worklog follow` does the same live, like `tail -f`. Keep it open in a split pane or a second window while you work, and each command, result and note appears as it's logged.

The colour is added only for display. The log file itself stays plain text, and the output is plain when you pipe it (`worklog show | grep fastp`) or set [`NO_COLOR`](https://no-color.org). worklog uses your terminal's eight standard colours, which every theme adjusts for its own background, so they stay readable in both light and dark themes. It also cleans the log text again before printing, so a copied-in or edited log can't send its own escape codes to your terminal.

## The pages

### Timeline: `worklog view`

![Timeline page](docs/timeline.png)

Notes, failures and how long each step took, session by session. Filter by notes, important notes, questions or failures; search; copy any command; click a square in the strip at the top to jump to it.

### Questions and answers

`#? question` asks; `#= answer` answers the most recent question that's still open in that log, even days later. In the timeline the question shows **✓ answered** (click to jump to the answer) or **open**, and the answer quotes its question. Open questions are counted on the timeline and on the index page. When you type an answer, the terminal shows which question it closed:

```console
% #? is the 16 GB Kraken database enough for influent samples?
 ? question
% #= no: switching to the full standard DB (12% more reads classified)
 = answer   answers: is the 16 GB Kraken database enough for influent samples?
```

If you have several open questions, answers close them newest first.

### All logs: `worklog index`

![Index page with calendar and search](docs/index.png)

A calendar of the days you worked (a red underline marks a day with a failure), search across every command and note in every log, and links to each timeline. Pages for logs that changed are rebuilt automatically.

### Methods draft: `worklog methods`

![Methods draft](docs/methods.png)

Built from the commands that **finished successfully**. Recognised tools (about 50 common microbial-genomics and metagenomics programs, from FastQC to GTDB-Tk) become sentences with the parameters that matter. Input/output files, thread counts and secrets are left out. Nextflow runs report the pipeline, revision, profile and non-default parameters. A provenance list collects Nextflow run IDs, conda environments and git commits, and there's a list of references to check.

It is a **draft**. It doesn't know tool versions (they're marked `[version]`), can't tell exploratory runs from final ones, and its references are pointers to confirm, not citations to paste. The same draft is behind the **Methods draft** button on each timeline. See [`examples/`](examples/) for one built from the example log.

## Context lines

While recording, worklog writes short context lines just before the command they apply to:

```
09:02:11  [env conda: amr-qc]
09:02:11  [git amr-survey main@4c1e9a2]
08:50:34  [nextflow nostalgic_kare · ERR · session 1f3c9e0a-77b2-…]
13:40:22  [in ~/projects/amr-survey/results/mag_b2]
```

- **env**: the active conda/mamba environment or Python venv, whenever it changes.
- **git**: repository, branch and commit (and "uncommitted changes") when you enter a repository and after each `git` command. Dirty state is checked at those moments, not after every command.
- **nextflow**: after a `nextflow run`, the run name, status and session ID from `.nextflow/history`, which is the ID `nextflow log` and `-resume` use.

## Settings

Set these in `~/.zshrc` or `~/.bashrc`, *before* the `source` line.

| Variable | Default | |
|---|---|---|
| `WORKLOG_DIR` | `~/worklog` | Where logs and pages go |
| `WORKLOG_DIVIDER` | `1` | Result line after each command |
| `WORKLOG_TABCOLOR` | `1` | Red tab in iTerm2 while recording |
| `WORKLOG_CONTEXT` | `1` | env / git / Nextflow lines |
| `WORKLOG_GIT` | `1` | Just the git line |
| `WORKLOG_REDACT` | `1` | Secret redaction |

## Using it on a cluster

Install the same repo there and run `./install.sh bash`. Recording works the same way. To see cluster logs in your index, give them distinct names (for example `worklog on amr-hpc`) and copy them home:

```sh
rsync -av cluster:worklog/*.log ~/worklog/ && worklog index
```

If you SSH from a recording session, only the `ssh` command itself is logged on your Mac; the commands on the cluster are logged by worklog there.

## Privacy and security

worklog is a personal notebook, so it's built to keep what it records to you:

- **Private files.** The log folder is created `700`; logs and pages `600`. Logs and pages are never written through a symlink, and pages are written to a temporary file and renamed into place.
- **Redaction.** Before anything is written it masks `NAME=value` where the name mentions a token, secret, password, API key or credential; `--password`/`--token`/`--api-key` values; passwords in URLs; `Authorization:` headers; `curl -u user:pass`; GitHub, GitLab, AWS, OpenAI-style and Slack tokens; and private-key blocks. [`tests/redact_cases.tsv`](tests/redact_cases.tsv) lists exactly what's covered. Redaction can't catch everything (a password passed as a bare argument, say), so use a **leading space** for anything sensitive.
- **Logs can't be forged by what you type.** Control characters and invisible text-direction characters ("Trojan Source") are replaced with `?`. A multi-line command can't fake a result line.
- **Pages can't run your log.** The log travels inside each page as a JSON data block that is never executed. A Content-Security-Policy allows only the page's own script (by hash) and blocks every network request, so a page can't send your log anywhere, even if someone edits it.
- **git safety.** git runs with `core.fsmonitor=false` and `GIT_OPTIONAL_LOCKS=0`, so entering an untrusted repository can't run a hook through worklog.
- **No desktop notifications.** Earlier versions could notify you when a long command finished; that was removed because notifications show command text on the lock screen and macOS keeps their history outside your private log folder. A test checks that nothing calls a notifier.
- **No network, ever.** Nothing is uploaded.

Before you share a page or a log, look through it: it contains your full command history, folder paths and your computer's name.

It is **not** a tamper-proof audit trail: you can edit your logs, and a leading space skips a command.

## How it works

**zsh** uses the built-in `preexec`, `precmd` and `zshaddhistory` hooks. `zshaddhistory` is what sees `#` notes, which never reach `preexec`.

**bash** has no `preexec`, so worklog uses a `DEBUG` trap to see each command start and `PROMPT_COMMAND` to see it finish. It reads the typed line from history. While recording, it keeps duplicates in history and turns on `ignorespace`, so a leading space still means "private"; your `HISTCONTROL` is restored by `worklog off`. Commands matched by `HISTIGNORE` are logged as private. If [bash-preexec](https://github.com/rcaloras/bash-preexec) is already loaded (Starship and Atuin use it), worklog registers with it instead of adding its own trap.

**Pages** are built by [`bin/worklog-render`](bin/worklog-render), a single Python file you can also run directly:

```sh
bin/worklog-render view    ~/worklog/amr-survey.log
bin/worklog-render index   ~/worklog
bin/worklog-render methods ~/worklog/amr-*.log -o methods.md
```

### Log format

Plain UTF-8 text, easy to grep, diff or read in any editor:

```
=== worklog ON — 2026-12-17 13:40:15 — mbp — ~/projects/amr-survey ===
13:40:15  [env conda: amr-annot]
13:40:20  ## AMR annotation of MAGs
13:42:40  $ abricate --db card --minid 90 --mincov 80 GenomeBinning/MaxBin2/*.fa > card_b2.tsv
            ↳ ok · 1m52s
13:47:51  $ Rscript scripts/plot_amr_heatmap.R card_b2.tsv
            ↳ EXIT 1 · 3s
13:48:20  $ [private command not logged]
            ↳ ok · 0s
13:49:40  #? Check whether the S17.003 tetM hit is on a contig edge
13:51:02  #= It is: tetM sits 40 bp from the end of the contig
=== worklog OFF — 2026-12-17 13:52:40 ===
```

Continuation lines of multi-line commands are indented 12 spaces. Logs from worklog 1.x still open fine.

## Known limits

- **Another `worklog` program.** Other tools share the name, such as Ubuntu's `worklog` time tracker. In a shell that loads terminal-worklog, `worklog` runs this tool; the other one is still there as `command worklog` or by its full path. The installer tells you if it finds one.
- **Prompt themes.** The badge is added to the front of your prompt. Most themes are fine; if Powerlevel10k hides it, the window title still shows ● REC.
- **SSH.** Only the `ssh` command itself is recorded, not what happens on the other machine (see [Using it on a cluster](#using-it-on-a-cluster)).
- **Nextflow.** The run line reads the fields Nextflow writes to `.nextflow/history` (name, status, session ID). If a future Nextflow changes that file's layout, the line is skipped; the command itself is still logged.
- **What has been tested.** zsh 5.9 (full and lite) and bash 5.2 on Linux, through automated terminal sessions (the GitHub workflow adds macOS once the repo is on GitHub); the renderer with Python 3.13 and a static check for 3.6 compatibility; pages in Chromium. The bash-preexec integration has a test (below) that hasn't been run yet, and nothing has been run on an actual Mac.

## Development

**Checks run on GitHub**, so you don't need anything installed locally. Every pull request into `main`, and every push to `main`, runs [`.github/workflows/check.yml`](.github/workflows/check.yml):

- **lint** (Linux): a syntax check of every script, [ShellCheck](https://www.shellcheck.net) on the bash and sh files, [Ruff](https://docs.astral.sh/ruff/) on the Python, and a check for trailing whitespace and files that shouldn't be committed (stray logs, pages, `.DS_Store`). ShellCheck doesn't support zsh, so the zsh files get the syntax check only.
- **test** (Linux and macOS): the full test suite. The tests type the same scenario into real zsh (full and lite) and bash sessions through a pseudo-terminal and check the log line by line, check that all three editions colour a log identically, and check that hostile logs can't send escape codes. On macOS, whose bash is 3.2, the bash tests skip themselves.

Results appear as ticks or crosses on the pull request, and a newer push to the same pull request cancels the older run. You can also start a run from the **Actions** tab (**check → Run workflow**). GitHub Actions is free for public repositories.

**To stop a failing pull request from being merged** (a one-time setting, after the workflow has run once): **Settings → Rules → Rulesets → New branch ruleset**, target `main`, turn on **Require a pull request before merging** and **Require status checks to pass**, and add `lint`, `test (ubuntu-latest)` and `test (macos-latest)`.

Ruff's settings are in [`ruff.toml`](ruff.toml). Where ShellCheck flags something that is intentional, the line has a `# shellcheck disable=` comment saying why. `tests/fakebin/` stands in for `nextflow` and `xdg-open`, plus a `notify-send` that records any call (there must be none).

**Running the checks locally (optional):** the workflow runs [`check.sh`](check.sh), which you can run yourself. Linters that aren't installed are skipped with a hint.

```sh
./check.sh            # lint, then the tests (about 2 minutes)
./check.sh lint       # lint only
BASH_PREEXEC=/path/to/bash-preexec.sh ./check.sh test   # also test the bash-preexec integration
```

## Uninstall

```sh
~/tools/terminal-worklog/install.sh --uninstall      # removes the source line (either edition); your logs stay in ~/worklog
```

## License

MIT
