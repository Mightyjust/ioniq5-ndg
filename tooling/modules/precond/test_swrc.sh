#!/bin/sh
# Host test of swrc-listen.sh (steering-wheel star key -> battery preconditioning). Runs anywhere with a POSIX sh:
#   sh test_swrc.sh [recording]
# recording = optional real log of the key recorder payload (lines "<uptime> <dbus-monitor line>"), e.g.
#   logs/<session>/u_micom_keys_record.sh.log  (recorded 2026-12-20 on an IONIQ 5 NE: 5 short presses, 3 long, 3 MODE)
# Nothing here touches D-Bus, CAN or the car: the classifier is fed text, "RUN start|stop" lines show what it would launch.
HERE="$(cd "$(dirname "$0")" && pwd)"; L="$HERE/swrc-listen.sh"
T=$(mktemp -d /tmp/swrc_test.XXXXXX) || exit 1
PASS=0; FAIL=0; OUT=""; RUNS=""
case "$T" in /tmp/swrc_test.??????) ;; *) echo "unexpected temp dir: [$T]"; exit 1;; esac
trap 'case "$T" in /tmp/swrc_test.??????) rm -f "$T"/fifo/* "$T"/* 2>/dev/null; rmdir "$T/fifo" "$T";; esac' EXIT

# one dbus-monitor signal in the recorder's format; $1 uptime, $2 payload
ev(){ printf '%s signal sender=:1.3 -> dest=(null destination) serial=1 path=/Can; interface=com.lge.car.micom.can; member=NotifyKeySWRCEvent\n%s    array of bytes [\n%s       %s\n%s    ]\n' "$1" "$1" "$1" "$2" "$1"; }
junk(){ printf '%s signal sender=org.freedesktop.DBus -> dest=:1.125 serial=2 path=/org/freedesktop/DBus; interface=org.freedesktop.DBus; member=NameAcquired\n%s    string ":1.125"\n' "$1" "$1"; }

# run <recording> <mode> [timer 0/1] [maps 0/1]  ->  $OUT (what it logged), $RUNS (what it would launch)
run(){ : > "$T/runs"; rm -f "$T/swrc-listener.log"
  OUT=$(SWRC_TEST_MODE=$2 SWRC_TEST_TIMER=${3:-0} SWRC_TEST_MAPS=${4:-0} SWRC_TEST_LOGDIR="$T" SWRC_TEST_OUT="$T/runs" sh "$L" --replay "$1" 2>&1)
  RUNS=$(tr '\n' ',' < "$T/runs" | sed 's/,$//'); }
