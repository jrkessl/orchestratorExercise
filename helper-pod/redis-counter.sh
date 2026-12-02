#!/usr/bin/env bash
#
# redis-counter.sh: walk a Redis (or Redis-compatible) keyspace with SCAN,
# listing or counting the keys that match a glob pattern.
#
# Usage: redis-counter.sh <pattern> <scan-count> <host:port> <list|count>
#
#   pattern     Redis glob pattern (e.g. 'NG:iccp:transfer:*'). Quote it.
#   scan-count  COUNT hint passed to each SCAN call (how far the cursor moves).
#   host:port   Address of the database (e.g. localhost:6379).
#   mode        list  - print every matching key.
#               count - print the first 5 matching keys, then the total.
#
# Requires redis-cli. Scans a single node; for Redis Cluster run it against
# each primary.

set -u

readonly SAMPLE_SIZE=5

err() {
    printf '[%s]: %s\n' "$(date +'%Y-%m-%dT%H:%M:%S%z')" "$*" >&2
}

die() {
    err "$@"
    exit 1
}

usage() {
    local lines=(
        "Usage: ${0##*/} <pattern> <scan-count> <host:port> <list|count>"
        ""
        "  pattern     Redis glob pattern to match keys against (quote it)"
        "  scan-count  COUNT hint for each SCAN call (positive integer)"
        "  host:port   Database address, e.g. localhost:6379"
        "  mode        list  = print all matching keys"
        "              count = print first ${SAMPLE_SIZE} matching keys and the total"
    )
    printf '%s\n' "${lines[@]}" >&2
}

main() {
    if [[ "$#" -ne 4 ]]; then
        usage
        exit 2
    fi

    local pattern="$1"
    local scan_count="$2"
    local address="$3"
    local mode="$4"

    if [[ ! "${scan_count}" =~ ^[1-9][0-9]*$ ]]; then
        die "scan-count must be a positive integer, got '${scan_count}'"
    fi

    if [[ ! "${address}" =~ ^(.+):([0-9]+)$ ]]; then
        die "address must be host:port, got '${address}'"
    fi
    local host="${BASH_REMATCH[1]}"
    local port="${BASH_REMATCH[2]}"

    if [[ "${mode}" != "list" && "${mode}" != "count" ]]; then
        die "mode must be 'list' or 'count', got '${mode}'"
    fi

    command -v redis-cli >/dev/null 2>&1 || die "redis-cli not found in PATH"

    local cursor=0
    local total=0
    local printed=0
    local reply
    local -a lines

    # SCAN returns the next cursor on the first line, then the keys found.
    # Iteration is complete when the cursor comes back as 0.
    while :; do
        reply="$(redis-cli -h "${host}" -p "${port}" \
            SCAN "${cursor}" MATCH "${pattern}" COUNT "${scan_count}")" \
            || die "SCAN failed against ${host}:${port}"

        mapfile -t lines <<<"${reply}"
        cursor="${lines[0]}"
        if [[ ! "${cursor}" =~ ^[0-9]+$ ]]; then
            die "unexpected SCAN reply: ${reply}"
        fi

        local key
        for key in "${lines[@]:1}"; do
            [[ -n "${key}" ]] || continue
            total=$(( total + 1 ))
            if [[ "${mode}" == "list" ]]; then
                printf '%s\n' "${key}"
            elif (( printed < SAMPLE_SIZE )); then
                printf '%s\n' "${key}"
                printed=$(( printed + 1 ))
            fi
        done

        [[ "${cursor}" == "0" ]] && break
    done

    if [[ "${mode}" == "count" ]]; then
        printf 'Total matching keys: %s\n' "${total}"
    fi
}

main "$@"
