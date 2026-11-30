# A WSL-like distribution for Docker: Ubuntu LTS booting systemd from wsl.conf, no user until the first interactive
# launch (OOBE) or `wsl-sim --install --user`, a login session started by every launch instead of lingering, and WSLg's
# runtime dir mounted over /run/user/<uid> racing systemd's own tmpfs there. README.md says what each part stands for.
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus dbus-user-session libpam-systemd procps python3 sudo util-linux >/dev/null \
    && rm -rf /var/lib/apt/lists/* \
    && userdel -r ubuntu
# the image's ubuntu user would take uid 1000, which WSL's OOBE gives the first user
COPY wsl.conf wsl-sim.conf /etc/
COPY wsl-enter wsl-oobe wslg-mount wsl-jitter /usr/local/sbin/
COPY wsl-session@.service wslg@.service /etc/systemd/system/
# the container shares the host kernel's boot id, so a persistent journal's -b would mix every boot
RUN chmod 755 /usr/local/sbin/wsl-*  /usr/local/sbin/wslg-mount \
    && mkdir -p /etc/systemd/journald.conf.d && printf '[Journal]\nStorage=volatile\n' > /etc/systemd/journald.conf.d/volatile.conf
# WSL distributions and Docker Desktop share one kernel: systemd-binfmt's start clears binfmt_misc, WSLInterop
# included, for every distribution
RUN ln -sf /dev/null /etc/systemd/system/systemd-binfmt.service
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
