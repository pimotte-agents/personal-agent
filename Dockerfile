FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl gnupg git build-essential iptables jq vim \
      graphviz sqlite3 chromium \
      procps file ripgrep python3-pip python3-venv poppler-utils openssh-client sudo tzdata \
      texlive-latex-base texlive-latex-recommended texlive-fonts-recommended \
      texlive-latex-extra latexmk \
      qemu-user-static linux-perf zstd pigz firefox-esr gcc-aarch64-linux-gnu libc6-dev-arm64-cross \
      binutils-multiarch gdb-multiarch hyperfine binaryen clang lld wabt erofs-utils \
      ffmpeg sox \
      pkg-config libcairo2-dev libpango1.0-dev python3-dev \
      dvisvgm texlive-science cm-super \
      fonts-noto-core fonts-inter \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
         -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
         > /etc/apt/sources.list.d/github-cli.list \
    && curl -fsSL https://deb.nodesource.com/setup_24.x | bash - \
    && apt-get install -y --no-install-recommends gh nodejs \
    && rm -rf /var/lib/apt/lists/*
RUN pip3 install --no-cache-dir --break-system-packages \
        manim networkx numpy scipy pydub faster-whisper
# Zig 0.16 (not packaged by Debian), e.g. for building unkernel from source.
ARG ZIG_VERSION=0.16.0
RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64 sha=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00 ;; \
      arm64) arch=aarch64 sha=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17 ;; \
      *) echo "no zig for $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/$ZIG_VERSION/zig-$arch-linux-$ZIG_VERSION.tar.xz" \
 && echo "$sha  /tmp/zig.tar.xz" | sha256sum -c - \
 && mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 \
 && ln -s /opt/zig/zig /usr/local/bin/zig \
 && rm /tmp/zig.tar.xz

# uv (and uvx) for Python projects/tools, copied from Astral's official image.
COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/

# Local time in the container (logs, commit timestamps, `date`) is Amsterdam time.
ENV TZ=Europe/Amsterdam
RUN ln -snf "/usr/share/zoneinfo/$TZ" /etc/localtime && echo "$TZ" > /etc/timezone

# claude and pi are installed by agent-start.sh into an npm prefix the agent user owns
# ($NPM_CONFIG_PREFIX, bind-mounted from .docker-cache), so they can auto-update themselves and
# the updates survive `--rm`. That prefix is last on PATH, behind the wrapper below.
#
# Container is an isolated sandbox (unprivileged user, network scoped by the entrypoint's
# iptables rule), so always run claude with permission prompts bypassed. The wrapper lives in
# /usr/local/bin, outside the npm prefix, so updates can't overwrite it, and it applies no matter
# how claude is invoked (interactively or via bin/claude-local, which execs "claude").
RUN printf '#!/usr/bin/env bash\nexec "$NPM_CONFIG_PREFIX/bin/claude" --dangerously-skip-permissions "$@"\n' \
      > /usr/local/bin/claude \
 && chmod 755 /usr/local/bin/claude

# Agent code runs as this user, not root. The entrypoint starts as root (needed for the iptables
# rule below), then drops to this user before running anything from /workspace.
RUN useradd --create-home --shell /bin/bash agent

RUN git config --system user.name "pimotte-agent" \
 && git config --system user.email "p.j.otte@tue.nl" \
 && git config --system credential.https://github.com.helper ghapp \
 && git config --system url."https://github.com/".insteadOf "git@github.com:" \
 && git config --system --add url."https://github.com/".insteadOf "ssh://git@github.com/"

# GitHub App auth: the private key is mounted under /root (0700, so `agent` can't read it) and only
# root can mint tokens from it. `agent` may run exactly gh-app-token via sudo, and the git
# credential helper and gh wrapper call it on demand, so tokens never go stale.
RUN chmod 700 /root \
 && printf '%s\n' \
      'agent ALL=(root) NOPASSWD: /usr/local/bin/gh-app-token "", /usr/local/bin/gh-app-token --refresh' \
      > /etc/sudoers.d/gh-app-token \
 && chmod 440 /etc/sudoers.d/gh-app-token \
 && visudo -cf /etc/sudoers.d/gh-app-token

# Debian marks the system Python as externally managed; in this throwaway container plain
# `pip install` (which falls back to ~/.local) is fine.
ENV PIP_BREAK_SYSTEM_PACKAGES=1

ENV HOME=/home/agent \
    ELAN_HOME=/home/agent/.elan \
    NPM_CONFIG_PREFIX=/home/agent/.npm-global
ENV PATH="${HOME}/bin:${ELAN_HOME}/bin:${PATH}:${NPM_CONFIG_PREFIX}/bin"

COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/agent-start.sh /usr/local/bin/agent-start.sh
COPY docker/gh-app-login.sh /usr/local/bin/gh-app-login
COPY docker/gh-app-token.sh /usr/local/bin/gh-app-token
COPY docker/git-credential-ghapp.sh /usr/local/bin/git-credential-ghapp
COPY docker/gh-wrapper.sh /usr/local/bin/gh
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/agent-start.sh /usr/local/bin/gh-app-login \
      /usr/local/bin/gh-app-token /usr/local/bin/git-credential-ghapp /usr/local/bin/gh

WORKDIR /workspace

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["bash"]
