# worklog-lite.zsh — the minimal worklog: record commands and notes to a log file.  zsh 5.0+
# One file, no dependencies, no extra processes per command. MIT licence · version 2.2.0
#
# Same commands and log format as the full worklog (../worklog.zsh), minus the extras:
# no context lines (env/git/Nextflow), no result divider or live timer, no pages.
# Lite logs can still be turned into pages later with ../bin/worklog-render.
# Load one edition or the other, not both: they share the `worklog` command.
#
#   worklog on [name|path]   start recording (default: ~/worklog/YYYY-MM-DD.log)
#   worklog off              stop recording
#   # note   ## section   #! important   #? question   #= answer
#    command                 (leading space) run without logging it
#   worklog note TEXT | status | show [name] [n] | follow [name] | open | help
#
# Install: add to ~/.zshrc   source /path/to/worklog/lite/worklog-lite.zsh

zmodload zsh/datetime 2>/dev/null
autoload -Uz add-zsh-hook

: ${WORKLOG_DIR:=$HOME/worklog} ${WORKLOG_REDACT:=1}
typeset -g WORKLOG_FILE="" WORKLOG_VERSION="2.2.0-lite"
typeset -g _WL_BADGE='%K{red}%F{white}%B ● REC %b%f%k ' _WL_PENDING="" _WL_LASTDIR="" _WL_HAD_IC=""
typeset -gi _WL_START=0

_wl_ts() { strftime -s REPLY '%H:%M:%S' $EPOCHSECONDS }

_wl_write() {   # append a line; never through a symlink; a re-created file stays private
  [[ -n $WORKLOG_FILE ]] || return
  [[ -L $WORKLOG_FILE ]] && { print -u2 -r -- "worklog: refusing to write: $WORKLOG_FILE is a symlink"; return 1 }
  [[ -e $WORKLOG_FILE ]] || ( umask 077; : >> "$WORKLOG_FILE" )
  print -r -- "$*" >> "$WORKLOG_FILE"
}

# Control and invisible text-direction characters become "?"; continuation lines are
# indented, and one starting with ↳ is shifted so it can't pose as a result line.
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

# Best-effort redaction: the same rules as the full edition (../tests/redact_cases.tsv).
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

_wl_dircheck() {
  [[ $PWD == $_WL_LASTDIR ]] && return
  _wl_clean "${(D)PWD}"; local d=$REPLY; _wl_ts
  _wl_write "$REPLY  [in $d]"
  _WL_LASTDIR=$PWD
}

# --- hooks (active only while recording) ------------------------------------

_wl_addhistory() {   # sees "# notes", which never reach preexec
  emulate -L zsh; setopt extendedglob
  local line=${1%%$'\n'}
  [[ $line == [[:space:]]#\#* && $line != ' '* ]] || return 0
  local body=${line##[[:space:]]#} kind='#' text
  case $body in
    '##'*) kind='##' ;;  '#!'*) kind='#!' ;;  '#?'*) kind='#?' ;;  '#='*) kind='#=' ;;
  esac
  text=${body#$kind}; text=${text##[[:space:]]#}; text=${text//$'\n'/ }
  _wl_dircheck
  _wl_redact "$text"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
  _wl_write "$REPLY  $kind $t"
  print -P "%F{yellow}  ✎ noted%f"
  return 0
}

