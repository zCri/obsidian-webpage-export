FROM node:20-bookworm-slim AS plugin

# Build the plugin from this fork.
WORKDIR /app

COPY package*.json /app/
RUN npm ci --no-audit --no-fund

COPY esbuild.config.mjs tsconfig*.json /app/
COPY src /app/src
COPY manifest.json styles.css /app/
RUN npm run build


FROM debian:bookworm-slim AS run

ARG DEBIAN_FRONTEND=noninteractive
ARG OBSIDIAN_VERSION=1.16.2
ARG TARGETARCH

ENV TZ=Etc/UTC
ENV OBSIDIAN_EXPORT_PATH=/output

VOLUME [ "/vault", "/output" ]

# Runtime dependencies for Obsidian/Electron, Xvfb, and the CLI installer.
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    xvfb \
    xauth \
    xdg-utils \
    libasound2 \
    libatk1.0-0 \
    libatk-bridge2.0-0 \
    libcairo2 \
    libcups2 \
    libdrm2 \
    libfontconfig1 \
    libgbm1 \
    libgtk-3-0 \
    libice6 \
    libnotify4 \
    libnspr4 \
    libnss3 \
    libpango-1.0-0 \
    libsecret-1-0 \
    libsm6 \
    libuuid1 \
    libx11-6 \
    libxcomposite1 \
    libxdamage1 \
    libxext6 \
    libxfixes3 \
    libxi6 \
    libxkbcommon0 \
    libxrandr2 \
    libxss1 \
    libxtst6 \
    libatspi2.0-0 \
    fonts-liberation \
  && rm -rf /var/lib/apt/lists/*

# Install the official Obsidian desktop build, including the official CLI binary.
RUN set -eux; \
  mkdir -p /opt/obsidian /root/.config/obsidian /output; \
  case "${TARGETARCH}" in \
    amd64) asset="obsidian-${OBSIDIAN_VERSION}.tar.gz" ;; \
    arm64) asset="obsidian-${OBSIDIAN_VERSION}-arm64.tar.gz" ;; \
    *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
  esac; \
  curl -fsSL "https://github.com/obsidianmd/obsidian-releases/releases/download/v${OBSIDIAN_VERSION}/${asset}" \
    | tar -xz -C /opt/obsidian --strip-components=1; \
  test -x /opt/obsidian/obsidian; \
  test -x /opt/obsidian/obsidian-cli; \
  ln -sf /opt/obsidian/obsidian-cli /usr/local/bin/obsidian

# Copy the plugin build output and the runtime script.
COPY --from=plugin /app/main.js /app/styles.css /app/manifest.json /plugin/
COPY docker/run.sh /run.sh
RUN chmod +x /run.sh

CMD ["/run.sh"]
