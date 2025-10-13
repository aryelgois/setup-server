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

systemctl_enable_and_start () { #{{{
    [ "$(systemctl is-enabled "$1")" = enabled ] || systemctl enable "$1"
    [ "$(systemctl is-active "$1")" = active ] || systemctl start "$1"
} #}}}

psql_query () { #{{{
    su - postgres -c "psql -Aqt -v ON_ERROR_STOP=1 -c \"$1\""
} #}}}

test_pg_database_exists () { #{{{
    test t = "$(psql_query "SELECT EXISTS(SELECT 1 FROM pg_database WHERE datname = '$1')")"
} #}}}

#endregion Helpers }}}

#region Commands {{{

cmd__base_system () { #{{{
    log_h1 'Setup System'

    #region {{{
    log_h2 'Installing system Packages...'

    pacman -S --noconfirm --needed \
        base-devel git patch \
        bash-completion entr httpie \
        htop tmux \
        less tree
    #endregion }}}

    #region {{{
    log_h2 'Configuring Git for root user...'

    if ! git config user.name > /dev/null; then
        git config --global user.name root
    fi

    if ! git config user.email > /dev/null; then
        git config --global user.email "root@$HOSTNAME"
    fi
    #endregion }}}
} #}}}

cmd__system_user () { #{{{
    local groups user

    user=$1
    groups=${2:-}

    log_h1 "Create system User '$user'"

    if getent passwd "$user" > /dev/null; then
        log "User '$user' already exists."
    elif [ -n "$groups" ]; then
        useradd --system \
            -s /usr/bin/nologin \
            -G "$groups" \
            "$user"
    else
        useradd --system \
            -s /usr/bin/nologin \
            "$user"
    fi
} #}}}

cmd__postgresql () { #{{{
    log_h1 'Setup PostgreSQL'

    #region {{{
    log_h2 'Installing PostgreSQL...'

    pacman -S --noconfirm --needed \
        postgresql
    #endregion }}}

    #region {{{
    log_h2 'Initializing the database cluster...'

    local cluster_dir

    cluster_dir=/var/lib/postgres/data

    if [ -e "$cluster_dir/postgresql.conf" ]; then
        log 'Database cluster already exists.'
    else
        su - postgres -c "initdb \
            --auth-local=peer --auth-host=scram-sha-256 \
            --locale=C.UTF-8 --encoding=UTF8 \
            -D '$cluster_dir'"
    fi
    #endregion }}}

    #region {{{
    log_h2 'Starting PostgreSQL service...'

    systemctl_enable_and_start postgresql.service
    #endregion }}}
} #}}}

cmd__pg_database () { #{{{
    log_h1 "Create database '$1'"

    if test_pg_database_exists "$1"; then
        log 'Database already exists.'
    else
        su - postgres -c "createdb '$1'"
    fi
} #}}}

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

    ${C_BOLD}base_system${C_RESET}

    ${C_BOLD}system_user${C_RESET} ${C_UNDER}user${C_RESET} [${C_UNDER}groups${C_RESET}]

    ${C_BOLD}postgresql${C_RESET}

    ${C_BOLD}pg_database${C_RESET} ${C_UNDER}database${C_RESET}
EOF
        #endregion }}}
        ;;
    base_system| \
    system_user| \
    postgresql| \
    pg_database)
        "cmd__$cmd" "$@"
        ;;
    '')
        log_fatal 1 "Missing command"
        ;;
    *)
        log_fatal 1 "Unknown command '$cmd'"
        ;;
esac
