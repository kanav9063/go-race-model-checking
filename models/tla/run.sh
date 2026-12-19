#!/bin/bash
# usage: run.sh SPEC FIXED RACEDEF PROP [MaxIter]
#   PROP: race | panic | baddata | hang   (one property per run, so each gets its own trace)
spec=$1; fixed=$2; rd=$3; prop=$4; mi=${5:-3}
mkdir -p out; tag="$spec-$fixed-$rd-$prop-$mi"
case $prop in
  race) inv=NoRace; [ "$rd" = SIMUL ] && inv=NoSimulRace; dl=-deadlock;;
  panic) inv=NoPanic; dl=-deadlock;;
  baddata) inv=NoBadData; dl=-deadlock;;
  hang) inv=""; dl="";;
esac
{ echo "SPECIFICATION Spec"; echo "CONSTANTS Fixed = $fixed"; echo "  RaceDef = \"$rd\""; echo "  MaxIter = $mi"; [ -n "$inv" ] && echo "INVARIANT $inv"; } > out/$tag.cfg
cd out && cp ../$spec.tla . && S0=$(date +%s.%N); timeout 3600 ../../../tools/jdk/bin/java -XX:+UseParallelGC -cp ../../../tools/tla2tools.jar tlc2.TLC -workers 4 $dl -config $tag.cfg $spec.tla > $tag.log 2>&1; S1=$(date +%s.%N)
r=$(grep -oE "Invariant [A-Za-z]+ is violated|Deadlock reached|No error has been found" $tag.log | head -1)
s=$(grep -oE "[0-9]+ distinct states found" $tag.log | tail -1)
d=$(grep -oE "depth of the complete state graph search is [0-9]+" $tag.log | grep -oE "[0-9]+$")
echo -e "$spec\t$fixed\t$rd\t$prop\t$mi\t${r:-ERROR}\t$s\t$(echo "$S1 - $S0" | bc 2>/dev/null || python3 -c "print(round($S1-$S0,1))")s"
