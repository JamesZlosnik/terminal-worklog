# worklog.zsh — record your terminal work (commands + notes) to a log file.  zsh 5.0+
# Same commands, log format and pages as worklog.bash. MIT licence · version 2.2.0
#
# Install: add to ~/.zshrc   source /path/to/worklog/worklog.zsh
# Type `worklog help` for commands. Settings are listed in README.md.

zmodload zsh/datetime 2>/dev/null
autoload -Uz add-zsh-hook

typeset -g WORKLOG_HOME=${${(%):-%x}:A:h}
typeset -g WORKLOG_VERSION=2.2.0
: ${WORKLOG_DIR:=$HOME/worklog} ${WORKLOG_REDACT:=1} ${WORKLOG_DIVIDER:=1} ${WORKLOG_TABCOLOR:=1}
: ${WORKLOG_CONTEXT:=1} ${WORKLOG_GIT:=1}
typeset -g WORKLOG_FILE=""            # non-empty means "recording"
typeset -g _WL_BADGE="" _WL_PENDING="" _WL_LASTDIR="" _WL_HAD_IC="" _WL_LASTENV="" _WL_LASTGIT=""
typeset -g _WL_GITAFTER="" _WL_NF=""
typeset -ga _WL_OPENQ          # questions (#?) asked this session and not yet answered (#=)
typeset -gi _WL_T0=0 _WL_NCMD=0 _WL_START=0
typeset -gA _WL_NFPREV

# --- small helpers (they set $REPLY instead of forking a subshell) ----------

