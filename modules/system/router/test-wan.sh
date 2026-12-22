#!/usr/bin/env bash
# Offline controller checks. No system routes, firewall or network access.
set -euo pipefail
source "$(dirname "$0")/wan.sh"
trap 'if [[ $- == *e* ]]; then echo "Failed at line $LINENO" >&2; fi' ERR
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

WAN=wan0
FIBER_SOURCE=192.0.2.2 FIBER_GATEWAY=192.0.2.1
LTE_SOURCE=198.51.100.2 LTE_GATEWAY=198.51.100.1
TARGETS="203.0.113.1 203.0.113.2"
DNS_PROBES=yes
FAILURE_ROUNDS=3 RECOVERY_SECONDS=30
previous='{}' ticks=10000
observe() {
    fiber=$1 lte=$2
    previous=$(decide)
    [[ $(jq -r .preferred <<<"$previous") == "$3" ]]
    ticks=$((ticks + 100))
}

observe false false null
observe true true fiber
for up in false false true false false; do observe "$up" true fiber; done
observe false true lte
for _ in {1..25}; do observe true true lte; done
observe false true lte
for _ in {1..30}; do observe true true lte; done
observe true true fiber

# Stalls do not count as stable recovery or evidence of live paths.
ticks=$((ticks + 4000))
observe false true lte
observe true true lte
ticks=$((ticks + 4000))
observe true true lte
for expected in lte lte fiber; do observe true false "$expected"; done
for expected in fiber fiber null; do observe false false "$expected"; done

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
            if [[ ${broken-} != "$9" ]]; then
                echo '. 60 IN SOA ns.test. admin.test. 1 60 60 60 60'
            fi ;;
        ping)
            [[ $* == "ping -4 -n -c 1 -W 0.8 -I $9 ${10}" ]] || return 1
            touch "$tmp/$9-${10}"
            # All targets must have started before any can succeed.
            for _ in {1..100}; do
                files=("$tmp"/*-203.0.113.*)
                if (( ${#files[@]} == 4 )); then break; fi
                command sleep 0.01
            done
            [[ ${#files[@]} == 4 && ${10} == 203.0.113.1 && ($9 == "$LTE_SOURCE" || $allow_fiber == yes) ]] ;;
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
sleep() { exit 0; }
RUNTIME_DIRECTORY=$tmp
firewall=yes allow_fiber=no step=1
for broken in +notcp +tcp; do
    if dns_answer "$LTE_SOURCE" 203.0.113.1 "$broken"; then exit 1; fi
done
unset broken
flush="flush map inet router preferred"
for path in fiber lte; do
    if [[ $path == fiber ]]; then mark=101; gateway=$FIBER_GATEWAY; src=$FIBER_SOURCE
    else mark=102; gateway=$LTE_GATEWAY; src=$LTE_SOURCE; fi
    apply "$path"
    [[ $(<"$tmp/ip") == "ip -4 route replace default via $gateway dev wan0 src $src proto 186 metric 55" ]]
    [[ $(<"$tmp/nft") == "$flush"$'\n'"add element inet router preferred { 0 : $mark }" ]]
done
route_error='No such process' main --withdraw
[[ $(<"$tmp/nft") == "$flush" ]]
if route_error='Operation not permitted' main --withdraw 2>/dev/null; then exit 1; fi
rm "$tmp/ip"
if firewall=no main --withdraw; then exit 1; fi
[[ $(<"$tmp/ip") == 'ip -4 route del default proto 186 metric 55' ]]

# Run each iteration as a fresh service, preserving only its applied state.
(main)
jq -e '.preferred == "lte" and (.paths.fiber.healthy | not)' "$tmp/status.json" >/dev/null
allow_fiber=yes
(main)
jq -e '.preferred == "lte" and .paths.fiber.healthy' "$tmp/status.json" >/dev/null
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
echo "WAN controller checks passed"
