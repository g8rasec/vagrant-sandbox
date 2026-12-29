#!/bin/bash
# Checks the isolation that agents.sh sets up, on every boot. Changes nothing.
# Run from the host: vagrant provision <name> --provision-with check-agents
# No pipefail: a refused connection is the expected answer of some of the commands piped to grep below.
set -u
user=${1:?usage: check-agents.sh <user> [<allowed address>:<port>...]}
shift
uid=$(id -u "$user") || exit 1
failed=0
check() { # description command...
  local what=$1
  shift
  if "$@" >/dev/null 2>&1; then echo "ok    $what"; else echo "FAIL  $what"; failed=1; fi
}
as_user() { sudo -H -u "$user" "$@"; }

no_groups() { ! id -nG "$user" | grep -qwE 'sudo|docker|admin|lxd'; }
no_sudo() { ! as_user sudo -n true; }
no_passwords() { ! passwd -Sa | awk '$2 == "P"' | grep -q .; }
keys_only() { sshd -T | grep -qx 'passwordauthentication no'; }
no_agent() { sshd -T | grep -qx 'allowagentforwarding no'; }
no_writable_share() { ! findmnt -rn -t vboxsf -o OPTIONS | grep -qE '^rw'; }
no_root_docker() { ! systemctl is-active -q docker.service docker.socket; }
claude_connectors_off() {
  local file=/etc/claude-code/managed-settings.json
  [ "$(stat -c '%U %a' "$file")" = "root 644" ] && jq -e '.disableClaudeAiConnectors == true' "$file"
}
codex_connectors_off() { as_user zsh -c 'cd && codex features list' 2>/dev/null | grep -qE '^apps .*false'; }
# The firewall answers "No route to host"; a port that is only closed answers "Connection refused".
blocked() { as_user env LC_ALL=C timeout 5 bash -c "</dev/tcp/$1/$2" 2>&1 | grep -q 'No route to host'; }
rootless() {
  for _ in $(seq 1 30); do
    as_user docker -H "unix:///run/user/$uid/docker.sock" info -f '{{.SecurityOptions}}' 2>/dev/null | grep -q rootless && return 0
    sleep 2
  done
  return 1
}

check "the user is in no group that leads to root" no_groups
check "sudo refuses the user" no_sudo
check "no account has a password" no_passwords
check "SSH takes keys only" keys_only
check "SSH agent forwarding is off" no_agent
check "no host folder is writable" no_writable_share
gateway=$(ip -4 route show default | awk '{ print $3; exit }')
check "the host's localhost is out of reach (${gateway:-no gateway})" blocked "${gateway:-0.0.0.0}" 22
for address in $(ip -4 -o addr show scope global | awk '$4 ~ /^192\.168\./ { print $4 }'); do
  check "the host is out of reach (${address%.*}.1)" blocked "${address%.*}.1" 22
done
check "private networks are out of reach (172.16.0.1)" blocked 172.16.0.1 80
check "the system-wide Docker is off" no_root_docker
check "Docker runs rootless" rootless
check "bubblewrap works" as_user bwrap --ro-bind / / --unshare-all true
check "Node and Go answer, through mise" as_user zsh -c 'cd && node --version && npm --version && go version'
check "the connectors of the Claude account are off" claude_connectors_off
check "the connectors of the Codex account are off" codex_connectors_off
for entry in "$@"; do
  # Only what the option lists: the address answers on that port, and on no other.
  check "of ${entry%:*}, only port ${entry##*:} is allowed" blocked "${entry%:*}" "$((${entry##*:} == 9 ? 10 : 9))"
  as_user timeout 5 bash -c "</dev/tcp/${entry%:*}/${entry##*:}" 2>/dev/null ||
    echo "warn  no answer from $entry (is the host's VPN on?)"
done
# The VM may be offline on purpose: this one only warns.
as_user curl -fsS --max-time 15 -o /dev/null https://github.com || echo "warn  no internet access"
if [ "$failed" = 0 ]; then echo "check-agents: isolated"; else echo "check-agents: NOT isolated, do not run agents here" >&2; fi
exit "$failed"
