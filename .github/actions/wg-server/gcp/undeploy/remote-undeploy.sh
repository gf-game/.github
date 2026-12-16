#!/usr/bin/env bash
# Usage: remote-undeploy.sh <bundle-dir>
# Runs as root on the GCP VM, started by wg-server/gcp/undeploy over IAP ssh. <bundle-dir> holds params.sh and
# lib/*.sh. The caller removes <bundle-dir> on exit.
#
# Removes one env/branch pair of one game: its Compose project, its nginx route and its deployment state.
# Every step is idempotent, so re-running after a partial failure finishes the job.
set -euo pipefail

bundle="$1"

for lib in string path lock deployment nginx; do
    source "${bundle}/lib/${lib}.sh"
done
source "${bundle}/params.sh"

validate_slug REPO_SLUG || exit 1
validate_slug ENV_SLUG || exit 1
validate_slug BRANCH_SLUG || exit 1
DEPLOY_FILE_DIR="$(validate_abs_path DEPLOY_FILE_DIR)"
NGINX_CONF_ROOT="$(validate_abs_path NGINX_CONF_ROOT)"

if [ "${PROJECT_NAME}" != "$(get_compose_project_name "${REPO_SLUG}" "${ENV_SLUG}" "${BRANCH_SLUG}")" ]; then
    echo "::error::Compose project name '${PROJECT_NAME}' doesn't match the repo/env/branch slugs"
    exit 1
fi
if [[ "${DEPLOY_FILE_DIR}" != */"${REPO_SLUG}"/"${ENV_SLUG}"/"${BRANCH_SLUG}" ]]; then
    echo "::error::deploy_file_dir '${DEPLOY_FILE_DIR}' isn't <root>/${REPO_SLUG}/${ENV_SLUG}/${BRANCH_SLUG}"
    exit 1
fi

# 1. Stop and remove the containers, by project name, so it works even if the compose file is gone
if [ -f "${DEPLOY_FILE_DIR}/docker-compose.yml" ]; then
    compose=(docker compose --project-name "${PROJECT_NAME}" -f "${DEPLOY_FILE_DIR}/docker-compose.yml")
    if [ -f "${DEPLOY_FILE_DIR}/.env" ]; then
        compose+=(--env-file "${DEPLOY_FILE_DIR}/.env")
    fi
    "${compose[@]}" down --remove-orphans
else
    containers="$(docker ps -aq --filter "label=com.docker.compose.project=${PROJECT_NAME}")"
    if [ -n "${containers}" ]; then
        # shellcheck disable=SC2086 # one id per word
        docker rm -f ${containers}
    else
        echo "No containers of ${PROJECT_NAME} to remove"
    fi
fi

# 2. Remove the nginx route, under the host-wide nginx lock shared with every deploy on this VM
conf_file="$(get_nginx_conf_file "${NGINX_CONF_ROOT}" "${REPO_SLUG}" "${ENV_SLUG}" "${BRANCH_SLUG}")"
acquire_host_lock nginx-conf 300
remove_reverse_proxy_server "${conf_file}"

# 3. Delete the deployment state
rm -rf -- "${DEPLOY_FILE_DIR}"
echo "Undeployed ${PROJECT_NAME}"
