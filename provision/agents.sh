#!/bin/bash
# Prepares a VM where AI agents work (MACHINES option `agents: true`): no way to root for the user the agents
# run as, no private network, rootless Docker and mise, with Node and Go. Safe to run again.
#
# Run from the host: vagrant provision <name> --provision-with agents
# Undo: remove `agents: true` and recreate the VM (vagrant destroy <name> && vagrant up <name>).
set -euo pipefail
user=${1:?usage: agents.sh <user> [<IPv4 address>:<port>...]}
shift
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
uid=$(id -u "$user")
# Private addresses the user may reach, one port each (MACHINES option `allow`, which validates them).
allowed=
for entry in "$@"; do
  allowed+="    meta skuid >= 1000 ip daddr ${entry%:*} tcp dport ${entry##*:} accept"$'\n'
done

# mise installs and switches the language versions (Node, Go, JDK...), with no root.
MISE_VERSION=2026.12.9
MISE_SHA=36e459756b4bbd30597f8218d87accd675a1ce41fc3494d9e7bb751966cf0d03

# 1. No way to root. With no password anywhere, neither sudo nor su can be answered. The administrator is
# `vagrant ssh <name>`, whose key exists only on the host.
if id -nG "$user" | grep -qw sudo; then gpasswd -d "$user" sudo >/dev/null; fi
rm -f "/etc/sudoers.d/90-$user-nopasswd"
for account in root $(getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 { print $1 }'); do
  passwd -l "$account" >/dev/null
done
# sshd keeps the first value it reads, so this file wins over the later ones. Local forwarding stays: remote
# editors need it.
cat >/etc/ssh/sshd_config.d/10-agents.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowAgentForwarding no
AllowTcpForwarding local
CONF
sshd -t
systemctl restart ssh

# 2. Packages. The system-wide Docker never starts: access to it is the same as root.
systemctl mask docker.service docker.socket containerd.service 2>/dev/null
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq -o DPkg::Lock::Timeout=300 nftables bubblewrap socat fzf docker.io docker-compose-v2 \
  docker-buildx rootlesskit slirp4netns uidmap dbus-user-session git gh jq ripgrep build-essential xz-utils \
  unattended-upgrades

# 3. Firewall. Regular users (containers of rootless Docker included) reach the internet, but no private
# network. The host is one of those addresses: through VirtualBox's NAT, 10.0.2.2 opens even what the host
# serves on its own localhost. Replies to connections made from the host pass, and names still resolve
# (systemd-resolved asks for them).
cat >/etc/nftables.conf <<CONF
#!/usr/sbin/nft -f
flush ruleset
table inet agents {
  chain output {
    type filter hook output priority 0; policy accept;
    ct state established,related accept
    oifname "lo" accept
${allowed}    meta skuid >= 1000 ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } reject with icmpx type admin-prohibited
    meta skuid >= 1000 ip6 daddr { fc00::/7, fe80::/10 } reject with icmpx type admin-prohibited
  }
}
CONF
nft -c -f /etc/nftables.conf
systemctl enable -q nftables.service
systemctl restart nftables.service

# 4. Sandboxes of Claude Code and Codex (bubblewrap). Ubuntu's own profile takes away capabilities that Claude
# Code's sandbox needs inside its namespace; this one, from its documentation, frees only bubblewrap.
if [ -e /etc/apparmor.d/bwrap-userns-restrict ]; then
  mkdir -p /etc/apparmor.d/disable
  ln -sf /etc/apparmor.d/bwrap-userns-restrict /etc/apparmor.d/disable/
  apparmor_parser -R /etc/apparmor.d/bwrap-userns-restrict 2>/dev/null || true
fi
cat >/etc/apparmor.d/bwrap <<'CONF'
abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}
CONF
apparmor_parser -r /etc/apparmor.d/bwrap

