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
#   mode        list  - print every matching key and its value, then the total.
#               count - print the first 5 matching keys and values, then the
#                       total.
#
# Output lines look like `key = value`. Collection types print as
# `[a, b, c]` (hashes as field, value pairs; sorted sets as member, score
# pairs). Streams and other types print a placeholder.
#
# Requires redis-cli. Scans a single node; for Redis Cluster run it against
# each primary.

set -u

readonly SAMPLE_SIZE=5

REDIS_HOST=""
REDIS_PORT=""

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
        "  mode        list  = print all matching keys and values, then the total"
        "              count = print first ${SAMPLE_SIZE} matching keys and values, then the total"
    )
    printf '%s\n' "${lines[@]}" >&2
}

# Print the value of a key, formatted by its type.
# Args: key
get_value() {
    local key="$1"
    local type
    local reply
    local joined
    local -a elems

    type="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" TYPE "${key}")" \
        || die "TYPE failed for key '${key}'"

    case "${type}" in
        string)
            reply="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" GET "${key}")" \
                || die "GET failed for key '${key}'"
            printf '%s' "${reply}"
            return 0
            ;;
        hash)
            reply="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" HGETALL "${key}")" \
                || die "HGETALL failed for key '${key}'"
            ;;
        list)
            reply="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" LRANGE "${key}" 0 -1)" \
                || die "LRANGE failed for key '${key}'"
            ;;
        set)
            reply="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" SMEMBERS "${key}")" \
                || die "SMEMBERS failed for key '${key}'"
            ;;
        zset)
            reply="$(redis-cli -h "${REDIS_HOST}" -p "${REDIS_PORT}" \
                ZRANGE "${key}" 0 -1 WITHSCORES)" \
                || die "ZRANGE failed for key '${key}'"
            ;;
        none)
            printf '(key gone)'
            return 0
            ;;
        *)
            printf '(%s value not shown)' "${type}"
            return 0
            ;;
    esac

    mapfile -t elems <<<"${reply}"
    if [[ "${#elems[@]}" -eq 1 && -z "${elems[0]}" ]]; then
        printf '[]'
        return 0
    fi
    printf -v joined '%s, ' "${elems[@]}"
    printf '[%s]' "${joined%, }"
}

# Print one `key = value` line.
# Args: key
print_entry() {
    local key="$1"
    local value
    value="$(get_value "${key}")" || exit 1
    printf '%s = %s\n' "${key}" "${value}"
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
    REDIS_HOST="${host}"
    REDIS_PORT="${port}"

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
                print_entry "${key}"
            elif (( printed < SAMPLE_SIZE )); then
                print_entry "${key}"
                printed=$(( printed + 1 ))
            fi
        done

        [[ "${cursor}" == "0" ]] && break
    done

    printf 'Total matching keys: %s\n' "${total}"
}

main "$@"
