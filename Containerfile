ARG BASE_IMAGE=quay.io/fedora/fedora-bootc:45
# From kernel/build.sh (kernel/asahi/build.sh); CI passes ghcr.io/<owner>/<platform>-kernel(-ogc).
ARG KERNEL_IMAGE=localhost/ps5-kernel:latest

FROM ${KERNEL_IMAGE} AS kernel

FROM scratch AS ctx
COPY build /

FROM ${BASE_IMAGE}
# build/<platform>/
ARG PLATFORM=ps5
# images.json's kernel: a flavor of <platform>-kernel, or one build/<platform>/platform.sh takes from a repository.
ARG KERNEL=
RUN --mount=type=bind,from=ctx,src=/,dst=/ctx \
    --mount=type=bind,from=kernel,src=/,dst=/ctx-kernel \
    --mount=type=tmpfs,dst=/run \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build.sh
# LINT=0: local builds under rosetta only.
ARG LINT=1
# The base's /run and /tmp go in the lint's layer: build.sh had a tmpfs on both.
# With no network the build mounts nothing on /etc/resolv.conf, so the image's own is written here: a regular one is
# not empty and readable by every user, and NetworkManager keeps that mode when it rewrites it. A symlink
# (systemd-resolved's) stays.
RUN --network=none --mount=type=bind,from=ctx,src=/,dst=/ctx \
    /ctx/empty-run-tmp.sh && \
    { [ -L /etc/resolv.conf ] || { [ -s /etc/resolv.conf ] || echo '# NetworkManager writes this file' > /etc/resolv.conf; \
      chmod 0644 /etc/resolv.conf; }; } && \
    { [ "$LINT" = 0 ] || bootc container lint; }
