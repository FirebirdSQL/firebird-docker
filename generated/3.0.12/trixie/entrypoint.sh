#!/usr/bin/env bash

#
# Docker entrypoint for firebird-docker images.
#
# Based on works of Jacob Alberty and The PostgreSQL Development Group.
#

#
# About the [Tabs ahead] marker:
#   Some sections of this file use tabs for better readability.
#   When using bash here strings the - option suppresses leading tabs but not spaces.
#



# https://linuxcommand.org/lc3_man_pages/seth.html
#   -E  If set, the ERR trap is inherited by shell functions.
#   -e  Exit immediately if a command exits with a non-zero status.
#   -u  Treat unset variables as an error when substituting
#   -o  Set the variable corresponding to option-name:
#       pipefail     the return value of a pipeline is the status of
#                    the last command to exit with a non-zero status,
#                    or zero if no command exited with a non-zero status
set -Eeuo pipefail

# usage: read_from_file_or_env VAR [DEFAULT]
#    ie: read_from_file_or_env 'DB_PASSWORD' 'example'
# If $(VAR)_FILE var is set, sets VAR value from file contents. Otherwise, uses DEFAULT value if VAR is not set.
read_from_file_or_env() {
    local var="$1"
    local fileVar="${var}_FILE"
    if [ "${!var:-}" ] && [ "${!fileVar:-}" ]; then
        # [Tabs ahead]
        cat >&2 <<-EOL
			-----
			ERROR: Both $var and $fileVar are set.
			
			       Variables $var and $fileVar are mutually exclusive. Remove either one.
			-----
		EOL
        exit 1
    fi

    local def="${2:-}"
    local val="$def"
    if [ "${!var:-}" ]; then
        val="${!var}"
    elif [ "${!fileVar:-}" ]; then
        val="$(< "${!fileVar}")"
    fi

    export "$var"="$val"
    unset "$fileVar"
}

# usage: escape_sql_string STR
#    ie: escape_sql_string "it's_me"
# Escapes single quotes for safe SQL interpolation.
escape_sql_string() {
    printf '%s' "${1//\'/\'\'}"
}

# usage: quote_sql_identifier NAME
#    ie: quote_sql_identifier 'dba.backend'
# Quotes NAME as a SQL identifier when needed.
#   Regular identifiers are returned unchanged (Firebird treats them as case-insensitive).
#   Values already wrapped in double quotes are returned verbatim.
#   Anything else is returned as a delimited (double-quoted, case-sensitive) identifier.
quote_sql_identifier() {
    local value="$1"
    local regular_identifier='^[A-Za-z][A-Za-z0-9_$]*$'
    if [[ "$value" =~ $regular_identifier ]]; then
        printf '%s' "$value"
    elif [ "${#value}" -ge 2 ] && [ "${value:0:1}" = '"' ] && [ "${value: -1}" = '"' ]; then
        printf '%s' "$value"
    else
        printf '"%s"' "${value//\"/\"\"}"
    fi
}

# usage: unquote_sql_identifier NAME
#    ie: unquote_sql_identifier '"dba.backend"'
# Removes the double quotes of a delimited identifier. Other values are returned unchanged.
unquote_sql_identifier() {
    local value="$1"
    if [ "${#value}" -ge 2 ] && [ "${value:0:1}" = '"' ] && [ "${value: -1}" = '"' ]; then
        value="${value:1:-1}"
        value="${value//\"\"/\"}"
    fi
    printf '%s' "$value"
}

# usage: firebird_config_set KEY VALUE
#    ie: firebird_config_set 'WireCrypt' 'Enabled'
# Set configuration key KEY to VALUE in 'firebird.conf'
firebird_config_set() {
    # Uncomment line
    sed -i "s/^#${1}/${1}/g" /opt/firebird/firebird.conf

    # Set KEY to VALUE
    sed -i "s~^\(${1}\s*=\s*\).*$~\1${2}~" /opt/firebird/firebird.conf
}

# Indent multi-line string -- https://stackoverflow.com/a/29779745
indent() {
    sed 's/^/    /';
}

