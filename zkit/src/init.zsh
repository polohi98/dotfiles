zmodload zsh/datetime zsh/system
autoload -Uz add-zsh-hook add-zle-hook-widget

export VIRTUAL_ENV_DISABLE_PROMPT=1
ZLE_RPROMPT_INDENT=0
PS2=$'%{\e[38;2;131;165;152m%}> %{\e[0m%}'

_zkit_preexec() {
  _zkit_cancel_fresh
  trap - INT
  print -n "\e]133;C\a"
  _zkit_started=$EPOCHREALTIME
}

_zkit_precmd() {
  local -i last_status=$? ran=0 duration=-1
  if [[ -n $_zkit_started ]]; then
    ran=1
    duration=$(( (EPOCHREALTIME - _zkit_started) * 1000 ))
    _zkit_started=
  fi
  unsetopt prompt_subst prompt_bang
  setopt prompt_percent
  _zkit_args=($last_status $ran $duration $COLUMNS)
  _zkit_cancel_fresh
  _zkit_show "$($_zkit_bin prompt zsh cached $_zkit_args)"
  _zkit_tooltip=
  _zkit_tooltip_word=
  RPROMPT=$_zkit_right
  if [[ -o zle ]]; then
    exec {_zkit_fresh_fd}< <($_zkit_bin prompt zsh fresh $_zkit_args)
    _zkit_fresh_pid=$sysparams[procsubstpid]
    zle -F -w $_zkit_fresh_fd _zkit_show_fresh
  fi
  # zsh skips zle-line-finish when Ctrl-C aborts the line.
  trap 'zle && _zkit_line_finish; return 130' INT
}

_zkit_report_pwd() {
  [[ $PWD == "$_zkit_reported_pwd" ]] && return
  _zkit_reported_pwd=$PWD
  setopt local_options extended_glob no_multibyte
  print -rn -- $'\e]7;file://'$HOST${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(( [##16] #MATCH ))}}$'\e\\'
}

_zkit_show() {
  local -a rendered=("${(@0)1}")
  PROMPT=${rendered[1]:-'%~ %# '}
  _zkit_right=$rendered[2]
  _zkit_transient=${rendered[3]:-$PROMPT}
}

_zkit_show_fresh() {
  local output chunk
  while sysread -i $1 chunk; do output+=$chunk; done
  _zkit_fresh_pid=
  _zkit_cancel_fresh
  [[ -n $output ]] || return
  local left_before=$PROMPT right_before=$RPROMPT
  _zkit_show "$output"
  RPROMPT=${_zkit_tooltip:-$_zkit_right}
  [[ $PROMPT == "$left_before" && $RPROMPT == "$right_before" ]] && return
  zle .reset-prompt
}

_zkit_cancel_fresh() {
  (( _zkit_fresh_fd )) || return
  zle -F $_zkit_fresh_fd 2>/dev/null
  exec {_zkit_fresh_fd}<&-
  _zkit_fresh_fd=0
  [[ -n $_zkit_fresh_pid ]] && kill $_zkit_fresh_pid 2>/dev/null
  _zkit_fresh_pid=
}

_zkit_line_finish() {
  PROMPT=$_zkit_transient
  RPROMPT=
  zle .reset-prompt
  zle -R
}

_zkit_space_with_gcloud_tooltip() {
  zle self-insert
  local word=${${(MS)BUFFER##[[:graph:]]*}%%[[:space:]]*}
  [[ $word == "$_zkit_tooltip_word" ]] && return
  _zkit_tooltip_word=$word
  _zkit_tooltip=
  [[ $word == (gcloud|gc) ]] && _zkit_tooltip=$($_zkit_bin tooltip)
  local right=${_zkit_tooltip:-$_zkit_right}
  [[ $right == "$RPROMPT" ]] && return
  RPROMPT=$right
  zle .reset-prompt
}

typeset -gi _zkit_fresh_fd
add-zsh-hook preexec _zkit_preexec
add-zsh-hook precmd _zkit_precmd
add-zsh-hook precmd _zkit_report_pwd
add-zle-hook-widget zle-line-finish _zkit_line_finish
zle -N _zkit_show_fresh
zle -N _zkit_space_with_gcloud_tooltip
bindkey -M viins ' ' _zkit_space_with_gcloud_tooltip
bindkey -M emacs ' ' _zkit_space_with_gcloud_tooltip

function ls { $_zkit_bin ls "$@" }
function kctx { $_zkit_bin kctx "$@" }
function kns { $_zkit_bin kns "$@" }

_zkit_complete_names() {
  (( CURRENT == 2 )) || return
  local -a names=(${(f)"$($_zkit_bin $words[1] 2>/dev/null)"})
  compadd -a names
}
(( $+functions[compdef] )) && compdef _zkit_complete_names kctx kns
