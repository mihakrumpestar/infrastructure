#!/usr/bin/env bash
# Offline controller checks. No system routes, firewall or network access.
set -euo pipefail
source "$(dirname "$0")/wan.sh"
trap 'if [[ $- == *e* ]]; then echo "Failed at line $LINENO" >&2; fi' ERR
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

WAN=wan0
UPLINKS='[
    {"name":"z-main","table":703,"source":"192.0.2.2","gateway":"192.0.2.1"},
    {"name":"mid_2","table":27,"source":"198.51.100.2","gateway":"198.51.100.1"},
    {"name":"alpha","table":401,"source":"203.0.113.130","gateway":"203.0.113.129"}
]'
TARGETS="203.0.113.1 203.0.113.2"
DNS_PROBES=yes
FAILURE_ROUNDS=3 RECOVERY_SECONDS=30
previous='{}' ticks=10000
observe() {
    local expected=$1
    shift
    previous=$(decide "$@")
    [[ $(jq -r .preferred <<<"$previous") == "$expected" ]]
    ticks=$((ticks + 100))
}

# The first argument is the expected selection. Remaining names passed.
observe null
observe z-main mid_2 z-main
observe z-main mid_2
observe z-main mid_2
observe z-main mid_2 z-main
observe z-main mid_2
observe z-main mid_2
observe mid_2 mid_2
for _ in {1..25}; do observe mid_2 z-main mid_2; done
observe mid_2 mid_2
for _ in {1..30}; do observe mid_2 z-main mid_2; done
observe z-main z-main mid_2

# Stalls do not count as stable recovery or evidence of live paths.
ticks=$((ticks + 4000))
observe mid_2 mid_2
observe mid_2 z-main mid_2
ticks=$((ticks + 4000))
observe mid_2 z-main mid_2
for expected in mid_2 mid_2 z-main; do observe "$expected" z-main; done
for expected in z-main z-main null; do observe "$expected"; done

# Fail back via the intermediate path while the best path is still settling.
RECOVERY_SECONDS=3
observe alpha alpha
observe alpha alpha mid_2
observe alpha alpha mid_2 z-main
observe alpha alpha mid_2 z-main
observe mid_2 alpha mid_2 z-main
observe z-main alpha mid_2 z-main
# A dead incumbent does not hold up an immediate switch to a recovering path.
observe z-main alpha
observe z-main alpha
observe mid_2 alpha mid_2
for expected in mid_2 mid_2 alpha; do observe "$expected" alpha; done
RECOVERY_SECONDS=30

