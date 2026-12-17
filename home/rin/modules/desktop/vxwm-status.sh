#!/usr/bin/env bash
set -euo pipefail

once=0
if [[ ${1:-} == --once ]]; then
  once=1
fi

wifi_label=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
wifi_label="${wifi_label:0:7}"

battery_path=""
for supply in /sys/class/power_supply/*; do
  [[ -r "$supply/type" ]] || continue
  if [[ "$(<"$supply/type")" == Battery ]]; then
    battery_path="$supply"
    break
  fi
done

prev_total=0
prev_idle=0

cpu_text=""
cpu_segment() {
  local user nice system idle iowait irq softirq steal _ total idle_all diff_total diff_idle pct=0
  read -r _ user nice system idle iowait irq softirq steal _ </proc/stat
  idle_all=$((idle + iowait))
  total=$((user + nice + system + idle_all + irq + softirq + steal))
  if (( prev_total > 0 )); then
    diff_total=$((total - prev_total))
    diff_idle=$((idle_all - prev_idle))
    if (( diff_total > 0 )); then
      pct=$(( (100 * (diff_total - diff_idle)) / diff_total ))
    fi
  fi
  prev_total=$total
  prev_idle=$idle_all
  printf -v cpu_text '󰘚 %d%%' "$pct"
}

power_segment() {
  local mode=normal
  [[ ! -r /run/power-limit/mode ]] || read -r mode </run/power-limit/mode
  case "$mode" in
    eco) printf '󰌪 eco' ;;
    performance) printf '󱐋 perf' ;;
  esac
}

volume_segment() {
  local mute vol icon
  mute=$(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null || true)
  if [[ "$mute" == *"yes"* ]]; then
    printf '󰖁'
    return
  fi
  vol=$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | awk 'NR==1 { for (i=1; i<=NF; i++) if ($i ~ /%$/) { gsub(/%/, "", $i); print $i; exit } }')
  if [[ -z "$vol" ]]; then
    return
  fi
  if (( vol <= 33 )); then
    icon="󰕿"
  elif (( vol <= 66 )); then
    icon="󰖀"
  else
    icon="󰕾"
  fi
  printf '%s %s%%' "$icon" "$vol"
}

battery_segment() {
  [[ -n "$battery_path" && -r "$battery_path/capacity" ]] || return
  local cap status icon
  cap=$(<"$battery_path/capacity")
  status=$(<"$battery_path/status")
  case "$status" in
    Full) icon="󰂅" ;;
    Charging) icon="󰂆" ;;
    *)
      local icons=(󰂎 󰁺 󰁻 󰁼 󰁾 󰁿 󰂀 󰂁 󰂂 󰁹)
      local idx=$(( cap / 10 ))
      (( idx > 9 )) && idx=9
      (( idx < 0 )) && idx=0
      icon="${icons[$idx]}"
      ;;
  esac
  printf '%s %s%%' "$icon" "$cap"
}

network_segment() {
  local wifi_up=0 eth_ip="" iface state
  for iface in /sys/class/net/*; do
    [[ -r "$iface/operstate" ]] || continue
    state=$(<"$iface/operstate")
    [[ "$state" == up ]] || continue
    if [[ -d "$iface/wireless" ]]; then
      wifi_up=1
    elif [[ "${iface##*/}" != lo && -z "$eth_ip" ]]; then
      eth_ip=$(ip -4 -o addr show dev "${iface##*/}" 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4; exit }')
    fi
  done
  if [[ -n "$eth_ip" && "$wifi_up" == 1 ]]; then
    printf '󰖩 %s  󰈀 %s' "$wifi_label" "$eth_ip"
  elif [[ -n "$eth_ip" ]]; then
    printf '󰈀 %s' "$eth_ip"
  elif [[ "$wifi_up" == 1 ]]; then
    printf '󰖩 %s' "$wifi_label"
  else
    printf '󰖪'
  fi
}

render_status() {
  local parts=() seg
  cpu_segment
  [[ -n "$cpu_text" ]] && parts+=("$cpu_text")
  for fn in power_segment volume_segment battery_segment network_segment; do
    seg=$("$fn" || true)
    [[ -n "$seg" ]] && parts+=("$seg")
  done
  parts+=("$(date '+%I:%M %p')")
  local out=""
  for seg in "${parts[@]}"; do
    out="${out:+$out   }$seg"
  done
  xsetroot -name " $out "
}

trap ':' USR1
trap 'exit 0' INT TERM HUP

if (( once )); then
  render_status
  exit 0
fi

while true; do
  render_status || true
  sleep 2 &
  wait $! 2>/dev/null || true
done
