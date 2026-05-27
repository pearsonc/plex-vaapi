# syntax=docker/dockerfile:1.6
ARG ALPINE_VERSION=edge
ARG PLEX_IMAGE=lscr.io/linuxserver/plex:latest

FROM alpine:${ALPINE_VERSION} AS extractor

SHELL ["/bin/ash", "-o", "pipefail", "-c"]

RUN apk add --no-cache \
      mesa-va-gallium \
      libva \
      libva-utils \
      libdrm \
      pax-utils

RUN set -eux; \
    mkdir -p /out/bin /out/lib /out/dri /out/share/libdrm; \
    cp -L /usr/bin/vainfo /out/bin/vainfo; \
    cp -L /usr/lib/dri/radeonsi_drv_video.so /out/dri/radeonsi_drv_video.so; \
    for f in /usr/lib/libgallium*.so* /usr/lib/libva.so* /usr/lib/libva-drm.so* /usr/lib/libva-x11.so* \
             /usr/lib/libdrm.so* /usr/lib/libdrm_amdgpu.so* /usr/lib/libdrm_radeon.so*; do \
      [ -e "$f" ] && cp -d "$f" /out/lib/ || true; \
    done; \
    cp -d /lib/ld-musl-x86_64.so.1 /out/lib/; \
    cp -d /lib/libc.musl-x86_64.so.1 /out/lib/; \
    cp /usr/share/libdrm/amdgpu.ids /out/share/libdrm/; \
    { \
      ldd /out/dri/radeonsi_drv_video.so 2>/dev/null; \
      ldd /out/bin/vainfo 2>/dev/null; \
      for f in /usr/lib/libgallium*.so* /usr/lib/libva*.so* /usr/lib/libdrm*.so*; do \
        [ -e "$f" ] && ldd "$f" 2>/dev/null; \
      done; \
    } | grep -oE "/(lib|usr/lib)[^ ]*\.so[^ ]*" | sort -u | while read -r lib; do \
      [ -e "$lib" ] || continue; \
      cp -dn "$lib" /out/lib/ 2>/dev/null || true; \
      real="$(readlink -f "$lib")"; \
      [ "$real" != "$lib" ] && [ -e "$real" ] && cp -dn "$real" /out/lib/ 2>/dev/null || true; \
    done; \
    echo "Extracted $(find /out/lib -mindepth 1 -maxdepth 1 | wc -l) libs ($(du -sh /out/lib | cut -f1)), driver $(stat -c %s /out/dri/radeonsi_drv_video.so) bytes"

FROM ${PLEX_IMAGE}

COPY --from=extractor /out /vaapi-amdgpu

COPY custom-cont-init.d/50-vaapi-amdgpu.sh /custom-cont-init.d/50-vaapi-amdgpu.sh
RUN chmod +x /custom-cont-init.d/50-vaapi-amdgpu.sh
