#!/command/with-contenv bash
# shellcheck shell=bash
set -eu

readonly VAAPI_DIR="/vaapi-amdgpu"
readonly PMS_DIR="/usr/lib/plexmediaserver"
readonly LOG_PREFIX="[vaapi-amdgpu]"

log() { echo "$LOG_PREFIX $*"; }

if [ ! -e "$VAAPI_DIR/dri/radeonsi_drv_video.so" ]; then
  log "Mesa VA driver missing at $VAAPI_DIR/dri/radeonsi_drv_video.so — skipping wrapper install"
  exit 0
fi
if [ ! -e "$VAAPI_DIR/lib/libc.musl-x86_64.so.1" ]; then
  log "Alpine musl missing at $VAAPI_DIR/lib/libc.musl-x86_64.so.1 — skipping wrapper install"
  exit 0
fi
if [ ! -e /dev/dri/renderD128 ]; then
  log "/dev/dri/renderD128 not found — GPU not passed through, skipping wrapper install"
  exit 0
fi

if [ ! -e /usr/share/libdrm/amdgpu.ids ]; then
  mkdir -p /usr/share/libdrm
  ln -sf "$VAAPI_DIR/share/libdrm/amdgpu.ids" /usr/share/libdrm/amdgpu.ids
  log "linked amdgpu.ids -> $VAAPI_DIR/share/libdrm/amdgpu.ids"
fi

wrap_binary() {
  local target="$1"
  if [ ! -e "$target" ]; then
    log "$target not found — skipping"
    return 0
  fi
  if [ -e "${target}.orig" ]; then
    log "$target already wrapped"
    return 0
  fi
  mv "$target" "${target}.orig"
  cat > "$target" <<EOF
#!/bin/bash
export LD_LIBRARY_PATH="$VAAPI_DIR/lib:\${LD_LIBRARY_PATH:-}"
export LIBVA_DRIVERS_PATH="$VAAPI_DIR/dri"
exec "${target}.orig" "\$@"
EOF
  chmod +x "$target"
  log "wrapped $target"
}

wrap_binary "$PMS_DIR/Plex Transcoder"
wrap_binary "$PMS_DIR/Plex Media Server"

log "init complete"
