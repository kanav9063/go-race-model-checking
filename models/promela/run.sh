#!/bin/bash
# run.sh VERSION(buggy|fixed) DEF(HB|LOCKSET) PROP(race|panic|bad|hang)
v=$1; d=$2; p=$3; D=""; [ $v = fixed ] && D="$D -DFIXED"; [ $d = LOCKSET ] && D="$D -DLOCKSET"
case $p in race) D="$D -DPROP_RACE";; panic) D="$D -DPROP_PANIC";; bad) D="$D -DPROP_BAD";; hang) D="$D -DNOPROPS";; esac
E=-E; [ $p = hang ] && E=""; tag=$v-$d-$p; mkdir -p out-$tag
cp fakezk.pml out-$tag/ && cd out-$tag && docker run --rm --network none --cpus 2 -m 4g -u $(id -u):$(id -g) -v $PWD:/w -w /w fvstudy-ctools sh -c "E=$E; spin $D -a fakezk.pml > spin.log 2>&1 && gcc -O2 -DSAFETY -o pan pan.c > gcc.log 2>&1 && ./pan -m100000 $E > pan.log 2>&1; spin -t -p $D fakezk.pml > trail.txt 2>&1"
r=$(grep -oE "assertion violated|invalid end state|errors: [0-9]+" pan.log | head -2 | tr '\n' ' ')
echo -e "promela\t$v\t$d\t$p\t$r\t$(grep -oE '[0-9]+ states, stored' pan.log)"
