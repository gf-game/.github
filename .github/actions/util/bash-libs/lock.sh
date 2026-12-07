# Usage: acquire_host_lock LOCK_NAME TIMEOUT_SECONDS
# Block until the calling shell holds the exclusive host-wide lock /run/lock/<LOCK_NAME>.lock, failing after
# TIMEOUT_SECONDS. The lock is held until the shell exits, so call it in the shell that does the locked work:
# not in a subshell or command substitution, where it would be released as soon as the call returns.
acquire_host_lock() {
    local lock_name="$1"
    local timeout="$2"

    local name_pattern='^[A-Za-z0-9._-]+$'
    if [[ ! "${lock_name}" =~ $name_pattern || "${lock_name}" == "." || "${lock_name}" == ".." ]]; then
        echo "::error::acquire_host_lock: '${lock_name}' is not a valid lock name" >&2
        return 1
    fi
    if [[ ! "${timeout}" =~ ^[0-9]+$ ]]; then
        echo "::error::acquire_host_lock: timeout '${timeout}' is not a number of seconds" >&2
        return 1
    fi

    local lock_file="/run/lock/${lock_name}.lock"

    # /run/lock is writable only by root on RHEL-family hosts (and is a tmpfs, emptied on reboot), so
    # create the file as root. flock needs only a descriptor open for reading, so the runner user can
    # then lock it as long as it can read it. Never replace an existing file: a job waiting on the old
    # inode would no longer exclude a job locking the new one.
    if [ ! -r "${lock_file}" ]; then
        sudo touch -- "${lock_file}" || return 1
        sudo chmod 0644 -- "${lock_file}" || return 1
    fi

    local lock_fd
    exec {lock_fd}<"${lock_file}" || return 1

    if ! flock -w "${timeout}" "${lock_fd}"; then
        exec {lock_fd}<&-
        echo "::error::acquire_host_lock: timed out after ${timeout}s waiting for ${lock_file}" >&2
        return 1
    fi
}
