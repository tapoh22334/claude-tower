#!/usr/bin/env bash
# shellcheck shell=bash
# transcript-schedules.sh - What a conversation set up that runs only while its
# claude does: scheduled prompts, wakeups, artifact watches (#271).
# Sourced by stop-done.sh.

# Schedules in transcript $1 that end with the process, into SCHEDULED (1/0).
# $2 = 1 leaves CronCreate out: the hook has told. A one-time schedule that has
# run still counts, for nothing in the transcript says it ran.
# Only the call itself counts. The tool's name also stands in the lists of
# tools, in the record of its result, and in whatever text quotes it.
SCHEDULED=0
transcript_schedules_set() {
    local jsonl="$1" skip_cron="${2:-0}" out line n t delay
    local cron=0 wake="" now
    local -A seen=() watched=()
    SCHEDULED=0
    out=$(LC_ALL=C grep -aE '"type":"tool_use","id":"[^"]+","name":"(CronCreate|CronDelete|ScheduleWakeup|[A-Za-z0-9_-]*__(un)?watch)"' "$jsonl" 2>/dev/null |
        LC_ALL=C grep -aoE '"type":"tool_use","id":"[^"]+","name":"(CronCreate|CronDelete|ScheduleWakeup|[A-Za-z0-9_-]*__(un)?watch)"|"delaySeconds":[0-9]+|"stop":true|"slug":"[^"]+"|"timestamp":"[^"]+"') || out=""
    while IFS= read -r line; do
        case "$line" in
            '"type":'*)
                n="${line##*\"name\":\"}"
                n="${n%\"}"
                t="${line#*\"id\":\"}"
                t="${t%%\"*}"
                if [[ -n "${seen[$t]+set}" ]]; then
                    n=""
                    continue
                fi
                seen[$t]=1
                case "$n" in
                    CronCreate) cron=$((cron + 1)) ;;
                    # Never below none: a deletion tried twice, or of nothing,
                    # must not hide the next one that is made.
                    CronDelete) cron=$((cron > 0 ? cron - 1 : 0)) ;;
                    # One watch per artifact, however often it is asked for.
                    *__watch) watched[-]=1 ;;
                    ScheduleWakeup)
                        wake="" delay=3600
                        ;;
                esac
                ;;
            '"slug":'*)
                t="${line#*:}"
                # A link and the bare id name the same artifact.
                [[ "$t" =~ [0-9a-f]{8}-[0-9a-f-]{27} ]] && t="${BASH_REMATCH[0]}"
                case "${n:-}" in
                    *__unwatch) unset "watched[$t]" ;;
                    *__watch)
                        unset "watched[-]"
                        watched[$t]=1
                        ;;
                esac
                n=""
                ;;
            '"delaySeconds":'*) [[ "${n:-}" == ScheduleWakeup ]] && delay="${line#*:}" ;;
            '"stop":true') [[ "${n:-}" == ScheduleWakeup ]] && delay=0 ;;
            '"timestamp":'*)
                [[ "${n:-}" == ScheduleWakeup ]] || continue
                t="${line#*:\"}"
                t=$(date -d "${t%\"}" +%s 2>/dev/null) || t=0
                if ((delay > 0 && t > 0)); then wake=$((t + delay + 300)); else wake=0; fi
                n=""
                ;;
        esac
    done <<<"$out"
    printf -v now '%(%s)T' -1
    if ((skip_cron)); then cron=0; fi
    if ((cron > 0 || ${#watched[@]} > 0)) || [[ -n "$wake" && "$wake" -gt "$now" ]]; then SCHEDULED=1; fi
}
