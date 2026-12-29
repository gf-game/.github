# Usage: slug=$(slugify VAR_NAME)
# Prints $VAR_NAME, with leading/trailing whitespace trimmed, lowercased, with each run of characters
# outside [a-z0-9] replaced by '-' and leading/trailing '-' trimmed. If that changed the trimmed value,
# '-<hash>' is appended, where <hash> is 6 base36 chars derived from the trimmed value's md5 digest,
# so different inputs don't produce the same slug. Values that differ only in leading/trailing
# whitespace give the same slug. Fails if the value is empty or whitespace-only, or the slugified part is empty.
slugify() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::slugify: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    # Trim leading/trailing whitespace, so it doesn't change the hash suffix below.
    local _slugify_value
    _slugify_value="$(trim_non_empty "${var_name}")" || return 1

    local slug
    slug="$(printf '%s' "${_slugify_value}" | tr '[:upper:]\n' '[:lower:]-' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    if [ -z "${slug}" ]; then
        echo "::error::${var_name}='${_slugify_value}' produced an empty slug" >&2
        return 1
    fi

    # A value that is already a slug can't collide with another, so only lossy
    # conversions get the hash suffix that tells them apart.
    if [ "${slug}" != "${_slugify_value}" ]; then
        local md5 n i hash='' digits='0123456789abcdefghijklmnopqrstuvwxyz'
        md5="$(printf '%s' "${_slugify_value}" | md5sum)" || return 1
        # Encode the first 32 bits of the digest as 6 base36 digits (~31 bits).
        n=$((16#${md5:0:8}))
        for ((i = 0; i < 6; i++)); do
            hash="${digits:n % 36:1}${hash}"
            n=$((n / 36))
        done
        slug="${slug}-${hash}"
    fi

    printf '%s' "${slug}"
}

# Usage: validate_slug VAR_NAME
# Validate $VAR_NAME is a string containing non-empty runs of lowercase letters/digits separated by single hyphens.
validate_slug() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_slug: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local value="${!var_name:-}"

    local pattern='^[a-z0-9]+(-[a-z0-9]+)*$'
    if [[ ! "${value}" =~ $pattern ]]; then
        echo "::error::validate_slug: ${var_name}='${value}' doesn't match the pattern ${pattern}" >&2
        return 1
    fi
}

# Usage: value=$(trim_non_empty VAR_NAME)
# Prints $VAR_NAME with leading/trailing whitespace trimmed. Fails if the result is empty.
trim_non_empty() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::trim_non_empty: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local value="${!var_name:-}"
    # Trim leading, then trailing whitespace.
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    if [ -z "${value}" ]; then
        echo "::error::trim_non_empty: ${var_name} is empty or whitespace-only" >&2
        return 1
    fi

    printf '%s' "${value}"
}

# Usage: validate_json_object VAR_NAME
# Validate $VAR_NAME is a json object.
validate_json_object() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_json_object: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local value="${!var_name:-}"

    # Slurp the input into an array so exactly one JSON document is required:
    # empty/whitespace-only input yields [] and multiple concatenated documents yield
    # more than one element. That document must then be an object.
    if ! printf '%s' "${value}" | jq -e -s 'length == 1 and (.[0] | type == "object")' > /dev/null 2>&1; then
        echo "::error::validate_json_object: ${var_name} is not a single valid JSON object" >&2
        return 1
    fi
}

# Usage: validate_file_name VAR_NAME
# Validate $VAR_NAME is a non-empty string of only letters, digits, '.', '_' and '-',
# other than the relative path segments '.' and '..'.
validate_file_name() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_file_name: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local value="${!var_name:-}"

    local pattern='^[A-Za-z0-9._-]+$'
    if [[ ! "${value}" =~ $pattern ]]; then
        echo "::error::validate_file_name: ${var_name}='${value}' doesn't match the pattern ${pattern}" >&2
        return 1
    fi

    if [[ "${value}" == "." || "${value}" == ".." ]]; then
        echo "::error::validate_file_name: ${var_name}='${value}' is a relative path segment" >&2
        return 1
    fi
}

# Usage: rendered=$(render_template TEMPLATE_VAR_NAME VALUES_ARRAY_NAME)
# Prints $TEMPLATE_VAR_NAME with each '{{<key>}}' replaced by the value of <key> in the associative array
# VALUES_ARRAY_NAME, each value taken literally. The values aren't escaped, so the caller must make sure
# they can't inject anything into the rendered text.
# Fails if the template doesn't use one of the array's keys, or holds a '{{...}}' that isn't one of them.
render_template() {
    local template_var="$1"
    local values_var="$2"

    # Guard the indirect expansion and the nameref below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${template_var}" =~ $name_pattern ]]; then
        echo "::error::render_template: '${template_var}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi
    if [[ ! "${values_var}" =~ $name_pattern ]]; then
        echo "::error::render_template: '${values_var}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi
    # The nameref below would refer to itself if the caller's array had its name
    if [ "${values_var}" = _render_template_values ]; then
        echo "::error::render_template: the values array can't be named '${values_var}'" >&2
        return 1
    fi

    local -n _render_template_values="${values_var}"
    local rendered="${!template_var:-}"

    local key
    for key in "${!_render_template_values[@]}"; do
        if [[ "${rendered}" != *"{{${key}}}"* ]]; then
            echo "::error::render_template: ${template_var} doesn't use the placeholder {{${key}}}" >&2
            return 1
        fi
        # The quoted replacement is taken literally, so an '&' in it isn't the matched text (bash 5.2+)
        rendered="${rendered//"{{${key}}}"/"${_render_template_values[${key}]}"}"
    done

    if [[ "${rendered}" =~ \{\{[^}]*\}\} ]]; then
        echo "::error::render_template: ${template_var} has an unknown placeholder ${BASH_REMATCH[0]}" >&2
        return 1
    fi

    printf '%s' "${rendered}"
}
