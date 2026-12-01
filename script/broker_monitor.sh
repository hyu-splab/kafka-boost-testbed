#!/usr/bin/env bash
# Run on the broker host. stdin closes when the controller disconnects.
monitor_dir=$1
shift
interval=$1
epoch=$2
shift 2
sampling=(--output - --interval "$interval" --epoch-size-ms "$epoch")

monitor_broker() {
    local pid= heap_job= broker_job= identity= previous= diagnostic= sleep_job= fixed=0
    [[ $1 != --target-pid && $1 != --target-pid=* ]] || fixed=1
    stop_broker() {
        local job
        for job in "$broker_job" "$heap_job"; do
            [[ -z "$job" ]] || kill -TERM "$job" 2>/dev/null
        done
        for job in "$broker_job" "$heap_job"; do
            [[ -z "$job" ]] || wait "$job" 2>/dev/null
        done
        return 0
    }
    trap '[[ -z "$sleep_job" ]] || kill "$sleep_job" 2>/dev/null; stop_broker; exit 0' TERM
    while true; do
        if identity=$(python3 "$monitor_dir/resolve_target_pid.py" --with-start-ticks "$@" 2>&1); then
            diagnostic=
            if [[ $identity != "$previous" ]]; then
                stop_broker
                [[ $fixed == 0 || -z "$previous" ]] || break
                read -r pid _ <<< "$identity"
                python3 "$monitor_dir/collect_resources.py" "${sampling[@]}" --target-pid "$pid" \
                    --stream-name broker &
                broker_job=$!
                python3 "$monitor_dir/collect_jvm_heap.py" "${sampling[@]}" --target-pid "$pid" \
                    --stream-name jvm-heap &
                heap_job=$!
                previous=$identity
            fi
        else
            if [[ "$identity" != "$diagnostic" ]]; then
                printf 'Broker PID lookup: %s\n' "$identity" >&2
                diagnostic=$identity
            fi
            stop_broker
            [[ $fixed == 0 || -z "$previous" ]] || break
            previous=
            broker_job= heap_job=
        fi
        sleep "$interval" &
        sleep_job=$!
        wait "$sleep_job"
        sleep_job=
    done
}

python3 "$monitor_dir/collect_resources.py" "${sampling[@]}" --stream-name host &
host_job=$!
monitor_broker "$@" &
target_job=$!
stop_monitor() {
    kill -TERM "$host_job" "$target_job" 2>/dev/null || :
    wait "$target_job" 2>/dev/null || :
    wait "$host_job"
}
trap 'stop_monitor; exit $?' TERM
IFS= read -r request || :
stop_monitor
