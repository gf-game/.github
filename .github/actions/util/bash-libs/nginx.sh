# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_nginx_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_nginx_lib_dir}/path.sh"
unset _nginx_lib_dir

# Usage: server_domain=$(get_server_domain_from_conf <conf-file>)
# Prints the domain the nginx server block config <conf-file> serves: the one name its 'server_name'
# directives give. Reads it with sudo, as the runner user may not be able to see into the conf root.
# Only reads a directive that starts a line and ends on that same line.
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

# Usage: issue_ssl_certificate <domain> CERT_VAR_NAME KEY_VAR_NAME
# Issue a certificate for <domain> with certbot's nginx plugin, in a lineage named <domain> so undeploy can
# delete it (delete_ssl_certificate), keeping an existing one that isn't due for renewal. Sets $CERT_VAR_NAME
# and $KEY_VAR_NAME to the paths of its certificate chain and private key. Renewals reload nginx to serve the
# renewed certificate.
# To answer the http-01 challenge, certbot temporarily edits the nginx configs, then tests and reloads nginx,
# so the caller must hold the host lock 'nginx-conf' (acquire_host_lock).
# Fails if <domain> isn't a valid DNS name, a variable name isn't valid or starts with '_issue_ssl_', certbot
# fails, or either path isn't a safe absolute path: they land in nginx configs, so must hold no whitespace,
# ';' or quote to inject directives.
issue_ssl_certificate() {
    # Every local is prefixed '_issue_ssl_', so the caller's variables, assigned by name below, can't be
    # shadowed by one
    local _issue_ssl_domain="$1"
    local _issue_ssl_cert_var="$2"
    local _issue_ssl_key_var="$3"

    validate_domain_name _issue_ssl_domain || return 1

    local _issue_ssl_name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    local _issue_ssl_var
    for _issue_ssl_var in "${_issue_ssl_cert_var}" "${_issue_ssl_key_var}"; do
        if [[ ! "${_issue_ssl_var}" =~ $_issue_ssl_name_pattern || "${_issue_ssl_var}" == _issue_ssl_* ]]; then
            echo "::error::issue_ssl_certificate: '${_issue_ssl_var}' is not a valid variable name, or starts with '_issue_ssl_'" >&2
            return 1
        fi
    done

    # --keep: keep an existing certificate that isn't due for renewal, rather than issue a new one.
    # --cert-name: name the lineage after the domain, so it can be looked up below and deleted by undeploy.
    # --deploy-hook: saved for renewals too, so nginx reloads to serve each renewed certificate.
    # --non-interactive: fail rather than wait on a prompt.
    sudo certbot certonly \
        --non-interactive \
        --keep \
        --nginx \
        --cert-name "${_issue_ssl_domain}" \
        -d "${_issue_ssl_domain}" \
        --deploy-hook "systemctl reload nginx" || return 1

    # Ask certbot for the certificate and key paths, parsed from its 'Certificate Path:' and
    # 'Private Key Path:' lines (2>&1: older versions print them to stderr).
    local _issue_ssl_info
    if ! _issue_ssl_info="$(sudo certbot certificates --non-interactive --cert-name "${_issue_ssl_domain}" 2>&1)"; then
        echo "::error::issue_ssl_certificate: certbot failed to list the certificate of ${_issue_ssl_domain}:" >&2
        echo "${_issue_ssl_info}" >&2
        return 1
    fi
    local _issue_ssl_cert _issue_ssl_key
    _issue_ssl_cert="$(sed -n '/^[[:space:]]*Certificate Path:/{s/^[^:]*:[[:space:]]*//;s/[[:space:]]*$//;p;q}' <<< "${_issue_ssl_info}")"
    _issue_ssl_key="$(sed -n '/^[[:space:]]*Private Key Path:/{s/^[^:]*:[[:space:]]*//;s/[[:space:]]*$//;p;q}' <<< "${_issue_ssl_info}")"
    if [ -z "${_issue_ssl_cert}" ] || [ -z "${_issue_ssl_key}" ]; then
        echo "::error::issue_ssl_certificate: certbot didn't list the certificate and private key paths of ${_issue_ssl_domain}:" >&2
        echo "${_issue_ssl_info}" >&2
        return 1
    fi

    _issue_ssl_cert="$(validate_abs_path _issue_ssl_cert)" || return 1
    _issue_ssl_key="$(validate_abs_path _issue_ssl_key)" || return 1

    printf -v "${_issue_ssl_cert_var}" '%s' "${_issue_ssl_cert}"
    printf -v "${_issue_ssl_key_var}" '%s' "${_issue_ssl_key}"
}

