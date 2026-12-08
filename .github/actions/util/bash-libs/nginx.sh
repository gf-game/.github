# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_nginx_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_nginx_lib_dir}/path.sh"
unset _nginx_lib_dir

# Usage: server_domain=$(get_server_domain_from_conf <conf-file>)
# Prints the domain the nginx server block config <conf-file> serves: the one name its 'server_name'
# directives give. Reads it with sudo, as the runner user may not be able to see into the conf root.
# Only reads a directive written on one line, as util/deploy-nginx-reverse-proxy's templates write it.
# Fails if <conf-file> isn't a safe absolute path or can't be read, its 'server_name' directives don't give
# exactly one name, or that name isn't a valid DNS name.
get_server_domain_from_conf() {
    local conf_file="$1"
    conf_file=$(validate_abs_path conf_file) || return 1

    local conf
    if ! conf="$(sudo cat -- "${conf_file}")"; then
        echo "::error::get_server_domain_from_conf: can't read ${conf_file}" >&2
        return 1
    fi

    # The distinct names of every 'server_name' directive, one per line, so a config splitting http and https
    # into two server blocks of the same name still gives one domain
    local server_names
    server_names="$(sed -n 's/^[[:space:]]*server_name[[:space:]]\{1,\}\([^;]*\);.*/\1/p' <<< "${conf}" \
        | tr -s '[:space:]' '\n' | sed '/^$/d' | sort -u)"

    if [ -z "${server_names}" ]; then
        echo "::error::get_server_domain_from_conf: ${conf_file} has no one-line 'server_name' directive" >&2
        return 1
    fi
    if [[ "${server_names}" == *$'\n'* ]]; then
        echo "::error::get_server_domain_from_conf: ${conf_file} serves more than one name: ${server_names//$'\n'/ }" >&2
        return 1
    fi

    local server_domain="${server_names}"
    validate_domain_name server_domain || return 1

    printf '%s' "${server_domain}"
}

# Usage: remove_reverse_proxy_server <conf-file>
# Remove the nginx server block config <conf-file>, if it exists, then test the host's nginx configs and
# reload nginx. Tests and reloads even when there is nothing to remove: an earlier run may have removed the
# file and then failed 'nginx -t' before reloading, leaving running nginx still serving its route.
# The caller must hold the host lock 'nginx-conf' (acquire_host_lock), so a concurrent deploy's half-written
# or broken config can't fail the test.
# Fails if <conf-file> isn't a safe absolute path, or 'nginx -t' or the reload fails.
remove_reverse_proxy_server() {
    local conf_file="$1"
    conf_file=$(validate_abs_path conf_file) || return 1

    # sudo, as in util/deploy-nginx-reverse-proxy: the runner user may not be able to see into the
    # conf root, and a plain test would then miss the file and leave its route live
    local removed
    if sudo test -e "${conf_file}"; then
        echo "Removing ${conf_file}"
        sudo rm -f -- "${conf_file}" || return 1
        removed=true
    else
        echo "Nothing deployed at ${conf_file}"
        removed=false
    fi

    # Removing a server block can't break the config itself, so a failure here means another config on
    # the host is broken
    if ! sudo nginx -t; then
        if [ "${removed}" = true ]; then
            echo "::error::Removed ${conf_file}, but 'nginx -t' failed on the host's other configs, so nginx wasn't reloaded and still serves it. Fix the host's nginx config, then re-run to reload." >&2
        else
            echo "::error::'nginx -t' failed on the host's configs, so nginx couldn't be reloaded; if an earlier run removed ${conf_file}, nginx may still serve it. Fix the host's nginx config, then re-run to reload." >&2
        fi
        return 1
    fi

    sudo nginx -s reload || return 1
}

# Usage: delete_ssl_certificate <domain>
# Delete the certbot certificate lineage named <domain>, with its renewal config, so certbot's renewal
# timer stops renewing it. Does nothing if there is no such lineage.
# Call it only once running nginx no longer serves a server block using the certificate. The caller must
# hold the host lock 'nginx-conf' (acquire_host_lock), so a concurrent deploy can't put the certificate back
# into use between that reload and the deletion.
# Fails if <domain> isn't a valid DNS name, or certbot fails to delete the lineage.
delete_ssl_certificate() {
    local domain="$1"
    validate_domain_name domain || return 1

    # certbot keeps one renewal config per lineage, named after it
    if ! sudo test -e "/etc/letsencrypt/renewal/${domain}.conf"; then
        echo "No SSL certificate of ${domain} to delete"
        return 0
    fi

    echo "Deleting the SSL certificate of ${domain}"
    sudo certbot delete --non-interactive --cert-name "${domain}" || return 1
}
