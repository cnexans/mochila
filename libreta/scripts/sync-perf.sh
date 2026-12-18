#!/usr/bin/env bash
# sync-perf: one generated PDF of SYNC_PERF_BYTES (default 200 MB) shared between two throwaway CLI libraries over
# 127.0.0.1 TLS, then one pen stroke. Prints wire bytes, peak RSS of both processes (/usr/bin/time -l) and elapsed time
# per session; fails if the stroke moves 64 KiB or more. The work directory is a mktemp directory left to the system's
# temp cleanup (its path is printed). Usage: scripts/sync-perf.sh <libreta binary>
set -euo pipefail
cli="${1:?usage: sync-perf.sh <libreta binary>}"
bytes="${SYNC_PERF_BYTES:-200000000}"
work="$(mktemp -d -t libreta-sync-perf)"
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
a="$work/a"
b="$work/b"
echo "sync-perf: work directory $work"

python3 -I - "$work/libro.pdf" "$bytes" <<'PY'
import os, sys
path, size = sys.argv[1], int(sys.argv[2])
out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
offsets = []
def obj(body):
    offsets.append(len(out))
    out.extend(b"%d 0 obj\n" % len(offsets) + body + b"\nendobj\n")
content = b"0 0 m 200 200 l S"
obj(b"<< /Type /Catalog /Pages 2 0 R >>")
obj(b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
obj(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>")
obj(b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream")
pad = max(0, size - 600)
obj(b"<< /Length %d >>\nstream\n" % pad + os.urandom(pad) + b"\nendstream")
xref = len(out)
table = "xref\n0 %d\n0000000000 65535 f \n" % (len(offsets) + 1) + "".join("%010d 00000 n \n" % o for o in offsets)
table += "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(offsets) + 1, xref)
out.extend(table.encode())
open(path, "wb").write(out)
PY

value() { grep -o "$1=[^ ]*" "$2" | head -1 | cut -d= -f2-; }
wait_for() {
    for _ in $(seq 400); do grep -q "^$1=" "$2" 2>/dev/null && return 0; sleep 0.05; done
    echo "sync-perf: no $1 in $2" >&2
    exit 1
}
rss() { awk '/maximum resident set size/ { printf "%d", $1 / 1048576 }' "$1"; }
now() { python3 -I -c 'import time; print(time.time())'; }

pa="$("$cli" sync enable --home "$a" | grep -o 'pin=[^ ]*' | cut -d= -f2)"
pb="$("$cli" sync enable --home "$b" | grep -o 'pin=[^ ]*' | cut -d= -f2)"
"$cli" import "$work/libro.pdf" --home "$a" > /dev/null
"$cli" sync pair --show-qr --home "$a" > "$work/qr.out" &
wait_for uri "$work/qr.out"
"$cli" sync pair --qr "$(value uri "$work/qr.out")" --home "$b" > /dev/null
wait
"$cli" sync grant --home "$a" --peer "$pb" --notebook libro > /dev/null
"$cli" sync approve --home "$b" --peer "$pa" > /dev/null

session() {
    local name="$1" start end
    /usr/bin/time -l "$cli" sync serve --home "$b" --timeout 900 > "$work/$name.serve" 2> "$work/$name.serve.time" &
    wait_for endpoint "$work/$name.serve"
    start="$(now)"
    /usr/bin/time -l "$cli" sync connect --home "$a" --endpoint "$(value endpoint "$work/$name.serve")" --peer "$pb" \
        --timeout 900 > "$work/$name.connect" 2> "$work/$name.connect.time"
    wait
    end="$(now)"
    echo "sync-perf $name pdf_bytes=$bytes wire_bytes=$(value bytes_out "$work/$name.connect")" \
        "sender_rss_mb=$(rss "$work/$name.connect.time") receiver_rss_mb=$(rss "$work/$name.serve.time")" \
        "elapsed_s=$(python3 -I -c "print(round($end - $start, 2))")"
}

session first
"$cli" new stroke libro --points "10,10;60,40;120,20" --home "$a" > /dev/null
session stroke
stroke_bytes="$(value bytes_out "$work/stroke.connect")"
if [ "$stroke_bytes" -le 0 ] || [ "$stroke_bytes" -ge 65536 ]; then
    echo "sync-perf: the stroke moved $stroke_bytes bytes" >&2
    exit 1
fi
