# Shared lifecycle for opt-in resource sampling.
RESOURCE_SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
resource_jobs=()
resource_fds=()

stop_resource_collectors() {
    local index fd pid result=0
    for fd in "${resource_fds[@]}"; do
        printf 'stop\n' >&"$fd"
        exec {fd}>&-
    done
    for index in "${!resource_jobs[@]}"; do
        pid=${resource_jobs[index]}
        if ! wait "$pid"; then
            echo "Resource collector failed. See $RESOURCE_RUN_DIR/collector-$index.log" >&2
            result=1
        fi
        unlink "$RESOURCE_RUN_DIR/control-$index"
    done
    resource_jobs=()
    resource_fds=()
    return "$result"
}

start_resource_collectors() {
    local index host fd command output deadline header sample
    local default_remote_collector="${RESOURCE_REMOTE_COLLECTOR:-script/collect_resources.py}"
    local RESOURCE_REMOTE_COLLECTOR
    local -a RESOURCE_TARGET_ARGS
    [[ ${#RESOURCE_HOSTS[@]} -gt 0 ]] || return 0
    if (( BASH_VERSINFO[0] < 4 )); then
        echo 'Resource collection requires Bash 4 or newer' >&2
        return 1
    fi
    RESOURCE_RUN_DIR="${RESOURCE_OUTPUT_DIR:-results}/$RUN_ID"
    mkdir -p -- "${RESOURCE_OUTPUT_DIR:-results}" && mkdir -- "$RESOURCE_RUN_DIR" || return 1
    printf 'timestamp_unix_ms,event,target_car_count\n' > "$RESOURCE_RUN_DIR/events.csv" || return 1

    # The wrapper owns the child and stops it on an explicit request or SSH EOF.
    local wrapper='
        python3 "$@" &
        collector=$!
        IFS= read -r request || :
        kill -TERM "$collector" 2>/dev/null || :
        wait "$collector"
    '
    for index in "${!RESOURCE_HOSTS[@]}"; do
        host=${RESOURCE_HOSTS[index]}
        RESOURCE_TARGET_ARGS=()
        RESOURCE_REMOTE_COLLECTOR="$default_remote_collector"
        if declare -F resource_target_args >/dev/null; then
            resource_target_args "$host" || return 1
        fi
        output="$RESOURCE_RUN_DIR/resources-$index.csv"
        : > "$output" || return 1
        mkfifo "$RESOURCE_RUN_DIR/control-$index" || return 1
        exec {fd}<>"$RESOURCE_RUN_DIR/control-$index" || return 1
        resource_fds+=("$fd")
        if [[ "$host" == local ]]; then
            bash -c "$wrapper" bash "$RESOURCE_SCRIPT_DIR/collect_resources.py" \
                --output - --interval "${RESOURCE_INTERVAL:-1}" "${RESOURCE_TARGET_ARGS[@]}" \
                <&"$fd" >"$output" 2>"$RESOURCE_RUN_DIR/collector-$index.log" &
        else
            printf -v command '%q ' bash -c "$wrapper" bash \
                "$RESOURCE_REMOTE_COLLECTOR" \
                --output - --interval "${RESOURCE_INTERVAL:-1}" "${RESOURCE_TARGET_ARGS[@]}"
            ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 \
                -o ServerAliveCountMax=2 -- "$host" "$command" \
                <&"$fd" >"$output" 2>"$RESOURCE_RUN_DIR/collector-$index.log" &
        fi
        resource_jobs[index]=$!
        deadline=$((SECONDS + 15))
        until { IFS= read -r header && IFS= read -r sample; } < "$output" 2>/dev/null; do
            if (( SECONDS >= deadline )) || ! kill -0 "${resource_jobs[index]}" 2>/dev/null; then
                echo "No resource samples from $host. See $RESOURCE_RUN_DIR/collector-$index.log" >&2
                return 1
            fi
            sleep 0.1
        done
    done
}

resource_event() {
    [[ ${#resource_jobs[@]} -gt 0 ]] || return 0
    local timestamp
    timestamp=$(date +%s%3N)
    if [[ ! "$timestamp" =~ ^[0-9]+$ ]]; then
        timestamp=$(python3 -c 'import time; print(time.time_ns() // 1000000)') || return 1
    fi
    printf '%s,%s,%s\n' "$timestamp" "$1" "${2:-}" >> "$RESOURCE_RUN_DIR/events.csv"
}
