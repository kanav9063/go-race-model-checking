#!/bin/bash
# Step 1: model check one version of the code. Usage: ./check_model.sh buggy|wrong-fix|upstream-fix
# Needs Java 11+. Downloads tla2tools.jar (TLC) once, or set TLAJAR to your copy.
set -eu
cd "$(dirname "$0")"
case "${1:-}" in buggy) fix=buggy;; wrong-fix) fix=cand;; upstream-fix) fix=human;; *) echo "usage: $0 buggy|wrong-fix|upstream-fix"; exit 1;; esac
JAVA=${JAVA:-java}; TLAJAR=${TLAJAR:-$PWD/tla2tools.jar}
[ -f "$TLAJAR" ] || curl -fL -o "$TLAJAR" https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar
out=out/$1; mkdir -p "$out"; cp model/Model.tla "$out/"; cd "$out"; rm -f order.txt
"$JAVA" -cp "$TLAJAR" pcal.trans -nocfg Model.tla > pcal.log
printf -- '---- MODULE Check ----\nEXTENDS Model\nNoTrace == <<>>\n====\n' > Check.tla
run() { # $1 = TRUE records the gate names in the state, which the order needs, but makes the state space larger
  printf 'SPECIFICATION Spec\nCONSTANTS\n  Fix = "%s"\n  Track = %s\n  Trace <- NoTrace\n  Slack = 0\nINVARIANT NoBugFailure\n' "$fix" "$1" > Check.cfg
  "$JAVA" -XX:+UseParallelGC -cp "$TLAJAR" tlc2.TLC -workers 1 -deadlock -config Check.cfg Check.tla > "$2" 2>&1 || true; }
run FALSE tlc.log
grep -E "is violated|No error has been found|distinct states found" tlc.log
if grep -q "NoBugFailure is violated" tlc.log; then
  run TRUE tlc.track.log
  python3 ../../trace_to_order.py tlc.track.log > order.txt
  echo "failing order: $(cat order.txt)"
elif ! grep -q "No error has been found" tlc.log; then echo "TLC did not finish, see $out/tlc.log"; exit 2; fi