# Requires write access to Firebird runtime files when running as a non-root user.
#   Supported non-root users are 'firebird' and any UID with GID 0 (e.g. OpenShift restricted SCC).
requires_write_permissions() {
    if [ "$(id -u)" = '0' ]; then
        return
    fi

    local dir
    for dir in /opt/firebird "$FIREBIRD_DATA"; do
        if [ ! -w "$dir" ]; then
            # [Tabs ahead]
            cat >&2 <<-EOL
				-----
				ERROR: Running as UID $(id -u) / GID $(id -g), which cannot write to $dir.
				
				       Run the container as root, as user 'firebird' (UID 84), or as any UID with GID 0.
				       A bind mount or an existing volume must also be writable by that user.
				-----
			EOL
            exit 1
        fi
    done
}

# Set Firebird configuration parameters from environment variables.
set_config() {
    read_from_file_or_env 'FIREBIRD_USE_LEGACY_AUTH'
    if [ "$FIREBIRD_USE_LEGACY_AUTH" == 'true' ]; then
        echo 'Using Legacy_Auth.'

        # Firebird 4+: Uses 'Srp256' before 'Srp'.
        local srp256=''
        [ "$FIREBIRD_MAJOR" -ge "4" ] && srp256='Srp256, '

        # Adds Legacy_Auth and Legacy_UserManager as first options.
        firebird_config_set AuthServer "Legacy_Auth, ${srp256}Srp"
        firebird_config_set AuthClient "Legacy_Auth, ${srp256}Srp"
        firebird_config_set UserManager 'Legacy_UserManager, Srp'

        # Default setting is 'Required'. Reduces it to 'Enabled'.
        firebird_config_set WireCrypt 'Enabled'
    fi

    # FIREBIRD_CONF_* variables: set key in 'firebird.conf'
    local v
    for v in $(compgen -A variable | grep 'FIREBIRD_CONF_'); do
        local key=${v/FIREBIRD_CONF_/}
        firebird_config_set "$key" "${!v}"
    done

    # Output changed settings
    local changed_settings
    changed_settings=$(grep -o '^[^#]*' /opt/firebird/firebird.conf) || true
    if [ -n "$changed_settings" ]; then
        echo "Using settings:"
        echo "$changed_settings" | indent
    fi
}

# usage: generate_password
# Prints a random 20-character alphanumeric password.
generate_password() {
    local password
    password=$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')
    printf '%s' "${password:0:20}"
}

# usage: change_sysdba_password PASSWORD
# Sets SYSDBA password in the security database (also for Legacy_UserManager if FIREBIRD_USE_LEGACY_AUTH is 'true').
change_sysdba_password() {
    local escaped_password
    escaped_password=$(escape_sql_string "$1")

    # [Tabs ahead]
    /opt/firebird/bin/isql -b -user SYSDBA security.db <<-EOL
			CREATE OR ALTER USER SYSDBA
			    PASSWORD '${escaped_password}'
			    USING PLUGIN Srp;
			EXIT;
		EOL

    if [ "$FIREBIRD_USE_LEGACY_AUTH" == 'true' ]; then
        # [Tabs ahead]
        /opt/firebird/bin/isql -b -user SYSDBA security.db <<-EOL
				CREATE OR ALTER USER SYSDBA
				    PASSWORD '${escaped_password}'
				    USING PLUGIN Legacy_UserManager;
				EXIT;
			EOL
    fi
}

# Prints the SQL command that makes the user tables (PLG$SRP and PLG$USERS) visible without a schema name.
#   Firebird 6+ keeps them in the schemas PLG$SRP and PLG$LEGACY_SEC. Older versions have no schemas: prints nothing.
user_tables_search_path() {
    if [ "$FIREBIRD_MAJOR" -ge "6" ]; then
        printf '%s' 'SET SEARCH_PATH TO PLG$SRP, PLG$LEGACY_SEC, SYSTEM;'
    fi
}

