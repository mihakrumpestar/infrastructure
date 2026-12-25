#!/usr/bin/env bash
# Only select new flows. Per-path policy tables keep probes and existing
# connections on their own gateways, even when the main default changes.
set -euo pipefail

declare -A sources gateways interfaces marks next_dns
load_paths() {
    local rows name source gateway interface mark
    rows=$(jq -er '.[] | [.name, .source, .gateway, .interface, .table] | @tsv' <<<"$UPLINKS")
    sources=() gateways=() interfaces=() marks=() next_dns=()
    while IFS=$'\t' read -r name source gateway interface mark; do
        sources[$name]=$source
        gateways[$name]=$gateway
        interfaces[$name]=$interface
        marks[$name]=$mark
        next_dns[$name]=0
    done <<<"$rows"
}

dns_answer() {
    local answer
    # +ignore disables dig's automatic UDP-to-TCP fallback. A zero exit
    # alone is also returned for SERVFAIL, so require a real SOA answer.
    answer=$(timeout -k 0.1 "$PROBE_TIMEOUT_SECONDS" dig -r -4 -b "$1" "@$2" . SOA "$3" \
        +time="$PROBE_TIMEOUT_SECONDS" +tries=1 +noedns +ignore +noall +answer 2>/dev/null) || return 1
    [[ $answer =~ ^\.[[:space:]]+[0-9]+[[:space:]]+IN[[:space:]]+SOA[[:space:]] ]]
}

probe() {
    local source=$1 target pid ok=false udp=false tcp=false
    local -a jobs=()
    local -a datagrams=() streams=()
    for target in "${probe_targets[@]}"; do
        # Give ping 200 ms to exit before its hard timeout.
        timeout -k 0.1 "$PROBE_TIMEOUT_SECONDS" ping -4 -n -c 1 \
            -W "$((PROBE_TIMEOUT_SECONDS - 1)).8" -I "$source" "$target" >/dev/null 2>&1 &
        jobs+=("$!")
        if [[ $2 == yes ]]; then
            dns_answer "$source" "$target" +notcp & datagrams+=("$!")
            dns_answer "$source" "$target" +tcp & streams+=("$!")
        fi
    done
    for pid in "${jobs[@]}"; do
        if wait "$pid"; then ok=true; fi
    done
    for pid in "${datagrams[@]}"; do
        if wait "$pid"; then udp=true; fi
    done
    for pid in "${streams[@]}"; do
        if wait "$pid"; then tcp=true; fi
    done
    [[ $ok == true && ($2 == no || ($udp == true && $tcp == true)) ]]
}

# /proc/uptime is monotonic, with two decimal places. Use centiseconds so
# a probe straddling a whole second cannot shorten the recovery hold.
clock() {
    local uptime
    read -r uptime _ </proc/uptime
    ticks=$((10#${uptime/./}))
}

# Arguments are the names that passed this round, not preference order.
decide() {
    jq -c --argjson now "$ticks" --argjson stale "$((STALE_SECONDS * 100))" --argjson uplinks "$UPLINKS" \
        --argjson limit "$FAILURE_ROUNDS" --argjson hold "$RECOVERY_SECONDS" --args '
        def update($ok):
            (if $ok then 0 else (.failedRounds // 0) + 1 end) as $misses |
            (if $ok then (.stableSince // $now) else null end) as $since |
            { healthy: ($ok or (.healthy == true and $misses < $limit)),
              failedRounds: $misses, stableSince: $since,
              stableSeconds: ((($now - ($since // $now)) / 100) | floor) };
        # A controller outage is not evidence of healthy paths. Retain the
        # previous preference only to avoid premature failback on restart.
        if .sampleTime == null or $now < .sampleTime or $now - .sampleTime >= $stale
        then .paths = {} else . end |
        .paths as $old |
        ($uplinks | map(.name)) as $names |
        .sampleTime = $now |
        # Rebuild from configuration so removed paths cannot survive reload.
        .paths = (reduce $names[] as $name ({};
            .[$name] = ($old[$name] | update($ARGS.positional | index($name) != null))
        )) |
        # A healthy incumbent yields only to a better, stable path. Without
        # one, take the best healthy path immediately or withdraw everything.
        (.preferred != null and .paths[.preferred].healthy) as $keep |
        .preferred = [
            $names[] as $name |
            select(.paths[$name].healthy and
                   (($keep | not) or $name == .preferred or .paths[$name].stableSeconds >= $hold)) |
            $name
        ][0]' "$@" <<<"$previous"
}

apply() {
    local choice=$1 error rc=0
    local -a owner=(proto 186 metric 55)
    local flush="flush map inet router preferred"
    if [[ $choice == none ]]; then
        # Always try both withdrawals, including during firewall reload.
        timeout 1 nft -f - <<<"$flush" || rc=1
        if ! error=$(timeout 1 ip -4 route del default "${owner[@]}" 2>&1); then
            if [[ $error != *"No such process"* ]]; then
                echo "Default withdrawal failed: $error" >&2
                rc=1
            fi
        fi
        return "$rc"
    fi
    [[ -n ${marks[$choice]-} ]] || return 1
    timeout 1 ip -4 route replace default via "${gateways[$choice]}" dev "${interfaces[$choice]}" \
        src "${sources[$choice]}" "${owner[@]}" || return 1
    # Renew the selector in one transaction, without a gap.
    timeout 1 nft -f - <<EOF
$flush
add element inet router preferred { 0 : ${marks[$choice]} }
EOF
}

round() {
    local start name check current choice
    local -A pids
    local -a passed=()
    clock
    start=$ticks
    # Limit periodic DNS traffic on healthy links. Recheck a failed path
    # every round so a cached failure cannot consume the failure budget.
    for name in "${!sources[@]}"; do
        check=no
        if [[ $DNS_PROBES == yes ]] && (( start >= next_dns[$name] )); then
            check=yes
            next_dns[$name]=$((start + DNS_PROBE_INTERVAL_SECONDS * 100))
        fi
        probe "${sources[$name]}" "$check" & pids[$name]=$!
    done
    for name in "${!pids[@]}"; do
        if wait "${pids[$name]}"; then
            passed+=("$name")
        else
            next_dns[$name]=0
        fi
    done
    clock
    # A slow probe cannot borrow the idle time between rounds.
    if (( ticks - start >= (PROBE_TIMEOUT_SECONDS + 2) * 100 )); then
        echo "Discarding stale WAN probe round" >&2
        return 1
    fi
    current=$(decide "${passed[@]}")
    choice=$(jq -er '.preferred // "none"' <<<"$current")
    apply "$choice"
    printf '%s\n' "$current" >"$status.new"
    mv -f "$status.new" "$status"
    if [[ $last != "$choice" ]]; then echo "WAN: $choice"; fi
    previous=$current
    last=$choice
    systemd-notify WATCHDOG=1
    clock
    local remaining=$((start + PROBE_INTERVAL_SECONDS * 100 - ticks))
    if (( remaining > 0 )); then
        printf -v delay '%d.%02d' "$((remaining / 100))" "$((remaining % 100))"
        sleep "$delay"
    fi
}

main() {
    if [[ ${1-} == --withdraw ]]; then
        apply none
        return
    fi
    read -ra probe_targets <<<"$TARGETS"
    load_paths
    status=$RUNTIME_DIRECTORY/status.json
    previous='{}'
    last=''
    if [[ -s $status ]]; then
        previous=$(jq -ce 'select(type == "object")' "$status") || previous='{}'
    fi
    while true; do round; done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
