#!/bin/zsh
set -eu
pid=${1:-$(pgrep -x Pointo)}
[[ "$pid" == <-> ]] || { echo '请只运行一个 Pointo，或将进程 PID 作为第一个参数。' >&2; exit 1; }
zmodload zsh/datetime
start=$EPOCHREALTIME
for i in {0..12}; do
  delay=$((start + 5*i - EPOCHREALTIME))
  if ((delay > 0)); then sleep "$delay"; fi
  printf '%5.2f s  ' "$((EPOCHREALTIME - start))"
  ps -p "$pid" -o time=,%cpu=,rss= | tr '\n' ' '
  footprint -p "$pid" | awk '/Footprint:/ && !seen++ {print $0}'
done