_wl_preexec() {
  emulate -L zsh; setopt extendedglob
  local cmd=$1
  [[ -z $cmd || $cmd == [[:space:]]#\#* || $cmd == worklog(| *) ]] && return
  _wl_dircheck
  _wl_ts; local ts=$REPLY
  if [[ $cmd == ' '* ]]; then _wl_write "$ts  \$ [private command not logged]"
  else _wl_redact "$cmd"; _wl_clean "$REPLY"; _wl_write "$ts  \$ $REPLY"
  fi
  _WL_PENDING=1 _WL_START=$EPOCHSECONDS
}

_wl_precmd() {
  local rc=$?
  if [[ -n $_WL_PENDING ]]; then
    local s=$(( EPOCHSECONDS - _WL_START )) d
    if   (( s < 60 ));   then d="${s}s"
    elif (( s < 3600 )); then printf -v d '%dm%02ds' $((s/60)) $((s%60))
    else                      printf -v d '%dh%02dm' $((s/3600)) $((s%3600/60)); fi
    if (( rc == 0 )); then _wl_write "            ↳ ok · $d"; else _wl_write "            ↳ EXIT $rc · $d"; fi
    _WL_PENDING=""
  fi
  [[ $PROMPT == "$_WL_BADGE"* ]] || PROMPT="$_WL_BADGE$PROMPT"   # a theme may have rebuilt it
  print -rn -- $'\e]0;● REC  worklog → '"${${WORKLOG_FILE:t}//[[:cntrl:]]/}"$'\a'
}

_wl_zshexit() {
  [[ -n $WORKLOG_FILE ]] || return
  strftime -s REPLY '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS
  _wl_write "=== worklog shell exited — $REPLY ===" && _wl_write ""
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

worklog() {
  local sub=${1:-status}; (( $# )) && shift
  case $sub in
    on|start)
      [[ -n $WORKLOG_FILE ]] && { print -r -- "Already recording to $WORKLOG_FILE"; return 0 }
      local target=$1
      if [[ -z $target ]]; then strftime -s REPLY '%Y-%m-%d' $EPOCHSECONDS; target="$WORKLOG_DIR/$REPLY.log"
      elif [[ $target != */* ]]; then target="$WORKLOG_DIR/${target%.log}.log"; fi
      target=${target:a}
      [[ $target == *[[:cntrl:]]* ]] && { print -u2 "worklog: file name contains control characters"; return 1 }
      [[ -L $target || -d $target ]] && { print -u2 -r -- "worklog: refusing to log to a symlink or folder: $target"; return 1 }
      ( umask 077; mkdir -p -- "${target:h}" ) || return 1
      [[ ${target:h} == ${WORKLOG_DIR:a} ]] && chmod 700 -- "${target:h}" 2>/dev/null
      ( umask 077; : >> "$target" ) || return 1
      chmod 600 -- "$target" 2>/dev/null
      WORKLOG_FILE=$target _WL_LASTDIR=$PWD _WL_PENDING=""
      [[ -o interactivecomments ]] && _WL_HAD_IC=1 || _WL_HAD_IC=""
      setopt interactivecomments
      add-zsh-hook zshaddhistory _wl_addhistory
      add-zsh-hook preexec       _wl_preexec
      add-zsh-hook precmd        _wl_precmd
      add-zsh-hook zshexit       _wl_zshexit
      strftime -s REPLY '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS; local day=$REPLY
      _wl_clean "${(D)PWD}"
      _wl_write ""; _wl_write "=== worklog ON — $day — ${HOST%%.*} — $REPLY ==="
      print -nP "%K{red}%F{white}%B ● RECORDING %b%f%k  → "; print -r -- "$WORKLOG_FILE"
      print -P "%F{8}  # note · ## section · #! important · #? question · #= answer · leading space = private · worklog off%f"
      ;;
    off|stop)
      [[ -z $WORKLOG_FILE ]] && { print "worklog: not recording"; return 0 }
      strftime -s REPLY '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS
      _wl_write "=== worklog OFF — $REPLY ==="
      add-zsh-hook -d zshaddhistory _wl_addhistory
      add-zsh-hook -d preexec       _wl_preexec
      add-zsh-hook -d precmd        _wl_precmd
      add-zsh-hook -d zshexit       _wl_zshexit
      [[ -z $_WL_HAD_IC ]] && unsetopt interactivecomments
      PROMPT=${PROMPT#"$_WL_BADGE"}
      print -rn -- $'\e]0;\a'
      print -nP "%F{green}■ stopped.%f  Log saved to "; print -r -- "$WORKLOG_FILE"
      WORKLOG_FILE=""
      ;;
    note)
      [[ -z $WORKLOG_FILE ]] && { print "worklog: not recording"; return 1 }
      local n="$*"; n=${n//$'\n'/ }
      _wl_dircheck; _wl_redact "$n"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
      _wl_write "$REPLY  # $t"; print -P "%F{yellow}  ✎ noted%f"
      ;;
    status)
      if [[ -n $WORKLOG_FILE ]]; then print -nP "%F{red}● recording%f → "; print -r -- "$WORKLOG_FILE"
      else print "worklog: not recording  (start with: worklog on [name])"; fi
      ;;
    show|follow)
      local n=30 a src=""
      for a in "$@"; do
        if [[ $a == <-> ]]; then n=$a; else if [[ $a == */* ]]; then src=${a:a}; else src="$WORKLOG_DIR/${a%.log}.log"; fi; fi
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
    open)
      local f=${WORKLOG_FILE:-$WORKLOG_DIR}
      # -t forces a text editor: plain `open` would *run* a log named *.command
      if [[ $OSTYPE == darwin* ]]; then
        if [[ -d $f ]]; then open -- "$f"; else open -t -- "$f"; fi
      else ${EDITOR:-less} -- "$f"; fi
      ;;
    version|--version) print -r -- "worklog $WORKLOG_VERSION" ;;
    *)
      print -r -- "worklog $WORKLOG_VERSION
  worklog on [name|path] · off · note TEXT · status · show [name] [n] · follow [name] · open
  # note · ## section · #! important · #? question · #= answer · leading space = private"
      [[ $sub == help || $sub == -h || $sub == --help ]] ;;
  esac
}
