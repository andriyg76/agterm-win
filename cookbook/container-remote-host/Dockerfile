# A Linux remote host in a container: Ubuntu LTS with systemd as pid 1 and a lingering user, since agterm-server runs
# only as a systemd user unit (its installer needs systemctl --user and loginctl). dbus carries logind, which starts the
# lingering user's manager; libpam-systemd gives that manager its XDG_RUNTIME_DIR. openssh-server is the way in for a
# Mac, which reaches remote hosts over ssh only. curl fetches an agent's installer, and the status hooks read the
# agent's JSON with jq.
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus libpam-systemd openssh-server procps ca-certificates curl jq git less nano >/dev/null \
    && rm -rf /var/lib/apt/lists/*
# a fixed uid, since the agterm-win remote line names /run/user/<uid>; lingering is set as an administrator would
RUN useradd -m -u 2000 -s /bin/bash agterm && mkdir -p /var/lib/systemd/linger && touch /var/lib/systemd/linger/agterm
# key login only
RUN printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' > /etc/ssh/sshd_config.d/box.conf
# Docker Desktop shares one kernel with WSL: systemd-binfmt's start clears binfmt_misc for every distribution
RUN ln -sf /dev/null /etc/systemd/system/systemd-binfmt.service
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
