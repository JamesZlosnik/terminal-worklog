# worklog.bash — record your terminal work (commands + notes) to a log file.  bash 4.2+
# Same commands, log format and pages as worklog.zsh. MIT licence · version 2.2.0
#
# Install: add to ~/.bashrc   source /path/to/worklog/worklog.bash
# Type `worklog help` for commands. Settings are listed in README.md.
#
# How it hooks in: a DEBUG trap sees each command start and PROMPT_COMMAND sees it
# finish. If bash-preexec is loaded (Starship, Atuin, ...), worklog uses that instead.

[[ -n ${BASH_VERSION-} ]] || return 0
case $- in *i*) ;; *) return 0 ;; esac
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 2) )); then
  echo "worklog: needs bash 4.2 or newer (this is $BASH_VERSION). On macOS, use worklog.zsh." >&2
  return 0
fi

WORKLOG_HOME=${WORKLOG_HOME:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)}
WORKLOG_VERSION=2.2.0
: "${WORKLOG_DIR:=$HOME/worklog}" "${WORKLOG_REDACT:=1}" "${WORKLOG_DIVIDER:=1}" "${WORKLOG_TABCOLOR:=1}"
: "${WORKLOG_CONTEXT:=1}" "${WORKLOG_GIT:=1}"
WORKLOG_FILE=""
_WL_BADGE="" _WL_PENDING="" _WL_LASTDIR="" _WL_LASTENV="" _WL_LASTGIT=""
_WL_OPENQ=()        # questions (#?) asked this session and not yet answered (#=)
_WL_GITAFTER="" _WL_NF="" _WL_NFPREV="" _WL_ARMED="" _WL_LASTHN="" _WL_BP="" _WL_OLD_HC=""
_WL_OLD_DEBUG="" _WL_OLD_EXIT="" _WL_T0=0 _WL_NCMD=0 _WL_START=0
_WL_BIDI=($'\xe2\x80\x8b' $'\xe2\x80\x8e' $'\xe2\x80\x8f' $'\xe2\x80\xaa' $'\xe2\x80\xab' $'\xe2\x80\xac'
          $'\xe2\x80\xad' $'\xe2\x80\xae' $'\xe2\x81\xa6' $'\xe2\x81\xa7' $'\xe2\x81\xa8' $'\xe2\x81\xa9' $'\xef\xbb\xbf')

# --- small helpers (they set REPLY instead of forking a subshell) -----------

_wl_now() { if [[ -n ${EPOCHSECONDS-} ]]; then _WL_NOW=$EPOCHSECONDS; else printf -v _WL_NOW '%(%s)T' -1; fi; }
_wl_ts()  { printf -v REPLY '%(%H:%M:%S)T' -1; }
_wl_day() { printf -v REPLY '%(%Y-%m-%d %H:%M:%S)T' -1; }

_wl_dur() {
  local s=$1
  if   (( s < 60 ));   then REPLY="${s}s"
  elif (( s < 3600 )); then printf -v REPLY '%dm%02ds' $((s/60)) $((s%60))
  else                      printf -v REPLY '%dh%02dm' $((s/3600)) $((s%3600/60))
  fi
}

_wl_write() {
  [[ -n $WORKLOG_FILE ]] || return 0
  if [[ -L $WORKLOG_FILE ]]; then
    printf 'worklog: refusing to write: %s is a symlink\n' "$WORKLOG_FILE" >&2; return 1
  fi
  [[ -e $WORKLOG_FILE ]] || ( umask 077; : >> "$WORKLOG_FILE" )
  printf '%s\n' "$*" >> "$WORKLOG_FILE"
}

