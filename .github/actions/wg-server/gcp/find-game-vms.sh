#!/usr/bin/env bash
# Usage: find-game-vms.sh <gcp_project_id> <repo_slug> <env_slug>
# Run by wg-server/gcp/deploy and wg-server/gcp/undeploy on the runner, after gcloud is authenticated.
#
# Prints the VMs one env of one game runs on, one '<name> <zone>' per line, sorted by name. infra/wg-gcp-live
# labels each of them wg-game=<repo_slug> and wg-env=<env_slug>, and adds more when the game's vm_count is raised.
# Fails if there is none, or if one isn't RUNNING: deploying to some of a game's VMs only would leave the others
# on another version behind the same load balancer.
set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "usage: $0 <gcp_project_id> <repo_slug> <env_slug>" >&2
    exit 2
fi
project="$1"
repo_slug="$2"
env_slug="$3"

slug_re='^[a-z0-9]+(-[a-z0-9]+)*$'
for value in "${repo_slug}" "${env_slug}"; do
    if [[ ! "${value}" =~ ${slug_re} ]]; then
        echo "::error::'${value}' isn't a slug (${slug_re})" >&2
        exit 1
    fi
done

# The gcloud filter narrows the list; the exact match on both labels is done here.
listing="$(gcloud compute instances list \
        --project "${project}" \
        --filter="labels.wg-game=${repo_slug} AND labels.wg-env=${env_slug}" \
        --format="value(name,zone.basename(),status,labels.wg-game,labels.wg-env)" < /dev/null \
    | awk -F '\t' -v game="${repo_slug}" -v env="${env_slug}" '$4 == game && $5 == env { print $1, $2, $3 }' \
    | sort -V)"

if [ -z "${listing}" ]; then
    echo "::error::No VM is labelled wg-game=${repo_slug}, wg-env=${env_slug}. Onboard the game in infra/wg-gcp-live first ('terraform output game_vms')." >&2
    exit 1
fi

not_running="$(awk '$3 != "RUNNING" { print $1 " (" $3 ")" }' <<< "${listing}")"
if [ -n "${not_running}" ]; then
    echo "::error::Some of the game's VMs aren't running: $(paste -sd ' ' <<< "${not_running}"). Start them, or lower the game's vm_count in infra/wg-gcp-live." >&2
    exit 1
fi

awk '{ print $1, $2 }' <<< "${listing}"
