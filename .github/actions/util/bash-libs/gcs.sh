# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_gcs_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_gcs_lib_dir}/path.sh"
unset _gcs_lib_dir

# Usage: validate_gcs_bucket VAR_NAME
# Validate $VAR_NAME is a GCS bucket name (without the gs:// scheme),
# see https://cloud.google.com/storage/docs/buckets#naming.
validate_gcs_bucket() {
    local var_name="$1"

    # Guard the indirect expansion below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::validate_gcs_bucket: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local value="${!var_name:-}"

    local pattern='^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$'
    if [[ ! "${value}" =~ $pattern ]]; then
        echo "::error::validate_gcs_bucket: ${var_name}='${value}' is not a valid GCS bucket name" >&2
        return 1
    fi
}

# Usage: check_gcs_bucket_in_url BUCKET_VAR_NAME URL_VAR_NAME
# Validates $BUCKET_VAR_NAME is a GCS bucket name (see validate_gcs_bucket) and is the bucket in the
# path-style GCS url (or url template) in $URL_VAR_NAME, i.e. its first path segment
# (https://storage.googleapis.com/<bucket>/...), so clients are pointed at the bucket data is uploaded into.
# The url's host isn't checked. Fails if the bucket isn't valid, the url has no path segment,
# or the two buckets differ.
check_gcs_bucket_in_url() {
    local bucket_var_name="$1"
    local url_var_name="$2"

    # Guard the indirect expansions below: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    local var_name
    for var_name in "${bucket_var_name}" "${url_var_name}"; do
        if [[ ! "${var_name}" =~ $name_pattern ]]; then
            echo "::error::check_gcs_bucket_in_url: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
            return 1
        fi
    done

    validate_gcs_bucket "${bucket_var_name}" || return 1

    local url_bucket
    url_bucket="$(get_url_first_path_segment "${url_var_name}")" || return 1
    if [ "${url_bucket}" != "${!bucket_var_name}" ]; then
        echo "::error::check_gcs_bucket_in_url: ${url_var_name}='${!url_var_name}' points at the GCS bucket" \
             "'${url_bucket}', but ${bucket_var_name}='${!bucket_var_name}'" >&2
        return 1
    fi
}

# Usage: json=$(list_gcs_objects "gs://<bucket>/<wildcard>" [<gcloud flag>...])
# Prints the matching objects as a JSON array of GCS API object resources (with name, generation (a string),
# metadata (the custom metadata as an object), ...), or '[]' when nothing matches.
# '*' matches within one folder level, '**' across levels. Any further arguments are passed on to
# 'gcloud storage objects list' (e.g. --limit=1). Fails if gcloud fails for any other reason.
list_gcs_objects() {
    local url="$1"

    local err_file out
    err_file="$(mktemp)" || return 1

    if out="$(gcloud storage objects list "${url}" --raw --format=json "${@:2}" 2> "${err_file}")"; then
        rm -f "${err_file}"
        printf '%s' "${out:-[]}"
        return 0
    fi

    # gcloud fails, rather than printing an empty list, when a wildcard matches nothing
    if grep -q 'matched no objects' "${err_file}"; then
        rm -f "${err_file}"
        printf '[]'
        return 0
    fi

    cat "${err_file}" >&2
    rm -f "${err_file}"
    return 1
}

# Usage: folders=$(list_gcs_folders "gs://<bucket>/[<folder>/]")
# Prints the names of the folders right under the given url (the '/'-delimited prefixes of the
# objects below it), one per line and without the trailing '/', or nothing when there are none.
# Fails if gcloud fails for any other reason.
list_gcs_folders() {
    local url="$1"
    [[ "${url}" == */ ]] || url+="/"

    local err_file out
    err_file="$(mktemp)" || return 1

    if ! out="$(gcloud storage ls "${url}" 2> "${err_file}")"; then
        # gcloud fails, rather than printing nothing, when there is nothing under the url
        if ! grep -q 'matched no objects' "${err_file}"; then
            cat "${err_file}" >&2
            rm -f "${err_file}"
            return 1
        fi
        out=""
    fi
    rm -f "${err_file}"

    # Folders are listed as '<url><name>/', objects right under the url without the trailing '/'
    local line
    while IFS= read -r line; do
        [[ "${line}" == "${url}"?*/ ]] || continue
        line="${line#"${url}"}"
        printf '%s\n' "${line%/}"
    done <<< "${out}"
}
