FROM almalinux:10.3@sha256:ccf217024b3d5e268cc208d1edb384a1edee6359370cf6ea1ecbc42254e57375 AS main

RUN <<ENDRUN
  set -eux
  dnf upgrade -y --security
  dnf install -y jq rsync tmux
  dnf clean all
  rm -rf /var/cache/dnf
ENDRUN

COPY --chmod=0755 routeviews.sh /opt/routeviews-sync/
COPY --chmod=0644 README.md /opt/routeviews-sync/
