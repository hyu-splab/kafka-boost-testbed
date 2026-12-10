# Script Documentation

## Overview

This document provides detailed information about the experiment orchestration scripts located in the `script/` directory. These scripts are used to automate the execution of the static and dynamic V2X experiments described in the main `README.md`.

### Configuration Precedence

The scripts use a three-tiered configuration system, applied in the following order of precedence:

1.  **Command-line arguments**: Highest precedence. Any option passed directly to the script will override other settings.
2.  **Configuration file**: A configuration file (specified with the `--config` option) can be used to set values. These values override the script's defaults.
3.  **Default values**: The scripts contain default values for all options, which are used if no other configuration is provided.

It is recommended to use a configuration file for fixed settings that do not change between runs, such as broker addresses and component paths.

## Common Configuration Options

The following options are common to both `static_v2x_expr.sh` and `dynamic_v2x_expr.sh` (and their `_light` variants).

### Broker and Script Settings
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--config <path>` | - | Path to a configuration file containing `KEY="VALUE"` pairs. | `""` |
| `--kafka-broker <host:port>` | `KAFKA_BROKER` | Address of the Kafka broker. | `127.0.0.1:9092` |
| `--mqtt-broker <host:port>` | `MQTT_BROKER` | Address of the MQTT broker. | `127.0.0.1:1883` |
| `--kafka-bin-path <path>` | `KAFKA_BIN_PATH` | Path to Kafka binary directory (containing `kafka-consumer-groups.sh`). | `./kafka/bin` |
| `--common-script-root <path>`| `COMMON_SCRIPT_ROOT` | Root directory where common helper scripts are located. | `.` |
| `--terminate-timeout <sec>` | `TERMINATE_TIMEOUT` | Timeout in seconds to wait before force-killing background processes. | `60` |
| `--start-guard-time <sec>` | `START_GUARD_TIME` | Guard time in seconds before starting producer. | `3` |
| `--end-guard-time <sec>` | `END_GUARD_TIME` | Guard time in seconds before starting producer. | `35` |
| `-v`, `--verbose` | `VERBOSE` | Enable verbose output. | `0` |

### Connector Settings
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--connector-host <user@host>` | `CONNECTOR_HOST` | Remote host for executing the Connector. | `""` |
| `--connector-root <path>` | `CONNECTOR_ROOT` | Root directory where the Connector is located. | `./connector` |
| `--connector-exec <path>` | `CONNECTOR_EXEC` | Path to the Connector executable. | `{connector-root}/bin/v2x_expr_mqtt_kafka_connector` |

### Load Consumer Settings (Load Generation)
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--load-consumer-host <host>` | `LOAD_CONSUMER_HOST` | Remote host for Load Consumers. | `""` |
| `--load-consumer-root <path>` | `LOAD_CONSUMER_ROOT` | Root directory for Load Consumers. | `./client` |
| `--load-consumer-exec <path>` | `LOAD_CONSUMER_EXEC` | Path to the Load Consumer executable. | `{load-consumer-root}/bin/v2x_expr_consumer` |
| `--load-consumer-poll-timeout <ms>` | `LOAD_CONSUMER_POLL_TIMEOUT` | Poll timeout in milliseconds for Load Consumer. | `100` |

### Measurement Consumer Settings (Metric Gathering)
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--measure-consumer-host <host>`| `MEASURE_CONSUMER_HOST`| Remote host for Measurement Consumers. | `""` |
| `--measure-consumer-root <path>`| `MEASURE_CONSUMER_ROOT`| Root directory for Measurement Consumers. | `./client` |
| `--measure-consumer-exec <path>`| `MEASURE_CONSUMER_EXEC`| Path to the Measurement Consumer executable. | `{measure-consumer-root}/bin/v2x_expr_consumer` |
| `--measure-consumer-poll-timeout <ms>` | `MEASURE_CONSUMER_POLL_TIMEOUT` | Poll timeout in milliseconds for Measure Consumer. | `0` |

### Producer Settings
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--producer-host <host>` | `PRODUCER_HOST` | Remote host for Producers. | `""` |
| `--producer-root <path>` | `PRODUCER_ROOT` | Root directory for Producers. | `./client` |
| `--producer-exec <path>` | `PRODUCER_EXEC` | Path to the Producer executable. | `{producer-root}/bin/v2x_expr_mqtt_producer` |

### Experiment Behavior Options
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--interval-noise-rate <f>` | `INTERVAL_NOISE_RATE` | Std. dev. of noise for producer interval (Non-light scripts). | `0.0` |
| `--producer-wakeup-interval <ms>`| `PRODUCER_WAKEUP_INTERVAL`| Wakeup interval for light producer (Light scripts only). | `5` |
| `--producer-spread-time <ms>`| `PRODUCER_SPREAD_TIME`| Total time to spread producer starts. | `100` |
| `--producer-spread-interval <ms>`| `PRODUCER_SPREAD_INTERVAL`| Interval between producer starts. | `5` |
| `--monitoring-epoch-size <ms>` | `MONITORING_EPOCH_SIZE` | Epoch size for calculating statistics. | `1000.0` |

