# Fork layer on top of the image built from upstream's deploy/Dockerfile (+ fork patch).
#   docker build -f deploy/Dockerfile ... -t od-base .        (in the patched tree, see build.sh)
#   docker build -f docker/Dockerfile --build-arg BASE=od-base ...
#
# Base is node:24-alpine (musl). Baked in: only open-source software that may be redistributed
# (opencode MIT, HyperFrames Apache-2.0, Chromium, ffmpeg). Claude Code is proprietary and is NOT
# in the image: docker/entrypoint.sh installs it from npm into the data volume at start.
ARG BASE
FROM ${BASE}

ARG OD_VERSION=unknown
ARG OD_UPSTREAM_TAG=unknown
ARG OD_REVISION=unknown
ARG OD_CREATED=unknown

USER root

# chromium + ffmpeg/ffprobe: HyperFrames renders frames with Chromium and encodes with ffmpeg.
# libgcc/libstdc++/ripgrep: the musl build of the Claude Code native binary needs them
#   (with USE_BUILTIN_RIPGREP=0 it uses the system rg, as Anthropic documents for Alpine).
# fonts: compositions and generated HTML need real fonts or text renders as boxes.
# python3 + rsvg-convert: agent-side tooling such as the logo-design skill's scripts (SVG audit,
#   PNG renders, favicon.ico) that design runs call from their shell.
RUN apk add --no-cache \
      chromium ffmpeg ripgrep libgcc libstdc++ curl fontconfig \
      font-noto font-noto-emoji font-inter ttf-dejavu \
      python3 rsvg-convert \
 && mkdir -p /opt/od-tools

# opencode + HyperFrames: whatever is latest on npm when the image is built.
ENV PUPPETEER_SKIP_DOWNLOAD=1 npm_config_update_notifier=false
RUN cd /opt/od-tools \
 && echo '{"name":"od-baked-tools","private":true}' > package.json \
 && npm install --no-audit --no-fund --loglevel=error opencode-ai@latest hyperframes@latest \
 && npm cache clean --force \
 && node -e "const v=n=>require('/opt/od-tools/node_modules/'+n+'/package.json').version; console.log('baked: opencode-ai', v('opencode-ai'), '| hyperframes', v('hyperframes'))" \
 && /opt/od-tools/node_modules/.bin/opencode --version

# Upstream's runtime stage omits design-templates/ (the rendering catalogue, incl. the `hyperframes`
# skill the daemon resolves for `od project create --skill hyperframes` and the Templates tab), so
# take it from the patched source tree, passed as the named build context `src`.
COPY --from=src --chown=open-design:open-design /design-templates /app/design-templates

COPY --chmod=755 docker/entrypoint.sh /usr/local/bin/od-entrypoint

# Heap: upstream ships 192 MB, too small for agents + video. Overridable: set NODE_OPTIONS at run time.
# PATH: the persistent Claude Code install dir comes first so `docker exec` sees it as well.
ENV NODE_OPTIONS=--max-old-space-size=2048 \
    OD_DATA_DIR=/app/.od \
    HOME=/app/.od/home \
    PATH=/app/.od/claude-code/node_modules/.bin:/opt/od-tools/node_modules/.bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    USE_BUILTIN_RIPGREP=0 \
    OD_HYPERFRAMES_BIN=/opt/od-tools/node_modules/hyperframes/bin/hyperframes.mjs \
    HYPERFRAMES_BROWSER_PATH=/usr/bin/chromium \
    HYPERFRAMES_NO_TELEMETRY=1 \
    DO_NOT_TRACK=1 \
    HYPERFRAMES_NO_UPDATE_CHECK=1 \
    HYPERFRAMES_SKIP_SKILLS=1

LABEL org.opencontainers.image.title="open-design" \
      org.opencontainers.image.description="OpenDesign (upstream release + folder-picker patch) with opencode, HyperFrames, Chromium and ffmpeg. Claude Code is installed at first start." \
      org.opencontainers.image.source="https://github.com/FranP-code/open-design" \
      org.opencontainers.image.url="https://github.com/FranP-code/open-design" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.version="${OD_VERSION}" \
      org.opencontainers.image.revision="${OD_REVISION}" \
      org.opencontainers.image.created="${OD_CREATED}" \
      org.opencontainers.image.base.name="${OD_UPSTREAM_TAG}" \
      dev.franp.od.upstream-tag="${OD_UPSTREAM_TAG}"

HEALTHCHECK --interval=30s --timeout=5s --start-period=150s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:7456/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]

USER open-design
ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/od-entrypoint"]
CMD ["node", "apps/daemon/dist/cli.js", "--no-open"]
