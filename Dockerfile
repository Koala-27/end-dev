# syntax=docker/dockerfile:1
FROM debian:trixie-slim

LABEL org.opencontainers.image.title="end-dev" \
      org.opencontainers.image.description="Headless MaaEnd Web UI development environment" \
      org.opencontainers.image.base.name="debian:trixie-slim" \
      org.opencontainers.image.version="1.0.4"

ENV LANG=C.UTF-8

# Native runtime libraries, SSH/SFTP and generic development tools.
# Install language runtimes (uv/Python, Node.js, Go, etc.) under /my-data/.home.
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        adb ca-certificates tini \
        libatomic1 libdbus-1-3 libglib2.0-0t64 libgomp1 libstdc++6 \
        libpipewire-0.3-0t64 libei1 \
        libnspr4 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 \
        libcups2t64 libxcomposite1 libxdamage1 libatspi2.0-0t64 \
        fonts-noto-cjk \
        openssh-server openssh-client openssh-sftp-server sudo \
        bash coreutils findutils grep sed gawk diffutils patch \
        ripgrep fd-find jq tree file less bat fzf \
        git nano gh git-lfs git-delta \
        curl wget iproute2 iputils-ping dnsutils netcat-openbsd \
        openssl lsof traceroute socat iperf3 \
        procps psmisc htop strace ltrace time tmux ncdu util-linux \
        tar gzip xz-utils zip unzip 7zip zstd bzip2 rsync \
        imagemagick ffmpeg \
        build-essential pkg-config cmake ninja-build binutils \
        gdb ccache clang clang-format clang-tidy patchelf \
        sqlite3 shellcheck shfmt gettext-base dos2unix; \
    ln -sf /usr/bin/fdfind /usr/local/bin/fd; \
    ln -sf /usr/bin/batcat /usr/local/bin/bat; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*; \
    if ! getent group 10 >/dev/null; then groupadd --gid 10 user1; fi; \
    install -d -o 1001 -g 10 -m 0750 /my-data; \
    useradd --uid 1001 --gid 10 --create-home --home-dir /my-data/.home \
        --shell /bin/bash --password '*' user1; \
    chmod 0750 /my-data/.home; \
    printf '%s\n' 'user1 ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/90-user1; \
    chmod 0440 /etc/sudoers.d/90-user1; \
    visudo -c; \
    install -d -m 0755 /run/sshd; \
    install -d -o 0 -g 0 -m 0700 /var/lib/end-dev/ssh; \
    rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub

# Use a dedicated configuration to avoid distribution defaults or drop-ins
# overriding the intended authentication policy.
COPY <<'EOF' /etc/ssh/sshd_config.end-dev
Port 62180
AddressFamily any
ListenAddress 0.0.0.0
ListenAddress ::
HostKey /var/lib/end-dev/ssh/ssh_host_ed25519_key
HostKey /var/lib/end-dev/ssh/ssh_host_rsa_key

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

# The development volume belongs to user1. Refuse unexpected ownership
# instead of recursively changing existing data or a host bind mount.
if [ -L /my-data ] || [ ! -d /my-data ] || [ "$(stat -c '%u:%g' /my-data)" != "1001:10" ]; then
    echo >&2 "end-dev: /my-data must be a real directory owned by 1001:10"
    exit 1
fi

# Initialize an absent home as the unprivileged user.
if [ -L /my-data/.home ]; then
    echo >&2 "end-dev: /my-data/.home must not be a symlink"
    exit 1
fi
if [ ! -e /my-data/.home ]; then
    runuser -u user1 -- sh -c 'umask 027; mkdir /my-data/.home; cp -R /etc/skel/. /my-data/.home/'
fi
if [ ! -d /my-data/.home ] || [ "$(stat -c '%u:%g' /my-data/.home)" != "1001:10" ]; then
    echo >&2 "end-dev: /my-data/.home must be a directory owned by 1001:10"
    exit 1
fi

# SSH host keys are root-owned and stored in a separate infrastructure volume.
# Never read or write root-owned host keys within a user-writable directory.
keys=/var/lib/end-dev/ssh
if [ -L "$keys" ] || [ ! -d "$keys" ] || [ "$(stat -c '%u:%g' "$keys")" != "0:0" ]; then
    echo >&2 "end-dev: SSH host key directory must be owned by root"
    exit 1
fi
chmod 0700 "$keys"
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

WORKDIR /my-data
VOLUME ["/my-data", "/var/lib/end-dev/ssh"]
EXPOSE 62180/tcp
STOPSIGNAL SIGTERM

# sshd needs root to initialize sessions; SSH logins are restricted to user1.
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/end-dev-entrypoint"]
CMD ["/usr/sbin/sshd", "-D", "-e", "-f", "/etc/ssh/sshd_config.end-dev"]