# 5. mise. The program and the defaults belong to root; the versions it installs live in the user's home. A
# project's own mise.toml or .nvmrc wins over these defaults.
if [ "$(/usr/local/bin/mise --version 2>/dev/null | cut -d' ' -f1)" != "$MISE_VERSION" ]; then
  tmp=$(mktemp)
  curl -fsSL -o "$tmp" "https://github.com/jdx/mise/releases/download/v$MISE_VERSION/mise-v$MISE_VERSION-linux-x64"
  echo "$MISE_SHA  $tmp" | sha256sum -c --quiet -
  install -m 0755 "$tmp" /usr/local/bin/mise
  rm -f "$tmp"
fi
install -d -m 0755 /etc/mise
cat >/etc/mise/config.toml <<'CONF'
[settings]
# Time for someone to notice a tampered release before it gets here.
minimum_release_age = "14d"
idiomatic_version_file_enable_tools = ["node"]

[tools]
node = "26"
go = "1.27"
CONF
sudo -u "$user" -H bash -c 'cd && mise install --yes'

# 6. Rootless Docker, as a service of the user. Ports from 80 up, so that a container can serve HTTPS.
echo 'net.ipv4.ip_unprivileged_port_start = 80' >/etc/sysctl.d/60-rootless-ports.conf
sysctl -q -p /etc/sysctl.d/60-rootless-ports.conf
cat >/etc/systemd/user/docker.service <<'CONF'
[Unit]
Description=Docker (rootless)
Requires=dbus.socket

[Service]
Environment=PATH=/usr/share/docker.io/contrib:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/usr/share/docker.io/contrib/dockerd-rootless.sh
ExecReload=/bin/kill -s HUP $MAINPID
Type=notify
NotifyAccess=all
Delegate=yes
KillMode=mixed
Restart=on-failure
RestartSec=2
TimeoutStartSec=120
LimitNOFILE=infinity
TasksMax=infinity

[Install]
WantedBy=default.target
CONF
# zsh reads zshenv in every session, also in the ones of agents and editors: they find the tools through mise's
# shims. In a terminal, `mise activate` also sets variables such as JAVA_HOME.
touch /etc/zsh/zshenv /etc/zsh/zshrc
sed -i '/# agents.sh$/d' /etc/zsh/zshenv /etc/zsh/zshrc
# shellcheck disable=SC2016
echo 'export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH" # agents.sh' >>/etc/zsh/zshenv
# shellcheck disable=SC2016
echo 'eval "$(/usr/local/bin/mise activate zsh)" # agents.sh' >>/etc/zsh/zshrc
# shellcheck disable=SC2016
echo '[ -S "/run/user/$UID/docker.sock" ] && export DOCKER_HOST="unix:///run/user/$UID/docker.sock" # agents.sh' >>/etc/zsh/zshenv
loginctl enable-linger "$user"
for _ in $(seq 1 30); do [ -S "/run/user/$uid/bus" ] && break; sleep 1; done
as_user() { sudo -H -u "$user" XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"; }
as_user systemctl --user daemon-reload
as_user systemctl --user enable -q docker.service
as_user systemctl --user restart docker.service
# DOCKER_HOST is enough for daily use. The named context is for scripts that ask which Docker to use; it does not
# become the active one.
if ! as_user docker context inspect rootless >/dev/null 2>&1; then
  as_user docker context create rootless --description "Rootless Docker of this VM" \
    --docker "host=unix:///run/user/$uid/docker.sock" >/dev/null
fi

# 7. The owner's accounts. Logging in brings the connectors of the account (mail, files, chat, cloud), which the
# firewall can't tell from other internet access. Off here, along with messages to the owner's other sessions.
# Remote Control stays available: the owner follows the work from another device. Only root changes these files,
# and the user's settings can't undo them.
install -d -m 0755 /etc/claude-code /etc/codex
cat >/etc/claude-code/managed-settings.json <<'CONF'
{
  "disableClaudeAiConnectors": true,
  "permissions": {
    "deny": ["RemoteTrigger", "ListAgents", "SendMessage"]
  }
}
CONF
cat >/etc/codex/requirements.toml <<'CONF'
[features]
apps = false
CONF
chmod 0644 /etc/claude-code/managed-settings.json /etc/codex/requirements.toml
echo "agents: ready"
