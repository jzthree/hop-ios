#!/bin/sh
# Installs hop on the phone as soon as it can be reached (home Wi-Fi or a
# cable). Jian, 2026-12-29: "when i am back to home wifi always install".
#
#   make -s install-when-home     # returns at once; the waiter runs on
#
# One waiter at a time: a second call while one waits does nothing, and the
# waiter installs whatever is checked out when the phone appears, so several
# commits made while the phone is away go on together. It gives up after
# seven days. Its log: build/install-waiter.log.
cd "$(dirname "$0")/.." || exit 1
DEVICE="${DEVICE:-FA720813-48B6-5E57-984D-C76733368A9D}"
mkdir -p build
PIDFILE=build/install-waiter.pid
LOG=build/install-waiter.log

if [ -z "$1" ]; then
	if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
		echo "already waiting for the phone (pid $(cat "$PIDFILE")); it will install the newest commit"
		exit 0
	fi
	nohup "$0" --wait >>"$LOG" 2>&1 </dev/null &
	echo "waiting for the phone (pid $!); log: $LOG"
	exit 0
fi

stamp() { date '+%Y-%m-%d %H:%M:%S'; }

# devicectl reports "unavailable" while the phone is away; on the same
# network or a cable it says "disconnected" (reachable, no tunnel yet) or
# "connected".
reachable() {
	j=$(mktemp) || return 1
	xcrun devicectl list devices --json-output "$j" >/dev/null 2>&1
	state=$(python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
for x in d["result"]["devices"]:
    if x.get("identifier")==sys.argv[2]: print(x.get("connectionProperties",{}).get("tunnelState",""))' "$j" "$DEVICE" 2>/dev/null)
	rm -f "$j"
	[ -n "$state" ] && [ "$state" != "unavailable" ]
}

if [ "$1" = "--check" ]; then
	reachable && echo reachable || echo away
	exit 0
fi

echo $$ >"$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT

echo "$(stamp) waiting for the phone (commit $(git rev-parse --short HEAD))"
end=$(($(date +%s) + 7 * 86400))
while [ "$(date +%s)" -lt "$end" ]; do
	if reachable; then
		echo "$(stamp) phone reachable; installing $(git rev-parse --short HEAD)"
		out=$(make -s install 2>&1)
		echo "$out" | grep -E "installed|relaunch|failed|error:" | sed 's/[A-Za-z0-9_-]\{40,\}/<r>/g'
		if echo "$out" | grep -q "^installed"; then
			echo "$(stamp) done"
			exit 0
		fi
		echo "$(stamp) not installed yet (phone locked?); trying again in 3 minutes"
		sleep 180
	else
		sleep 120
	fi
done
echo "$(stamp) gave up after seven days"
exit 1
