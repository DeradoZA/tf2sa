# One image for every TF2SA server type: a thin layer over melkortf/tf2-competitive,
# which provides TF2 (baked in), SourceMod, the league configs and the plugins.
# SERVER_TYPE picks a directory in types/ when the container starts.
#
# Dependabot opens a PR when upstream releases, usually for a TF2 patch. To bump by hand,
# keep the tag and digest together:
#   docker buildx imagetools inspect ghcr.io/melkortf/tf2-competitive:<tag>
FROM ghcr.io/melkortf/tf2-competitive:4.1.20@sha256:d6b8c369847fb8fd2fc1db303ae3f906e98e8b21f2b51444c3e009d6662510e2

ARG GIT_SHA=unknown
LABEL org.opencontainers.image.source="https://github.com/DeradoZA/tf2sa" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.description="TF2SA game server"

# Upstream: USER tf2, WORKDIR /home/tf2/server (= $SERVER_DIR)
COPY --chown=tf2:tf2 cfg/ tf/cfg/
COPY --chown=tf2:tf2 plugins/ tf/addons/sourcemod/plugins/disabled/
COPY types/ /opt/tf2sa/types/
COPY entrypoint.sh healthcheck.sh /opt/tf2sa/
COPY rcon.sh /usr/local/bin/rcon

# - TF2 updates arrive only with a new base image. Upstream runs steamcmd on every start,
#   and once the image is a patch behind, that downloads about 12 GB into each container.
#   Stubbing steamcmd out keeps disk use flat and every server on the version we tested.
# - Upstream's template forces SourceTV on at every map load, which makes fixstvslot reload
#   the map in a loop on types without it. The entrypoint sets tv_enable per type instead.
# - The echo tells the smoke test, through the container's log, that a map and its configs have
#   loaded. RCON connections made before that can hang.
# - Plugins that only suit some types start disabled, and types opt in with PLUGINS_ON.
# - Logs, demos and SourceMod's databases become links into /state, set by the entrypoint.
# - /state is the mount point of a named volume, which takes its ownership from the image, so
#   it must belong to tf2.
USER root
RUN printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/share/Steam/steamcmd/steamcmd.sh" \
 && sed -i '/^tv_enable /d' tf/cfg/server.cfg.template \
 && printf '\nexec tf2sa_base\nexec tf2sa_type\necho "[tf2sa] configs loaded"\n' >> tf/cfg/server.cfg.template \
 && . /opt/tf2sa/types/match-plugins.env \
 && for p in mge $MATCH_PLUGINS; do mv "tf/addons/sourcemod/plugins/$p.smx" tf/addons/sourcemod/plugins/disabled/ || exit 1; done \
 && rm -f tf/addons/sourcemod/plugins/disabled/.gitkeep \
 && rm -rf tf/demos tf/logs tf/addons/sourcemod/data/sqlite \
 && install -d -o tf2 -g tf2 /state
USER tf2

# Upstream's check, on the port the entrypoint claimed. The first boot downloads the maps.
HEALTHCHECK --interval=10s --timeout=10s --start-period=10m CMD ["/opt/tf2sa/healthcheck.sh"]

ENTRYPOINT ["/opt/tf2sa/entrypoint.sh"]
