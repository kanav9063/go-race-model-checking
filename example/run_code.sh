#!/bin/bash
# Step 2: run the real Go test, plain or with a forced order.
# Usage: ./run_code.sh buggy|wrong-fix|upstream-fix plain|ORDER_FILE [runs]
# Needs Docker and the image: docker build -t vitess-race docker/
set -eu
cd "$(dirname "$0")"
v=$1; order=$2; n=${3:-20}; image=${IMAGE:-vitess-race}
case "$v" in buggy|wrong-fix|upstream-fix) ;; *) echo "unknown version $v"; exit 1;; esac
sched=""; [ "$order" = plain ] || sched=$(cat "$order")
docker run --rm -i --network none --user root --cpus 2 -m 4g -e V="$v" -e N="$n" -e SCHED="$sched" \
  -v "$PWD/patches:/patches:ro" -v "$PWD/../library:/library:ro" "$image" bash -s <<'IN'
set -u
root=$(go env GOROOT); mkdir -p "$root/src/fvgate"; cp /library/*.go "$root/src/fvgate/"
cat > /tmp/inner.sh <<'SH'
set -u; cd /workspace/codebase
[ "$V" = buggy ] || patch -p1 -s < /patches/$V.patch || exit 3
[ -z "$SCHED" ] || patch -p1 -s < /patches/gates.$V.patch || exit 3
bash /workspace/reproduce/build_sanitizer.sh > /tmp/build.log 2>&1 || { tail -20 /tmp/build.log; echo "build failed"; exit 2; }
race=0; other=0; pass=0
for i in $(seq "$N"); do
  [ -z "$SCHED" ] || export FVGATE_SCHED="$SCHED"
  if timeout --signal=QUIT --kill-after=10 120 bash /workspace/reproduce/reproduce.sh > /tmp/r.log 2>&1; then pass=$((pass+1))
  # the target race: one race report with both ChildrenW and closeAllWatches
  elif python3 - <<'PY'
import re,sys
t=open('/tmp/r.log',errors='replace').read()
sys.exit(0 if any('ChildrenW' in b and 'closeAllWatches' in b and 'DATA RACE' in b for b in t.split('==================')) else 1)
PY
  then race=$((race+1)); else other=$((other+1)); fi
done
echo "$V, $([ -z "$SCHED" ] && echo plain || echo forced): target race in $race of $N runs, passed $pass, other failure $other"
SH
export HOME=/home/agent; exec runuser -u agent -- bash /tmp/inner.sh
IN
