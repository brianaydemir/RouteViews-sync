FROM almalinux:9.9@sha256:02df05719ef287ebd0df0a1eedb9172a00bd70703aed7b25660e426b8e0d6047 AS main

RUN <<ENDRUN
  set -eux
  dnf upgrade -y --security
  dnf install -y jq rsync tmux
  dnf clean all
  rm -rf /var/cache/dnf
ENDRUN

COPY --chmod=0755 routeviews.sh /opt/routeviews-sync/
COPY --chmod=0644 README.md /opt/routeviews-sync/
