# Source the libraries this file depends on, resolved relative to this file so it works from any cwd.
_deployment_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_deployment_lib_dir}/string.sh"
source "${_deployment_lib_dir}/path.sh"
unset _deployment_lib_dir

# Usage: project_name=$(get_compose_project_name <repo-slug> <env-slug> <branch-slug>)
# Prints the Docker Compose project name of the given env/branch deployment, in the pattern
# "<repo_slug>_<env_slug>_<branch_slug>". Slugs never contain '_', so distinct slug triples
# always give distinct names.
# Fails if <repo-slug>, <env-slug> or <branch-slug> isn't a valid slug.
get_compose_project_name() {
    local repo_slug="$1"
    validate_slug repo_slug || return 1

    local env_slug="$2"
    validate_slug env_slug || return 1

    local branch_slug="$3"
    validate_slug branch_slug || return 1

    printf '%s' "${repo_slug}_${env_slug}_${branch_slug}"
}

# Usage: deploy_file_dir=$(get_deploy_file_dir <deploy-file-root> <env-slug> <branch-slug>)
# Prints the directory holding the given env/branch deployment's state, in the pattern
# "<deploy_file_root>/<env_slug>/<branch_slug>" (any trailing slash on <deploy-file-root> is dropped).
# Fails if <deploy-file-root> isn't a safe absolute path, or <env-slug> or <branch-slug> isn't a valid slug.
get_deploy_file_dir() {
    local deploy_file_root="$1"
    deploy_file_root=$(validate_abs_path deploy_file_root) || return 1

    local env_slug="$2"
    validate_slug env_slug || return 1

    local branch_slug="$3"
    validate_slug branch_slug || return 1

    # validate_abs_path keeps a bare "/" as-is, so drop it here to avoid a leading "//".
    printf '%s' "${deploy_file_root%/}/${env_slug}/${branch_slug}"
}

# Usage: conf_file=$(get_nginx_conf_file <nginx-conf-root> <repo-slug> <env-slug> <branch-slug>)
# Prints the path of the given env/branch deployment's nginx server block config, in the pattern
# "<nginx_conf_root>/<repo_slug>_<env_slug>_<branch_slug>.conf" (any trailing slash on <nginx-conf-root>
# is dropped). Slugs never contain '_' or '/', so distinct slug triples always give distinct files,
# all directly inside <nginx-conf-root>.
# Fails if <nginx-conf-root> isn't a safe absolute path, or <repo-slug>, <env-slug> or <branch-slug>
# isn't a valid slug.
get_nginx_conf_file() {
    local nginx_conf_root="$1"
    nginx_conf_root=$(validate_abs_path nginx_conf_root) || return 1

    local repo_slug="$2"
    validate_slug repo_slug || return 1

    local env_slug="$3"
    validate_slug env_slug || return 1

    local branch_slug="$4"
    validate_slug branch_slug || return 1

    # validate_abs_path keeps a bare "/" as-is, so drop it here to avoid a leading "//".
    printf '%s' "${nginx_conf_root%/}/${repo_slug}_${env_slug}_${branch_slug}.conf"
}

# Usage: server_domain=$(get_server_domain <server-domain-suffix> <repo-slug> <env-slug> <branch-slug>)
# Prints the domain the given env/branch deployment is served at, in the pattern
# "<branch_slug>.<env_slug>.<repo_slug>.<server_domain_suffix>".
# Fails if <repo-slug>, <env-slug> or <branch-slug> isn't a valid slug, or the result isn't a valid DNS name.
get_server_domain() {
    local server_domain_suffix="$1"

    local repo_slug="$2"
    validate_slug repo_slug || return 1

    local env_slug="$3"
    validate_slug env_slug || return 1

    local branch_slug="$4"
    validate_slug branch_slug || return 1

    local server_domain="${branch_slug}.${env_slug}.${repo_slug}.${server_domain_suffix}"
    validate_domain_name server_domain || return 1

    printf '%s' "${server_domain}"
}