_wl_ts()  { strftime -s REPLY '%H:%M:%S' $EPOCHSECONDS }
_wl_day() { strftime -s REPLY '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS }

_wl_dur() {   # seconds -> 4s / 3m12s / 1h05m
  local s=$1
  if   (( s < 60 ));   then REPLY="${s}s"
  elif (( s < 3600 )); then printf -v REPLY '%dm%02ds' $((s/60)) $((s%60))
  else                      printf -v REPLY '%dh%02dm' $((s/3600)) $((s%3600/60))
  fi
}

# Append a line to the log. Never through a symlink; a re-created file stays private.
_wl_write() {
  [[ -n $WORKLOG_FILE ]] || return
  if [[ -L $WORKLOG_FILE ]]; then
    print -u2 -r -- "worklog: refusing to write: $WORKLOG_FILE is a symlink"; return 1
  fi
  [[ -e $WORKLOG_FILE ]] || ( umask 077; : >> "$WORKLOG_FILE" )
  print -r -- "$*" >> "$WORKLOG_FILE"
}

# Make text safe to log: control characters and invisible/text-direction characters
# become "?", continuation lines are indented, and a continuation line starting
# with ↳ is shifted so it can't pose as a result line.
_wl_clean() {
  emulate -L zsh
  local -a parts=("${(@f)1}")
  parts=("${(@)parts//[[:cntrl:]]/?}")
  if [[ -o multibyte && ${(L)${LC_ALL:-${LC_CTYPE:-$LANG}}} == *utf*8* ]]; then
    local bad="[${(#):-0x200B}${(#):-0x200E}${(#):-0x200F}${(#):-0x202A}-${(#):-0x202E}${(#):-0x2066}-${(#):-0x2069}${(#):-0xFEFF}]"
    parts=("${(@)parts//${~bad}/?}")
  fi
  (( $#parts > 1 )) && parts[2,-1]=("${(@)parts[2,-1]/#↳/ ↳}")
  REPLY="${(pj:\n            :)parts}"
}

# Best-effort redaction of common secrets (tests/redact_cases.tsv lists what is covered).
_wl_redact() {
  emulate -L zsh; setopt extendedglob
  local s=$1 R='[REDACTED]'
  if [[ $WORKLOG_REDACT != 0 ]]; then
    s=${s//(#bi)([A-Za-z0-9_.-]#(token|secret|passw(or|)d|api[_-]#key|access[_-]key|credential)[A-Za-z0-9_]#=)(\"[^\"]#\"|\'[^\']#\'|[^[:space:]\&]##)/${match[1]}$R}
    s=${s//(#bi)(configure[[:space:]]##set[[:space:]]##[A-Za-z0-9_.]#(secret|token|password)[A-Za-z0-9_]#[[:space:]]##)[^[:space:]]##/${match[1]}$R}
    s=${s//(#bi)(--#(token|secret|password|passwd|api[_-]key)(=|[[:space:]]##))(\"[^\"]#\"|\'[^\']#\'|[^-[:space:]][^[:space:]]#)/${match[1]}$R}
    s=${s//(#b)(:\/\/[^\/:@[:space:]]##:)[^\/@[:space:]]##@/${match[1]}$R@}
    s=${s//(#bi)(authorization:[[:space:]]#(bearer|basic|token)[[:space:]]##)[^\"\'[:space:]]##/${match[1]}$R}
    s=${s//(#b)((-u|--user)[[:space:]]##[^:[:space:]]##:)[^[:space:]]##/${match[1]}$R}
    s=${s//(gh[pousr]_|github_pat_)[A-Za-z0-9_]##/$R}
    s=${s//(AKIA|ASIA)[A-Z0-9](#c16)/$R}
    s=${s//sk-[A-Za-z0-9_-](#c20,)/$R}
    s=${s//xox[abposr]-[A-Za-z0-9-]##/$R}
    s=${s//glpat-[A-Za-z0-9_-]##/$R}
    s=${s//-----BEGIN[^-]#PRIVATE KEY-----*/$R}
  fi
  REPLY=$s
}

# A bare name (no "/") means $WORKLOG_DIR/name.log; anything else is a path.
_wl_resolve() {
  local target=$1
  if   [[ -z $target ]];     then target=$2
  elif [[ $target != */* ]]; then target="$WORKLOG_DIR/${target%.log}.log"
  fi
  REPLY=${target:a}
}

_wl_render() {
  local r=$WORKLOG_HOME/bin/worklog-render
  [[ -f $r ]] || { print -u2 -r -- "worklog: can't find $r"; return 1 }
  (( $+commands[python3] )) || { print -u2 "worklog: view, index and methods need python3"; return 1 }
  python3 "$r" "$@"
}

_wl_openfile() {
  if   [[ $OSTYPE == darwin* ]];    then open -- "$1"
  elif [[ -n $DISPLAY$WAYLAND_DISPLAY ]] && (( $+commands[xdg-open] )); then xdg-open "$1" >/dev/null 2>&1 &!
  fi
}

# --- context: folder, software environment, git, Nextflow -------------------

_wl_envname() {
  if   [[ -n $VIRTUAL_ENV ]];        then REPLY="venv: ${VIRTUAL_ENV:t}"
  elif [[ -n $CONDA_DEFAULT_ENV ]];  then REPLY="conda: $CONDA_DEFAULT_ENV"
  else REPLY="none"; fi
}

_wl_gitctx() {
  [[ $WORKLOG_CONTEXT == 0 || $WORKLOG_GIT == 0 ]] && return
  (( $+commands[git] )) || return
  # core.fsmonitor=false: never run a hook configured inside a repository you cd into
  local -a g=(git -c core.fsmonitor=false)
  local top sha br dirty="" s
  top=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" rev-parse --show-toplevel 2>/dev/null) || { _WL_LASTGIT=""; return }
  sha=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" rev-parse --short HEAD 2>/dev/null) || sha="no-commits"
  br=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" symbolic-ref --short -q HEAD 2>/dev/null) || br="detached"
  [[ -n $(GIT_OPTIONAL_LOCKS=0 "${g[@]}" status --porcelain -uno 2>/dev/null) ]] && dirty=" (uncommitted changes)"
  s="${top:t} $br@$sha$dirty"
  if [[ $s != $_WL_LASTGIT ]]; then
    _WL_LASTGIT=$s
    _wl_clean "$s"; local c=$REPLY; _wl_ts
    _wl_write "$REPLY  [git $c]"
  fi
}

# Log folder / environment / git changes, just before the command they apply to.
_wl_context() {
  local moved=""
  if [[ $PWD != $_WL_LASTDIR ]]; then
    _wl_clean "${(D)PWD}"; local d=$REPLY; _wl_ts
    _wl_write "$REPLY  [in $d]"
    _WL_LASTDIR=$PWD moved=1
  fi
  [[ $WORKLOG_CONTEXT == 0 ]] && return
  _wl_envname
  if [[ $REPLY != $_WL_LASTENV ]]; then
    _WL_LASTENV=$REPLY
    _wl_clean "$REPLY"; local e=$REPLY; _wl_ts
    _wl_write "$REPLY  [env $e]"
  fi
  [[ -n $moved ]] && _wl_gitctx
}

# After a `nextflow run`, record the run name, status and session id that
# Nextflow wrote to .nextflow/history.
_wl_nfctx() {
  emulate -L zsh
  zmodload -F zsh/stat b:zstat 2>/dev/null
  local d f last
  local -a fl mt lines
  for d in "$_WL_NF" "$PWD"; do
    f=$d/.nextflow/history
    [[ -f $f && -r $f && ! -L $f ]] || continue
    zstat -A mt +mtime -- "$f" 2>/dev/null && (( mt[1] < _WL_START )) && continue   # not touched by this command
    lines=("${(@f)$(<$f)}"); last=$lines[-1]
    [[ -n $last && $last != ${_WL_NFPREV[$d]-} ]] || continue
    fl=("${(@ps:\t:)last}")
    (( $#fl >= 6 )) || continue
    _wl_clean "$fl[3] · $fl[4] · session $fl[6]"; local c=$REPLY; _wl_ts
    _wl_write "$REPLY  [nextflow $c]"
    return
  done
}

# --- look & feel ------------------------------------------------------------

_wl_badge() {   # ● REC 12m03s · 7  at the front of the prompt
  emulate -L zsh
  _wl_dur $(( EPOCHSECONDS - _WL_T0 ))
  local new="%K{red}%F{white}%B ● REC $REPLY · $_WL_NCMD %b%f%k "
  [[ -n $_WL_BADGE && $PROMPT == "$_WL_BADGE"* ]] && PROMPT=${PROMPT#"$_WL_BADGE"}
  PROMPT="$new$PROMPT"
  _WL_BADGE=$new
}

_wl_divider() {   # ───────────── ✓ 3m12s ──
  emulate -L zsh
  local rc=$1 d=$2 label colour
  if (( rc == 0 )); then label=" ✓ $d ";            colour=242
  else                   label=" ✗ exit $rc · $d "; colour=red
  fi
  local n=$(( ${COLUMNS:-80} - ${#label} - 3 ))
  (( n < 4 )) && n=4
  print -P "%F{$colour}${(l:$n::─:)}${label}───%f"
}

_wl_tabcolour() {   # iTerm2 only: other terminals never get the escape code
  [[ $WORKLOG_TABCOLOR == 0 || $TERM_PROGRAM != iTerm.app ]] && return
  if [[ $1 == on ]]; then
    print -rn -- $'\e]6;1;bg;red;brightness;210\a\e]6;1;bg;green;brightness;55\a\e]6;1;bg;blue;brightness;50\a'
  else
    print -rn -- $'\e]6;1;bg;*;default\a'
  fi
}

# --- hooks (active only while recording) ------------------------------------

# Every typed line passes here first; "# notes" are caught here because a
# comment-only line never reaches preexec.
_wl_addhistory() {
  emulate -L zsh; setopt extendedglob
  local line=${1%%$'\n'}
  [[ $line == [[:space:]]#\#* ]] || return 0
  [[ $line == ' '* ]] && return 0                  # leading space = don't log
  local body=${line##[[:space:]]#} kind='#' text pill
  case $body in
    '##'*) kind='##'; text=${body#'##'}; pill="%K{238}%F{white} § section %k%f" ;;
    '#!'*) kind='#!'; text=${body#'#!'}; pill="%K{208}%F{black} ! flagged %k%f" ;;
    '#?'*) kind='#?'; text=${body#'#?'}; pill="%K{33}%F{white} ? question %k%f" ;;
    '#='*) kind='#='; text=${body#'#='}; pill="%K{29}%F{white} = answer %k%f" ;;
    *)     text=${body#'#'};             pill="%K{yellow}%F{black} ✎ noted %k%f" ;;
  esac
  text=${text##[[:space:]]#}; text=${text//$'\n'/ }
  _wl_context
  _wl_redact "$text"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
  _wl_write "$REPLY  $kind $t"
  # An answer closes the most recent open question (the timeline links them).
  local q=""
  if [[ $kind == '#?' ]]; then _WL_OPENQ+=("$t")
  elif [[ $kind == '#=' ]] && (( $#_WL_OPENQ )); then q=$_WL_OPENQ[-1]; _WL_OPENQ[-1]=()
  fi
  print -nP "$pill"
  if [[ -n $q ]]; then print -r -- "  answers: ${q[1,70]}${q[71]:+…}"; else print; fi
  return 0
}

_wl_preexec() {
  emulate -L zsh; setopt extendedglob
  local cmd=$1
  [[ -z $cmd || $cmd == [[:space:]]#\#* ]] && return      # notes are handled above
  [[ $cmd == worklog(| *) ]] && return                     # don't log the tool itself
  _wl_context
  _wl_ts; local ts=$REPLY
  if [[ $cmd == ' '* ]]; then                              # leading space = private
    _wl_write "$ts  \$ [private command not logged]"
  else
    _wl_redact "$cmd"; _wl_clean "$REPLY"
    _wl_write "$ts  \$ $REPLY"
  fi
  _WL_GITAFTER="" _WL_NF=""
  [[ $cmd == [[:space:]]#git([[:space:]]*|) || $cmd == *(\&\&|\;)[[:space:]]#git[[:space:]]* ]] && _WL_GITAFTER=1
  if [[ $WORKLOG_CONTEXT != 0 && $cmd == *nextflow*run* ]]; then
    _WL_NF=$PWD
    local f=$PWD/.nextflow/history
    _WL_NFPREV[$PWD]=""
    if [[ -f $f && -r $f ]]; then local -a hl=("${(@f)$(<$f)}"); _WL_NFPREV[$PWD]=$hl[-1]; fi
  fi
  _WL_PENDING=1
  _WL_START=$EPOCHSECONDS
}

_wl_precmd() {
  local rc=$?
  emulate -L zsh
  if [[ -n $_WL_PENDING ]]; then
    _wl_dur $(( EPOCHSECONDS - _WL_START )); local d=$REPLY
    if (( rc == 0 )); then _wl_write "            ↳ ok · $d"
    else                   _wl_write "            ↳ EXIT $rc · $d"
    fi
    (( _WL_NCMD++ ))
    [[ -n $_WL_NF ]] && _wl_nfctx
    [[ -n $_WL_GITAFTER ]] && _wl_gitctx
    [[ $WORKLOG_DIVIDER != 0 ]] && _wl_divider $rc $d
    _WL_PENDING="" _WL_NF="" _WL_GITAFTER=""
  fi
  _wl_badge
  # Window/tab title: the file name goes through print -r (never prompt expansion).
  print -rn -- $'\e]0;● REC  worklog → '"${${WORKLOG_FILE:t}//[[:cntrl:]]/}"$'\a'
}

_wl_zshexit() {
  [[ -n $WORKLOG_FILE ]] || return
  _wl_day; _wl_write "=== worklog shell exited — $REPLY ===" && _wl_write ""
}

# --- colour when reading (worklog show / follow) -----------------------------
# The log file stays plain text: colour is added only on the way to a terminal.
# Log text is printed with print -r after control and text-direction characters are
# replaced, so the only escape codes that reach the terminal are the colours below.

_wl_usecolour() { [[ -t 1 && -z ${NO_COLOR-} && $TERM != dumb ]] }

_wl_paint_flush() {   # print the held command in colour $1 (uses _wl_paint's locals)
  (( $#held )) || return
  local l=$held[1]
  print -r -- "$D${l[1,8]}$Z  $D\$$Z $1${l[13,-1]}$Z"
  for l in "${(@)held[2,-1]}"; do print -r -- "$1$l$Z"; done
  held=()
}

# stdin: log lines; stdout: the same lines in colour. With $1=1 each command is held
# until its result line, so a failed command can be shown in red (show); follow
# passes 0 to print commands as soon as they start.
_wl_paint() {
  emulate -L zsh; setopt extendedglob
  local hold=${1:-1} line t r c bad=""
  local Z=$'\e[0m' D=$'\e[2m' B=$'\e[1m' RED=$'\e[31m' GRN=$'\e[32m' YEL=$'\e[33m' BLU=$'\e[34m' MAG=$'\e[35m' CYN=$'\e[36m'
  local -a held
  [[ -o multibyte && ${(L)${LC_ALL:-${LC_CTYPE:-$LANG}}} == *utf*8* ]] &&
    bad="[${(#):-0x200B}${(#):-0x200E}${(#):-0x200F}${(#):-0x202A}-${(#):-0x202E}${(#):-0x2066}-${(#):-0x2069}${(#):-0xFEFF}]"
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line//[[:cntrl:]]/?}
    [[ -n $bad ]] && line=${line//${~bad}/?}
    if [[ $line == '            ↳ EXIT '* ]]; then _wl_paint_flush $RED; print -r -- "$B$RED$line$Z"; continue
    elif [[ $line == '            ↳ '* ]]; then  _wl_paint_flush "";   print -r -- "$GRN$line$Z";   continue
    elif (( $#held )) && [[ $line == '            '* ]]; then held+=("$line"); continue
    fi
    _wl_paint_flush ""
    if   [[ $line == '=== worklog ON '* ]]; then print -r -- "$B$CYN$line$Z"
    elif [[ $line == '=== worklog '* ]];    then print -r -- "$D$line$Z"
    elif [[ $line == [0-9][0-9]:[0-9][0-9]:[0-9][0-9]'  '* ]]; then
      t=${line[1,8]} r=${line[11,-1]} c=""
      case $r in
        '$ [private command not logged]') print -r -- "$D$t  "$'\e[3m'"$r$Z"; continue ;;
        '$ '*)  held=("$line"); (( hold )) || _wl_paint_flush ""; continue ;;
        '##'*)  c=$B$'\e[4m' ;;
        '#!'*)  c=$B$MAG ;;
        '#?'*)  c=$BLU ;;
        '#='*)  c=$GRN ;;
        '#'*)   c=$YEL ;;
        '[nextflow '*'· ERR'*) c=$RED ;;
        '[nextflow '*) c=$CYN ;;
        '['*)   c=$D ;;
      esac
      print -r -- "$D$t$Z  $c$r$Z"
    else
      print -r -- "$line"
    fi
  done
  _wl_paint_flush ""
}

# --- the command -------------------------------------------------------------

_wl_help() {
  print -r -- "worklog $WORKLOG_VERSION — record commands and notes to a log

  worklog on [name|path]     start recording (default: ~/worklog/YYYY-MM-DD.log)
  worklog off                stop recording
  # text                     note          ## text   section heading
  #! text                    important     #? text   question / to do
  #= text                    answer to the most recent open question
   command                   (leading space) run without logging it
  worklog note TEXT          add a note from a script or alias
  worklog status             recording?  where to?  current context
  worklog show [name] [n]    last n lines of a log, in colour (default: current/latest, 30)
  worklog follow [name]      watch a log live, in colour (run it in a second pane)
  worklog view [name|path]   timeline page for a log (default: current or latest)
  worklog index              page with every log: calendar, search, list
  worklog methods [name...]  draft Methods section (Markdown) on stdout
  worklog open               open the current log in a text editor
  worklog help               this help"
}

worklog() {
  local sub=${1:-status}; (( $# )) && shift
  case $sub in
    on|start)
      if [[ -n $WORKLOG_FILE ]]; then
        print -nP "%F{yellow}Already recording to%f "; print -r -- "$WORKLOG_FILE"; return 0
      fi
      strftime -s REPLY '%Y-%m-%d' $EPOCHSECONDS
      _wl_resolve "$1" "$WORKLOG_DIR/$REPLY.log"; local target=$REPLY
      if [[ $target == *[[:cntrl:]]* ]]; then
        print -u2 "worklog: file name contains control characters"; return 1
      fi
      if [[ -L $target || -d $target ]]; then
        print -u2 -r -- "worklog: refusing to log to a symlink or folder: $target"; return 1
      fi
      ( umask 077; mkdir -p -- "${target:h}" ) || return 1
      [[ ${target:h} == ${WORKLOG_DIR:a} ]] && chmod 700 -- "${target:h}" 2>/dev/null
      ( umask 077; : >> "$target" ) || return 1
      chmod 600 -- "$target" 2>/dev/null
      WORKLOG_FILE=$target
      _WL_LASTDIR=$PWD _WL_T0=$EPOCHSECONDS _WL_NCMD=0 _WL_PENDING="" _WL_LASTGIT="" _WL_LASTENV="none" _WL_OPENQ=()
      [[ -o interactivecomments ]] && _WL_HAD_IC=1 || _WL_HAD_IC=""
      setopt interactivecomments          # so "# note" isn't run as a command
      add-zsh-hook zshaddhistory _wl_addhistory
      add-zsh-hook preexec       _wl_preexec
      add-zsh-hook precmd        _wl_precmd
      add-zsh-hook zshexit       _wl_zshexit
      _wl_write ""
      _wl_day; local day=$REPLY; _wl_clean "${(D)PWD}"
      _wl_write "=== worklog ON — $day — ${HOST%%.*} — $REPLY ==="
      if [[ $WORKLOG_CONTEXT != 0 ]]; then
        _wl_envname
        if [[ $REPLY != none ]]; then
          _WL_LASTENV=$REPLY; _wl_clean "$REPLY"; local e=$REPLY; _wl_ts; _wl_write "$REPLY  [env $e]"
        fi
        _wl_gitctx
      fi
      _wl_tabcolour on
      print -nP "%K{red}%F{white}%B ● RECORDING %b%f%k  → "; print -r -- "$WORKLOG_FILE"
      print -P "%F{8}  # note · ## section · #! important · #? question · #= answer · leading space = private · worklog off%f"
      ;;
    off|stop)
      if [[ -z $WORKLOG_FILE ]]; then print "worklog: not recording"; return 0; fi
      _wl_day; _wl_write "=== worklog OFF — $REPLY ==="
      add-zsh-hook -d zshaddhistory _wl_addhistory
      add-zsh-hook -d preexec       _wl_preexec
      add-zsh-hook -d precmd        _wl_precmd
      add-zsh-hook -d zshexit       _wl_zshexit
      [[ -z $_WL_HAD_IC ]] && unsetopt interactivecomments
      [[ -n $_WL_BADGE && $PROMPT == "$_WL_BADGE"* ]] && PROMPT=${PROMPT#"$_WL_BADGE"}
      _WL_BADGE=""
      _wl_tabcolour off
      print -rn -- $'\e]0;\a'
      _wl_dur $(( EPOCHSECONDS - _WL_T0 ))
      print -nP "%F{green}■ stopped%f after $REPLY, $_WL_NCMD commands.  Log: "; print -r -- "$WORKLOG_FILE"
      print -P "%F{8}  see it as a timeline: worklog view%f"
      WORKLOG_FILE=""
      ;;
    note)
      [[ -z $WORKLOG_FILE ]] && { print "worklog: not recording"; return 1 }
      local n="$*"; n=${n//$'\n'/ }
      _wl_context
      _wl_redact "$n"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
      _wl_write "$REPLY  # $t"; print -P "%K{yellow}%F{black} ✎ noted %k%f"
      ;;
    status)
      if [[ -n $WORKLOG_FILE ]]; then
        _wl_dur $(( EPOCHSECONDS - _WL_T0 ))
        print -nP "%F{red}● recording%f for $REPLY, $_WL_NCMD commands → "; print -r -- "$WORKLOG_FILE"
        _wl_envname; print -r -- "  env: $REPLY${_WL_LASTGIT:+   git: $_WL_LASTGIT}"
      else print "worklog: not recording  (start with: worklog on [name])"; fi
      ;;
    show|follow)
      local n=30 a src=""
      for a in "$@"; do
        if [[ $a == <-> ]]; then n=$a; else _wl_resolve "$a"; src=$REPLY; fi
      done
      if [[ -z $src ]]; then
        if [[ -n $WORKLOG_FILE ]]; then src=$WORKLOG_FILE
        else local -a recent=( "$WORKLOG_DIR"/*.log(N.om) ); src=$recent[1]; fi
      fi
      [[ -n $src && -f $src ]] || { print -u2 -r -- "worklog: no log found${src:+ at $src}"; return 1 }
      if [[ $sub == show ]]; then
        if _wl_usecolour; then tail -n $n -- "$src" | _wl_paint 1; else tail -n $n -- "$src"; fi
      else
        print -nP "%F{8}following%f "; print -nr -- "${${src:t}//[[:cntrl:]]/?}"; print -P " %F{8}· Ctrl-C to stop%f"
        if _wl_usecolour; then tail -n $n -F -- "$src" | _wl_paint 0; else tail -n $n -F -- "$src"; fi
      fi
      ;;
    view)
      local src
      if [[ -n $1 ]]; then _wl_resolve "$1"; src=$REPLY
      elif [[ -n $WORKLOG_FILE ]]; then src=$WORKLOG_FILE
      else local -a recent=( "$WORKLOG_DIR"/*.log(N.om) ); src=$recent[1]
      fi
      [[ -n $src && -f $src ]] || { print -u2 -r -- "worklog: no log found${src:+ at $src}"; return 1 }
      local out; out=$(_wl_render view "$src") || return 1
      print -nP "%F{cyan}◆ timeline%f → "; print -r -- "$out"
      _wl_openfile "$out"
      ;;
    index)
      [[ -d $WORKLOG_DIR ]] || { print -u2 -r -- "worklog: no logs yet in $WORKLOG_DIR"; return 1 }
      local out; out=$(_wl_render index "$WORKLOG_DIR") || return 1
      print -nP "%F{cyan}◆ index%f → "; print -r -- "$out"
      _wl_openfile "$out"
      ;;
    methods)
      local -a srcs; local a
      for a in "$@"; do _wl_resolve "$a"; srcs+=("$REPLY"); done
      if (( ! $#srcs )); then
        if [[ -n $WORKLOG_FILE ]]; then srcs=("$WORKLOG_FILE")
        else local -a recent=( "$WORKLOG_DIR"/*.log(N.om) ); srcs=($recent[1]); fi
      fi
      (( $#srcs )) || { print -u2 "worklog: no log found"; return 1 }
      _wl_render methods "${srcs[@]}"
      ;;
    open)
      local f=${WORKLOG_FILE:-$WORKLOG_DIR}
      # -t forces a text editor: plain `open` would *run* a log named *.command
      if [[ $OSTYPE == darwin* ]]; then
        if [[ -d $f ]]; then open -- "$f"; else open -t -- "$f"; fi
      else ${EDITOR:-less} -- "$f"; fi
      ;;
    help|-h|--help) _wl_help ;;
    version|--version) print -r -- "worklog $WORKLOG_VERSION" ;;
    *) _wl_help; return 1 ;;
  esac
}
