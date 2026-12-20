#!/bin/sh
# MENU-HIDE: 1   (started at plug when SWRC_PRECOND is 1 or 2, and by core/settings-apply.sh when it is switched on)
# MENU-TITLE: Steering-wheel star key: battery preconditioning (listener)
# MENU-DESC: Listens (receive-only) for the head unit's steering-wheel key signal and, on a SHORT press of the star key, starts or stops the NDG battery preconditioning timer. Setting SWRC_PRECOND: 0 off, 1 only log what it would do, 2 on.
#
# Receive-only: ONE `dbus-monitor` on the system bus with a match rule for the broadcast signal
# com.lge.car.micom.can NotifyKeySWRCEvent(ay) (no policy change, no method call, no CAN of its own). The only thing it can
# ever do is run precond/start.sh or precond/stop.sh, which keep every interlock they already have.
#
# Payloads (measured on an IONIQ 5 NE, 2026-12-20; precond/README.md "Steering-wheel star key"):
#   02 01 FF star down | 02 02 FF star up | 02 03 FF long press (about 0.76 s after the down) | 02 04 FF seen once while held
#   07 01 FF / 07 02 FF MODE down / up.  A short press = 02 01 then 02 02 (0.18-0.27 s), nothing in between.
# Rules: act ONLY on the release of a clean short press. No action on the press, on a long press (02 03 / 02 04, or held
# longer than SW_MAXPRESS), on MODE or any other key arriving while the star is down, on a second press without a release,
# on a release without a press. A press whose release never comes is forgotten after SW_STALE. Two actions at least
# SW_DEBOUNCE apart. The long press stays the car's own custom-button menu: this never touches it.
#
# The car's own function for the same key press still runs (a receiver cannot stop it): set the car's custom button to
# nothing (or to something harmless) when this is on.
#
# Usage: swrc-listen.sh            run (live)       swrc-listen.sh --stop   stop a running listener
#        swrc-listen.sh --replay F classify a recording "<uptime> <dbus-monitor line>" (the format of the key recorder's log) and print
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
SW_DIR="$(cd "$(dirname "$0")" && pwd)"
# SWRC_* variables below are host-test hooks only (test_swrc.sh); on the car none is set
SW_CONF=${SWRC_CONF:-/tmp/.ndg_settings.conf}
SW_STATUS=${SWRC_STATUS:-/tmp/.ndg_swrc.status}  # last decision, one line (shown on the Preconditioning page)
SW_PID=${SWRC_PID:-/tmp/.ndg_swrc.pid}
SW_W=${SWRC_FIFO_DIR:-/tmp/.ndg_swrc}            # RAM: the fifo
SW_MON_BIN=${SWRC_DBUSMON:-dbus-monitor}
SW_MAXPRESS=70     # cs: a short press is released within this (measured 18-27 cs; the long-press event comes at 76)
SW_STALE=500       # cs: a press without a release is forgotten after this
SW_DEBOUNCE=200    # cs between two actions
SW_ST=0            # 0 idle | 1 star is down (clean so far) | 2 star is down but the sequence is not a short press
SW_T0=0; SW_IN=0; SW_B=""; SW_N=0; SW_LAST=""; SW_UP=""; SW_CS=""

sw_logfile(){ _d=${SWRC_TEST_LOGDIR:-$(cat /tmp/.ndg_session_dir 2>/dev/null)}; [ -d "$_d" ] || _d=/tmp; printf '%s' "$_d/swrc-listener.log"; }
sw_log(){ _m="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) up=${SW_UP:-?} $*"; echo "$_m" >> "$(sw_logfile)" 2>/dev/null; [ "${SW_ECHO:-}" = 1 ] && echo "$_m"; return 0; }
sw_note(){ case "$(sw_mode)" in 1|2) sw_log "$@";; esac; return 0; }   # classification notes: only while the feature is on
sw_status(){ echo "$(date +%H:%M:%S 2>/dev/null) $*" > "$SW_STATUS" 2>/dev/null; return 0; }

# the setting, read at every short press (0 off, 1 log only, 2 on); the host test overrides it
sw_mode(){
  if [ "${SWRC_TEST:-}" = 1 ] && [ -n "${SWRC_TEST_MODE:-}" ]; then echo "$SWRC_TEST_MODE"; return; fi
  _v=$(sed -n 's/^SWRC_PRECOND=\([0-9]*\).*/\1/p' "$SW_CONF" 2>/dev/null | head -n 1); echo "${_v:-0}"; }

