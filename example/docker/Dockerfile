# vitess at the buggy revision, with Go 1.16 and its race detector. Build context: this folder.
FROM golang:1.16@sha256:5f6a4662de3efc6d6bb812d02e9de3d8698eea16b8eb7281f03e6f3e8383018e
RUN { apt-get update || { sed -i -e 's|deb.debian.org|archive.debian.org|g' -e 's|security.debian.org|archive.debian.org|g' -e '/-updates/d' /etc/apt/sources.list && apt-get -o Acquire::Check-Valid-Until=false update; }; } && apt-get install -y --no-install-recommends patch $(command -v python3 >/dev/null || echo python3) \
    && rm -rf /var/lib/apt/lists/*
RUN useradd -m agent && mkdir -p /workspace/bin && chown -R agent /workspace
USER agent
ENV CGO_ENABLED=1 GOTOOLCHAIN=local GOWORK=off GOFLAGS=-mod=mod
# System packages the test needs, installed as root.
USER root
RUN { apt-get update || { sed -i -e 's|deb.debian.org|archive.debian.org|g' -e 's|security.debian.org|archive.debian.org|g' -e '/-updates/d' /etc/apt/sources.list && apt-get -o Acquire::Check-Valid-Until=false update; }; } && apt-get install -y --no-install-recommends libzookeeper-mt-dev && rm -rf /var/lib/apt/lists/*
USER agent
# Only the buggy revision, without history. The patches are applied at run time.
RUN git init -q /workspace/codebase && cd /workspace/codebase \
    && for i in 1 2 3 4 5; do git fetch -q --depth 1 https://github.com/vitessio/vitess.git 7696ccbf347b415e323092aa6d9605987c5ce39a && break; [ $i = 5 ] && exit 1; sleep $((i * 30)); done \
    && git checkout -q FETCH_HEAD && rm -rf .git
# Where modules come from while building.
ARG GOPROXY=https://proxy.golang.org,direct
RUN cd /workspace/codebase && go mod init github.com/youtube/vitess
RUN cd /workspace/codebase && go mod tidy -e
RUN cd /workspace/codebase && go get github.com/golang/glog@v1.0.0
# The module files of the first build, so this build uses the same versions.
COPY --chown=agent modules /workspace/codebase
COPY --chown=agent reproduce /workspace/reproduce
# Download modules with one race build and a listing of the plain build's packages,
# then delete the build cache and the module zips.
RUN cd /workspace/codebase && GOMAXPROCS=2 bash /workspace/reproduce/build_sanitizer.sh \
    && (cd go/vt/zktopo && go list -e -deps -test . > /dev/null) \
    && rm -f /workspace/bin/reproducer.test && go clean -cache \
    && zips="$(go env GOMODCACHE)/cache/download" \
    && if [ -d "$zips" ]; then find "$zips" -name '*.zip' -delete; fi
ENV GOPROXY=off
WORKDIR /workspace/codebase
