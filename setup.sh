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

download_file () { #{{{
    local retval out tmp url

    url=$1
    out=$2

    tmp=$(mktemp)

    retval=0
    curl --fail --connect-timeout 60 --retry 10 --retry-delay 5 -so "$tmp" "$url" || retval=$?

    case $retval in
    0)
        install -m 644 "$tmp" "$out"
        ;;
    22)
        log_error "curl: HTTP 404 $url"
        ;;
    28)
        log_error "curl: Timeout $url"
        ;;
    *)
        log_error "curl: Exit code $retval $url"
        ;;
    esac

    rm "$tmp"
} #}}}

get_my_ip () { #{{{
    ip route get 8.8.8.8 | head -1 | sed -E 's/^.*\bsrc ([^ ]+)\b.*$/\1/'
} #}}}

git_clone_or_pull () { #{{{
    local dir url

    dir=$1
    url=$2

    if [ -d "$dir" ]; then
        git -C "$dir" pull
    else
        git clone "$url" "$dir"
    fi
} #}}}

git_commit_on_change () { #{{{
    local dir msg

    dir=$1
    msg=$2

    if [ -n "$(git -C "$dir" status --untracked-files=no --porcelain)" ]; then
        git -C "$dir" commit -m "$msg"
    else
        log 'Nothing to commit.'
    fi
} #}}}

systemctl_enable_and_start () { #{{{
    [ "$(systemctl is-enabled "$1")" = enabled ] || systemctl enable "$1"
    [ "$(systemctl is-active "$1")" = active ] || systemctl start "$1"
} #}}}

psql_query () { #{{{
    su - postgres -c "psql -Aqt -v ON_ERROR_STOP=1 -c \"$1\""
} #}}}

psql_query_db () { #{{{
    su - postgres -c "psql -Aqt -v ON_ERROR_STOP=1 -d '$1' -c \"$2\""
} #}}}

test_pg_database_exists () { #{{{
    test t = "$(psql_query "SELECT EXISTS(SELECT 1 FROM pg_database WHERE datname = '$1')")"
} #}}}

test_pg_role_exists () { #{{{
    test t = "$(psql_query "SELECT EXISTS(SELECT 1 FROM pg_roles WHERE rolname = '$1')")"
} #}}}

test_pg_schema_exists () { #{{{
    test t = "$(psql_query_db "$1" "SELECT EXISTS(SELECT 1 FROM pg_namespace WHERE nspname = '$2')")"
} #}}}

pgxs_get_source_version () { #{{{
    sed -En "s/^default_version *= *'(.+)'/\1/p"
} #}}}

pgxs_get_available_version () { #{{{
    psql_query "SELECT default_version FROM pg_available_extensions WHERE name = '$1'"
} #}}}