# the manual timer (CANService precond-timer) is running: same test as _precond.sh pt_running
sw_timer_running(){
  if [ "${SWRC_TEST:-}" = 1 ]; then [ "${SWRC_TEST_TIMER:-0}" = 1 ]; return; fi
  _p=$(cat /tmp/.ndg_ptimer.pid 2>/dev/null); [ -n "$_p" ] || return 1
  case "$(tr '\0' ' ' 2>/dev/null < /proc/$_p/cmdline)" in *CANService*precond-timer*) return 0;; esac; return 1; }

# Google Maps (AA_PRECOND relay) wants preconditioning: the follower refreshes this marker every 500 ms
sw_maps_active(){
  if [ "${SWRC_TEST:-}" = 1 ]; then [ "${SWRC_TEST_MAPS:-0}" = 1 ]; return; fi
  [ -f /tmp/.ndg_cantx.pc_want ] || return 1
  _m=$(stat -c %Y /tmp/.ndg_cantx.pc_want 2>/dev/null); _n=$(date +%s 2>/dev/null); [ -n "$_m" ] && [ -n "$_n" ] || return 1
  [ $((_n - _m)) -le 3 ]; }

# "322.54" -> SW_CS=32254 (centiseconds; /proc/uptime has two decimals; no floating point in sh)
sw_cs(){
  _i=${1%%.*}; _f=${1#*.}; [ "$_f" = "$1" ] && _f=0
  _f="${_f}00"; _f=${_f%"${_f#??}"}; _f=${_f#0}
  case "${_i}x${_f}" in ""|*[!0-9x]*|x*) SW_CS=""; return 1;; esac
  SW_CS=$(( ${_i:-0} * 100 + ${_f:-0} )); }

sw_run(){   # start | stop: the existing scripts, in the background so the listener keeps listening
  if [ "${SWRC_TEST:-}" = 1 ]; then echo "RUN $1" >> "${SWRC_TEST_OUT:-/dev/null}"; return; fi
  _lf=$(sw_logfile)
  ( sh "$SW_DIR/$1.sh" >> "$_lf" 2>&1; echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) $1.sh finished rc=$?" >> "$_lf" ) </dev/null >/dev/null 2>&1 & }

sw_short(){   # $1 = how long the star was down (cs); _t = now (cs)
  _mode=$(sw_mode)
  case "$_mode" in 1|2) ;; *) return;; esac
  SW_N=$((SW_N + 1))
  if [ -n "$SW_LAST" ] && [ $((_t - SW_LAST)) -lt $SW_DEBOUNCE ]; then
    sw_log "short press #$SW_N (down $1 cs): ignored, only $((_t - SW_LAST)) cs after the last action (debounce)"; return; fi
  SW_LAST=$_t
  if sw_timer_running; then _a=stop; elif sw_maps_active; then _a=maps; else _a=start; fi
  case "$_a:$_mode" in
    maps:*)         sw_log "short press #$SW_N (down $1 cs): Google Maps preconditioning is active - left alone"
                    sw_status "star key: Google Maps preconditioning is active, not touched";;
    start:1|stop:1) sw_log "short press #$SW_N (down $1 cs): LOG ONLY, it would $_a preconditioning"
                    sw_status "star key: short press, would $_a (log only)";;
    start:2|stop:2) sw_log "short press #$SW_N (down $1 cs): $_a preconditioning"
                    sw_status "star key: $_a"; sw_run "$_a";;
  esac; }

sw_down(){
  if [ "$SW_ST" != 0 ] && [ $((_t - SW_T0)) -le $SW_STALE ]; then
    SW_ST=2; SW_T0=$_t; sw_note "star down again without a release: not a short press"
  else SW_ST=1; SW_T0=$_t; fi; }
sw_hold(){ [ "$SW_ST" = 1 ] && { SW_ST=2; sw_note "long press (hold event $1): no action"; }; return 0; }
sw_up(){
  case "$SW_ST" in
    1) _d=$((_t - SW_T0)); SW_ST=0
       if [ "$_d" -le "$SW_MAXPRESS" ]; then sw_short "$_d"
       else sw_note "star released after $_d cs without a hold event: not a short press"; fi;;
    2) SW_ST=0; sw_note "star released after a long or invalid sequence: no action";;
    *) ;;     # a release without a press: ignored
  esac; }
