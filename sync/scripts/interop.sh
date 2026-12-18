#!/bin/bash
# Transport-level interop over 127.0.0.1 TLS 1.3 between the Swift peer and the Kotlin :peer, both directions
# (TLS, pinning, pairing and codecs through a fake exchange; the session engine is covered by the apps' sync-interop)
# (make interop). Usage: scripts/interop.sh <swift-peer> <kotlin-peer>
# Pins are exchanged through files (trust command) or by pairing (QR or code). Prints one line per check.
set -u -o pipefail

SWIFT_PEER=$1
KOTLIN_PEER=$2
# Work directories (state, keys, outputs) stay under the ignored .build/interop for inspection.
WORK="$(cd "$(dirname "$0")/.." && pwd)/.build/interop/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$WORK"
trap 'kill $(jobs -p) 2>/dev/null' EXIT
FAILED=0
PASSED=0

check() { # name, condition result (0 = ok)
	if [ "$2" -eq 0 ]; then PASSED=$((PASSED + 1)); echo "ok   $1"; else FAILED=$((FAILED + 1)); echo "FAIL $1"; fi
}
has() { grep -Eq -- "$2" "$1"; }
count() { grep -c -- "$2" "$1" || true; }
value() { grep -m1 "^$2=" "$1" | cut -d= -f2-; }

# start_server <bin> <state> <out> <args…>: background serve, waits for "listening=true", sets EP and SPID.
start_server() {
	local bin=$1 state=$2 out=$3
	shift 3
	"$bin" serve --app libreta --state "$state" --host 127.0.0.1 --port "${PORT:-0}" --print-endpoint "$@" > "$out" 2>&1 &
	SPID=$!
	for _ in $(seq 1 200); do
		grep -q '^listening=true' "$out" 2>/dev/null && break
		sleep 0.05
	done
	EP=$(value "$out" endpoint)
}
wait_server() { # returns the server's exit status
	local status=0
	wait "$SPID" || status=$?
	return $status
}
stop_server() { kill "$SPID" 2>/dev/null; wait "$SPID" 2>/dev/null; }

