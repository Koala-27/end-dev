# syntax=docker/dockerfile:1
FROM debian:trixie-slim

LABEL org.opencontainers.image.title="end-dev" \
      org.opencontainers.image.description="Headless MaaEnd Web UI development environment" \
      org.opencontainers.image.base.name="debian:trixie-slim"

ENV LANG=C.UTF-8

# Native runtime libraries, SSH/SFTP and generic development tools.
# Install language runtimes (uv/Python, Node.js, Go, etc.) under /home/user1.
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        adb ca-certificates tini \
        libatomic1 libdbus-1-3 libglib2.0-0t64 libgomp1 libstdc++6 \
        libpipewire-0.3-0t64 libei1 \
        openssh-server openssh-client openssh-sftp-server \
        curl wget git xz-utils unzip zip file less \
        build-essential pkg-config cmake ninja-build \
        procps iproute2; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*; \
    if ! getent group 10 >/dev/null; then groupadd --gid 10 user1; fi; \
    useradd --uid 1001 --gid 10 --create-home --home-dir /home/user1 \
        --shell /bin/bash --password '*' user1; \
    chmod 0750 /home/user1; \
    install -d -m 0755 /run/sshd; \
    rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub

# Use a dedicated configuration to avoid distribution defaults or drop-ins
# overriding the intended authentication policy.
COPY <<'EOF' /etc/ssh/sshd_config.end-dev
Port 62180
AddressFamily any
ListenAddress 0.0.0.0
ListenAddress ::
HostKey /home/.ssh-host-keys/ssh_host_ed25519_key
HostKey /home/.ssh-host-keys/ssh_host_rsa_key

UsePAM yes
PermitRootLogin no
AllowUsers user1
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AuthorizedKeysFile .ssh/authorized_keys
StrictModes yes

AllowTcpForwarding yes
GatewayPorts no
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
AcceptEnv LANG LC_*
Subsystem sftp internal-sftp
LogLevel INFO
EOF

COPY --chmod=0755 <<'EOF' /usr/local/bin/end-dev-entrypoint
#!/bin/sh
set -eu

# Initialize only an absent home; never recursively change existing volume data.
if [ ! -d /home/user1 ]; then
    install -d -o 1001 -g 10 -m 0750 /home/user1
    cp -a /etc/skel/. /home/user1/
    chown -R 1001:10 /home/user1
fi
if [ -L /home/user1 ] || [ "$(stat -c '%u:%g' /home/user1)" != "1001:10" ]; then
    echo >&2 "end-dev: /home/user1 must be a real directory owned by 1001:10"
    exit 1
fi

# Store per-deployment SSH host keys in the persistent volume, not the image.
# /home must be root-owned and not writable by unprivileged users.
if [ "$(stat -c '%u' /home)" != "0" ] || [ -n "$(find /home -maxdepth 0 -perm /022 -print)" ]; then
    echo >&2 "end-dev: /home must be owned by root and not group/other writable"
    exit 1
fi
keys=/home/.ssh-host-keys
if [ -L "$keys" ]; then
    echo >&2 "end-dev: SSH host key directory must not be a symlink"
    exit 1
fi
install -d -o 0 -g 0 -m 0700 "$keys"
if [ ! -s "$keys/ssh_host_ed25519_key" ]; then
    ssh-keygen -q -t ed25519 -N '' -f "$keys/ssh_host_ed25519_key"
fi
if [ ! -s "$keys/ssh_host_rsa_key" ]; then
    ssh-keygen -q -t rsa -b 3072 -N '' -f "$keys/ssh_host_rsa_key"
fi

install -d -m 0755 /run/sshd
/usr/sbin/sshd -t -f /etc/ssh/sshd_config.end-dev
exec "$@"
EOF

WORKDIR /home/user1
VOLUME ["/home"]
EXPOSE 62180/tcp
STOPSIGNAL SIGTERM

# sshd needs root to initialize sessions; SSH logins are restricted to user1.
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/end-dev-entrypoint"]
CMD ["/usr/sbin/sshd", "-D", "-e", "-f", "/etc/ssh/sshd_config.end-dev"]
