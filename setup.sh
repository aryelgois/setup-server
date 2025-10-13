#!/usr/bin/env bash
# vim: fdm=marker

set -eu

#region Helpers {{{

ESC=$(printf '\033')
C_RESET="${ESC}[0m"
C_BOLD="${ESC}[1m"
C_UNDER="${ESC}[4m"
C_ERR="${ESC}[41;97m"
C_H1="${ESC}[1;35m"
C_H2="${ESC}[1;36m"
C_SPOILER="${ESC}[37;47m"

log () { #{{{
    >&2 echo "$1"
} #}}}

log_error () { #{{{
    >&2 echo "$C_ERR ERR $C_RESET $1"
} #}}}

log_h1 () { #{{{
    >&2 echo "$C_H1#$C_RESET $C_BOLD$1$C_RESET"
} #}}}

log_h2 () { #{{{
    >&2 echo "$C_H2##$C_RESET $1"
} #}}}

log_fatal () { #{{{
    log_error "$2"
    exit "$1"
} #}}}

assert_is_root_user () { #{{{
    [ "$(id -u)" -eq 0 ] || log_fatal 1 'Please run this script as root!'
} #}}}

#endregion Helpers }}}

#region Commands {{{

#endregion Commands }}}

assert_is_root_user

cmd=${1:-}
[ $# -eq 0 ] || shift

case $cmd in
    help|-h|--help)
        #region {{{
        cat <<EOF
Usage: $0 ${C_BOLD}command${C_RESET} [${C_UNDER}options${C_RESET} ...]

Commands:
    ${C_BOLD}help${C_RESET}
EOF
        #endregion }}}
        ;;
    '')
        log_fatal 1 "Missing command"
        ;;
    *)
        log_fatal 1 "Unknown command '$cmd'"
        ;;
esac
