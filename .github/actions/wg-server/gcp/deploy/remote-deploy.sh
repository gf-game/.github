#!/usr/bin/env bash
# Usage: remote-deploy.sh <bundle-dir> [migrate|skip-migration]
# Runs as root on one of the game's GCP VMs, started by wg-server/gcp/deploy over IAP ssh. <bundle-dir> holds
# the files the action built: .env, docker-compose.yml, an optional docker-compose.override.yml,
# nginx.conf.tmpl, params.sh, registry_token and lib/*.sh. The caller removes <bundle-dir> on exit, success or
# failure.
#
# Deploys one env/branch pair of one game on this VM: runs the migration (unless skip-migration: the action
# runs it on the game's first VM only), (re)starts the server, waits for it to be ready, then routes its domain
# to it in nginx. Lines starting with 'GCP_DEPLOY_OUTPUT ' are read back by the action as step outputs.
set -euo pipefail

bundle="$1"
migration="${2:-migrate}"
case "${migration}" in migrate | skip-migration) ;;
*)
    echo "::error::The second argument must be 'migrate' or 'skip-migration', not '${migration}'"
    exit 2
    ;;
esac

for lib in string path lock deployment nginx; do
    source "${bundle}/lib/${lib}.sh"
done
source "${bundle}/params.sh"

# --- 0. Wait for the VM's bootstrap ------------------------------------------------------------------------
# A VM just added to the game (infra/wg-gcp-live, vm_count) may still be installing Docker and nginx. Its
# startup script creates this file once they are set up, on every boot.
BOOTSTRAP_MARKER=/run/wg-game-vm-bootstrapped
if [ ! -e "${BOOTSTRAP_MARKER}" ]; then
    echo "Waiting up to 600s for the VM's bootstrap (${BOOTSTRAP_MARKER})"
    deadline=$((SECONDS + 600))
    until [ -e "${BOOTSTRAP_MARKER}" ]; do
        if (( SECONDS >= deadline )); then
            echo "::error::The VM's bootstrap didn't finish within 600s. Check it on the VM: sudo journalctl -u google-startup-scripts -b"
            exit 1
        fi
        sleep 5
    done
fi

# --- 1. Validate the parameters --------------------------------------------------------------------------
validate_slug REPO_SLUG || exit 1
validate_slug ENV_SLUG || exit 1
validate_slug BRANCH_SLUG || exit 1
DEPLOY_FILE_DIR="$(validate_abs_path DEPLOY_FILE_DIR)"
NGINX_CONF_ROOT="$(validate_abs_path NGINX_CONF_ROOT)"

if [ "${PROJECT_NAME}" != "$(get_compose_project_name "${REPO_SLUG}" "${ENV_SLUG}" "${BRANCH_SLUG}")" ]; then
    echo "::error::Compose project name '${PROJECT_NAME}' doesn't match the repo/env/branch slugs"
    exit 1
fi

# Several games share this VM, and get_deploy_file_dir has no repo part, so each repo must deploy under a
# root of its own (<root>/<repo>/<env>/<branch>), or two games' state would overwrite each other.
if [[ "${DEPLOY_FILE_DIR}" != */"${REPO_SLUG}"/"${ENV_SLUG}"/"${BRANCH_SLUG}" ]]; then
    echo "::error::deploy_file_dir '${DEPLOY_FILE_DIR}' isn't <root>/${REPO_SLUG}/${ENV_SLUG}/${BRANCH_SLUG}; give each repo a deploy root of its own"
    exit 1
fi

server_domain="$(get_server_domain "${SERVER_DOMAIN_SUFFIX}" "${REPO_SLUG}" "${ENV_SLUG}" "${BRANCH_SLUG}")"
if [ "${server_domain}" != "${EXPECTED_SERVER_DOMAIN}" ]; then
    echo "::error::The computed domain '${server_domain}' isn't the onboarded '${EXPECTED_SERVER_DOMAIN}'"
    exit 1
fi

if [[ ! "${READY_TIMEOUT}" =~ ^[0-9]+$ ]]; then
    echo "::error::READY_TIMEOUT='${READY_TIMEOUT}' is not a number of seconds"
    exit 1
fi

# --- 2. Log in to the registry with credentials private to this deploy -----------------------------------
# Each repo's token only reads its own packages, and games may deploy concurrently, so a shared
# ~/.docker/config.json would let one deploy's login replace another's. This one lives in the bundle dir and
# goes away with it.
export DOCKER_CONFIG="${bundle}/docker"
mkdir -m 700 "${DOCKER_CONFIG}"
docker login ghcr.io --username gha --password-stdin < "${bundle}/registry_token" > /dev/null
rm -f -- "${bundle}/registry_token"

