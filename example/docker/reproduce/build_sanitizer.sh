#!/bin/bash
# Build the test binary once, with the Go race detector.
set -eu
cd /workspace/codebase/go/vt/zktopo
go test -vet=off -race -c -o /workspace/bin/reproducer.test .
