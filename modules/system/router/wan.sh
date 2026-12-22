#!/usr/bin/env bash
# Only select new flows. The two policy tables keep probes and existing
# connections on their own gateways, even when the main default changes.
set -euo pipefail

dns_answer() {
    local answer
    # +ignore disables dig's automatic UDP-to-TCP fallback. A zero exit
    # alone is also returned for SERVFAIL, so require a real SOA answer.
    answer=$(timeout -k 0.1 1 dig -r -4 -b "$1" "@$2" . SOA "$3" \
        +time=1 +tries=1 +noedns +ignore +noall +answer 2>/dev/null) || return 1
    [[ $answer =~ ^\.[[:space:]]+[0-9]+[[:space:]]+IN[[:space:]]+SOA[[:space:]] ]]
}

probe() {
    local source=$1 target pid ok=false udp=false tcp=false
    local -a jobs=()
    local -a datagrams=() streams=()
    for target in "${targets[@]}"; do
        timeout -k 0.1 1 ping -4 -n -c 1 -W 0.8 -I "$source" "$target" >/dev/null 2>&1 &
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

decide() {
    jq -c --argjson now "$ticks" --argjson fiber "$fiber" --argjson lte "$lte" \
        --argjson limit "$FAILURE_ROUNDS" --argjson hold "$RECOVERY_SECONDS" '
        def update($ok):
            (if $ok then 0 else (.failedRounds // 0) + 1 end) as $misses |
            (if $ok then (.stableSince // $now) else null end) as $since |
            { healthy: ($ok or (.healthy == true and $misses < $limit)),
              failedRounds: $misses, stableSince: $since,
              stableSeconds: ((($now - ($since // $now)) / 100) | floor) };
        # A controller outage is not evidence of healthy paths. Retain the
        # previous preference only to avoid premature failback on restart.
        if .sampleTime == null or $now < .sampleTime or $now - .sampleTime >= 300
        then .paths = {} else . end |
        .sampleTime = $now |
        .paths.fiber |= update($fiber) |
        .paths.lte |= update($lte) |
        .preferred = (
            if .paths.fiber.healthy | not then
                if .paths.lte.healthy then "lte" else null end
            elif .preferred == "lte" and .paths.lte.healthy and
                 (($fiber | not) or .paths.fiber.stableSeconds < $hold) then "lte"
            else "fiber" end
        )' <<<"$previous"
}

apply() {
    local choice=$1 mark gateway source error rc=0
    local -a owner=(proto 186 metric 55)
    local flush="flush map inet router preferred"
    case "$choice" in
        fiber) mark=101; gateway=$FIBER_GATEWAY; source=$FIBER_SOURCE ;;
        lte)   mark=102; gateway=$LTE_GATEWAY; source=$LTE_SOURCE ;;
        none)
            # Always try both withdrawals, including during firewall reload.
            timeout 1 nft -f - <<<"$flush" || rc=1
            if ! error=$(timeout 1 ip -4 route del default "${owner[@]}" 2>&1); then
                if [[ $error != *"No such process"* ]]; then
                    echo "Default withdrawal failed: $error" >&2
                    rc=1
                fi
            fi
            return "$rc" ;;
        *) return 1 ;;
    esac
    timeout 1 ip -4 route replace default via "$gateway" dev "$WAN" src "$source" "${owner[@]}" || return 1
    # Renew the six-second selector in one transaction, without a gap.
    timeout 1 nft -f - <<EOF
$flush
add element inet router preferred { 0 : $mark }
EOF
}

round() {
    local start fiber_pid lte_pid fiber=false lte=false current choice check_fiber=no check_lte=no
    clock
    start=$ticks
    # Limit periodic DNS traffic on healthy links. Recheck a failed path
    # every round so a cached failure cannot consume the failure budget.
    if [[ $DNS_PROBES == yes ]]; then
        if (( start >= next_fiber )); then check_fiber=yes; fi
        if (( start >= next_lte )); then check_lte=yes; fi
    fi
    probe "$FIBER_SOURCE" "$check_fiber" & fiber_pid=$!
    probe "$LTE_SOURCE" "$check_lte" & lte_pid=$!
    if wait "$fiber_pid"; then fiber=true; fi
    if wait "$lte_pid"; then lte=true; fi
    if [[ $fiber == false ]]; then next_fiber=0
    elif [[ $check_fiber == yes ]]; then next_fiber=$((start + 500)); fi
    if [[ $lte == false ]]; then next_lte=0
    elif [[ $check_lte == yes ]]; then next_lte=$((start + 500)); fi
    clock
    if (( ticks - start >= 300 )); then
        echo "Discarding stale WAN probe round" >&2
        return 1
    fi
    current=$(decide)
    choice=$(jq -er '.preferred // "none"' <<<"$current")
    apply "$choice"
    printf '%s\n' "$current" >"$status.new"
    mv -f "$status.new" "$status"
    if [[ $last != "$choice" ]]; then echo "WAN: $choice"; fi
    previous=$current
    last=$choice
    systemd-notify WATCHDOG=1
    clock
    local remaining=$((start + 100 - ticks))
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
    read -ra targets <<<"$TARGETS"
    next_fiber=0 next_lte=0
    status=$RUNTIME_DIRECTORY/status.json
    previous='{}'
    last=''
    if [[ -s $status ]]; then
        previous=$(jq -ce 'select(type == "object")' "$status") || previous='{}'
    fi
    while true; do round; done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
