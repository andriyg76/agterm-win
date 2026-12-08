# A Linux host whose own terminal is agterm-linux (#396): Ubuntu LTS with systemd as pid 1 and a lingering user manager,
# as docker-remote's image, plus the pinned agterm-linux release and a headless X session to run it in, the way
# agterm-linux's scripts/test-linux-ui.sh runs its UI tests: Xvfb with GLX, openbox, Mesa llvmpipe.
# zsh is the user's shell, since Live sessions need zsh or fish; sshd takes the test's key for the CLI cases.
FROM ubuntu:24.04
ARG AGTERM_LINUX_VERSION=0.45.0
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus dbus-x11 libpam-systemd procps ca-certificates curl \
      xvfb xauth openbox x11-utils libgl1-mesa-dri libegl-mesa0 mesa-utils \
      zsh openssh-server >/dev/null \
    && curl -fsSL -o /tmp/agterm-linux.deb \
      "https://github.com/melonamin/agterm-linux/releases/download/linux-v${AGTERM_LINUX_VERSION}/agterm-linux-v${AGTERM_LINUX_VERSION}-x86_64.deb" \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends /tmp/agterm-linux.deb >/dev/null \
    && rm -rf /tmp/agterm-linux.deb /var/lib/apt/lists/*
# a fixed uid, since the remote's command names /run/user/<uid>; lingering is set as an administrator would
RUN useradd -m -u 2000 -s /usr/bin/zsh agterm && touch /home/agterm/.zshrc && chown agterm:agterm /home/agterm/.zshrc \
    && mkdir -p /var/lib/systemd/linger && touch /var/lib/systemd/linger/agterm \
    && mkdir -p /home/agterm/.ssh && chmod 700 /home/agterm/.ssh && chown agterm:agterm /home/agterm/.ssh
# WSL distributions and Docker Desktop share one kernel: systemd-binfmt's start clears binfmt_misc, WSLInterop
# included, for every distribution
RUN ln -sf /dev/null /etc/systemd/system/systemd-binfmt.service && systemctl enable ssh >/dev/null 2>&1 || true
COPY linux-desktop.sh /usr/local/bin/linux-desktop.sh
# a Windows checkout may hand the script over with CRLF endings, which break its shebang
RUN sed -i "s/\r$//" /usr/local/bin/linux-desktop.sh && chmod 755 /usr/local/bin/linux-desktop.sh
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
