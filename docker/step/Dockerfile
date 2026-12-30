# syntax=docker/dockerfile:1
# The step image of project.yaml `steps.server` and `steps.scripts`. The factory builds it on the step host from this file
# alone (no build context) and caches it by content. Steps run as the host's uid, never root: everything is in system paths.
FROM ubuntu:24.04

# Twins: BUN_VERSION is package.json's packageManager; the ffmpeg tag and archive are those of .github/workflows/check.yml.
# scripts/step-image.test.ts fails when either side moves alone.
ARG BUN_VERSION=1.5.0
ARG FFMPEG_TAG=autobuild-2026-11-30-12-45
ARG FFMPEG_ARCHIVE=ffmpeg-n9.1-7-gb19b76de55-linux64-gpl-9.1.tar.xz

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git make jq shellcheck openssl rsync zsh perl procps unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*

# bun, checked against the checksum file of its release.
RUN set -eu; base="https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}"; cd "$(mktemp -d)"; \
    curl -fsSL --retry 3 -O "$base/bun-linux-x64.zip" -O "$base/SHASUMS256.txt"; \
    grep ' bun-linux-x64.zip$' SHASUMS256.txt | sha256sum -c -; \
    unzip -q bun-linux-x64.zip; \
    install -m 0755 bun-linux-x64/bun /usr/local/bin/bun; \
    ln -s bun /usr/local/bin/bunx

# ffmpeg and ffprobe, checked the same way.
RUN set -eu; base="https://github.com/BtbN/FFmpeg-Builds/releases/download/${FFMPEG_TAG}"; cd "$(mktemp -d)"; \
    curl -fsSL --retry 3 -O "$base/${FFMPEG_ARCHIVE}" -O "$base/checksums.sha256"; \
    grep " ${FFMPEG_ARCHIVE}\$" checksums.sha256 | sha256sum -c -; \
    tar -xJf "${FFMPEG_ARCHIVE}" --strip-components=2 --wildcards '*/bin/ffmpeg' '*/bin/ffprobe'; \
    install -m 0755 ffmpeg ffprobe /usr/local/bin/; \
    rm -rf "$PWD"

# The factory runs the step as the host's uid; this only keeps any other run of the image off root.
USER ubuntu