# usage: count_sysdba_credentials TABLE
#    ie: count_sysdba_credentials 'PLG$SRP'
# Prints how many SYSDBA records exist in TABLE of the security database: 'PLG$SRP' (Srp) or 'PLG$USERS' (Legacy_Auth).
#   A missing table counts as zero. Any other failure stops the container: an unknown state must never be handled as
#   "SYSDBA already has a password".
count_sysdba_credentials() {
    local output search_path
    search_path=$(user_tables_search_path)
    # [Tabs ahead]
    output=$(/opt/firebird/bin/isql -b -q -user SYSDBA security.db <<-EOL
			$search_path
			SET HEADING OFF;
			SET TERM ^;
			EXECUTE BLOCK RETURNS (N INTEGER) AS
			BEGIN
			    N = 0;
			    IF (EXISTS(SELECT 1 FROM RDB\$RELATIONS WHERE RDB\$RELATION_NAME = '$1')) THEN
			        EXECUTE STATEMENT 'SELECT COUNT(*) FROM $1 WHERE PLG\$USER_NAME = ''SYSDBA''' INTO N;
			    SUSPEND;
			END^
		EOL
    ) || output=''

    if [[ ! "$output" =~ ^[[:space:]]*([0-9]+)[[:space:]]*$ ]]; then
        echo 'ERROR: Cannot read SYSDBA credentials from the security database.' >&2
        exit 1
    fi
    printf '%s' "${BASH_REMATCH[1]}"
}

# Removes the Legacy_Auth password of SYSDBA from the security database, if there is one.
remove_sysdba_legacy_password() {
    local legacy_credentials search_path
    search_path=$(user_tables_search_path)
    legacy_credentials=$(count_sysdba_credentials 'PLG$USERS')
    if [ "$legacy_credentials" -gt 0 ]; then
        echo "Removing SYSDBA password for Legacy_Auth: FIREBIRD_USE_LEGACY_AUTH is not 'true'."
        # [Tabs ahead]
        /opt/firebird/bin/isql -b -q -user SYSDBA security.db <<-EOL
				$search_path
				DELETE FROM PLG\$USERS WHERE PLG\$USER_NAME = 'SYSDBA';
				COMMIT;
			EOL
    fi
}

# usage: write_sysdba_password_file PASSWORD
# Stores PASSWORD in /opt/firebird/SYSDBA.password, using the same format of Firebird installer.
write_sysdba_password_file() {
    # The file is read-only (0440): removes and recreates it.
    rm -f /opt/firebird/SYSDBA.password
    # [Tabs ahead]
    (umask 0337; cat > /opt/firebird/SYSDBA.password <<-EOL
			#
			# Firebird generated password for user SYSDBA is:
			#
			ISC_USER=sysdba
			ISC_PASSWORD=$1
			#
			# Also set legacy variable though it can't be exported directly
			#
			ISC_PASSWD=$1
			#
			# generated on ${HOSTNAME} at time $(date)
			#
			# Your password can be changed to a more suitable one using
			# SQL operator ALTER USER.
			#
		EOL
    )
}

# Requires FIREBIRD_RANDOM_ROOT_PASSWORD to be 'true' (default) or 'false'.
#   Runs before any other initialization step, so an invalid configuration fails without changing anything.
requires_valid_random_root_password() {
    read_from_file_or_env 'FIREBIRD_RANDOM_ROOT_PASSWORD' 'true'
    case "$FIREBIRD_RANDOM_ROOT_PASSWORD" in
        true|false) ;;
        *)
            # [Tabs ahead]
            cat >&2 <<-EOL
				-----
				ERROR: Invalid value for FIREBIRD_RANDOM_ROOT_PASSWORD: '$FIREBIRD_RANDOM_ROOT_PASSWORD'.
				
				       Use 'true' (default) or 'false'.
				-----
			EOL
            exit 1
            ;;
    esac
}

