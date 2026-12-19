#!/bin/sh
# Lint and test terminal-worklog. GitHub runs this on every pull request into main
# (.github/workflows/check.yml); running it locally is optional.
#   ./check.sh                 lint, then the full test suite (about 2 minutes)
#   ./check.sh lint            lint only (a few seconds)
#   ./check.sh test            tests only
#   ./check.sh --install-hook  run `./check.sh lint` before every git commit
#
# Linters that aren't installed are skipped with a hint, so this works anywhere.
# For the full set on a Mac:  brew install shellcheck ruff
set -u
cd "$(dirname "$0")" || exit 1
failed=""

step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { printf '   ok\n'; }
bad()  { printf '   \033[31mFAILED\033[0m\n'; failed="$failed $1"; }
skip() { printf '   skipped: %s\n' "$1"; }
result() { if [ "$1" -eq 0 ]; then ok; else bad "$2"; fi; }   # result <exit status> <name>

lint() {
  step "syntax"
  if command -v zsh >/dev/null; then
    zsh -n worklog.zsh && zsh -n lite/worklog-lite.zsh; result $? zsh-syntax
  else skip "zsh not installed"; fi
  bash -n worklog.bash && sh -n install.sh check.sh tests/fakebin/*; result $? sh-syntax
  python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' bin/worklog-render; result $? python-syntax

  step "shellcheck (bash and sh; it has no zsh support)"
  if command -v shellcheck >/dev/null; then
    shellcheck -s bash worklog.bash && shellcheck -s sh install.sh check.sh tests/fakebin/*; result $? shellcheck
  else skip "install with: brew install shellcheck"; fi

  step "ruff (Python)"
  if command -v ruff >/dev/null; then
    ruff check -q; result $? ruff
  else skip "install with: brew install ruff  (or pip install ruff)"; fi

  step "whitespace and leftovers"
  ws=$(git ls-files | grep -vE '\.(png|html)$' | xargs grep -lE '[[:blank:]]+$' 2>/dev/null)
  if [ -n "$ws" ]; then printf '   trailing spaces in: %s\n' "$ws"; bad whitespace; else ok; fi
  stray=$(git ls-files | grep -E '(^|/)\.DS_Store$|\.log$|\.html$' | grep -vE '^examples/' || true)
  if [ -n "$stray" ]; then printf '   files that should not be committed: %s\n' "$stray"; bad stray-files; else ok; fi
}

tests() {
  step "tests"
  python3 -m unittest discover -s tests; result $? tests
  find tests bin -name __pycache__ -type d -exec rm -rf {} + 2>/dev/null
}

case ${1:-all} in
  lint) lint ;;
  test) tests ;;
  all)  lint; tests ;;
  --install-hook)
    hook=$(git rev-parse --git-path hooks)/pre-commit
    printf '#!/bin/sh\n# installed by check.sh: lint before every commit (skip once with: git commit --no-verify)\nexec ./check.sh lint\n' > "$hook"
    chmod +x "$hook"
    echo "Installed $hook: each commit now runs ./check.sh lint first."
    exit 0 ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac

if [ -n "$failed" ]; then
  printf '\n\033[31mFailed:%s\033[0m\n' "$failed"; exit 1
fi
printf '\n\033[32mAll checks passed.\033[0m\n'
