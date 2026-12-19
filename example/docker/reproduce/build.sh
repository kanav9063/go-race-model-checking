#!/bin/bash
# Build the test binary once, without the race detector.
set -eu
cd /workspace/codebase/go/vt/zktopo
go test -vet=off -c -o /workspace/bin/reproducer.test .
