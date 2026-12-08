# Shared lifecycle for opt-in resource sampling.
RESOURCE_SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
resource_job=

stop_resource_collectors() {
    [[ -n "$resource_job" ]] || return 0
    local result=0
    send_resource_command stop || result=1
    wait "$resource_job" || result=1
    resource_job=
    if (( result )); then
        echo "Resource collector failed. See $resource_log_location" >&2
    fi
    return "$result"
}

send_resource_command() {
    [[ -n "${RESOURCE_MONITOR[1]:-}" ]] || return 1
    # Apply the coprocess redirection in this shell before launching Python.
    { python3 "$RESOURCE_SCRIPT_DIR/resource_run_log.py" "$@"; } >&"${RESOURCE_MONITOR[1]}"
}

start_resource_collectors() {
    local host="${BROKER_SERVER_HOST:-}"
    [[ -n "$host" ]] || return 0
    if (( BASH_VERSINFO[0] < 4 )); then
        echo 'Resource collection requires Bash 4 or newer' >&2
        return 1
    fi
    local monitor_dir="${BROKER_MONITOR_DIR:-script}" command response= deadline
    local output_dir="${RESOURCE_OUTPUT_DIR:-results}"
    local -a launch selectors
    selectors=("${BROKER_TARGET_ARGS[@]}")
    if [[ ${#selectors[@]} -eq 0 ]]; then
        selectors=(--target-arg kafka.Kafka)
    fi
    resource_log_location="$output_dir/collector.log"
    if [[ "$host" == local ]]; then
        monitor_dir="${BROKER_MONITOR_DIR:-$RESOURCE_SCRIPT_DIR}"
    else
        resource_log_location="$host:$resource_log_location"
    fi
    launch=(bash "$monitor_dir/broker_monitor.sh" "$monitor_dir" "$output_dir" "$RUN_ID" "$host")
    launch+=("${RESOURCE_INTERVAL:-1}" "${MONITORING_EPOCH_SIZE:-1000}" "${selectors[@]}")
    if [[ "$host" != local ]]; then
        printf -v command '%q ' "${launch[@]}"
        launch=(ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5
            -o ServerAliveCountMax=2 -- "$host" "$command")
    fi
    coproc RESOURCE_MONITOR { exec "${launch[@]}"; }
    resource_job=$!
    deadline=$((SECONDS + 15))
    while (( SECONDS < deadline )) && [[ -n "${RESOURCE_MONITOR[0]:-}" ]] &&
        IFS= read -r -t "$((deadline - SECONDS))" -u "${RESOURCE_MONITOR[0]}" response; do
        case "$response" in
            READY) return 0 ;;
            ERROR) break ;;
            *) printf 'Unexpected resource monitor output from %s: %s\n' "$host" "$response" >&2 ;;
        esac
    done

    echo "No resource samples from $host. See $resource_log_location" >&2
    if [[ "$response" == ERROR ]]; then
        send_resource_command stop || :
    else
        kill -TERM "$resource_job" 2>/dev/null || :
    fi
    wait "$resource_job" || :
    resource_job=
    return 1
}

resource_event() {
    [[ -n "$resource_job" ]] || return 0
    if ! send_resource_command send-event "$1" "${2:-}"; then
        echo "Could not send resource event $1. See $resource_log_location" >&2
        return 1
    fi
}