sw_event(){   # $1 = uptime, $2 = payload "02 01 ff"
  sw_cs "$1" || return 0; _t=$SW_CS
  case "$2" in
    "02 01 "[fF][fF]) sw_down;;
    "02 02 "[fF][fF]) sw_up;;
    "02 03 "[fF][fF]|"02 04 "[fF][fF]) sw_hold "${2%% [fF][fF]}";;
    *) [ "$SW_ST" = 1 ] && { SW_ST=2; sw_note "another key event while the star is down ($2): not a short press"; };;
  esac; }

# one line of dbus-monitor output (the recorder's log has the uptime in front of every line)
sw_line(){   # $1 = uptime, $2 = the line
  case "$2" in
    *member=NotifyKeySWRCEvent*) SW_IN=1; SW_B=""; return;;
    signal\ *|method\ *|error\ *) SW_IN=0; return;;
  esac
  [ "$SW_IN" = 1 ] || return 0
  case "$2" in
    *"array of bytes"*) return;;
    *"]"*) SW_IN=0; SW_B=${SW_B# }; sw_event "$1" "$SW_B"; return;;
    *) for _x in $2; do SW_B="$SW_B $_x"; done;;
  esac; }

sw_exit(){ [ -n "${SW_MON:-}" ] && kill "$SW_MON" 2>/dev/null; rm -f "$SW_PID" "$SW_W/ev" 2>/dev/null; sw_log "listener stopped"; exit 0; }

sw_live(){
  command -v "$SW_MON_BIN" >/dev/null 2>&1 || { sw_log "ERROR: dbus-monitor not available"; return 1; }
  mkdir -p "$SW_W" 2>/dev/null || { sw_log "ERROR: cannot create $SW_W"; return 1; }
  _n=0
  while [ "$_n" -lt 5 ]; do
    rm -f "$SW_W/ev"; mkfifo "$SW_W/ev" 2>/dev/null || { sw_log "ERROR: mkfifo failed"; return 1; }
    "$SW_MON_BIN" --system "type='signal',member='NotifyKeySWRCEvent'" > "$SW_W/ev" 2>&1 &
    SW_MON=$!
    SW_IN=0; SW_ST=0
    while IFS= read -r _l; do read -r SW_UP _ < /proc/uptime; sw_line "$SW_UP" "$_l"; done < "$SW_W/ev"
    kill "$SW_MON" 2>/dev/null; wait "$SW_MON" 2>/dev/null; SW_MON=""
    _n=$((_n + 1)); sw_log "dbus-monitor ended (restart $_n of 5)"; sleep "${SWRC_RESTART_S:-5}" & wait $!
  done
  sw_log "giving up after 5 restarts"; }

case "${1:-}" in
  --replay) [ -f "${2:-}" ] || { echo "usage: $0 --replay <recording>" >&2; exit 2; }
            SWRC_TEST=1; SW_ECHO=1; export SWRC_TEST
            while IFS= read -r _l; do SW_UP=${_l%% *}; sw_line "$SW_UP" "${_l#* }"; done < "$2"; exit 0;;
  --stop)   _p=$(cat "$SW_PID" 2>/dev/null); [ -n "$_p" ] && kill "$_p" 2>/dev/null; exit 0;;
  "")       ;;
  *)        echo "usage: $0 [--stop | --replay <recording>]" >&2; exit 2;;
esac

# live: one instance
_p=$(cat "$SW_PID" 2>/dev/null)
if [ -n "$_p" ] && [ "$_p" != "$$" ]; then
  case "$(tr '\0' ' ' 2>/dev/null < /proc/$_p/cmdline)" in *swrc-listen.sh*) echo "already running (pid $_p)"; exit 0;; esac; fi
echo $$ > "$SW_PID"
trap sw_exit TERM INT HUP
sw_log "listener start: SWRC_PRECOND=$(sw_mode) (0 off, 1 log only, 2 on), pid $$"
sw_status "star key listener running (SWRC_PRECOND=$(sw_mode))"
sw_live
rm -f "$SW_PID"; exit 0