## `static_v2x_expr.sh` / `static_v2x_expr_light.sh`

These scripts run the static V2X experiment. They iterate through a list of fixed client counts (`--num-car`), running a complete test for each count.

The THOR variants, `static_v2x_expr_with_thor.sh` and
`static_v2x_expr_with_thor_light.sh`, also support these options.

### Script-Specific Options
| Option | Config Key | Description | Default |
|---|---|---|---|
| `-d`, `--duration <sec>` | `DURATION` | The duration in seconds for each test run. | `100` |
| `--num-car <n1,n2,...>` | `NUM_CAR` | A comma-separated list of car counts to test. | `(10)` |
| `--load-progress-log` | `LOAD_PROGRESS_LOG` | Enable the load consumer progress log. Set the config key to `1` to enable it from a config file. | `0` |
| `--load-progress-interval <sec>` | `LOAD_PROGRESS_INTERVAL` | Interval in seconds for the load consumer progress log. | `1` |

The progress log is written to `$LOAD_CONSUMER_OUT/load-progress-<run_id>.log`
on the load consumer host. Each block reports the Unix start time, received
and cumulative counts, and the number of clients that received a message out
of those assigned to each service. `Partial=1` marks an interval only partly
covered by the run.

For standalone `v2x_expr_consumer` or `v2x_expr_with_thor_consumer` runs, pass
`--progress-log <path>` and optionally `--progress-interval <seconds>`. With
`--no-log`, the consumer skips latency statistics, latency CSVs, and
per-epoch CSVs.

## `dynamic_v2x_expr.sh` / `dynamic_v2x_expr_light.sh`

These scripts run the dynamic V2X experiment, simulating scaling up and down.

### Script-Specific Options
| Option | Config Key | Description | Default |
|---|---|---|---|
| `--step-cars <n1,n2,...>` | `STEP_CARS` | A comma-separated list of car counts for scaling steps. | `(10,20...120)` |
| `--step-interval <sec>` | `STEP_INTERVAL`| Interval between scaling steps. | `20` |
| `--final-hold <sec>` | `FINAL_HOLD` | Duration to hold at peak load. | `20` |

## Broker resource collection

Set these variables in the Bash file passed to `--config` to collect
broker-host CPU and memory, broker-process CPU and RSS, and JVM heap usage
during static or dynamic experiments, including light variants.

```bash
BROKER_SERVER_HOST="lab@broker01"
BROKER_MONITOR_DIR="/opt/kafka-boost-testbed/script"
BROKER_TARGET_ARGS=(--target-arg kafka.Kafka --target-arg config/server.properties)
RESOURCE_INTERVAL=1
RESOURCE_OUTPUT_DIR=results
```

Set `BROKER_SERVER_HOST=local` for local collection or leave it empty to
disable collection. For SSH, use a noninteractive login and deploy
`broker_monitor.sh`, `resolve_target_pid.py`, `collect_resources.py`,
`collect_jvm_heap.py`, and `resource_run_log.py` together under
`BROKER_MONITOR_DIR`. The default is the local script directory for `local`
and `script` relative to the remote login directory for SSH. Use Python 3.7 or
newer on both hosts and Bash 4 or newer on the control host. The broker host
needs Bash and access to the broker's HotSpot counters via `jstat` on its PATH.

The default broker selector is `--target-arg kafka.Kafka`. Add the exact
configuration-file argument when multiple brokers share the host. You can
also use `--target-unit UNIT`, `--target-pid-file PATH`, or `--target-pid PID`.
The two broker collectors share a resolved PID. Dynamic selectors can
follow a restarted broker. A literal PID tracks one process identity.
PID lookup and JVM sampling errors are recorded in `collector.log`.

The broker host writes `host-<run_id>.csv`, `broker-<run_id>.csv`, and
`jvm-heap-<run_id>.csv` under `RESOURCE_OUTPUT_DIR` and appends to
`events.csv` and `collector.log` in the same directory. Use an absolute broker
path to choose a destination. Relative paths, including the default `results`,
are resolved from the remote login directory over SSH and from the experiment's
working directory when `BROKER_SERVER_HOST=local`.

Each sample includes `SecondEpoch`,
using the same bucket width as the measurement consumer, and the exact
Unix millisecond timestamp. Synchronize clocks across experiment hosts
before comparing results. The first CPU value is empty until a second
sample is available. `target_cpu_pct` uses one logical CPU as 100%.
`target_cpu_host_pct` is the target's share of the total CPU time across
all logical CPUs on the broker host, including idle CPU time.