_wl_tilde() { REPLY=$1; [[ $REPLY == "$HOME" || $REPLY == "$HOME"/* ]] && REPLY="~${REPLY#"$HOME"}"; }

# Make text safe to log (see worklog.zsh for the reasons).
_wl_clean() {
  local s=$1 c line out="" first=1
  for c in "${_WL_BIDI[@]}"; do s=${s//"$c"/?}; done
  while :; do
    if [[ $s == *$'\n'* ]]; then line=${s%%$'\n'*}; s=${s#*$'\n'}; else line=$s; s=""; fi
    line=${line//[[:cntrl:]]/?}
    if (( first )); then out=$line; first=0
    else [[ $line == '↳'* ]] && line=" $line"; out+=$'\n            '$line
    fi
    [[ -n $s ]] || break
  done
  REPLY=$out
}

# Replace every match of regex $1 in _WL_S with [REDACTED], keeping capture group
# $2 in front and group $3 behind (0 = none). Scans left to right, so text it has
# already replaced is never matched again.
_wl_gsub() {
  local re=$1 pg=$2 sg=$3 out="" rest=$_WL_S m
  while [[ -n $rest && $rest =~ $re ]]; do
    m=${BASH_REMATCH[0]}
    [[ -n $m ]] || break
    out+=${rest%%"$m"*}
    (( pg )) && out+=${BASH_REMATCH[pg]}
    out+='[REDACTED]'
    (( sg )) && out+=${BASH_REMATCH[sg]}
    rest=${rest#*"$m"}
  done
  _WL_S=$out$rest
}

# Best-effort redaction: the same rules as worklog.zsh (tests/redact_cases.tsv).
_wl_redact() {
  _WL_S=$1
  if [[ $WORKLOG_REDACT != 0 ]]; then
    local nc=""; shopt -q nocasematch && nc=1
    shopt -s nocasematch
    _wl_gsub "([A-Za-z0-9_.-]*(token|secret|passw(or)?d|api[_-]*key|access[_-]key|credential)[A-Za-z0-9_]*=)(\"[^\"]*\"|'[^']*'|[^[:space:]&]+)" 1 0
    _wl_gsub "(configure[[:space:]]+set[[:space:]]+[A-Za-z0-9_.]*(secret|token|password)[A-Za-z0-9_]*[[:space:]]+)[^[:space:]]+" 1 0
    _wl_gsub "(-+(token|secret|password|passwd|api[_-]key)(=|[[:space:]]+))(\"[^\"]*\"|'[^']*'|[^-[:space:]][^[:space:]]*)" 1 0
    _wl_gsub "(authorization:[[:space:]]*(bearer|basic|token)[[:space:]]+)[^\"'[:space:]]+" 1 0
    [[ -n $nc ]] || shopt -u nocasematch
    _wl_gsub "(://[^/:@[:space:]]+:)[^/@[:space:]]+(@)" 1 2
    _wl_gsub "((-u|--user)[[:space:]]+[^:[:space:]]+:)[^[:space:]]+" 1 0
    _wl_gsub "(gh[pousr]_|github_pat_)[A-Za-z0-9_]+" 0 0
    _wl_gsub "(AKIA|ASIA)[A-Z0-9]{16}" 0 0
    _wl_gsub "sk-[A-Za-z0-9_-]{20,}" 0 0
    _wl_gsub "xox[abposr]-[A-Za-z0-9-]+" 0 0
    _wl_gsub "glpat-[A-Za-z0-9_-]+" 0 0
    _wl_gsub "-----BEGIN[^-]*PRIVATE KEY-----.*" 0 0
  fi
  REPLY=$_WL_S
}

_wl_resolve() {
  local target=$1
  if   [[ -z $target ]];     then target=$2
  elif [[ $target != */* ]]; then target="$WORKLOG_DIR/${target%.log}.log"
  fi
  [[ $target == /* ]] || target="$PWD/$target"
  REPLY=$target
}

_wl_latest() {   # newest *.log in WORKLOG_DIR
  local f best=""
  for f in "$WORKLOG_DIR"/*.log; do
    [[ -f $f && ! -L $f ]] || continue
    [[ -z $best || $f -nt $best ]] && best=$f
  done
  REPLY=$best
}

_wl_render() {
  local r=$WORKLOG_HOME/bin/worklog-render
  [[ -f $r ]] || { echo "worklog: can't find $r" >&2; return 1; }
  command -v python3 >/dev/null || { echo "worklog: view, index and methods need python3" >&2; return 1; }
  python3 "$r" "$@"
}

_wl_openfile() {
  if [[ $OSTYPE == darwin* ]]; then open -- "$1"
  elif [[ -n ${DISPLAY-}${WAYLAND_DISPLAY-} ]] && command -v xdg-open >/dev/null; then
    ( xdg-open "$1" >/dev/null 2>&1 & )
  fi
}

# --- context: folder, software environment, git, Nextflow -------------------

_wl_envname() {
  if   [[ -n ${VIRTUAL_ENV-} ]];       then REPLY="venv: ${VIRTUAL_ENV##*/}"
  elif [[ -n ${CONDA_DEFAULT_ENV-} ]]; then REPLY="conda: $CONDA_DEFAULT_ENV"
  else REPLY="none"; fi
}

_wl_gitctx() {
  [[ $WORKLOG_CONTEXT == 0 || $WORKLOG_GIT == 0 ]] && return
  command -v git >/dev/null || return
  local g=(git -c core.fsmonitor=false) top sha br dirty="" s
  top=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" rev-parse --show-toplevel 2>/dev/null) || { _WL_LASTGIT=""; return; }
  sha=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" rev-parse --short HEAD 2>/dev/null) || sha="no-commits"
  br=$(GIT_OPTIONAL_LOCKS=0 "${g[@]}" symbolic-ref --short -q HEAD 2>/dev/null) || br="detached"
  [[ -n $(GIT_OPTIONAL_LOCKS=0 "${g[@]}" status --porcelain -uno 2>/dev/null) ]] && dirty=" (uncommitted changes)"
  s="${top##*/} $br@$sha$dirty"
  if [[ $s != "$_WL_LASTGIT" ]]; then
    _WL_LASTGIT=$s
    _wl_clean "$s"; local c=$REPLY; _wl_ts
    _wl_write "$REPLY  [git $c]"
  fi
}

_wl_context() {
  local moved=""
  if [[ $PWD != "$_WL_LASTDIR" ]]; then
    _wl_tilde "$PWD"; _wl_clean "$REPLY"; local d=$REPLY; _wl_ts
    _wl_write "$REPLY  [in $d]"
    _WL_LASTDIR=$PWD moved=1
  fi
  [[ $WORKLOG_CONTEXT == 0 ]] && return
  _wl_envname
  if [[ $REPLY != "$_WL_LASTENV" ]]; then
    _WL_LASTENV=$REPLY
    _wl_clean "$REPLY"; local e=$REPLY; _wl_ts
    _wl_write "$REPLY  [env $e]"
  fi
  [[ -n $moved ]] && _wl_gitctx
}

# Find the line Nextflow wrote to .nextflow/history for the run that just ended.
# Must run before the result line is written (it compares against the log's mtime).
_wl_nfpick() {
  REPLY=""
  local d f last
  for d in "$_WL_NF" "$PWD"; do
    f=$d/.nextflow/history
    [[ -f $f && -r $f && ! -L $f ]] || continue
    last=$(tail -n 1 -- "$f" 2>/dev/null)
    [[ -n $last ]] || continue
    if [[ $d == "$_WL_NF" ]]; then [[ $last != "$_WL_NFPREV" ]] || continue
    else [[ $f -nt $WORKLOG_FILE ]] || continue
    fi
    local -a fl; IFS=$'\t' read -r -a fl <<< "$last"
    (( ${#fl[@]} >= 6 )) || continue
    _wl_clean "${fl[2]} · ${fl[3]} · session ${fl[5]}"
    return
  done
}

# --- look & feel ------------------------------------------------------------

_wl_badge() {
  _wl_now; _wl_dur $(( _WL_NOW - _WL_T0 ))
  local new="\[\e[41;97;1m\] ● REC $REPLY · $_WL_NCMD \[\e[0m\] "
  [[ -n $_WL_BADGE && $PS1 == "$_WL_BADGE"* ]] && PS1=${PS1#"$_WL_BADGE"}
  PS1=$new$PS1
  _WL_BADGE=$new
}

_wl_divider() {
  local rc=$1 d=$2 label colour line
  if (( rc == 0 )); then label=" ✓ $d ";            colour=$'\e[38;5;242m'
  else                   label=" ✗ exit $rc · $d "; colour=$'\e[31m'
  fi
  local n=$(( ${COLUMNS:-80} - ${#label} - 3 ))
  (( n < 4 )) && n=4
  printf -v line '%*s' "$n" ''; line=${line// /─}
  printf '%s%s%s───\e[0m\n' "$colour" "$line" "$label"
}

_wl_tabcolour() {
  [[ $WORKLOG_TABCOLOR == 0 || ${TERM_PROGRAM-} != iTerm.app ]] && return
  if [[ $1 == on ]]; then printf '\e]6;1;bg;red;brightness;210\a\e]6;1;bg;green;brightness;55\a\e]6;1;bg;blue;brightness;50\a'
  else printf '\e]6;1;bg;*;default\a'; fi
}

# --- hooks (active only while recording) ------------------------------------

# history 1 -> _WL_HN (entry number) and _WL_HLINE (the line exactly as stored)
_wl_histline() {
  local h
  h=$(HISTTIMEFORMAT='' builtin history 1 2>/dev/null) || return 1
  [[ $h =~ ^[[:space:]]*([0-9]+)[*\ ]\ (.*)$ ]] || return 1
  _WL_HN=${BASH_REMATCH[1]}; _WL_HLINE=${BASH_REMATCH[2]}
}

_wl_note() {   # $1 = a typed line starting with #
  local line=$1 kind='#' text pill
  [[ $line == ' '* ]] && return                 # leading space = don't log
  line=${line#"${line%%[![:space:]]*}"}
  [[ $line == '#'* ]] || return
  case $line in
    '##'*) kind='##'; text=${line#'##'}; pill=$'\e[48;5;238;97m § section \e[0m' ;;
    '#!'*) kind='#!'; text=${line#'#!'}; pill=$'\e[48;5;208;30m ! flagged \e[0m' ;;
    '#?'*) kind='#?'; text=${line#'#?'}; pill=$'\e[48;5;33;97m ? question \e[0m' ;;
    '#='*) kind='#='; text=${line#'#='}; pill=$'\e[48;5;29;97m = answer \e[0m' ;;
    *)     text=${line#'#'};             pill=$'\e[43;30m ✎ noted \e[0m' ;;
  esac
  text=${text#"${text%%[![:space:]]*}"}; text=${text//$'\n'/ }
  _wl_context
  _wl_redact "$text"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
  _wl_write "$REPLY  $kind $t"
  # An answer closes the most recent open question (the timeline links them).
  local q=""
  if [[ $kind == '#?' ]]; then _WL_OPENQ+=("$t")
  elif [[ $kind == '#=' ]] && (( ${#_WL_OPENQ[@]} )); then
    q=${_WL_OPENQ[${#_WL_OPENQ[@]}-1]}; unset '_WL_OPENQ[${#_WL_OPENQ[@]}-1]'
  fi
  if [[ -n $q ]]; then
    (( ${#q} > 70 )) && q="${q:0:70}…"
    printf '%s  answers: %s\n' "$pill" "$q"
  else printf '%s\n' "$pill"; fi
}

_wl_cmdstart() {   # $1 = command line as typed; $2 = 1 if it must not be logged
  local cmd=$1
  case $cmd in worklog|worklog[[:space:]]*) return 0 ;; esac
  _wl_context
  _wl_ts; local ts=$REPLY
  if [[ -n $2 || $cmd == ' '* ]]; then
    _wl_write "$ts  \$ [private command not logged]"
  else
    _wl_redact "$cmd"; _wl_clean "$REPLY"
    _wl_write "$ts  \$ $REPLY"
  fi
  _WL_GITAFTER="" _WL_NF=""
  local gre='(^|[;&|][[:space:]]*)git([[:space:]]|$)'
  [[ $cmd =~ $gre ]] && _WL_GITAFTER=1
  if [[ $WORKLOG_CONTEXT != 0 && $cmd == *nextflow*run* ]]; then
    _WL_NF=$PWD _WL_NFPREV=""
    [[ -f $PWD/.nextflow/history ]] && _WL_NFPREV=$(tail -n 1 -- "$PWD/.nextflow/history" 2>/dev/null)
  fi
  _WL_PENDING=1
  _wl_now; _WL_START=$_WL_NOW
}

_wl_debug() {      # DEBUG trap: runs before every simple command
  [[ -n $_WL_ARMED ]] || return 0
  [[ -n ${COMP_LINE-} || -n ${READLINE_LINE+x} ]] && return 0   # completion / key bindings
  _WL_ARMED=""
  [[ $BASH_COMMAND == _wl_precmd* ]] && return 0    # the line ran no command (empty, or a # note)
  [[ -n $WORKLOG_FILE ]] || return 0
  if _wl_histline && [[ $_WL_HN != "$_WL_LASTHN" ]]; then
    _WL_LASTHN=$_WL_HN
    _wl_cmdstart "$_WL_HLINE" ""
  else
    _wl_cmdstart "" 1        # not added to history: leading space (or HISTIGNORE)
  fi
  return 0
}

_wl_bp_preexec() {  # bash-preexec gives the command line as $1
  [[ -n $WORKLOG_FILE ]] || return 0
  _wl_histline && _WL_LASTHN=$_WL_HN
  _wl_cmdstart "$1" ""
}

_wl_precmd() {
  local rc=$?
  [[ -n $WORKLOG_FILE ]] || return $rc
  if [[ -n $_WL_PENDING ]]; then
    _wl_now; local secs=$(( _WL_NOW - _WL_START )) nf=""
    [[ -n $_WL_NF ]] && { _wl_nfpick; nf=$REPLY; }
    _wl_dur $secs; local d=$REPLY
    if (( rc == 0 )); then _wl_write "            ↳ ok · $d"
    else                   _wl_write "            ↳ EXIT $rc · $d"
    fi
    (( _WL_NCMD++ ))
    if [[ -n $nf ]]; then _wl_ts; _wl_write "$REPLY  [nextflow $nf]"; fi
    [[ -n $_WL_GITAFTER ]] && _wl_gitctx
    [[ $WORKLOG_DIVIDER != 0 ]] && _wl_divider "$rc" "$d"
    _WL_PENDING="" _WL_NF="" _WL_GITAFTER=""
  elif _wl_histline && [[ $_WL_HN != "$_WL_LASTHN" ]]; then
    _WL_LASTHN=$_WL_HN                       # a line that ran no command: maybe a # note
    [[ $_WL_HLINE == *'#'* ]] && _wl_note "$_WL_HLINE"
  fi
  return $rc
}

_wl_arm() {        # last in PROMPT_COMMAND: refresh the badge, then wait for the next command
  local rc=$?
  [[ -n $WORKLOG_FILE ]] || return $rc
  _wl_badge
  local name=${WORKLOG_FILE##*/}
  printf '\e]0;● REC  worklog → %s\a' "${name//[[:cntrl:]]/}"
  _WL_ARMED=1
  return $rc
}

_wl_exit() {
  [[ -n $WORKLOG_FILE ]] || return 0
  _wl_day; _wl_write "=== worklog shell exited — $REPLY ===" && _wl_write ""
}

_wl_hooks_on() {
  local t
  if [[ -n ${bash_preexec_imported-}${__bp_imported-} ]] || declare -F __bp_preexec_invoke_exec >/dev/null; then
    _WL_BP=1
    preexec_functions+=(_wl_bp_preexec)
    precmd_functions=(_wl_precmd "${precmd_functions[@]}" _wl_arm)
  else
    _WL_BP=""
    # PROMPT_COMMAND may be a string or (bash 5.1+) an array: handle whichever it is.
    if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
      PROMPT_COMMAND=(_wl_precmd "${PROMPT_COMMAND[@]}" _wl_arm)
    else
      # shellcheck disable=SC2178,SC2128
      PROMPT_COMMAND="_wl_precmd${PROMPT_COMMAND:+; $PROMPT_COMMAND}; _wl_arm"
    fi
    _WL_OLD_DEBUG=$(trap -p DEBUG)
    local old=""
    if [[ -n $_WL_OLD_DEBUG ]]; then eval "t=($_WL_OLD_DEBUG)"; old=${t[2]}; fi
    # Double quotes on purpose: the existing trap's text is captured now and kept.
    # shellcheck disable=SC2064
    trap "_wl_debug${old:+; $old}" DEBUG
    # Keep every typed line in history while recording (that's where commands are
    # read from); a leading space still keeps a line out, as private.
    _WL_OLD_HC=${HISTCONTROL-__unset__}
    local hc=":${HISTCONTROL-}:"
    hc=${hc//:ignoreboth:/:ignorespace:}; hc=${hc//:ignoredups:/:}; hc=${hc//:erasedups:/:}
    [[ $hc == *:ignorespace:* ]] || hc+="ignorespace:"
    hc=${hc#:}; hc=${hc%:}; HISTCONTROL=${hc//::/:}
    [[ -o history ]] || echo "worklog: shell history is off (set -o history), so commands can't be read" >&2
  fi
  _wl_histline && _WL_LASTHN=$_WL_HN
  _WL_OLD_EXIT=$(trap -p EXIT)
  local olde=""
  if [[ -n $_WL_OLD_EXIT ]]; then eval "t=($_WL_OLD_EXIT)"; olde=${t[2]}; fi
  # shellcheck disable=SC2064
  trap "_wl_exit${olde:+; $olde}" EXIT
}

_wl_hooks_off() {
  local i a=()
  if [[ -n $_WL_BP ]]; then
    for i in "${preexec_functions[@]}"; do [[ $i == _wl_bp_preexec ]] || a+=("$i"); done; preexec_functions=("${a[@]}")
    a=(); for i in "${precmd_functions[@]}"; do [[ $i == _wl_precmd || $i == _wl_arm ]] || a+=("$i"); done
    precmd_functions=("${a[@]}")
  else
    if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
      for i in "${PROMPT_COMMAND[@]}"; do [[ $i == _wl_precmd || $i == _wl_arm ]] || a+=("$i"); done
      PROMPT_COMMAND=("${a[@]}")
    else
      # shellcheck disable=SC2128
      local pc=$PROMPT_COMMAND
      pc=${pc/#_wl_precmd; /}; pc=${pc/#_wl_precmd/}; pc=${pc/%; _wl_arm/}; pc=${pc/#_wl_arm/}
      # shellcheck disable=SC2178
      PROMPT_COMMAND=$pc
    fi
    if [[ -n $_WL_OLD_DEBUG ]]; then eval "$_WL_OLD_DEBUG"; else trap - DEBUG; fi
    if [[ $_WL_OLD_HC == __unset__ ]]; then unset HISTCONTROL; else HISTCONTROL=$_WL_OLD_HC; fi
  fi
  if [[ -n $_WL_OLD_EXIT ]]; then eval "$_WL_OLD_EXIT"; else trap - EXIT; fi
  _WL_ARMED=""
}

# --- colour when reading (worklog show / follow) -----------------------------
# The log file stays plain text: colour is added only on the way to a terminal.
# Log text is printed with printf %s after control and text-direction characters are
# replaced, so the only escape codes that reach the terminal are the colours below.
# Output is byte-for-byte the same as worklog.zsh's (tests/test_paint.py).

_wl_usecolour() { [[ -t 1 && -z ${NO_COLOR-} && ${TERM-} != dumb ]]; }

_WL_Z=$'\e[0m' _WL_D=$'\e[2m' _WL_B=$'\e[1m' _WL_RED=$'\e[31m' _WL_GRN=$'\e[32m' _WL_YEL=$'\e[33m'
_WL_BLU=$'\e[34m' _WL_MAG=$'\e[35m' _WL_CYN=$'\e[36m'

_wl_paint_flush() {   # print the held command in colour $1
  (( ${#_WL_HELD[@]} )) || return 0
  local l=${_WL_HELD[0]} i
  printf '%s\n' "$_WL_D${l:0:8}$_WL_Z  $_WL_D\$$_WL_Z $1${l:12}$_WL_Z"
  for (( i = 1; i < ${#_WL_HELD[@]}; i++ )); do printf '%s\n' "$1${_WL_HELD[i]}$_WL_Z"; done
  _WL_HELD=()
}

# stdin: log lines; stdout: the same lines in colour. With $1=1 each command is held
# until its result line, so a failed command can be shown in red (show); follow
# passes 0 to print commands as soon as they start.
_wl_paint() {
  local hold=${1:-1} line t r c ch Z=$_WL_Z D=$_WL_D
  local tre='^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]  '
  _WL_HELD=()
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line//[[:cntrl:]]/?}
    for ch in "${_WL_BIDI[@]}"; do line=${line//"$ch"/?}; done
    if [[ $line == '            ↳ EXIT '* ]]; then _wl_paint_flush "$_WL_RED"; printf '%s\n' "$_WL_B$_WL_RED$line$Z"; continue
    elif [[ $line == '            ↳ '* ]]; then  _wl_paint_flush "";        printf '%s\n' "$_WL_GRN$line$Z";        continue
    elif (( ${#_WL_HELD[@]} )) && [[ $line == '            '* ]]; then _WL_HELD+=("$line"); continue
    fi
    _wl_paint_flush ""
    if   [[ $line == '=== worklog ON '* ]]; then printf '%s\n' "$_WL_B$_WL_CYN$line$Z"
    elif [[ $line == '=== worklog '* ]];    then printf '%s\n' "$D$line$Z"
    elif [[ $line =~ $tre ]]; then
      t=${line:0:8} r=${line:10} c=""
      case $r in
        '$ [private command not logged]') printf '%s\n' "$D$t  "$'\e[3m'"$r$Z"; continue ;;
        '$ '*)  _WL_HELD=("$line"); (( hold )) || _wl_paint_flush ""; continue ;;
        '##'*)  c=$_WL_B$'\e[4m' ;;
        '#!'*)  c=$_WL_B$_WL_MAG ;;
        '#?'*)  c=$_WL_BLU ;;
        '#='*)  c=$_WL_GRN ;;
        '#'*)   c=$_WL_YEL ;;
        '[nextflow '*'· ERR'*) c=$_WL_RED ;;
        '[nextflow '*) c=$_WL_CYN ;;
        '['*)   c=$D ;;
      esac
      printf '%s\n' "$D$t$Z  $c$r$Z"
    else
      printf '%s\n' "$line"
    fi
  done
  _wl_paint_flush ""
}

# --- the command -------------------------------------------------------------

_wl_help() {
  cat <<EOF
worklog $WORKLOG_VERSION — record commands and notes to a log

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
  worklog help               this help
EOF
}

worklog() {
  local sub=${1:-status}; (( $# )) && shift
  case $sub in
    on|start)
      if [[ -n $WORKLOG_FILE ]]; then echo "Already recording to $WORKLOG_FILE"; return 0; fi
      printf -v REPLY '%(%Y-%m-%d)T' -1
      _wl_resolve "${1-}" "$WORKLOG_DIR/$REPLY.log"; local target=$REPLY
      if [[ $target == *[[:cntrl:]]* ]]; then echo "worklog: file name contains control characters" >&2; return 1; fi
      if [[ -L $target || -d $target ]]; then echo "worklog: refusing to log to a symlink or folder: $target" >&2; return 1; fi
      ( umask 077; mkdir -p -- "${target%/*}" ) || return 1
      [[ ${target%/*} == "${WORKLOG_DIR%/}" ]] && chmod 700 -- "${target%/*}" 2>/dev/null
      ( umask 077; : >> "$target" ) || return 1
      chmod 600 -- "$target" 2>/dev/null
      WORKLOG_FILE=$target
      _wl_now
      _WL_LASTDIR=$PWD _WL_T0=$_WL_NOW _WL_NCMD=0 _WL_PENDING="" _WL_LASTGIT="" _WL_LASTENV="none" _WL_BADGE="" _WL_OPENQ=()
      _wl_write ""
      _wl_day; local day=$REPLY; _wl_tilde "$PWD"; _wl_clean "$REPLY"
      _wl_write "=== worklog ON — $day — ${HOSTNAME%%.*} — $REPLY ==="
      if [[ $WORKLOG_CONTEXT != 0 ]]; then
        _wl_envname
        if [[ $REPLY != none ]]; then
          _WL_LASTENV=$REPLY; _wl_clean "$REPLY"; local e=$REPLY; _wl_ts; _wl_write "$REPLY  [env $e]"
        fi
        _wl_gitctx
      fi
      _wl_hooks_on
      _wl_tabcolour on
      printf '\e[41;97;1m ● RECORDING \e[0m  → %s\n' "$WORKLOG_FILE"
      printf '\e[90m  # note · ## section · #! important · #? question · #= answer · leading space = private · worklog off\e[0m\n'
      ;;
    off|stop)
      if [[ -z $WORKLOG_FILE ]]; then echo "worklog: not recording"; return 0; fi
      _wl_day; _wl_write "=== worklog OFF — $REPLY ==="
      _wl_hooks_off
      [[ -n $_WL_BADGE && $PS1 == "$_WL_BADGE"* ]] && PS1=${PS1#"$_WL_BADGE"}
      _WL_BADGE=""
      _wl_tabcolour off
      printf '\e]0;\a'
      _wl_now; _wl_dur $(( _WL_NOW - _WL_T0 ))
      printf '\e[32m■ stopped\e[0m after %s, %s commands.  Log: %s\n' "$REPLY" "$_WL_NCMD" "$WORKLOG_FILE"
      printf '\e[90m  see it as a timeline: worklog view\e[0m\n'
      WORKLOG_FILE=""
      ;;
    note)
      [[ -z $WORKLOG_FILE ]] && { echo "worklog: not recording"; return 1; }
      local n="$*"; n=${n//$'\n'/ }
      _wl_context
      _wl_redact "$n"; _wl_clean "$REPLY"; local t=$REPLY; _wl_ts
      _wl_write "$REPLY  # $t"; printf '\e[43;30m ✎ noted \e[0m\n'
      ;;
    status)
      if [[ -n $WORKLOG_FILE ]]; then
        _wl_now; _wl_dur $(( _WL_NOW - _WL_T0 ))
        printf '\e[31m● recording\e[0m for %s, %s commands → %s\n' "$REPLY" "$_WL_NCMD" "$WORKLOG_FILE"
        _wl_envname; echo "  env: $REPLY${_WL_LASTGIT:+   git: $_WL_LASTGIT}"
      else echo "worklog: not recording  (start with: worklog on [name])"; fi
      ;;
    show|follow)
      local n=30 a src=""
      for a in "$@"; do
        if [[ $a =~ ^[0-9]+$ ]]; then n=$a; else _wl_resolve "$a"; src=$REPLY; fi
      done
      if [[ -z $src ]]; then
        if [[ -n $WORKLOG_FILE ]]; then src=$WORKLOG_FILE; else _wl_latest; src=$REPLY; fi
      fi
      [[ -n $src && -f $src ]] || { echo "worklog: no log found${src:+ at $src}" >&2; return 1; }
      if [[ $sub == show ]]; then
        if _wl_usecolour; then tail -n "$n" -- "$src" | _wl_paint 1; else tail -n "$n" -- "$src"; fi
      else
        local name=${src##*/}
        printf '\e[90mfollowing\e[0m %s \e[90m· Ctrl-C to stop\e[0m\n' "${name//[[:cntrl:]]/?}"
        if _wl_usecolour; then tail -n "$n" -F -- "$src" | _wl_paint 0; else tail -n "$n" -F -- "$src"; fi
      fi
      ;;
    view)
      local src
      if [[ -n ${1-} ]]; then _wl_resolve "$1"; src=$REPLY
      elif [[ -n $WORKLOG_FILE ]]; then src=$WORKLOG_FILE
      else _wl_latest; src=$REPLY; fi
      [[ -n $src && -f $src ]] || { echo "worklog: no log found${src:+ at $src}" >&2; return 1; }
      local out; out=$(_wl_render view "$src") || return 1
      printf '\e[36m◆ timeline\e[0m → %s\n' "$out"
      _wl_openfile "$out"
      ;;
    index)
      [[ -d $WORKLOG_DIR ]] || { echo "worklog: no logs yet in $WORKLOG_DIR" >&2; return 1; }
      local out; out=$(_wl_render index "$WORKLOG_DIR") || return 1
      printf '\e[36m◆ index\e[0m → %s\n' "$out"
      _wl_openfile "$out"
      ;;
    methods)
      local srcs=() a
      for a in "$@"; do _wl_resolve "$a"; srcs+=("$REPLY"); done
      if (( ! ${#srcs[@]} )); then
        if [[ -n $WORKLOG_FILE ]]; then srcs=("$WORKLOG_FILE"); else _wl_latest; [[ -n $REPLY ]] && srcs=("$REPLY"); fi
      fi
      (( ${#srcs[@]} )) || { echo "worklog: no log found" >&2; return 1; }
      _wl_render methods "${srcs[@]}"
      ;;
    open)
      local f=${WORKLOG_FILE:-$WORKLOG_DIR}
      if [[ $OSTYPE == darwin* ]]; then
        if [[ -d $f ]]; then open -- "$f"; else open -t -- "$f"; fi
      else "${EDITOR:-less}" -- "$f"; fi
      ;;
    help|-h|--help) _wl_help ;;
    version|--version) echo "worklog $WORKLOG_VERSION" ;;
    *) _wl_help; return 1 ;;
  esac
}