# Sets SYSDBA password. The image has no SYSDBA password: see DECISIONS.md D-021.
#   If FIREBIRD_ROOT_PASSWORD variable is set, uses it and removes /opt/firebird/SYSDBA.password.
#   Otherwise, if SYSDBA has no password yet, generates a random one and stores it in /opt/firebird/SYSDBA.password
#     (unless FIREBIRD_RANDOM_ROOT_PASSWORD is 'false').
#   An existing password (set by a previous start, or stored in a persisted security database) is left untouched.
set_sysdba() {
    read_from_file_or_env 'FIREBIRD_ROOT_PASSWORD'
    if [ -n "$FIREBIRD_ROOT_PASSWORD" ]; then
        echo 'Changing SYSDBA password.'
        change_sysdba_password "$FIREBIRD_ROOT_PASSWORD"

        # Security databases persisted from older images still have the default Legacy_Auth password of SYSDBA.
        if [ "$FIREBIRD_USE_LEGACY_AUTH" != 'true' ]; then
            remove_sysdba_legacy_password
        fi

        rm -rf /opt/firebird/SYSDBA.password
        return
    fi

    # Separate assignments: a failure inside $(...) must stop the container.
    local srp_credentials legacy_credentials
    srp_credentials=$(count_sysdba_credentials 'PLG$SRP')
    legacy_credentials=$(count_sysdba_credentials 'PLG$USERS')
    if [ "$((srp_credentials + legacy_credentials))" -gt 0 ]; then
        echo 'Keeping the existing SYSDBA password.'
        return
    fi

    if [ "$FIREBIRD_RANDOM_ROOT_PASSWORD" == 'false' ]; then
        echo 'SYSDBA has no password: it can only connect from inside the container.'
        return
    fi

    echo 'Generating random SYSDBA password.'
    local password
    password=$(generate_password)
    if [ "${#password}" -ne 20 ]; then
        echo 'ERROR: Cannot generate a random SYSDBA password.' >&2
        exit 1
    fi

    # Writes the file first: if the container is killed between these two steps, SYSDBA still has no password and the
    #   next start generates another one.
    write_sysdba_password_file "$password"
    change_sysdba_password "$password"

    # The password is not printed: container logs are often readable by more people than the container itself.
    echo 'SYSDBA password stored in /opt/firebird/SYSDBA.password.'
}

# Requires FIREBIRD_PASSWORD if FIREBIRD_USER is set.
#   Runs before any other initialization step, so an invalid configuration fails without changing anything.
requires_user_password() {
    read_from_file_or_env 'FIREBIRD_USER'
    read_from_file_or_env 'FIREBIRD_PASSWORD'

    if [ -n "$FIREBIRD_USER" ] && [ -z "$FIREBIRD_PASSWORD" ]; then
        # [Tabs ahead]
        cat >&2 <<-EOL
			-----
			ERROR: FIREBIRD_PASSWORD variable is not set.
			
			       When using FIREBIRD_USER you must also set FIREBIRD_PASSWORD variable.
			-----
		EOL
        exit 1
    fi
}

# Create Firebird user.
create_user() {
    if [ -n "$FIREBIRD_USER" ]; then
        echo "Creating user '$FIREBIRD_USER'..."

        local quoted_user
        quoted_user=$(quote_sql_identifier "$FIREBIRD_USER")
        local escaped_password
        escaped_password=$(escape_sql_string "$FIREBIRD_PASSWORD")

        # [Tabs ahead]
        /opt/firebird/bin/isql -b -user SYSDBA security.db <<-EOL
			CREATE OR ALTER USER ${quoted_user}
			    PASSWORD '${escaped_password}'
			    GRANT ADMIN ROLE;
			EXIT;
		EOL
    fi
}

# Run isql
process_sql() {
	local isql_command=( /opt/firebird/bin/isql -b )

    if [ -n "$FIREBIRD_USER" ]; then
        # Pass the effective (unquoted) username: this local (embedded) connection skips
        #   authentication, and the server then normalizes the name exactly like it
        #   normalized the database owner name, so DDL permissions work in init scripts.
        isql_command+=( -u "$(unquote_sql_identifier "$(quote_sql_identifier "$FIREBIRD_USER")")" -p "$FIREBIRD_PASSWORD" )
    else
        # Local connections otherwise take the OS user name, which is SYSDBA only for root.
        isql_command+=( -u SYSDBA )
	fi

	if [ -n "$FIREBIRD_DATABASE" ]; then
		isql_command+=( "$FIREBIRD_DATABASE" )
	fi

    "${isql_command[@]}" "$@"
}

