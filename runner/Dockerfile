# Ephemeral self-hosted GitHub Actions runner (arm64 and x86_64). See run.sh and the README.
FROM debian:trixie-slim
ARG TARGETARCH
ARG RUNNER_VERSION=2.339.1
ARG RUNNER_SHA256_AMD64=54f810059f43463d2caf9d57fec2fc04fab8f57fd207c6d77be57ff7f07ba11f
ARG RUNNER_SHA256_ARM64=e281e58381a03c67a5f4387b0323ac57c879e24872a46e14570b1ef0690f49d0
ARG TRIVY_VERSION=0.77.0
ARG TRIVY_SHA256_AMD64=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
ARG TRIVY_SHA256_ARM64=fd74c0251b136a68532f1cdbe38c3a52c2da1b4f11b0b81f643babfbc36ca595

# gh: the changes job drafts and reads the PR. nodejs: pyright (its own download fails on arm64).
# procps: `ps` for the perf gate. unzip: setup-deno. libegl1, libgl1, libdbus-1-3, libxkbcommon0: PySide6 imports.
# imagemagick-7.q16hdri: `magick` for the PSB and meteor tests.
# build-essential, pkg-config, libssl-dev: C linker and headers for Rust builds, OpenSSL for openssl-sys (AstrolapseLab).
# docker.io (daemon), docker-cli, docker-buildx (BuildKit for the CLI), iptables: the job's own Docker daemon (DIND=1, see entrypoint.sh).
RUN apt-get update -q && apt-get install -yq --no-install-recommends \
      git gh nodejs curl ca-certificates util-linux procps unzip build-essential pkg-config libssl-dev \
      libegl1 libgl1 libdbus-1-3 libxkbcommon0 imagemagick-7.q16hdri docker.io docker-cli docker-buildx iptables \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
      amd64) r=x64;   rsum=$RUNNER_SHA256_AMD64; t=64bit; tsum=$TRIVY_SHA256_AMD64 ;; \
      arm64) r=arm64; rsum=$RUNNER_SHA256_ARM64; t=ARM64; tsum=$TRIVY_SHA256_ARM64 ;; \
      *) echo "unsupported arch $arch" >&2; exit 1 ;; \
    esac; \
    useradd --create-home --shell /bin/bash --groups docker runner; \
    mkdir /home/runner/actions-runner; cd /home/runner/actions-runner; \
    curl -fsSL -o runner.tgz "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${r}-${RUNNER_VERSION}.tar.gz"; \
    echo "$rsum  runner.tgz" | sha256sum -c -; \
    tar xzf runner.tgz; rm runner.tgz; \
    ./bin/installdependencies.sh; rm -rf /var/lib/apt/lists/*; \
    chown -R runner:runner /home/runner; \
    curl -fsSL -o /tmp/trivy.tgz "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-${t}.tar.gz"; \
    echo "$tsum  /tmp/trivy.tgz" | sha256sum -c -; \
    tar xzf /tmp/trivy.tgz -C /usr/local/bin trivy; rm /tmp/trivy.tgz

COPY entrypoint.sh /entrypoint.sh
# Used only by compose/docker-compose.yml (run.sh keeps /entrypoint.sh).
COPY compose/entrypoint.sh /compose-entrypoint.sh
# Starts as root so the entrypoint can run dockerd; it then drops to `runner`.
WORKDIR /home/runner/actions-runner
ENTRYPOINT ["/entrypoint.sh"]