is(){ if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1: expected [$3] got [$2]"; fi; }
n(){ printf '%s\n' "$OUT" | grep -c "$1"; }

# ---------------- clean short press ----------------
{ junk 300.00; ev 322.54 "02 01 ff"; ev 322.72 "02 02 ff"; } > "$T/short"
run "$T/short" 0;       is "short press, mode 0 (off): nothing launched" "$RUNS" ""
is "short press, mode 0: nothing logged" "$(n 'short press')" 0
run "$T/short" 1;       is "short press, mode 1 (log only): nothing launched" "$RUNS" ""
is "short press, mode 1: logged as would-start" "$(n 'LOG ONLY, it would start')" 1
run "$T/short" 2;       is "short press, mode 2 (on): start" "$RUNS" "RUN start"
run "$T/short" 2 1;     is "short press, timer running: stop" "$RUNS" "RUN stop"
run "$T/short" 1 1;     is "short press, mode 1, timer running: logged as would-stop" "$(n 'LOG ONLY, it would stop')" 1
run "$T/short" 2 0 1;   is "short press, Google Maps preconditioning active: nothing launched" "$RUNS" ""
is "short press, Maps active: says so" "$(n 'Google Maps preconditioning is active')" 1
run "$T/short" 2 1 1;   is "short press, own timer running AND Maps active: the own timer is stopped" "$RUNS" "RUN stop"

# ---------------- long press / other sequences: never an action ----------------
{ ev 10.00 "02 01 ff"; ev 10.76 "02 03 ff"; ev 11.60 "02 02 ff"; } > "$T/long";    run "$T/long" 2;  is "long press (02 03 after 0.76 s): no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 10.80 "02 04 ff"; ev 11.60 "02 02 ff"; } > "$T/long4";   run "$T/long4" 2; is "hold event 02 04: no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 11.50 "02 02 ff"; } > "$T/slow";                          run "$T/slow" 2;  is "held 1.5 s but no hold event: no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 10.60 "02 02 ff"; } > "$T/slowish";                       run "$T/slowish" 2; is "released after 0.60 s: still short" "$RUNS" "RUN start"
{ ev 10.00 "02 01 ff"; ev 10.71 "02 02 ff"; } > "$T/edge";                          run "$T/edge" 2;  is "released after 0.71 s: not short" "$RUNS" ""
{ ev 10.00 "02 02 ff"; } > "$T/relonly";                                            run "$T/relonly" 2; is "release without a press: no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 10.10 "07 01 ff"; ev 10.20 "02 02 ff"; } > "$T/mixed";    run "$T/mixed" 2; is "MODE pressed while the star is down: no action" "$RUNS" ""
{ ev 10.00 "07 01 ff"; ev 10.20 "07 02 ff"; } > "$T/mode";                          run "$T/mode" 2;  is "MODE alone: no action" "$RUNS" ""
{ ev 10.00 "05 01 ff"; ev 10.20 "05 02 ff"; ev 11.00 "02 01"; ev 11.20 "02 02"; ev 12.00 "02 01 00"; ev 12.20 "02 02 00"; } > "$T/other"
run "$T/other" 2; is "other keys / wrong length / wrong third byte: no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 11.00 "02 01 ff"; ev 11.20 "02 02 ff"; } > "$T/dd";      run "$T/dd" 2;    is "second down without a release (1 s): no action" "$RUNS" ""
{ ev 10.00 "02 01 ff"; ev 30.00 "02 01 ff"; ev 30.20 "02 02 ff"; } > "$T/lost";     run "$T/lost" 2;  is "lost release, next press 20 s later: that press counts" "$RUNS" "RUN start"
{ ev 10.00 "02 01 ff"; ev 10.15 "02 01 ff"; ev 10.25 "02 02 ff"; ev 10.30 "02 02 ff"; } > "$T/dup"
run "$T/dup" 2;   is "duplicated down/up events: no action (not a clean short press)" "$RUNS" ""

# ---------------- debounce ----------------
{ ev 10.00 "02 01 ff"; ev 10.20 "02 02 ff"; ev 11.00 "02 01 ff"; ev 11.20 "02 02 ff"; } > "$T/two"
run "$T/two" 2;   is "two short presses 1 s apart: the second is debounced" "$RUNS" "RUN start"
{ ev 10.00 "02 01 ff"; ev 10.20 "02 02 ff"; ev 13.00 "02 01 ff"; ev 13.20 "02 02 ff"; } > "$T/two3"
run "$T/two3" 2;  is "two short presses 3 s apart: both act" "$RUNS" "RUN start,RUN start"

# ---------------- uptime parsing ----------------
{ ev 9.05 "02 01 ff"; ev 9.25 "02 02 ff"; } > "$T/up"; run "$T/up" 2;           is "uptime 9.05 / 9.25 (leading zero decimals): short" "$RUNS" "RUN start"
{ ev 100.99 "02 01 ff"; ev 101.10 "02 02 ff"; } > "$T/wrap"; run "$T/wrap" 2;   is "press across a full second (100.99 -> 101.10): short" "$RUNS" "RUN start"
{ ev 1234.5 "02 01 ff"; ev 1234.7 "02 02 ff"; } > "$T/one"; run "$T/one" 2;     is "one-digit fraction (1234.5 -> 1234.7): short" "$RUNS" "RUN start"

