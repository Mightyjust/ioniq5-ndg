#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Settings: apply (hub pages)
# MENU-DESC: Saves the choices made on the hub pages to the stick (ndg-settings.conf) and applies what can be applied now.
# Choices arrive as reads: the page READS /tmp/.ndg_tap/aa/<KEY>_<value>; the newest atime per key wins. (core: every
# build; the per-feature "apply now" parts are module blocks, deleted from builds without that module.)
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"   # no D-Bus needed here
CONF="$USB_ROOT/ndg-settings.conf"; RAMC=/tmp/.ndg_settings.conf; PD=/tmp/.ndg_tap/aa
[ -d "$PD" ] || { echo "REFUSED: $PD missing (payload.sh creates it at plug)" >>"$L"; exit 2; }
# newest pick per key in ONE pass: one stat over every choice file + one awk (was a stat per file and a sed/tr per key:
# ~400 processes, 9-25 s on the head unit, so a toggle seemed to do nothing for that long). Same rule as before: the
# newest atime per key wins (strict >, glob order on a tie); keys without a choice file keep their RAM value.
picks(){ { stat -c 'S %X %n' "$PD"/* 2>/dev/null; sed -n 's/^\([A-Z][A-Z0-9_]*=[0-9]*\).*/R \1/p' "$RAMC" 2>/dev/null; } | PCS_REAL="$PCS_REAL" awk '
$1 == "S" { n = $3; sub(/.*\//, "", n); if (n !~ /^[A-Z][A-Z0-9_]*_[0-9]+$/) next
  k = n; sub(/_[0-9]+$/, "", k); v = substr(n, length(k) + 2)
  if (!(k in A) || $2 + 0 > A[k] + 0) { A[k] = $2; P[k] = v }
  next }
$1 == "R" { k = $2; sub(/=.*/, "", k); v = $2; sub(/^[^=]*=/, "", v); if (!(k in R)) R[k] = v }
END { for (k in P) R[k] = P[k]
  if (!("AA_PRECOND" in P) && ENVIRON["PCS_REAL"] != "") R["AA_PRECOND"] = ENVIRON["PCS_REAL"]
  for (k in R) if (R[k] != "") print k "=" R[k] }' | sort; }
get(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" "$RAMC" 2>/dev/null | head -n 1; }
PCS_REAL=""
# >>> mod:aa-cluster-tbt
# Maps preconditioning stopped for this route (aa-cluster-tbt/_pcstop.sh): the RAM settings hold AA_PRECOND=0 (the relay's
# cancel), the stick keeps the real value. Everything below works with the real value; the override is put back after the save.
PCS_SH="$NDG_MODS/aa-cluster-tbt/_pcstop.sh"; [ -f "$PCS_SH" ] && . "$PCS_SH" && pcs_active && PCS_REAL=$(pcs_real)
# <<< mod:aa-cluster-tbt
OLD_DPI=$(get AA_DPI); OLD_NS=$(get AA_NOTICE_SKIP); OLD_AO=$(get AA_AUTO_OPEN); OLD_NF=$(get AA_NAV_FOCUS)
OLD_EV=$(get AA_EV_MODEL); OLD_EVCAP=$(get AA_EV_CAP_WH)
# >>> mod:ev-model
# Registered numeric UI settings are the source of truth for thermal forecasts and the extended Maps energy-model fields (VEM).
ev_thermal_choices(){ grep -E '^AA_EV_(THERMAL(_MIN|_DRIVE|_HEATER|_AMB)?|VEM|HEATPUMP)=[0-9]+$' "$RAMC" 2>/dev/null | sort; }
OLD_EVTHERM=$(ev_thermal_choices)
# <<< mod:ev-model
OLD_TBT=$(get AA_CLUSTER_TBT); OLD_PC=$(get AA_PRECOND); OLD_RICH=$(get AA_NAV_RICH)
[ -n "$PCS_REAL" ] && OLD_PC=$PCS_REAL
# every KEY=digits already in the settings is kept (future keys too); keys with a choice file take the newest pick.
# Comments in the stick file are not preserved (it is rewritten as KEY=value lines).
{ echo "# NDG settings - written by the hub $(date '+%Y-%m-%d %H:%M' 2>/dev/null). KEY=digits only."; picks; } > "$RAMC.tmp" && {
  cp "$RAMC.tmp" "$RAMC.stick"   # what the stick gets (RAM may differ below)
  # >>> mod:aa-cluster-tbt
  # a stopped Maps preconditioning: a NEW pick of AA_PRECOND ends the stop; otherwise RAM keeps the override (0)
  if [ -n "$PCS_REAL" ]; then _npc=$(sed -n 's/^AA_PRECOND=\([0-9]*\).*/\1/p' "$RAMC.tmp" | head -n 1)
    if [ "$_npc" != "$PCS_REAL" ]; then rm -f "$PCS_MARK"; PCS_REAL=""; echo "Maps preconditioning: AA_PRECOND picked ($_npc): the stop for this route is over" >>"$L"
    else sed "s/^AA_PRECOND=[0-9]*/AA_PRECOND=0/" "$RAMC.tmp" > "$RAMC.pcs" && mv -f "$RAMC.pcs" "$RAMC.tmp"
      echo "Maps preconditioning: still stopped for this route (RAM AA_PRECOND=0, stick $PCS_REAL)" >>"$L"; fi; fi
  # <<< mod:aa-cluster-tbt
  # RAM first: the hub re-reads it every 2 s, so a toggle shows / takes effect now, not after the stick write
  mv -f "$RAMC.tmp" "$RAMC"
  cp "$RAMC.stick" "$CONF" 2>>"$L" && sync; echo "saved:" >>"$L"; cat "$RAMC.stick" >>"$L"; rm -f "$RAMC.stick"; }
# TRY_UNTESTED may have changed: recompute this car's support tiers (RUN_* / EV_MODEL_OK in ndg_car.conf, the hub's json)
[ -f "$NDG_MODS/core/_support.sh" ] && sh "$NDG_MODS/core/_support.sh" >>"$L" 2>&1
DPI=$(get AA_DPI)
# A phone already connected only sees a newly armed Android Auto patch / DPI after it reconnects (exchanged at
# connection). AA_AUTO_RECONNECT=1 (default): restart the projection app, which re-arms everything that is on.
. "$NDG_MODS/android-auto/_aa_rearm.sh"
NEWAA=0; { [ -n "$OLD_DPI" ] && [ "$DPI" != "$OLD_DPI" ]; } && NEWAA=1
EV=$(get AA_EV_MODEL); { [ "$EV" = 1 ] && [ "$OLD_EV" != 1 ] && aa_ev_ok; } && NEWAA=1
TBT=$(get AA_CLUSTER_TBT); PC=$(get AA_PRECOND); [ -n "$PCS_REAL" ] && PC=$PCS_REAL
want(){ [ "$1" = 1 ] || [ "$2" = 1 ] || [ "$2" = 2 ]; }
W_OLD=0; want "$OLD_TBT" "$OLD_PC" && W_OLD=1; W_NEW=0; want "$TBT" "$PC" && W_NEW=1
[ "$W_NEW" = 1 ] && [ "$W_OLD" = 0 ] && NEWAA=1
RC=0
if [ "$NEWAA" = 1 ] && [ "$(get AA_AUTO_RECONNECT)" != 0 ] && aa_session_active; then
  RC=1; echo "phone connected ($AA_SESSION) and a new Android Auto feature/size was switched on -> restarting the projection app so it applies now (AA_AUTO_RECONNECT=1)" >>"$L"; fi
case "$DPI" in ''|*[!0-9]*) DPI=0;; esac
if [ "$DPI" -ge 100 ] && [ "$DPI" -le 400 ]; then echo "$DPI" > /tmp/.ndg_aa_dpi   # 240 = factory (sent live so a reconnect reverts)
  P=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)
  if [ "$DPI" != "$OLD_DPI" ] && [ -n "$P" ] && grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null && [ -p /run/ndg_aa/cmd ]; then
    echo "density $DPI" > /run/ndg_aa/cmd; sleep 1; grep "density:" /run/ndg_aa/native.log 2>/dev/null | tail -n 1 >>"$L"; fi; fi
# size / notice / auto-open changed: (re)apply through the helper for the USB cable (76 wired mode loads it if needed and sends
# every current choice, factory values included; a running wireless session keeps its own copy: 76 runs one instance)
if [ $RC != 1 ] && { aa_wired_wanted || aa_helper_loaded; } && \
   { [ "$DPI" != "$OLD_DPI" ] || [ "$(get AA_NOTICE_SKIP)" != "$OLD_NS" ] || [ "$(get AA_AUTO_OPEN)" != "$OLD_AO" ]; }; then aa_wired_start 30; fi
# navigation priority (AA_NAV_FOCUS): live, no reconnect needed - straight to a loaded helper (also the one of a running
# wireless session), else the wired helper loads it
if [ $RC != 1 ] && [ "$(get AA_NAV_FOCUS)" != "$OLD_NF" ]; then
  if aa_helper_loaded; then ( sh "$NDG_MODS/android-auto/navfocus-apply.sh" ) >/dev/null 2>&1 </dev/null & echo "navigation priority: AA_NAV_FOCUS=$(get AA_NAV_FOCUS) handed to the helper" >>"$L"
  elif aa_wired_wanted; then aa_wired_start 30; fi; fi
if [ "$EV" != "$OLD_EV" ]; then
  if [ "$EV" = 1 ] && [ $RC = 1 ]; then :
  elif [ "$EV" = 1 ] && ! aa_ev_ok; then echo "EV model: REFUSED - not an Inster / car type unknown (see /tmp/.ndg_car.conf); setting saved, nothing armed" >>"$L"
  elif [ "$EV" = 1 ]; then ( EV_AA_WAIT=60 sh "$NDG_MODS/ev-model/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "EV model: arming now" >>"$L"
  else NDG_REVERT=1 sh "$NDG_MODS/ev-model/arm.sh" >>"$L" 2>&1; echo "EV model: disarmed" >>"$L"; fi; fi
# >>> mod:ev-model
# Battery size and thermal forecast settings share one live reload. Neither a
# thermal change nor a capacity change requires restarting AppProjection.
EVCAP=$(get AA_EV_CAP_WH); EVC=/tmp/ev_aa_model.conf
EVTHERM=$(ev_thermal_choices)
if { [ "$EVCAP" != "$OLD_EVCAP" ] || [ "$EVTHERM" != "$OLD_EVTHERM" ]; } && [ -f "$EVC" ]; then
  {
    # Preserve independent hand-set EV_AA_* options and all unrelated config.
    if [ "$EVCAP" != "$OLD_EVCAP" ]; then
      grep -vE '^(EV_AA_CAPACITY_WH|AA_EV_CAP_WH|AA_EV_(THERMAL(_MIN|_DRIVE|_HEATER|_AMB)?|VEM|HEATPUMP))=' "$EVC"
      [ "${EVCAP:-0}" -gt 1000 ] 2>/dev/null && echo "EV_AA_CAPACITY_WH=$EVCAP"
    else
      grep -vE '^AA_EV_(THERMAL(_MIN|_DRIVE|_HEATER|_AMB)?|VEM|HEATPUMP)=' "$EVC"
    fi
    [ -n "$EVTHERM" ] && printf '%s\n' "$EVTHERM"
    :
  } > "$EVC.new" 2>/dev/null && {
    # Preserve permissions/SMACK of the existing config; notify only after write.
    if cat "$EVC.new" > "$EVC"; then
      [ -p /tmp/ev_aa_model.cmd ] && T 3 sh -c "echo reload > /tmp/ev_aa_model.cmd"
      echo "EV model: capacity / thermal choices saved; shim reload requested (next model update)" >>"$L"
    fi
    rm -f "$EVC.new"
  }
fi
# <<< mod:ev-model
# AA turn-by-turn -> cluster: the follower (CANService nav-follow) re-reads /tmp/.ndg_settings.conf every 0.5 s, so OFF
# clears the cluster at once; 86 additionally loads/disarms the receiver and starts/stops the follower process.
# Maps -> preconditioning (AA_PRECOND 0/1/2) shares the receiver + follower: "wanted" = either feature on.
[ "$PC" != "$OLD_PC" ] && echo "Maps preconditioning: AA_PRECOND=$PC (the follower re-reads it every 0.5 s; 0 = vendor cancel at once)" >>"$L"
if [ "$W_NEW" != "$W_OLD" ]; then
  if [ "$W_NEW" = 1 ] && [ $RC = 1 ]; then :
  elif [ "$W_NEW" = 1 ]; then ( AA_NAV_WAIT=60 sh "$NDG_MODS/aa-cluster-tbt/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "cluster TBT: starting (86)" >>"$L"
  else NDG_REVERT=1 sh "$NDG_MODS/aa-cluster-tbt/arm.sh" >>"$L" 2>&1; echo "cluster TBT: off (86 revert: follower stopped + cluster cleared)" >>"$L"; fi; fi
# AA_NAV_RICH (developer experiment: ask the phone for AA 1.7): straight to an armed receiver over its command pipe; it is
# negotiated when the phone connects, so it applies from the next phone connection
if [ "$(get AA_NAV_RICH)" != "$OLD_RICH" ] && [ -p /tmp/aa_nav.cmd ]; then
  _r=off; [ "$(get AA_NAV_RICH)" = 1 ] && _r=on
  ( printf 'rich %s\n' "$_r" > /tmp/aa_nav.cmd ) >/dev/null 2>&1 </dev/null & _rp=$!   # no reader -> killed after 5 s
  ( sleep 5; kill "$_rp" 2>/dev/null ) >/dev/null 2>&1 </dev/null &
  echo "AA 1.7 experiment: rich $_r handed to the receiver (applies from the next phone connection)" >>"$L"
fi
[ $RC = 1 ] && { ( unset NDG_NO_SBUS; sh "$NDG_MODS/android-auto/restart-projection.sh" ) >/dev/null 2>&1 </dev/null & echo "restart projection started: it re-arms every enabled feature" >>"$L"; }
# CarPlay -> cluster (CP_CLUSTER_TBT, UNTESTED feature, needs TRY_UNTESTED=1 too): while the CarPlay worker runs, make sure
# the shared follower (CANService nav-follow) is up; it re-reads both settings every 0.5 s (OFF clears the cluster at once).
_cpw=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
if [ "$(get CP_CLUSTER_TBT)" = 1 ] && [ -n "$_cpw" ] && [ -d "/proc/$_cpw" ] && [ -f "$NDG_MODS/aa-cluster-tbt/follow.sh" ]; then
  ( sh "$NDG_MODS/aa-cluster-tbt/follow.sh" start ) >/dev/null 2>&1 </dev/null & echo "CarPlay -> cluster: CP_CLUSTER_TBT=1 TRY_UNTESTED=$(get TRY_UNTESTED) (follower ensured)" >>"$L"; fi
# >>> mod:precond
# Steering-wheel star key (SWRC_PRECOND 0 off / 1 log only / 2 on): the listener runs while it is 1 or 2. 1 <-> 2 needs no
# restart (it reads the setting at every short press); a second start finds the first and exits.
_sw=$(get SWRC_PRECOND); [ -n "$_sw" ] || _sw=0
if [ "$_sw" != 0 ]; then ( sh "$NDG_MODS/precond/swrc-listen.sh" ) >/dev/null 2>&1 </dev/null & echo "star key: SWRC_PRECOND=$_sw (listener ensured)" >>"$L"
elif [ -f /tmp/.ndg_swrc.pid ]; then sh "$NDG_MODS/precond/swrc-listen.sh" --stop >/dev/null 2>&1; echo "star key: off (listener stopped)" >>"$L"; fi
# <<< mod:precond
# Profile (PROFILE_*): saved only; applied on command (Profile page › Apply now = tap profile.apply), never on a change here.
sync; exit 0