# --- 3. Install the deployment files ---------------------------------------------------------------------
install -d -m 700 "${DEPLOY_FILE_DIR}"
install -m 600 "${bundle}/.env" "${DEPLOY_FILE_DIR}/.env"
install -m 644 "${bundle}/docker-compose.yml" "${DEPLOY_FILE_DIR}/docker-compose.yml"

compose=(docker compose
    --project-name "${PROJECT_NAME}"
    --env-file "${DEPLOY_FILE_DIR}/.env"
    -f "${DEPLOY_FILE_DIR}/docker-compose.yml")
if [ -f "${bundle}/docker-compose.override.yml" ]; then
    install -m 644 "${bundle}/docker-compose.override.yml" "${DEPLOY_FILE_DIR}/docker-compose.override.yml"
    compose+=(-f "${DEPLOY_FILE_DIR}/docker-compose.override.yml")
else
    # So removing a limit takes effect
    rm -f -- "${DEPLOY_FILE_DIR}/docker-compose.override.yml"
fi

# The container port the server listens on, as the compose file publishes it
container_port="$(sed -n 's/^PORT=//p' "${DEPLOY_FILE_DIR}/.env" | tail -n 1 | tr -d '[:space:]"'"'")"
if [[ ! "${container_port}" =~ ^[0-9]{1,5}$ ]] || (( 10#${container_port} < 1 || 10#${container_port} > 65535 )); then
    echo "::error::PORT='${container_port}' in .env is not a port number in 1-65535"
    exit 1
fi

# --- 4. Pull the images ----------------------------------------------------------------------------------
# Only the migration and the server: the compose file's db and redis services aren't used here, as the
# database and Redis are external.
"${compose[@]}" pull db-migrate server

# --- 5. Migrate before touching the running server -------------------------------------------------------
# --no-deps: don't start the local db container the migration depends on in the compose file. If the
# migration fails, set -e stops here, leaving the running server and its nginx route as they were.
if [ "${migration}" = migrate ]; then
    echo "Running the database migration"
    "${compose[@]}" run --rm --no-deps -T db-migrate < /dev/null
else
    echo "Skipping the database migration: it ran on the game's first VM"
fi

# --- 6. Start the server ---------------------------------------------------------------------------------
# Recreated only if its image or config changed.
"${compose[@]}" up -d --no-deps --remove-orphans server

# --- 7. Find its host port -------------------------------------------------------------------------------
port_mapping="$("${compose[@]}" port server "${container_port}" | head -n 1)"
server_port="${port_mapping##*:}"
if [[ ! "${server_port}" =~ ^[0-9]{1,5}$ ]]; then
    echo "::error::Couldn't read the host port of the server from '${port_mapping}'"
    exit 1
fi
echo "${server_port}" > "${DEPLOY_FILE_DIR}/server_port"

# --- 8. Wait for the server to be ready ------------------------------------------------------------------
echo "Waiting up to ${READY_TIMEOUT}s for http://127.0.0.1:${server_port}/readyz"
deadline=$((SECONDS + 10#${READY_TIMEOUT}))
until curl -fsS --max-time 3 "http://127.0.0.1:${server_port}/readyz" > /dev/null 2>&1; do
    if (( SECONDS >= deadline )); then
        "${compose[@]}" logs --no-color --tail 200 server || true
        echo "::error::The server wasn't ready within ${READY_TIMEOUT}s; nginx still routes ${server_domain} to the previous port. Redeploy the previous tag to roll back."
        exit 1
    fi
    sleep 3
done
echo "The server is ready"

# --- 9. Route the domain to it ---------------------------------------------------------------------------
conf_file="$(get_nginx_conf_file "${NGINX_CONF_ROOT}" "${REPO_SLUG}" "${ENV_SLUG}" "${BRANCH_SLUG}")"
NGINX_TEMPLATE="$(cat "${bundle}/nginx.conf.tmpl")"
declare -A placeholders=(
    [server_domain]="${server_domain}"
    [upstream_port]="${server_port}"
)
nginx_conf="$(render_template NGINX_TEMPLATE placeholders)"

# 'nginx -t' tests every config on the host, including other games' ones, so hold the host-wide nginx lock
# (shared with every deploy and undeploy on this VM) through the reload.
acquire_host_lock nginx-conf 300
configure_reverse_proxy_server "${conf_file}" "${nginx_conf}" "${server_domain}" "${BRANCH_SLUG}.${ENV_SLUG}.${REPO_SLUG}."

# --- 10. Report ------------------------------------------------------------------------------------------
echo "GCP_DEPLOY_OUTPUT server_port=${server_port}"
echo "GCP_DEPLOY_OUTPUT server_domain=${server_domain}"