# ---------------- live path: a fake dbus-monitor feeds the real read loop (timing is real, not replayed) ----------------
cat > "$T/fakemon" <<'EOF'
#!/bin/sh
# stands in for dbus-monitor: a header line, then a short press (down, 0.2 s, up)
echo "signal sender=org.freedesktop.DBus -> dest=:1.9 serial=2 path=/org/freedesktop/DBus; interface=org.freedesktop.DBus; member=NameAcquired"
echo '   string ":1.9"'
sleep 0.3
echo "signal sender=:1.3 -> dest=(null destination) serial=4033 path=/Can; interface=com.lge.car.micom.can; member=NotifyKeySWRCEvent"
echo "   array of bytes ["; echo "       02 01 ff"; echo "    ]"
sleep 0.2
echo "signal sender=:1.3 -> dest=(null destination) serial=4034 path=/Can; interface=com.lge.car.micom.can; member=NotifyKeySWRCEvent"
echo "   array of bytes ["; echo "       02 02 ff"; echo "    ]"
sleep 2
EOF
chmod +x "$T/fakemon" 2>/dev/null
mkdir -p "$T/fifo"; echo "SWRC_PRECOND=1" > "$T/settings.conf"
( SWRC_DBUSMON="$T/fakemon" SWRC_CONF="$T/settings.conf" SWRC_PID="$T/pid" SWRC_STATUS="$T/status" SWRC_FIFO_DIR="$T/fifo" SWRC_TEST_LOGDIR="$T" SWRC_RESTART_S=30 \
  sh "$L" ) >/dev/null 2>&1 &
LP=$!
i=0; while [ $i -lt 40 ] && ! grep -q 'LOG ONLY' "$T/swrc-listener.log" 2>/dev/null; do sleep 0.25; i=$((i + 1)); done
OUT=$(cat "$T/swrc-listener.log" 2>/dev/null)
is "live loop: listener started"                    "$(n 'listener start: SWRC_PRECOND=1')" 1
is "live loop: short press seen through the fifo"   "$(n 'LOG ONLY, it would start')" 1
is "live loop: status line written"                 "$(grep -c 'would start (log only)' "$T/status" 2>/dev/null)" 1
SWRC_PID="$T/pid" sh "$L" --stop
i=0; while [ $i -lt 20 ] && kill -0 "$LP" 2>/dev/null; do sleep 0.25; i=$((i + 1)); done
if kill -0 "$LP" 2>/dev/null; then kill -9 "$LP" 2>/dev/null; is "live loop: --stop ends the listener" stuck ended; else is "live loop: --stop ends the listener" ended ended; fi
OUT=$(cat "$T/swrc-listener.log" 2>/dev/null)
is "live loop: stop is logged" "$(n 'listener stopped')" 1

# ---------------- the real recording ----------------
if [ -n "${1:-}" ]; then
  [ -f "$1" ] || { echo "recording not found: $1"; exit 2; }
  run "$1" 0; is "real recording, mode 0: nothing launched, nothing logged" "$RUNS|$(n 'press')" "|0"
  run "$1" 1; is "real recording, mode 1: five short presses logged"   "$(n 'LOG ONLY, it would start')" 5
              is "real recording, mode 1: nothing launched"             "$RUNS" ""
  run "$1" 2; is "real recording, mode 2: exactly five starts"          "$RUNS" "RUN start,RUN start,RUN start,RUN start,RUN start"
              is "real recording: three long presses recognised"        "$(n 'long press (hold event')" 3
              is "real recording: MODE and everything else ignored"     "$(n 'another key event')" 0
  run "$1" 2 1; is "real recording, timer running: every short press would stop (5)" "$(printf '%s' "$RUNS" | tr ',' '\n' | grep -c 'RUN stop')" 5
fi

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
