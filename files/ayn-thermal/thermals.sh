#!/bin/sh
# ayn thermal readout: one line "cpu gpu fanmax fanlist pwr util vram"
# CPU package temp: coretemp temp1_input; fans: nct6799 fan*_input;
# GPU: the Arc B580 (xe driver) hwmon — pkg temp + watts from the energy counter.
# Prints nothing for a missing source (never errors).
cpu=""
fanmax=0
fanlist=""
for d in /sys/class/hwmon/hwmon*; do
  [ -r "$d/name" ] || continue
  name=$(cat "$d/name" 2>/dev/null)
  if [ "$name" = "coretemp" ] && [ -z "$cpu" ] && [ -r "$d/temp1_input" ]; then
    cpu=$(( $(cat "$d/temp1_input") / 1000 ))
  fi
  if [ "$name" = "nct6799" ]; then
    for f in "$d"/fan*_input; do
      [ -r "$f" ] || continue
      v=$(cat "$f" 2>/dev/null) || continue
      [ "$v" -gt 0 ] || continue
      n=$(basename "$f" _input)
      fanlist="$fanlist $n:$v"
      [ "$v" -gt "$fanmax" ] && fanmax=$v
    done
  fi
done
# GPU: no nvidia-smi any more (the GTX 1070 is out, the B580 is a xe card). Its hwmon
# has temp*_label=pkg and a cumulative energy counter; watts come from the delta
# between two polls, cached in /tmp. util/vram have no hwmon source on xe, so they
# stay "?" rather than being invented.
gpu=""; pwr=""; util=""; vram=""
for d in /sys/class/drm/card*/device/hwmon/hwmon*; do
  [ -r "$d/name" ] || continue
  [ "$(cat "$d/name" 2>/dev/null)" = "xe" ] || continue
  for t in "$d"/temp*_label; do
    [ -r "$t" ] || continue
    if [ "$(cat "$t" 2>/dev/null)" = "pkg" ]; then
      gpu=$(( $(cat "${t%_label}_input" 2>/dev/null) / 1000 ))
      break
    fi
  done
  if [ -r "$d/energy1_input" ]; then
    now=$(date +%s%N); e=$(cat "$d/energy1_input" 2>/dev/null)
    pe=""; pn=""
    [ -r /tmp/.ayn-thermal-energy ] && read -r pe pn < /tmp/.ayn-thermal-energy
    if [ -n "$pe" ] && [ -n "$pn" ]; then
      dt=$(( (now - pn) / 1000000 ))          # ms
      # uJ/ms = mW, so divide by 1000 for watts
      [ "$dt" -ge 500 ] && pwr=$(( (e - pe) / dt / 1000 ))
    fi
    printf '%s %s\n' "$e" "$now" > /tmp/.ayn-thermal-energy 2>/dev/null
  fi
  break
done
echo "cpu=${cpu:-?} gpu=${gpu:-?} fanmax=$fanmax fans=${fanlist# } pwr=${pwr:-?} util=${util:-?} vram=${vram:-?}"