docs() { # state, files…
	mkdir -p "$1/docs"
	echo "notebook from $1" > "$1/docs/$2"
	[ $# -ge 3 ] && head -c 700000 /dev/urandom > "$1/docs/$3"
	return 0
}

direction() { # server-bin client-bin label
	local S=$1 C=$2 L=$3 D="$WORK/$3"
	mkdir -p "$D"
	echo "== $L"

	# M06: pins exchanged through files; first sync then a repeat with zero bytes.
	docs "$D/srv" 11111111-1111-4111-8111-111111111111 22222222-2222-4222-8222-222222222222
	docs "$D/cli" 33333333-3333-4333-8333-333333333333
	local spin cpin
	spin=$("$S" identity --app libreta --state "$D/srv" | cut -d= -f2)
	cpin=$("$C" identity --app libreta --state "$D/cli" | cut -d= -f2)
	"$S" trust --app libreta --state "$D/srv" --pin "$cpin" > /dev/null
	"$C" trust --app libreta --state "$D/cli" --pin "$spin" > /dev/null
	start_server "$S" "$D/srv" "$D/serve1.out" --count 2
	"$C" connect --app libreta --state "$D/cli" --endpoint "$EP" --pin "$spin" > "$D/first.out" 2>&1
	check "$L first sync: client received both documents" "$(has "$D/first.out" 'received_bytes=70[0-9]{4} docs_received=2'; echo $?)"
	"$C" connect --app libreta --state "$D/cli" --endpoint "$EP" --pin "$spin" > "$D/repeat.out" 2>&1
	check "$L repeat: zero bytes both ways" "$(has "$D/repeat.out" 'sent_bytes=0 received_bytes=0 docs_received=0'; echo $?)"
	wait_server
	check "$L server exited cleanly" $?
	check "$L server received the client's document then nothing" "$([ "$(count "$D/serve1.out" 'docs_received=1')" = 1 ] && has "$D/serve1.out" 'sent_bytes=0 received_bytes=0'; echo $?)"
	cmp -s "$D/srv/docs/22222222-2222-4222-8222-222222222222" "$D/cli/docs/22222222-2222-4222-8222-222222222222"
	check "$L documents are byte-identical" $?

	# Wrong server pin: refused before any frame, UNAUTHORIZED.
	start_server "$S" "$D/srv" "$D/serve2.out" --count 1
	local bogus
	bogus=$(printf 'bogus' | shasum -a 256 | cut -d' ' -f1)
	"$C" connect --app libreta --state "$D/cli" --endpoint "$EP" --pin "$bogus" > "$D/wrong-server.out" 2>&1
	check "$L wrong server pin is UNAUTHORIZED (exit 3)" "$([ $? = 3 ] && has "$D/wrong-server.out" 'error=UNAUTHORIZED'; echo $?)"

	# Wrong client pin: the client reaches ready but gets no frame; the server never authenticates it.
	"$C" trust --app libreta --state "$D/stranger" --pin "$spin" > /dev/null
	"$C" connect --app libreta --state "$D/stranger" --endpoint "$EP" --pin "$spin" > "$D/wrong-client.out" 2>&1
	check "$L unknown client key is UNAUTHORIZED and never authenticated" \
		"$(has "$D/wrong-client.out" 'error=UNAUTHORIZED' && ! has "$D/wrong-client.out" authenticated && ! has "$D/serve2.out" authenticated; echo $?)"
	stop_server

	# Changed key for a known peer: same address, new key, refused.
	"$S" trust --app libreta --state "$D/srv-newkey" --pin "$cpin" > /dev/null
	start_server "$S" "$D/srv-newkey" "$D/serve3.out" --count 1
	"$C" connect --app libreta --state "$D/cli" --endpoint "$EP" --pin "$spin" > "$D/changed.out" 2>&1
	check "$L changed server key is refused as UNAUTHORIZED" "$([ $? = 3 ] && has "$D/changed.out" 'error=UNAUTHORIZED'; echo $?)"
	stop_server

	# M07: QR pairing, then a pinned session with no prompts.
	start_server "$S" "$D/qr-srv" "$D/qr-serve.out" --pair qr --count 2
	"$C" pair --app libreta --state "$D/qr-cli" --uri "$(value "$D/qr-serve.out" uri)" > "$D/qr-pair.out" 2>&1
	check "$L QR pairing succeeds with one approval per side" \
		"$(has "$D/qr-pair.out" "paired=$(value "$D/qr-serve.out" pin)" && [ "$(count "$D/qr-pair.out" prompt=)" = 1 ]; echo $?)"
	docs "$D/qr-srv" 44444444-4444-4444-8444-444444444444
	"$C" connect --app libreta --state "$D/qr-cli" --endpoint "$EP" --pin "$(value "$D/qr-serve.out" pin)" > "$D/qr-session.out" 2>&1
	check "$L pinned session after QR pairing, no prompts" \
		"$(has "$D/qr-session.out" 'docs_received=1' && ! has "$D/qr-session.out" prompt=; echo $?)"
	wait_server
	check "$L QR server paired once and prompted once" "$([ $? = 0 ] && [ "$(count "$D/qr-serve.out" prompt=)" = 1 ] && has "$D/qr-serve.out" paired=; echo $?)"

	# Rejecting on the scanning screen stores no pin on either side.
	start_server "$S" "$D/rej-srv" "$D/rej-serve.out" --pair qr --count 1
	"$C" pair --app libreta --state "$D/rej-cli" --uri "$(value "$D/rej-serve.out" uri)" --reject > "$D/rej-pair.out" 2>&1
	wait_server
	check "$L rejection pairs nobody" \
		"$(has "$D/rej-pair.out" 'error=PAIRING_rejected' && [ ! -s "$D/rej-cli/trust.json" ] && [ ! -s "$D/rej-srv/trust.json" ]; echo $?)"

	# Outside a pairing window an unknown key gets no metadata at all.
	start_server "$S" "$D/closed-srv" "$D/closed-serve.out" --count 1
	"$C" pair --app libreta --state "$D/closed-cli" --endpoint "$EP" --code > "$D/closed-pair.out" 2>&1
	check "$L no pairing outside the window, nothing disclosed" \
		"$(has "$D/closed-pair.out" 'error=UNAUTHORIZED' && ! has "$D/closed-pair.out" prompt= && ! has "$D/closed-serve.out" prompt=; echo $?)"
	stop_server

	# M08: code (SAS) pairing shows the same code on both sides, then a pinned session.
	start_server "$S" "$D/sas-srv" "$D/sas-serve.out" --pair code --count 2
	"$C" pair --app libreta --state "$D/sas-cli" --endpoint "$EP" --code > "$D/sas-pair.out" 2>&1
	sleep 0.2
	local ccode scode
	ccode=$(grep -m1 -o 'code=[0-9]*' "$D/sas-pair.out")
	scode=$(grep -m1 -o 'code=[0-9]*' "$D/sas-serve.out")
	check "$L SAS codes match ($ccode)" "$([ -n "$ccode" ] && [ "$ccode" = "$scode" ] && has "$D/sas-pair.out" paired=; echo $?)"
	"$C" connect --app libreta --state "$D/sas-cli" --endpoint "$EP" --pin "$(value "$D/sas-serve.out" pin)" > "$D/sas-session.out" 2>&1
	check "$L pinned session after SAS pairing, no prompts" "$(has "$D/sas-session.out" 'authenticated=true' && ! has "$D/sas-session.out" prompt=; echo $?)"
	wait_server
	check "$L SAS server exited cleanly" $?
}

direction "$SWIFT_PEER" "$KOTLIN_PEER" "swift-server-kotlin-client"
direction "$KOTLIN_PEER" "$SWIFT_PEER" "kotlin-server-swift-client"

echo "interop: $PASSED passed, $FAILED failed (outputs in $WORK)"
[ "$FAILED" -eq 0 ]
