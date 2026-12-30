# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_repo_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_repo_lib_dir}/string.sh"
unset _repo_lib_dir

# Usage: repo=$(parse_repo_url VAR_NAME)
# Prints '<org>/<repo>' taken from the repository in $VAR_NAME, given either as a URL
# (e.g. https://github.com/<org>/<repo>) or as '<org>/<repo>' itself.
# Leading/trailing whitespace, one trailing '/' and then one trailing '.git' are ignored.
# Neither part contains '/', ':' or whitespace: split the result with "${repo%%/*}" and "${repo#*/}".
# Fails if the value is empty or isn't in the form http(s)://<host>/<org>/<repo> or <org>/<repo>.
parse_repo_url() {
    local var_name="$1"

    # Guard the indirect expansion in trim_non_empty: an invalid name is a fatal expansion error
    # that exits the whole (non-interactive) shell instead of returning non-zero.
    local name_pattern='^[A-Za-z_][A-Za-z0-9_]*$'
    if [[ ! "${var_name}" =~ $name_pattern ]]; then
        echo "::error::parse_repo_url: '${var_name}' is not a valid variable name (pass the name, not the value)" >&2
        return 1
    fi

    local repo_url
    repo_url="$(trim_non_empty "${var_name}")" || return 1
    repo_url="${repo_url%/}"
    repo_url="${repo_url%.git}"

    # The URL prefix is optional, so a bare '<org>/<repo>' matches too. The parts exclude ':' as well as '/',
    # so a malformed URL such as 'https:/<repo>' can't pass as the bare form with the org 'https:'.
    local pattern='^(https?://[^/[:space:]]+/)?([^/:[:space:]]+)/([^/:[:space:]]+)$'
    if [[ ! "${repo_url}" =~ $pattern ]]; then
        echo "::error::parse_repo_url: ${var_name}='${repo_url}' doesn't match the pattern ${pattern}" >&2
        return 1
    fi

    printf '%s' "${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
}

# Usage: repo_slug=$(slugify_repo_name VAR_NAME)
# Prints the slug (see slugify) of the repo name in the repository in $VAR_NAME, given in either form
# parse_repo_url takes (e.g. 'web-client' for https://github.com/<org>/web-client or <org>/web-client).
# Fails if parse_repo_url can't parse the URL, or the repo name gives an empty slug.
slugify_repo_name() {
    local var_name="$1"

    # parse_repo_url validates the variable name before expanding it.
    local repo_name
    repo_name="$(parse_repo_url "${var_name}")" || return 1
    # Drop the '<org>/' prefix; the org can't contain '/'.
    repo_name="${repo_name#*/}"

    slugify repo_name
}
