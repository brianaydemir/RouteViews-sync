FROM almalinux:10.3@sha256:ccf217024b3d5e268cc208d1edb384a1edee6359370cf6ea1ecbc42254e57375 AS main

ARG TARGETARCH
RUN --mount=type=bind,source=routeviews.sh,target=/mnt/context/routeviews.sh \
    --mount=type=bind,source=README.md,target=/mnt/context/README.md \
    --mount=type=bind,source=docs/reference.md,target=/mnt/context/docs/reference.md \
    <<ENDRUN
  set -eux

  dnf upgrade -y --security
  dnf install -y https://repo.osg-htc.org/osg/26-main/osg-26-main-el10-release-latest.rpm
  dnf install -y jq pelican procps rsync tmux
  dnf clean all
  rm -rf /var/cache/dnf

  # EPEL 10 has no tini package, so install the static binary
  # from tini's GitHub release. Each binary's GPG signature was verified
  # before its hash was pinned here.
  case "${TARGETARCH}" in
    amd64) sha256=c5b0666b4cb676901f90dfcb37106783c5fe2077b04590973b885950611b30ee ;;
    arm64) sha256=eae1d3aa50c48fb23b8cbdf4e369d0910dfc538566bfd09df89a774aa84a48b9 ;;
    *) echo "ERROR: no tini binary for ${TARGETARCH}" >&2; exit 1 ;;
  esac
  curl -fsSL -o /usr/local/bin/tini \
    "https://github.com/krallin/tini/releases/download/v0.19.0/tini-static-${TARGETARCH}"
  echo "${sha256}  /usr/local/bin/tini" | sha256sum -c -
  chmod 0755 /usr/local/bin/tini

  install -D -m 0755 /mnt/context/routeviews.sh /opt/routeviews-sync/routeviews.sh
  install -D -m 0644 /mnt/context/README.md /opt/routeviews-sync/README.md
  install -D -m 0644 /mnt/context/docs/reference.md /opt/routeviews-sync/docs/reference.md
ENDRUN

ENTRYPOINT ["/usr/local/bin/tini", "--"]
CMD ["/bin/bash"]
