#!/bin/sh
# terminal-worklog installer: add (or remove) the one line that loads the `worklog`
# command in your shell's startup file.
#   ./install.sh               full edition, for your login shell (zsh or bash)
#   ./install.sh bash          choose the shell
#   ./install.sh --lite        lite edition (zsh only): commands and notes, nothing else
#   ./install.sh --uninstall   remove whichever edition is installed
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
mode=install lite=""
for a in "$@"; do
  case $a in
    --uninstall) mode=uninstall ;;
    --lite) lite=1 ;;
    zsh|bash) shell=$a ;;
    *) echo "usage: ./install.sh [--lite] [--uninstall] [zsh|bash]" >&2; exit 1 ;;
  esac
done
shell=${shell:-$(basename "${SHELL:-zsh}")}
case $here in
  *[\"\$\`\\]*) echo "worklog: please move the folder to a path without \" \$ \` or \\ in it" >&2; exit 1 ;;
esac
case $shell in
  zsh)  rc=${ZDOTDIR:-$HOME}/.zshrc; full=$here/worklog.zsh ;;
  bash) rc=$HOME/.bashrc;            full=$here/worklog.bash ;;
  *)    echo "worklog: supports zsh and bash (got $shell)" >&2; exit 1 ;;
esac
litefile=$here/lite/worklog-lite.zsh
comment="# terminal-worklog: the worklog command (see $here/README.md)"
oldcomment="# worklog: record terminal work (see $here/README.md)"   # written by earlier versions
if [ "$mode" = uninstall ]; then
  [ -f "$rc" ] || { echo "Nothing to remove: $rc doesn't exist"; exit 0; }
  tmp=$(mktemp "$rc.XXXXXX")
  grep -Fvx -e "source \"$full\"" -e "source \"$litefile\"" -e "$comment" -e "$oldcomment" "$rc" > "$tmp" || true
  cat "$tmp" > "$rc"; rm -f "$tmp"
  echo "Removed worklog from $rc. Your logs in ~/worklog are untouched."
  exit 0
fi
if [ -n "$lite" ]; then
  [ "$shell" = zsh ] || { echo "worklog: the lite edition is for zsh; for bash use the full edition" >&2; exit 1; }
  file=$litefile other=$full
else
  file=$full other=$litefile
fi
if [ -f "$rc" ] && grep -Fqx "source \"$other\"" "$rc"; then
  echo "The other edition is already in $rc. Run ./install.sh --uninstall first (logs are kept)." >&2; exit 1
fi
line="source \"$file\""
if [ -f "$rc" ] && grep -Fqx "$line" "$rc"; then echo "Already installed in $rc"; exit 0; fi
printf '\n%s\n%s\n' "$comment" "$line" >> "$rc"
echo "Added to $rc:"
echo "  $line"
if [ "$shell" = bash ] && [ "$(uname)" = Darwin ]; then
  echo "Note: macOS ships bash 3.2; worklog.bash needs 4.2+. On a Mac, use zsh (the default shell)."
fi
# Another program called worklog (e.g. Ubuntu's time tracker) would be hidden by ours.
other=$(command -v worklog 2>/dev/null || true)
case $other in
  /*) echo "Note: another program called worklog is installed at $other."
      echo "      In shells that load terminal-worklog, \`worklog\` runs this tool;"
      echo "      reach the other one with:  command worklog   (or $other)" ;;
esac
echo "Open a new terminal tab, then type:  worklog on"
