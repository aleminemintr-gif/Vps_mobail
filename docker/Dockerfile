# syntax=docker/dockerfile:1
#
# vps_mobail control plane: api.py + the X11/VNC tooling that Linux instances need.
# Android is NOT in this image. It is the redroid container in docker-compose.yml,
# and this container drives it over adb on the compose network.
#
# Build from the repository root:
#   docker build -f docker/Dockerfile -t vps-mobail/api .
FROM debian:13-slim

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    VPS_MOBAIL_ROOT=/var/lib/vps_mobail \
    VPS_MOBAIL_CONF=/etc/vps_mobail \
    VPS_MOBAIL_LOG=/var/log/vps_mobail/api.log \
    VPS_MOBAIL_ADB_SERIAL=android:5555

# Versions are deliberately not pinned: the base is debian:13-slim, and pinning the
# Debian package versions breaks the build as soon as the archive moves on.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      python3 \
      ca-certificates \
      adb \
      xvfb \
      x11vnc \
      novnc \
      websockify \
      xdotool \
      imagemagick \
      xterm \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/vps_mobail
COPY api.py mcp.py /opt/vps_mobail/
COPY apps.json /etc/vps_mobail/apps.json
COPY docker/entrypoint.sh /usr/local/bin/vps-mobail-entrypoint
COPY docker/api-healthcheck.sh /usr/local/bin/vps-mobail-healthcheck

RUN chmod 0755 \
      /opt/vps_mobail/api.py \
      /opt/vps_mobail/mcp.py \
      /usr/local/bin/vps-mobail-entrypoint \
      /usr/local/bin/vps-mobail-healthcheck \
 && mkdir -p /var/lib/vps_mobail/instances /var/log/vps_mobail /etc/vps_mobail

# 8787 API, then one VNC and one noVNC port per Linux instance: 5901/6081, 5902/6082, ...
EXPOSE 8787 5901-5910 6081-6090

HEALTHCHECK --interval=15s --timeout=5s --start-period=15s --retries=4 \
  CMD ["/usr/local/bin/vps-mobail-healthcheck"]

ENTRYPOINT ["/usr/local/bin/vps-mobail-entrypoint"]
CMD ["--host", "0.0.0.0", "--port", "8787"]
