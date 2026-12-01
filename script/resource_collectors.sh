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
    local host="${BROKER_SERVER_HOST:-}"
    [[ -n "$host" ]] || return 0
    if (( BASH_VERSINFO[0] < 4 )); then
        echo 'Resource collection requires Bash 4 or newer' >&2
        return 1
    fi
    local monitor_dir="${BROKER_MONITOR_DIR:-script}" command output deadline header sample fd
    local -a launch selectors
    selectors=("${BROKER_TARGET_ARGS[@]}")
    if [[ ${#selectors[@]} -eq 0 ]]; then
        selectors=(--target-arg kafka.Kafka)
    fi
    RESOURCE_RESULTS_DIR="${RESOURCE_OUTPUT_DIR:-results}"
    mkdir -p -- "$RESOURCE_RESULTS_DIR" || return 1
    python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" events "$RESOURCE_RESULTS_DIR/events.csv" || return 1
    local prefix
    for prefix in host broker jvm-heap; do
        if [[ -e "$RESOURCE_RESULTS_DIR/$prefix-$RUN_ID.csv" ]]; then
            echo "Resource CSV already exists for $RUN_ID" >&2
            return 1
        fi
    done
    resource_control_dir=$(mktemp -d "$RESOURCE_RESULTS_DIR/.resource-control.XXXXXXXX") || return 1
    mkfifo "$resource_control_dir/control-broker" || return 1
    exec {fd}<>"$resource_control_dir/control-broker" || return 1
    resource_fds+=("$fd")
    if [[ "$host" == local ]]; then
        monitor_dir="${BROKER_MONITOR_DIR:-$RESOURCE_SCRIPT_DIR}"
    fi
    launch=(bash "$monitor_dir/broker_monitor.sh" "$monitor_dir")
    launch+=("${RESOURCE_INTERVAL:-1}" "${MONITORING_EPOCH_SIZE:-1000}" "${selectors[@]}")
    if [[ "$host" != local ]]; then
        printf -v command '%q ' "${launch[@]}"
        launch=(ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5
            -o ServerAliveCountMax=2 -- "$host" "$command")
    fi
    (
        set -o pipefail
        { "${launch[@]}" <&"$fd" | python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" \
            samples "$RESOURCE_RESULTS_DIR" "$RUN_ID"; } 2>&1 |
            python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" diagnostics \
                "$RESOURCE_RESULTS_DIR/collector.log" "$RUN_ID" "$host"
    ) &
    resource_jobs+=("$!")
    output="$RESOURCE_RESULTS_DIR/host-$RUN_ID.csv"
    deadline=$((SECONDS + 15))
    until [[ -f "$output" ]] && { IFS= read -r header && IFS= read -r sample; } < "$output"; do
        if (( SECONDS >= deadline )) || ! kill -0 "${resource_jobs[0]}" 2>/dev/null; then
            echo "No resource samples from $host. See $RESOURCE_RESULTS_DIR/collector.log" >&2
            return 1
        fi
        sleep 0.1
    done
}

resource_event() {
    [[ ${#resource_jobs[@]} -gt 0 ]] || return 0
    python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" events \
        "$RESOURCE_RESULTS_DIR/events.csv" "$RUN_ID" "$1" "${2:-}"
}
