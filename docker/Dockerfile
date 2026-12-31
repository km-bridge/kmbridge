# syntax=docker/dockerfile:1
# SPDX-License-Identifier: MIT
#
# KMBridge container image. Build it with scripts/build-image.sh, which lays out the context from a release:
#   bin/<amd64|arm64|armv5>/kmbridge   the release binary, signature trailer included
#   kmbridge-entry                     docker/kmbridge-entry
#
# busybox provides the sh and tar that installing an update package needs; the bridge itself is a static binary.
# /usr/bin/kmbridge is the base: on start it switches to an update installed from the web UI (/data/bin/kmbridge)
# when that one is newer, or was installed while this same image was running. kmbridge-entry starts it again
# after it exits, which restarting from the web UI and every update do.
FROM busybox:uclibc@sha256:b2e35951f72501f6a99f1bf45bcfe6d4795be08c518c2f97d0ed2fe776958a3b

ARG TARGETARCH
ARG TARGETVARIANT
COPY --chmod=0755 bin/${TARGETARCH}${TARGETVARIANT}/kmbridge /usr/bin/kmbridge
COPY --chmod=0755 kmbridge-entry /usr/bin/kmbridge-entry

ENV KNX_DATA_PATH=/data
WORKDIR /data
VOLUME /data
EXPOSE 8080

ENTRYPOINT ["/usr/bin/kmbridge-entry"]