pgxs_get_installed_version () { #{{{
    psql_query_db "$1" "SELECT extversion FROM pg_extension WHERE extname = '$2'"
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

cmd__pg_extension () { #{{{
    local database ext_dir ext_name ext_url latest_version

    database=$1
    ext_dir=$2
    ext_name=$(basename "$2")
    ext_url=$3

    log_h1 "Install extension '$ext_name'"

    #region {{{
    log_h2 'Installing system Packages...'

    pacman -S --noconfirm --needed \
        clang llvm
    #endregion }}}

    #region {{{
    log_h2 "Installing extension..."

    git_clone_or_pull "$ext_dir" "$ext_url"

    latest_version=$(pgxs_get_source_version < "$ext_dir/$ext_name.control")

    if [ "$latest_version" == "$(pgxs_get_available_version "$ext_name")" ]; then
        log 'Latest version already installed.'
    else
        (
            cd "$ext_dir"
            make clean
            make
            make install
        )
    fi

    if [ "$latest_version" == "$(pgxs_get_installed_version "$database" "$ext_name")" ]; then
        log 'Database already has extension.'
    else
        psql_query_db "$database" "CREATE EXTENSION $ext_name"
    fi
    #endregion }}}
} #}}}

cmd__pg_role_and_schema () { #{{{
    local database pass role schema

    database=$1
    role=$2
    schema=${3:-$2}

    log_h1 'Create Role and Schema'

    #region {{{
    log_h2 "Creating role '$role'..."

    if test_pg_role_exists "$role"; then
        log 'Role already exists.'
    else
        su - postgres -c "createuser '$role'"

        pass=$(openssl rand -base64 24)

        #region {{{
        log "
The following password was generated to allow remote connection to the '$role' role.
It is hidden by the display color, between the quotes.

    \"$C_SPOILER$pass$C_RESET\"
"
        #endregion }}}

        psql_query "ALTER USER \"$role\" WITH ENCRYPTED PASSWORD '$pass'"
    fi
    #endregion }}}

    #region {{{
    log_h2 "Creating schema '$schema'..."

    if test_pg_schema_exists "$database" "$schema"; then
        log 'Schema already exists.'
    else
        psql_query_db "$database" "
            CREATE SCHEMA \"$schema\";

            GRANT USAGE
                ON SCHEMA \"$schema\"
                TO \"$role\";

            ALTER DEFAULT PRIVILEGES
                IN SCHEMA \"$schema\"
            GRANT SELECT, INSERT, UPDATE, DELETE
                ON TABLES
                TO \"$role\";

            ALTER DEFAULT PRIVILEGES
                IN SCHEMA \"$schema\"
            GRANT USAGE
                ON SEQUENCES
                TO \"$role\";
        "
    fi
    #endregion }}}
} #}}}

cmd__nginx () { #{{{
    log_h1 'Setup NGINX'

    #region {{{
    log_h2 'Installing NGINX...'

    pacman -S --noconfirm --needed \
        nginx \
        certbot
    #endregion }}}

    #region {{{
    log_h2 'Configuring NGINX...'

    local nginx_dir source_dir

    source_dir=rootfs/etc/nginx
    nginx_dir=/etc/nginx

    if [ -d "$nginx_dir/.git" ]; then
        log 'Found history repository.'
    else
        git -C "$nginx_dir" init --initial-branch main
        git -C "$nginx_dir" add .
        git_commit_on_change "$nginx_dir" 'Initial config'
    fi

    if [ -e "$nginx_dir/.gitignore" ]; then
        log 'Found some files, skipping this step.'
    else
        #region {{{
        cat <<EOF > "$nginx_dir/.gitignore"
/dhparam.pem
/sites-enabled/*
!/sites-enabled/default.conf
EOF
        #endregion }}}

        install -m 644 \
            "$source_dir/nginx.conf" \
            "$nginx_dir/"

        install -d "$nginx_dir/nginxconfig.io"

        install -m 644 \
            "$source_dir/nginxconfig.io/general.conf" \
            "$source_dir/nginxconfig.io/letsencrypt.conf" \
            "$source_dir/nginxconfig.io/proxy.conf" \
            "$source_dir/nginxconfig.io/security.conf" \
            "$nginx_dir/nginxconfig.io/"

        install -d \
            "$nginx_dir/sites-available" \
            "$nginx_dir/sites-enabled"

        install -m 644 \
            "$source_dir/sites-enabled/default.conf" \
            "$nginx_dir/sites-enabled/"

        git -C "$nginx_dir" add \
            .gitignore \
            nginx.conf \
            nginxconfig.io/general.conf \
            nginxconfig.io/letsencrypt.conf \
            nginxconfig.io/proxy.conf \
            nginxconfig.io/security.conf \
            sites-enabled/default.conf

        git_commit_on_change "$nginx_dir" "feat: configure NGINX"
    fi
    #endregion }}}

    #region {{{
    log_h2 'Installing NGINX Ultimate Bad Bot Blocker...'

    local f ngxblocker myip

    ngxblocker=https://raw.githubusercontent.com/mitchellkrogza/nginx-ultimate-bad-bot-blocker/master

    if [ -e "$nginx_dir/conf.d/globalblacklist.conf" ]; then
        log 'Already installed.'
    else
        echo '/www/' >> "$nginx_dir/.gitignore"

        git -C "$nginx_dir" add .gitignore

        install -d \
            "$nginx_dir/bots.d" \
            "$nginx_dir/conf.d"

        for f in \
            bots.d/blockbots.conf \
            bots.d/ddos.conf \
            bots.d/custom-bad-referrers.conf \
            bots.d/bad-referrer-words.conf \
            bots.d/blacklist-ips.conf \
            bots.d/blacklist-user-agents.conf \
            bots.d/whitelist-domains.conf \
            bots.d/whitelist-ips.conf \
            conf.d/botblocker-nginx-settings.conf \
            conf.d/globalblacklist.conf
        do
            download_file \
                "$ngxblocker/$f" \
                "$nginx_dir/$f"

            sed -i "\$a\\" "$nginx_dir/$f"

            git -C "$nginx_dir" add "$f"
        done

        install -d "$nginx_dir/www"

        download_file \
            "$ngxblocker/robots.txt/robots.txt" \
            "$nginx_dir/www/robots.txt"

        git_commit_on_change "$nginx_dir" "feat: install NGINX Ultimate Bad Bot Blocker"

        myip=$(get_my_ip)

        if [ -z "$myip" ]; then
            log_error 'Could not detect the server IP.'
        else
            printf '%-23s %s;\n' "$myip" 0 >> "$nginx_dir/bots.d/whitelist-ips.conf"
            git -C "$nginx_dir" add bots.d/whitelist-ips.conf
            git_commit_on_change "$nginx_dir" "feat: whitelist server IP"
        fi
    fi
    #endregion }}}

    #region {{{
    log_h2 'Configuring SSL...'

    f=$nginx_dir/dhparam.pem
    [ -e "$f" ] || openssl dhparam -out "$f" 2048

    install -g http -m 2775 -d /var/lib/letsencrypt/.well-known

    f=/etc/letsencrypt/renewal-hooks/post/nginx-reload.sh
    [ -e "$f" ] || install -m 755 "rootfs$f" "$f"
    #endregion }}}

    #region {{{
    log_h2 'Starting NGINX service...'

    systemctl_enable_and_start nginx.service
    #endregion }}}
} #}}}

cmd__nginx_vhost () { #{{{
    local conf_available conf_enabled conf_file conf_source d domains nginx_dir restore site webmaster

    nginx_dir=/etc/nginx

    webmaster=$1

    domains=$2
    site=${2%%,*}

    conf_source=$3
    conf_file=$(basename "$conf_source")
    conf_available=$nginx_dir/sites-available/$conf_file
    conf_enabled=$nginx_dir/sites-enabled/$conf_file

    log_h1 "Configure Virtual Host for '$site'"

    #region {{{
    log_h2 'Creating SSL certificate...'

    if [ -e "/etc/letsencrypt/live/$site/fullchain.pem" ]; then
        log 'Certificate already exists'
    else
        restore=false
        if [ -e "$conf_enabled" ]; then
            mv "$conf_enabled" "$conf_enabled~"
            restore=true
        fi

        #region {{{
        cat <<EOF > "$conf_enabled"
server {
    listen 80;
    server_name .$site;
    include nginxconfig.io/letsencrypt.conf;
}
EOF
        #endregion }}}

        systemctl reload nginx.service

        certbot certonly --webroot \
            -d "$domains" \
            --email "$webmaster" \
            -w /var/lib/letsencrypt \
            -n --agree-tos --force-renewal

        if $restore; then
            mv "$conf_enabled~" "$conf_enabled"
        else
            rm "$conf_enabled"
        fi
    fi
    #endregion }}}

    #region {{{
    log_h2 'Creating configuration...'

    if [ -e "$conf_available" ]; then
        log "Configuration already exists."
    else
        install -m 644 "$conf_source" "$conf_available"

        for d in $(echo "$domains" | tr ',' '\n' | sed -E 's/([.-])/\\\1/g'); do
            printf '"%-49s" %s;\n' '~*(?:\b)'"$d"'(?:\b)' 0 >> "$nginx_dir/bots.d/whitelist-domains.conf"
        done

        git -C "$nginx_dir" add \
            "sites-available/$conf_file" \
            bots.d/whitelist-domains.conf

        git_commit_on_change "$nginx_dir" "feat: configure site $site"
    fi
    #endregion }}}

    #region {{{
    log_h2 'Enabling Virtual Host...'

    if [ -e "$conf_enabled" ]; then
        log 'Configuration is already enabled.'
    else
        ln -s \
            "../sites-available/$conf_file" \
            "$conf_enabled"
    fi

    systemctl reload nginx.service
    #endregion }}}

    #region {{{
    log_h2 'Starting Certbot Renew timer...'

    systemctl_enable_and_start certbot-renew.timer
    #endregion }}}
} #}}}

#endregion Commands }}}

cmd=${1:-}
[ $# -eq 0 ] || shift

case $cmd in
    help|-h|--help)
        #region {{{
        cat <<EOF
Usage: $0 ${C_BOLD}command${C_RESET} [${C_UNDER}options${C_RESET} ...]

Commands:
    ${C_BOLD}help${C_RESET}
        Shows this help message.

    ${C_BOLD}base_system${C_RESET}
        Installs general packages.

    ${C_BOLD}system_user${C_RESET} ${C_UNDER}user${C_RESET} [${C_UNDER}groups${C_RESET}]
        Creates a new system user with no login.
        The extra groups must be separated with comma.

    ${C_BOLD}postgresql${C_RESET}
        Installs PostgreSQL and creates a new database cluster.
        Local users can access a role with the same name without a password.

    ${C_BOLD}pg_database${C_RESET} ${C_UNDER}database${C_RESET}
        Creates a new database in the PostgreSQL cluster.

    ${C_BOLD}pg_extension${C_RESET} ${C_UNDER}database${C_RESET} ${C_UNDER}ext_dir${C_RESET} ${C_UNDER}ext_url${C_RESET}
        Installs a PostgreSQL extension and enables it in a database.
        The extension is downloaded from a Git URL.

    ${C_BOLD}pg_role_and_schema${C_RESET} ${C_UNDER}database${C_RESET} ${C_UNDER}role${C_RESET} [${C_UNDER}schema${C_RESET}]
        Creates a new role in the PostgreSQL cluster and a new schema in a database.
        When the role and schema names match, the connection through that role will default to that schema.
        The role will get a random password for remote access.
        The role has limited permissions on the schema, so migrations must be applied by administration.

    ${C_BOLD}nginx${C_RESET}
        Installs NGINX and Certbot for Let's Encrypt.
        The NGINX config directory will have a Git repository for managing changes.
        A custom config based on <${C_UNDER}nginxconfig.io${C_RESET}> will be installed.
        The NGINX Ultimate Bad Bot Blocker will be installed.

    ${C_BOLD}nginx_vhost${C_RESET} ${C_UNDER}webmaster${C_RESET} ${C_UNDER}domains${C_RESET} ${C_UNDER}config_file${C_RESET}
        Configures a Virtual Host in NGINX.
        A certificate will be issued with Let's Encrypt for the listed domains, which must be separated with comma.
        The domains will be whitelisted in the bot blocker.
        The actual config file must be provided and must use the domains listed to the command.
        You can use the example file ${C_UNDER}rootfs/etc/nginx/sites-available/domain-here.com.conf${C_RESET}.
EOF
        #endregion }}}
        ;;
    base_system| \
    system_user| \
    postgresql| \
    pg_database| \
    pg_extension| \
    pg_role_and_schema| \
    nginx| \
    nginx_vhost)
        assert_is_root_user
        "cmd__$cmd" "$@"
        ;;
    '')
        log_fatal 1 "Missing command"
        ;;
    *)
        log_fatal 1 "Unknown command '$cmd'"
        ;;
esac