# Only mocked commands are reachable through the controller's timeout calls.
timeout() {
    if [[ $1 == -k ]]; then
        [[ $2 == 0.1 ]] || return 1
        shift 2
    fi
    [[ $1 == 1 ]] || return 1
    shift
    case $1 in
        dig)
            [[ $* == "dig -r -4 -b $5 $6 . SOA $9 "* && $6 == @203.0.113.1 ]] || return 1
            echo "$9" >>"$tmp/$5.dns"
            if [[ ${broken-} != "$9" ]]; then
                echo '. 60 IN SOA ns.test. admin.test. 1 60 60 60 60'
            fi ;;
        ping)
            [[ $* == "ping -4 -n -c 1 -W 0.8 -I $9 ${10}" ]] || return 1
            touch "$probes/$9-${10}"
            # All targets must have started before any can succeed.
            for _ in {1..100}; do
                files=("$probes"/*-203.0.113.*)
                if (( ${#files[@]} == expected_pings )); then break; fi
                command sleep 0.01
            done
            [[ ${#files[@]} == "$expected_pings" && ${10} == 203.0.113.1 &&
                ($9 != 192.0.2.2 || $allow_main == yes) ]] ;;
        ip)
            echo "$*" >"$tmp/ip"
            if [[ -n ${route_error-} ]]; then echo "$route_error" >&2; return 2; fi ;;
        nft)
            [[ $* == 'nft -f -' ]] || return 1
            cat >"$tmp/nft"
            [[ $firewall == yes ]] ;;
        *) return 1 ;;
    esac
}
systemd-notify() { [[ $* == WATCHDOG=1 ]]; echo 1 >>"$tmp/notify"; }
clock() { ticks=$((ticks + step)); }
rounds=1
sleep() {
    rounds=$((rounds - 1))
    if (( rounds == 0 )); then exit 0; fi
    ticks=$((ticks + 100))
}
RUNTIME_DIRECTORY=$tmp
firewall=yes allow_main=no step=1
probes=$tmp/all
mkdir "$probes"
expected_pings=6
for broken in +notcp +tcp; do
    if dns_answer 198.51.100.2 203.0.113.1 "$broken"; then exit 1; fi
done
unset broken
flush="flush map inet router preferred"
load_paths
check_apply() {
    apply "$1"
    [[ $(<"$tmp/ip") == "ip -4 route replace default via $2 dev wan0 src $3 proto 186 metric 55" ]]
    [[ $(<"$tmp/nft") == "$flush"$'\n'"add element inet router preferred { 0 : $4 }" ]]
}
check_apply z-main 192.0.2.1 192.0.2.2 703
check_apply mid_2 198.51.100.1 198.51.100.2 27
check_apply alpha 203.0.113.129 203.0.113.130 401
route_error='No such process' main --withdraw
[[ $(<"$tmp/nft") == "$flush" ]]
if route_error='Operation not permitted' main --withdraw 2>/dev/null; then exit 1; fi
rm "$tmp/ip"
if firewall=no main --withdraw; then exit 1; fi
[[ $(<"$tmp/ip") == 'ip -4 route del default proto 186 metric 55' ]]

# Run each iteration as a fresh service, preserving only its applied state.
(main)
jq -e '.preferred == "mid_2" and (.paths["z-main"].healthy | not) and .paths.alpha.healthy' "$tmp/status.json" >/dev/null
allow_main=yes
(main)
jq -e '.preferred == "mid_2" and .paths["z-main"].healthy' "$tmp/status.json" >/dev/null
cp "$tmp/status.json" "$tmp/applied"
rm "$tmp/nft"
step=300
set +e
(set -e; main) 2>"$tmp/stale"
rc=$?
set -e
[[ $rc != 0 && ! -e $tmp/nft ]]
grep -qx 'Discarding stale WAN probe round' "$tmp/stale"
step=1 firewall=no
set +e
(set -e; main)
rc=$?
set -e
[[ $rc != 0 && -e $tmp/nft ]]
cmp "$tmp/status.json" "$tmp/applied"
[[ $(wc -l <"$tmp/notify") == 2 ]]

# A failed path retries both DNS transports each round. Healthy paths only
# probe DNS at startup and five seconds later, independently of the failure.
firewall=yes allow_main=no step=0
for src in "${sources[@]}"; do : >"$tmp/$src.dns"; done
(rounds=6 main)
[[ $(wc -l <"$tmp/192.0.2.2.dns") == 12 ]]
[[ $(wc -l <"$tmp/198.51.100.2.dns") == 4 ]]
[[ $(wc -l <"$tmp/203.0.113.130.dns") == 4 ]]

# Reload with just one uplink, dropping even the previous incumbent.
ticks=$(jq '.sampleTime + 100' "$tmp/status.json")
UPLINKS=$(jq -c '.[0:1]' <<<"$UPLINKS")
probes=$tmp/one
mkdir "$probes"
expected_pings=2
(main)
jq -e '.preferred == null and (.paths | keys) == ["z-main"]' "$tmp/status.json" >/dev/null
[[ $(<"$tmp/nft") == "$flush" ]]
[[ $(<"$tmp/ip") == 'ip -4 route del default proto 186 metric 55' ]]
allow_main=yes
(main)
jq -e '.preferred == "z-main" and .paths["z-main"].healthy' "$tmp/status.json" >/dev/null
[[ $(<"$tmp/nft") == "$flush"$'\n'"add element inet router preferred { 0 : 703 }" ]]
echo "WAN controller checks passed"
