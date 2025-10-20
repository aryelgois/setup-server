# Setup Server

Common commands to setup a server.

## Usage

```sh
database=appname
domains=appname.com,www.appname.com
system_user=appname_prod
vhost_conf=/absolute/path/to/my/appname.com.conf
webmaster=email_for_letsencrypt@example.com

git clone https://github.com/aryelgois/setup-server.git /tmp/setup-server

(
    cd /tmp/setup-server

    ./setup.sh help

    sudo ./setup.sh base_system

    sudo ./setup.sh system_user "$system_user"

    sudo ./setup.sh postgresql

    sudo ./setup.sh pg_database "$database"

    # example
    sudo ./setup.sh pg_extension \
        "$database" \
        /tmp/pg_rational \
        https://github.com/begriffs/pg_rational.git

    sudo ./setup.sh pg_role_and_schema "$database" "$system_user"

    sudo ./setup.sh nginx

    sudo ./setup.sh nginx_vhost "$webmaster" "$domains" "$vhost_conf"
)
```
