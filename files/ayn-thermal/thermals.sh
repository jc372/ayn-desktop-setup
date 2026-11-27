#!/bin/sh
# ayn thermal readout: one line "cpu gpu fanmax fanlist pwr util vram"
# CPU package temp: coretemp temp1_input; fans: nct6799 fan*_input;
# GPU: nvidia-smi. Prints nothing for a missing source (never errors).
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
gpu=""; pwr=""; util=""; vram=""
if command -v nvidia-smi >/dev/null 2>&1; then
  line=$(nvidia-smi --query-gpu=temperature.gpu,power.draw,utilization.gpu,memory.used --format=csv,noheader,nounits 2>/dev/null | head -1)
  if [ -n "$line" ]; then
    gpu=$(echo "$line" | cut -d, -f1 | tr -d ' ')
    pwr=$(echo "$line" | cut -d, -f2 | tr -d ' ')
    util=$(echo "$line" | cut -d, -f3 | tr -d ' ')
    vram=$(echo "$line" | cut -d, -f4 | tr -d ' ')
  fi
fi
echo "cpu=${cpu:-?} gpu=${gpu:-?} fanmax=$fanmax fans=${fanlist# } pwr=${pwr:-?} util=${util:-?} vram=${vram:-?}"