# Usage: configure_reverse_proxy_server <conf-file> <nginx-conf> <server-domain> <deployment-domain-prefix>
# Write <nginx-conf>, a server block serving <server-domain>, to <conf-file>, then test the host's nginx
# configs and reload nginx. If nginx rejects the configs, restore the previous <conf-file>, or remove it if
# there was none, and fail: a rejected config left in place would fail every later 'nginx -t' and reload on
# this host.
# If the previous <conf-file> served another domain starting with <deployment-domain-prefix>, delete that
# domain's now-unused certificate, which undeploy can't find; a failure there only warns.
# The caller must hold the host lock 'nginx-conf' (acquire_host_lock): 'nginx -t' tests every config on the
# host, so a concurrent job's half-written or broken config would fail it and make this roll back a good
# config, and delete_ssl_certificate requires it.
# Fails if <conf-file> isn't a safe absolute path, <server-domain> isn't a valid DNS name,
# <deployment-domain-prefix> is empty, or the config can't be written, tested or reloaded.
#
# The body is a subshell, so its EXIT trap removes the backup on every path out without replacing the
# caller's own EXIT trap. The caller's host lock is an inherited descriptor, so it stays held.
configure_reverse_proxy_server() (
    local conf_file="$1"
    local nginx_conf="$2"
    local server_domain="$3"
    local deployment_domain_prefix="$4"

    conf_file=$(validate_abs_path conf_file) || exit 1
    validate_domain_name server_domain || exit 1
    if [ -z "${deployment_domain_prefix}" ]; then
        echo "::error::configure_reverse_proxy_server: the deployment domain prefix is empty" >&2
        exit 1
    fi

    # Back up the existing config, if any, so it can be restored if nginx rejects the new one. The backup
    # lives outside the conf root, so nginx never loads it.
    local backup=''
    if sudo test -e "${conf_file}"; then
        backup="$(mktemp -p "${RUNNER_TEMP:-/tmp}")" || exit 1
        trap 'rm -f -- "${backup}"' EXIT
        sudo cp -- "${conf_file}" "${backup}" || exit 1
    fi

    printf '%s\n' "${nginx_conf}" | sudo tee "${conf_file}" > /dev/null || exit 1

    if ! sudo nginx -t; then
        if [ -n "${backup}" ]; then
            echo "::error::nginx rejected the config; restoring the previous ${conf_file}" >&2
            # cp into the existing file keeps its owner and mode
            sudo cp -- "${backup}" "${conf_file}"
        else
            echo "::error::nginx rejected the config; removing ${conf_file}" >&2
            sudo rm -f -- "${conf_file}"
        fi
        # Running nginx never loaded the rejected config, so it needs no reload
        exit 1
    fi

    sudo nginx -s reload || exit 1

    # Running nginx no longer serves the previous domain after the reload above, as delete_ssl_certificate
    # requires. Only a domain starting with this deployment's prefix is deleted.
    if [ -n "${backup}" ]; then
        local previous_domain
        if ! previous_domain="$(get_server_domain_from_conf "${backup}" 2> /dev/null)"; then
            echo "::warning::Couldn't read the domain the previous ${conf_file} served, so its SSL certificate, if no longer used, wasn't deleted"
        elif [ "${previous_domain}" != "${server_domain}" ] \
            && [[ "${previous_domain}" == "${deployment_domain_prefix}"* ]]; then
            echo "Cleaning up the SSL certificate of the previous domain ${previous_domain}"
            if ! delete_ssl_certificate "${previous_domain}"; then
                echo "::warning::Failed to delete the SSL certificate of the previous domain ${previous_domain}; delete it with 'sudo certbot delete --cert-name ${previous_domain}'"
            fi
        fi
    fi
)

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

    # sudo: the runner user may not be able to see into the conf root, and a plain test would then
    # miss the file and leave its route live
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

# Usage: if has_ssl_certificate <domain>; then ...
# Succeeds if the host has a certbot certificate lineage named <domain>.
# Fails if it has none, or <domain> isn't a valid DNS name.
has_ssl_certificate() {
    local domain="$1"
    validate_domain_name domain || return 1

    # certbot keeps one renewal config per lineage, named after it
    sudo test -e "/etc/letsencrypt/renewal/${domain}.conf"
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

    if ! has_ssl_certificate "${domain}"; then
        echo "No SSL certificate of ${domain} to delete"
        return 0
    fi

    echo "Deleting the SSL certificate of ${domain}"
    sudo certbot delete --non-interactive --cert-name "${domain}" || return 1
}
