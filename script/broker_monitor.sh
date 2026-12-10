#!/usr/bin/env bash
# Run on the broker host. stdin closes when the controller disconnects.
monitor_dir=$1
output_dir=$2
run_id=$3
host=$4
interval=$5
epoch=$6
shift 6
sampling=(--output - --interval "$interval" --epoch-size-ms "$epoch")
run_log="$monitor_dir/resource_run_log.py"
events_file="$output_dir/events.csv"
diagnostics_file="$output_dir/collector.log"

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

host_job= target_job= samples_job= diagnostics_job=
samples_connected=0 diagnostics_connected=0
stop_monitor() {
    local result=$? job fifo
    trap '' HUP TERM
    for job in "$host_job" "$target_job"; do
        [[ -z "$job" ]] || kill -TERM "$job" 2>/dev/null || :
    done
    [[ -z "$target_job" ]] || wait "$target_job" || :
    [[ -z "$host_job" ]] || wait "$host_job" || result=1
    if (( samples_connected )); then
        exec 4>&-
        wait "$samples_job" || result=1
    elif [[ -n "$samples_job" ]]; then
        kill -TERM "$samples_job" 2>/dev/null || :
        wait "$samples_job" || :
    fi
    if (( diagnostics_connected )); then
        exec 2>&3 3>&-
        wait "$diagnostics_job" || result=1
    elif [[ -n "$diagnostics_job" ]]; then
        kill -TERM "$diagnostics_job" 2>/dev/null || :
        wait "$diagnostics_job" || :
    fi
    for fifo in "$samples_fifo" "$diagnostics_fifo"; do
        [[ ! -p "$fifo" ]] || unlink "$fifo"
    done
    rmdir -- "$monitor_temp" || result=1
    exit "$result"
}

mkdir -p -- "$output_dir" || exit 1
: >> "$diagnostics_file" || exit 1
monitor_temp=$(mktemp -d "${TMPDIR:-/tmp}/resource-monitor.XXXXXXXX") || exit 1
samples_fifo="$monitor_temp/samples"
diagnostics_fifo="$monitor_temp/diagnostics"
trap stop_monitor EXIT
trap 'exit 1' HUP TERM
mkfifo "$samples_fifo" "$diagnostics_fifo" || exit 1

# Keep sample data and diagnostics on this host. Stdout carries startup status.
python3 "$run_log" diagnostics "$diagnostics_file" "$run_id" "$host" < "$diagnostics_fifo" &
diagnostics_job=$!
exec 3>&2 2>"$diagnostics_fifo" || exit 1
diagnostics_connected=1
python3 "$run_log" events "$events_file" || exit 1
python3 "$run_log" samples "$output_dir" "$run_id" < "$samples_fifo" &
samples_job=$!
exec 4>"$samples_fifo" || exit 1
samples_connected=1

python3 "$monitor_dir/collect_resources.py" "${sampling[@]}" --stream-name host >&4 &
host_job=$!
monitor_broker "$@" >&4 &
target_job=$!

while IFS=$'\t' read -r request timestamp event car_count; do
    case "$request" in
        stop) break ;;
        event) python3 "$run_log" events "$events_file" "$run_id" "$timestamp" "$event" "$car_count" || exit 1 ;;
    esac
done
