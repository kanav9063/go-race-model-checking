#!/bin/bash
# One run of the reproducer. It fails (non-zero exit) when the race detector reports a race.
cd /workspace/codebase/go/vt/zktopo
export GOMAXPROCS=2
exec /workspace/bin/reproducer.test -test.run '^(TestActions)$' -test.count=1 -test.timeout=60s
