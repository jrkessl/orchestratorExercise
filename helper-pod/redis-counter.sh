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
# Requires redis-cli. Standalone servers are scanned directly. If the server
# reports cluster mode, every primary in the cluster is scanned in turn, using
# the addresses the cluster itself advertises (so they must be reachable from
# where this runs).

set -u

readonly SAMPLE_SIZE=5

# Shared across scan_node calls so totals span all cluster nodes.
TOTAL=0
PRINTED=0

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
        ""
        "Redis Cluster is detected automatically; all primaries are scanned."
    )
    printf '%s\n' "${lines[@]}" >&2
}

# Print the host:port of every usable primary, one per line.
# Args: host port
cluster_primaries() {
    local host="$1"
    local port="$2"
    local reply
    local line
    local -a fields
    local addr

    reply="$(redis-cli -h "${host}" -p "${port}" CLUSTER NODES)" \
        || die "CLUSTER NODES failed against ${host}:${port}"

    # Line format: <id> <ip:port@cport[,hostname]> <flags> <master> ...
    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        read -r -a fields <<<"${line}"
        [[ "${#fields[@]}" -ge 3 ]] || die "unexpected CLUSTER NODES line: ${line}"
        [[ ",${fields[2]}," == *,master,* ]] || continue
        [[ ",${fields[2]}," == *,fail,* ]] && continue
        [[ ",${fields[2]}," == *,fail?,* ]] && continue
        [[ ",${fields[2]}," == *,noaddr,* ]] && continue
        [[ ",${fields[2]}," == *,handshake,* ]] && continue
        addr="${fields[1]%%@*}"
        printf '%s\n' "${addr}"
    done <<<"${reply}"
}

# SCAN one node to completion, updating TOTAL and PRINTED.
# Args: host port pattern scan-count mode
scan_node() {
    local host="$1"
    local port="$2"
    local pattern="$3"
    local scan_count="$4"
    local mode="$5"

    local cursor=0
    local reply
    local key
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
            die "unexpected SCAN reply from ${host}:${port}: ${reply}"
        fi

        for key in "${lines[@]:1}"; do
            [[ -n "${key}" ]] || continue
            TOTAL=$(( TOTAL + 1 ))
            if [[ "${mode}" == "list" ]]; then
                printf '%s\n' "${key}"
            elif (( PRINTED < SAMPLE_SIZE )); then
                printf '%s\n' "${key}"
                PRINTED=$(( PRINTED + 1 ))
            fi
        done

        [[ "${cursor}" == "0" ]] && break
    done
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

    local info
    info="$(redis-cli -h "${host}" -p "${port}" INFO cluster)" \
        || die "could not reach ${host}:${port}"

    local -a nodes
    if [[ "${info}" == *cluster_enabled:1* ]]; then
        mapfile -t nodes < <(cluster_primaries "${host}" "${port}")
        [[ "${#nodes[@]}" -gt 0 ]] || die "no primaries found in cluster at ${host}:${port}"
        err "cluster mode: scanning ${#nodes[@]} primaries"
    else
        nodes=("${host}:${port}")
    fi

    local node
    local node_host
    local node_port
    for node in "${nodes[@]}"; do
        node_host="${node%:*}"
        node_port="${node##*:}"
        scan_node "${node_host}" "${node_port}" "${pattern}" "${scan_count}" "${mode}"
    done

    if [[ "${mode}" == "count" ]]; then
        printf 'Total matching keys: %s\n' "${TOTAL}"
    fi
}

main "$@"
