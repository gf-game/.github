# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_app_sn_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_app_sn_lib_dir}/semver.sh"
source "${_app_sn_lib_dir}/repo.sh"
unset _app_sn_lib_dir

# Usage: app_sn=$(compute_app_sn "${repository}" "${branch}" "${cocos_version}" "${platform}" "${app_version}")
# Prints the app's serial number (SN): the 64-character lowercase sha256 hex digest of
# '<repository>|<branch>|<cocos_version>|<platform>|<app_version>'. The same inputs always give the same SN.
# Fails if repository, branch or platform is empty, repository isn't exactly '<owner>/<repo>' (normalize
# it with parse_repo_url first), or cocos_version or app_version isn't a semantic version.
compute_app_sn() {
    local repository="$1"
    local branch="$2"
    local cocos_version="$3"
    local platform="$4"
    local app_version="$5"

    local var_name
    for var_name in repository branch platform; do
        if [ -z "${!var_name}" ]; then
            echo "::error::compute_app_sn: ${var_name} is not set" >&2
            return 1
        fi
    done

    # Reject unnormalized repository
    local normalized_repository
    normalized_repository="$(parse_repo_url repository)" || return 1
    if [ "${repository}" != "${normalized_repository}" ]; then
        echo "::error::compute_app_sn: repository '${repository}' is not in the form '<owner>/<repo>'" \
            "(normalize it with parse_repo_url, which gives '${normalized_repository}')" >&2
        return 1
    fi

    validate_semver cocos_version || return 1
    validate_semver app_version || return 1

    # The values are hashed exactly as given: changing the format changes every app SN.
    local app_sn
    app_sn="$(printf '%s' "${repository}|${branch}|${cocos_version}|${platform}|${app_version}" | sha256sum | cut -d' ' -f1)" || return 1

    printf '%s' "${app_sn}"
}
