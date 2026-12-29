# Usage: path=$(validate_abs_path VAR_NAME)
# Fails unless $VAR_NAME is a safe absolute path; prints it with any trailing slash removed.
validate_abs_path() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_abs_path: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local abs_path="${!var_name:-}"

    if [ -z "${abs_path}" ]; then
        echo "::error::${var_name} is not set" >&2
        return 1
    fi

    local pattern='^/[A-Za-z0-9._/-]*$'
    if [[ ! "${abs_path}" =~ $pattern ]]; then
        echo "::error::absolute path (${var_name}='${abs_path}')"\
             "doesn't match the pattern ${pattern}"\
             >&2
        return 1
    fi

    if [[ "${abs_path}" =~ (^|/)\.\.?(/|$) ]]; then
        echo "::error::absolute path (${var_name}='${abs_path}')"\
             "contains a '.' or '..' segment"\
             >&2
        return 1
    fi

    if [[ "${abs_path}" == *//* ]]; then
        echo "::error::absolute path (${var_name}='${abs_path}')"\
             "contains '//'"\
             >&2
        return 1
    fi

    # Strip a trailing slash (but keep "/" as-is)
    if [ "${abs_path}" != "/" ]; then
        abs_path="${abs_path%/}"
    fi

    printf '%s' "${abs_path}"
}

# Usage: validate_domain_name VAR_NAME
# Validate $VAR_NAME is a DNS name: dot-separated labels of letters, digits and '-', each 1-63 chars
# and not starting/ending with '-', at most 253 chars in all, with no trailing dot.
validate_domain_name() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_domain_name: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local domain="${!var_name:-}"

    local label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    local pattern='^'"${label}"'(\.'"${label}"')*$'
    if [[ ! "${domain}" =~ $pattern ]]; then
        echo "::error::validate_domain_name: ${var_name}='${domain}' doesn't match the pattern ${pattern}" >&2
        return 1
    fi

    if (( ${#domain} > 253 )); then
        echo "::error::validate_domain_name: ${var_name}='${domain}' is longer than 253 characters" >&2
        return 1
    fi
}

# Usage: url=$(validate_http_url VAR_NAME)
# Fails unless $VAR_NAME is a valid http(s) url; prints it with any trailing slash removed.
validate_http_url() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_http_url: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local url="${!var_name:-}"

    if [ -z "${url}" ]; then
        echo "::error::${var_name} is not set" >&2
        return 1
    fi

    # scheme://host[:port][/path][?query][#fragment]
    # - host is a DNS name (or IPv4) whose labels are non-empty and don't start/end with '-'
    # - userinfo ('user:pass@') isn't allowed before the host
    # - path/query/fragment are limited to RFC 3986 characters (minus the single quote)
    local label='[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
    local pattern='^https?://'"${label}"'(\.'"${label}"')*(:[0-9]{1,5})?([/?#][A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$'
    if [[ ! "${url}" =~ $pattern ]]; then
        echo "::error::http(s) url (${var_name}='${url}')"\
             "doesn't match the pattern ${pattern}"\
             >&2
        return 1
    fi

    # Pull the port (if any) out of the authority, i.e. what sits between '://' and the first '/', '?' or '#'
    local authority="${url#*://}"
    authority="${authority%%[/?#]*}"
    if [[ "${authority}" == *:* ]]; then
        local port="${authority##*:}"
        if (( 10#${port} < 1 || 10#${port} > 65535 )); then
            echo "::error::http(s) url (${var_name}='${url}')"\
                 "has an out-of-range port ${port}"\
                 >&2
            return 1
        fi
    fi

    # Every '%' must start a percent-encoded octet
    local bad_percent_pattern='%([^0-9A-Fa-f]|.[^0-9A-Fa-f]|.?$)'
    if [[ "${url}" =~ $bad_percent_pattern ]]; then
        echo "::error::http(s) url (${var_name}='${url}')"\
             "contains a malformed percent-encoding"\
             >&2
        return 1
    fi

    # Strip a trailing slash
    url="${url%/}"

    printf '%s' "${url}"
}

# Usage: host=$(get_url_host VAR_NAME)
# Prints the lowercased host of the http(s) url (or url template) in $VAR_NAME, i.e. what sits between
# '://' and the first '/', '?' or '#', without any port. Leading/trailing whitespace is ignored.
# Only the scheme is checked, so a template holding placeholders such as '<bundle-registry-sn>' is accepted.
# Fails unless the url starts with http:// or https:// (case-insensitive) and has a non-empty host.
get_url_host() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::get_url_host: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local url="${!var_name:-}"
    # Trim leading, then trailing whitespace.
    url="${url#"${url%%[![:space:]]*}"}"
    url="${url%"${url##*[![:space:]]}"}"

    local scheme_pattern='^[Hh][Tt][Tt][Pp][Ss]?://'
    if [[ ! "${url}" =~ $scheme_pattern ]]; then
        echo "::error::get_url_host: ${var_name}='${url}' is not an http(s) url" >&2
        return 1
    fi

    local host="${url#*://}"
    host="${host%%[/?#]*}"
    host="${host%:*}"
    if [ -z "${host}" ]; then
        echo "::error::get_url_host: ${var_name}='${url}' has no host" >&2
        return 1
    fi

    printf '%s' "${host,,}"
}

# Usage: segment=$(get_url_first_path_segment VAR_NAME)
# Prints the first segment of the path of the http(s) url (or url template) in $VAR_NAME, i.e. what sits
# between the first '/' after the host and the next '/', '?' or '#' (e.g. 'b' for https://a.com/b/c).
# Leading/trailing whitespace is ignored. Only the scheme is checked, as in get_url_host.
# Fails unless the url starts with http:// or https:// (case-insensitive) and its path has a non-empty first segment.
get_url_first_path_segment() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::get_url_first_path_segment: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local url="${!var_name:-}"
    # Trim leading, then trailing whitespace.
    url="${url#"${url%%[![:space:]]*}"}"
    url="${url%"${url##*[![:space:]]}"}"

    local scheme_pattern='^[Hh][Tt][Tt][Pp][Ss]?://'
    if [[ ! "${url}" =~ $scheme_pattern ]]; then
        echo "::error::get_url_first_path_segment: ${var_name}='${url}' is not an http(s) url" >&2
        return 1
    fi

    # Drop the scheme and the authority; a '?' or '#' before the first '/' means there's no path
    local rest="${url#*://}"
    local authority="${rest%%[/?#]*}"
    rest="${rest#"${authority}"}"
    local segment=""
    if [[ "${rest}" == /* ]]; then
        segment="${rest#/}"
        segment="${segment%%[/?#]*}"
    fi
    if [ -z "${segment}" ]; then
        echo "::error::get_url_first_path_segment: ${var_name}='${url}' has no path segment" >&2
        return 1
    fi

    printf '%s' "${segment}"
}
