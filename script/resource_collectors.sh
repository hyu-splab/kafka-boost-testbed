# Shared lifecycle for opt-in resource sampling.
RESOURCE_SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
resource_jobs=()
resource_fds=()

stop_resource_collectors() {
    local index fd pid control result=0
    for fd in "${resource_fds[@]}"; do
        printf 'stop\n' >&"$fd"
        exec {fd}>&-
    done
    for index in "${!resource_jobs[@]}"; do
        pid=${resource_jobs[index]}
        if ! wait "$pid"; then
            echo "Resource collector failed. See $RESOURCE_RESULTS_DIR/collector.log" >&2
            result=1
        fi
    done
    if [[ -n "${resource_control_dir:-}" ]]; then
        for control in "$resource_control_dir"/control-*; do
            [[ ! -p "$control" ]] || unlink "$control"
        done
        rmdir -- "$resource_control_dir"
        resource_control_dir=
    fi
    resource_jobs=()
    resource_fds=()
    return "$result"
}

start_resource_collectors() {
    local index host fd command output deadline header sample
    local default_remote_collector="${RESOURCE_REMOTE_COLLECTOR:-script/collect_resources.py}"
    local RESOURCE_REMOTE_COLLECTOR
    local -a RESOURCE_TARGET_ARGS launch
    [[ ${#RESOURCE_HOSTS[@]} -gt 0 ]] || return 0
    if (( BASH_VERSINFO[0] < 4 )); then
        echo 'Resource collection requires Bash 4 or newer' >&2
        return 1
    fi
    RESOURCE_RESULTS_DIR="${RESOURCE_OUTPUT_DIR:-results}"
    mkdir -p -- "$RESOURCE_RESULTS_DIR" || return 1
    python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" events "$RESOURCE_RESULTS_DIR/events.csv" || return 1
    resource_control_dir=$(mktemp -d "$RESOURCE_RESULTS_DIR/.resource-control.XXXXXXXX") || return 1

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
        output="$RESOURCE_RESULTS_DIR/resources-$RUN_ID-$index.csv"
        if ! (set -o noclobber; : > "$output"); then
            echo "Cannot create resource CSV: $output" >&2
            return 1
        fi
        mkfifo "$resource_control_dir/control-$index" || return 1
        exec {fd}<>"$resource_control_dir/control-$index" || return 1
        resource_fds+=("$fd")
        if [[ "$host" == local ]]; then
            launch=(bash -c "$wrapper" bash "$RESOURCE_SCRIPT_DIR/collect_resources.py"
                --output - --interval "${RESOURCE_INTERVAL:-1}"
                --epoch-size-ms "${MONITORING_EPOCH_SIZE:-1000}" "${RESOURCE_TARGET_ARGS[@]}")
        else
            printf -v command '%q ' bash -c "$wrapper" bash \
                "$RESOURCE_REMOTE_COLLECTOR" \
                --output - --interval "${RESOURCE_INTERVAL:-1}" \
                --epoch-size-ms "${MONITORING_EPOCH_SIZE:-1000}" "${RESOURCE_TARGET_ARGS[@]}"
            launch=(ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5
                -o ServerAliveCountMax=2 -- "$host" "$command")
        fi
        (
            set -o pipefail
            "${launch[@]}" <&"$fd" 2>&1 >"$output" |
                python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" diagnostics \
                    "$RESOURCE_RESULTS_DIR/collector.log" "$RUN_ID" "$host"
        ) &
        resource_jobs[index]=$!
        deadline=$((SECONDS + 15))
        until { IFS= read -r header && IFS= read -r sample; } < "$output" 2>/dev/null; do
            if (( SECONDS >= deadline )) || ! kill -0 "${resource_jobs[index]}" 2>/dev/null; then
                echo "No resource samples from $host. See $RESOURCE_RESULTS_DIR/collector.log" >&2
                return 1
            fi
            sleep 0.1
        done
    done
}

resource_event() {
    [[ ${#resource_jobs[@]} -gt 0 ]] || return 0
    python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" events \
        "$RESOURCE_RESULTS_DIR/events.csv" "$RUN_ID" "$1" "${2:-}"
}