# Execute database initialization scripts
init_db() {
    # Guard against empty glob (no files match)
    if ! compgen -G "$1" > /dev/null 2>&1; then
        return
    fi

    local f
    for f; do
        case "$f" in
            *.sh)
                if [ -x "$f" ]; then
                    # Script is executable. Run it.
                    printf '  running %s\n' "$f"
                    "$f"
                else
                    # Script is not executable. Source it.
                    printf '  sourcing %s\n' "$f"
                    . "$f"
                fi
                ;;
            *.sql)     printf '  running %s\n' "$f"; cat "$f" | process_sql; printf '\n' ;;
            *.sql.gz)  printf '  running %s\n' "$f"; gunzip -c "$f" | process_sql; printf '\n' ;;
            *.sql.xz)  printf '  running %s\n' "$f"; xzcat "$f" | process_sql; printf '\n' ;;
            *.sql.zst) printf '  running %s\n' "$f"; zstd -dc "$f" | process_sql; printf '\n' ;;
            *)         printf '  ignoring %s\n' "$f" ;;
        esac
        printf '\n'
    done
}

# Create user database.
create_db() {
    read_from_file_or_env 'FIREBIRD_DATABASE'
    if [ -n "$FIREBIRD_DATABASE" ]; then
        # Expand FIREBIRD_DATABASE to full path
        cd "$FIREBIRD_DATA"
        export FIREBIRD_DATABASE=$(realpath --canonicalize-missing "$FIREBIRD_DATABASE")

        # Store it for other sessions of this instance (append, do not overwrite)
        echo "export FIREBIRD_DATABASE='$FIREBIRD_DATABASE'" >> /opt/firebird/.firebird_env

        # Create database only if not exists.
        if [ ! -f "$FIREBIRD_DATABASE" ]; then
            echo "Creating database '$FIREBIRD_DATABASE'..."

            read_from_file_or_env 'FIREBIRD_DATABASE_PAGE_SIZE'
            read_from_file_or_env 'FIREBIRD_DATABASE_DEFAULT_CHARSET'

            local escaped_database
            escaped_database=$(escape_sql_string "$FIREBIRD_DATABASE")

            local user_and_password=''
            if [ -n "$FIREBIRD_USER" ]; then
                # The USER clause value is used as the database owner name and is not
                #   parsed as an identifier. Pass the effective (unquoted) username.
                local owner_name
                owner_name=$(unquote_sql_identifier "$(quote_sql_identifier "$FIREBIRD_USER")")
                local escaped_user
                escaped_user=$(escape_sql_string "$owner_name")
                local escaped_password
                escaped_password=$(escape_sql_string "$FIREBIRD_PASSWORD")
                user_and_password=" USER '${escaped_user}' PASSWORD '${escaped_password}'"
            fi

            local page_size=''
            [ -n "$FIREBIRD_DATABASE_PAGE_SIZE" ] && page_size="PAGE_SIZE $FIREBIRD_DATABASE_PAGE_SIZE"

            local default_charset=''
            [ -n "$FIREBIRD_DATABASE_DEFAULT_CHARSET" ] && default_charset="DEFAULT CHARACTER SET $FIREBIRD_DATABASE_DEFAULT_CHARSET"

            # [Tabs ahead]
            /opt/firebird/bin/isql -b -q -user SYSDBA <<-EOL
			CREATE DATABASE '${escaped_database}'
			    $user_and_password
			    $page_size
			    $default_charset;
			EXIT;
			EOL

            init_db /docker-entrypoint-initdb.d/*
        fi
    fi
}

sigint_handler() {
    echo "Stopping Firebird... [SIGINT received]"
}

sigterm_handler() {
    echo "Stopping Firebird... [SIGTERM received]"
}

run_daemon_and_wait() {
    # Traps SIGINT (handles Ctrl-C in interactive mode)
    trap sigint_handler SIGINT

    # Traps SIGTERM (polite shutdown)
    trap sigterm_handler SIGTERM

    # Firebird version
    echo -n 'Starting '
    /opt/firebird/bin/firebird -z

    # Run fbguard and wait
    /opt/firebird/bin/fbguard &
    wait $!
}



#
# main()
#
if [ "$1" = 'firebird' ]; then
    requires_user_password
    requires_valid_random_root_password
    requires_write_permissions
    set_config
    set_sysdba

    create_user
    create_db

    run_daemon_and_wait
else
    exec "$@"
fi
