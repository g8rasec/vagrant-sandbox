# -*- mode: ruby -*-
# vi: set ft=ruby :

require "fileutils"

# Enable Vagrant's built-in disk management (no plugin required)
ENV["VAGRANT_EXPERIMENTAL"] = "disks"

# Per-machine overrides (gitignored), e.g.: DISK_SIZE = "200GB"
load "#{__dir__}/Vagrantfile.local" if File.exist?("#{__dir__}/Vagrantfile.local")

# ==============================================================================
# 1. VM CONFIGURATION CONSTANTS
# ==============================================================================
BOX_IMAGE        = "cloud-image/ubuntu-26.04" unless defined?(BOX_IMAGE)
PROJECT          = "dev-project" unless defined?(PROJECT)
CPUs             = 2 unless defined?(CPUs)
MEMORY           = "8192" unless defined?(MEMORY)
USERNAME         = "user" unless defined?(USERNAME)
PASSWORD         = "pass" unless defined?(PASSWORD)
SSH_KEY_FILENAME     = "id_ed25519" unless defined?(SSH_KEY_FILENAME)             # host key authorized to SSH INTO the VM
DISK_SIZE            = "50GB" unless defined?(DISK_SIZE)
# Dotfiles are optional: false skips them (a plain Ubuntu with the bootstrap packages and the AI CLIs).
USE_DOTFILES         = true unless defined?(USE_DOTFILES)
# Host checkout of the dotfiles (chezmoi's source dir). When it exists, the VM reads it through a read-only
# share; otherwise the VM gets no dotfiles.
DOTFILES_SOURCE      = "~/.local/share/chezmoi" unless defined?(DOTFILES_SOURCE)
# Ubuntu archive mirror for the guest's apt. archive.ubuntu.com (the box default) can be
# unreachable while country mirrors still answer; "" keeps the box default.
# security.ubuntu.com is left as is.
APT_MIRROR           = "http://br.archive.ubuntu.com/ubuntu" unless defined?(APT_MIRROR)

# ==============================================================================
# 2. NETWORK CONFIGURATION
# ==============================================================================
# Network mode:
# - "private"       : Host-Only IP (always accessible via fixed IP from host)
# - "public_static" : Bridge with static IP
# - "public_dhcp"   : Bridge with DHCP (dynamic IP from router)
NETWORK_MODE             = "private" unless defined?(NETWORK_MODE)
VM_PRIVATE_IP            = "192.168.56.10" unless defined?(VM_PRIVATE_IP)
VM_BRIDGED_IP            = "192.168.15.10" unless defined?(VM_BRIDGED_IP)

# Interface prefix to auto-detect the host network card for bridged networking:
# - "en" or "eth"   : Wired Ethernet interfaces (e.g., enp1s0, eth0)
# - "wlp" or "wlan" : Wireless Wi-Fi interfaces (e.g., wlp0s20f3, wlan0)
NETWORK_INTERFACE_PREFIX = "en" unless defined?(NETWORK_INTERFACE_PREFIX)

# ==============================================================================
# 3. HELPER FUNCTIONS
# ==============================================================================
# Read SSH key safely without crashing if the file is missing on the host
def read_ssh_key(filename, is_public = false)
  path = File.expand_path("~/.ssh/#{filename}" + (is_public ? ".pub" : ""))
  if File.exist?(path)
    File.read(path).strip
  else
    puts "WARNING: Host SSH key not found at #{path}."
    ""
  end
end

# The host's known_hosts entries for github.com (ssh-keygen -F also finds hashed ones),
# so Git over the forwarded agent works in the VM. Nothing else from that file is copied.
def read_github_known_hosts
  path = File.expand_path("~/.ssh/known_hosts")
  return "" unless File.exist?(path)
  out = IO.popen(["ssh-keygen", "-F", "github.com", "-f", path], err: File::NULL, &:read)
  out.lines.reject { |l| l.start_with?("#") || l.strip.empty? }.join
rescue StandardError
  ""
end

# Detect the network interface matching the prefix
def detect_interface
  puts "Detecting network interface..."
  interface = `ip -o link show | awk -F': ' '{print $2}' | grep ^#{NETWORK_INTERFACE_PREFIX}`.strip
  if interface.empty?
    raise "Error: No network interface matching '#{NETWORK_INTERFACE_PREFIX}' was found."
  else
    puts "Detected network interface: #{interface}"
    interface
  end
end

# ==============================================================================
# 4. LOAD STATE & LOG CONFIGURATION
# ==============================================================================
# Derive names from the box's distro token, not its org (boxes are now
# "<org>/<distro>", e.g. "cloud-image/ubuntu-26.04"). Non-alnum -> "-".
BOX_TAG   = BOX_IMAGE.split("/").last.gsub(/[^A-Za-z0-9]+/, "-")
HOSTNAME  = "vm-" + BOX_TAG unless defined?(HOSTNAME)
VM_NAME   = ("vm-" + BOX_TAG + "-" + PROJECT).upcase

VM_SSH_PUB_KEY  = read_ssh_key(SSH_KEY_FILENAME, true)
GITHUB_KNOWN_HOSTS = read_github_known_hosts
GITHUB_KNOWN_HOSTS_MODE = if GITHUB_KNOWN_HOSTS.empty? then "none in ~/.ssh/known_hosts: Git over SSH in the VM will refuse github.com"
                          else "#{GITHUB_KNOWN_HOSTS.lines.size} from ~/.ssh/known_hosts"
                          end

DOTFILES_HOST_DIR = File.expand_path(DOTFILES_SOURCE)
DOTFILES_FROM_HOST = USE_DOTFILES && File.directory?(File.join(DOTFILES_HOST_DIR, ".git"))
DOTFILES_MOUNT = "/opt/dotfiles"
DOTFILES_MODE = if DOTFILES_FROM_HOST then "host checkout (#{DOTFILES_SOURCE}, read-only)"
                elsif USE_DOTFILES then "none found: skipped (see README, Dotfiles)"
                else "off (USE_DOTFILES = false)"
                end

GATEWAY_NETWORK = if NETWORK_MODE.start_with?("public")
                    `ip route | awk '/default/ && $5 ~ /#{NETWORK_INTERFACE_PREFIX}/ {print $3}'`.strip
                  else
                    "N/A (Private Network)"
                  end

# ==============================================================================
# 5. HOST TERMINFO SYNC
# ==============================================================================
# Captures the host's current $TERM terminfo entry so it can be installed on
# the guest. Without this, SSH clients using a TERM the guest doesn't know
# about (e.g. xterm-ghostty on older distros) get garbled/duplicated input,
# because cursor-control sequences from the shell prompt can't be resolved.
HOST_TERM = ENV["TERM"]
HOST_TERMINFO_PATH = "#{__dir__}/.vagrant/host-terminfo.terminfo"

if HOST_TERM
  FileUtils.mkdir_p("#{__dir__}/.vagrant")
  if system("infocmp -x #{HOST_TERM} > #{HOST_TERMINFO_PATH} 2>/dev/null")
    puts "Captured host TERM='#{HOST_TERM}' terminfo for guest sync."
  else
    HOST_TERMINFO_PATH = nil
    puts "Could not capture host TERM='#{HOST_TERM}' terminfo (infocmp unavailable or unknown to host too)."
  end
else
  HOST_TERMINFO_PATH = nil
end

# ==============================================================================
# 5.5 MACHINES (one VM, or one VM per project)
# ==============================================================================
# By default there is one VM, VM_NAME, configured by the constants above. To
# keep one VM per project, each started and stopped on its own, define MACHINES
# in Vagrantfile.local: the keys are the names used in commands
# (`vagrant up <name>`), and every option falls back to the constants above.
# See README "One VM per project".
#
#   MACHINES = {
#     "app-a" => { ip: "192.168.56.11", memory: "4096" },
#     "app-b" => { ip: "192.168.56.12", cpus: 4, hostname: "my-app-b" },
#   }
#
# Options: ip, hostname, display_name, cpus, memory, disk, autostart, folders,
# dotfiles, agents, allow, ssh_port. `folders` says which host folders the VM sees, and how:
#
#   "app-c" => { ip: "192.168.56.13", folders: { "~/repos/app-c" => "ro" }, dotfiles: false },
#
# "rw" is a normal Vagrant share. "ro" is enforced by VirtualBox on the host, so
# not even root in the VM can write to it. {} shares nothing.
#
# `agents: true` prepares the VM for AI agents (provision/agents.sh): nothing
# shared by default, no way to root, no private network, rootless Docker.
# `allow: ["10.1.2.3:22"]` opens single private addresses to it, one port each.
#
# `ssh_port: 2230` takes the VM off the network chosen in NETWORK_MODE: it has no
# address of its own, and SSH answers only on the host's 127.0.0.1:2230.
DEFAULT_FOLDERS = { "~/repos" => "rw" }
MACHINES = { VM_NAME => {} } unless defined?(MACHINES)
MULTI_MACHINE = !(MACHINES.size == 1 && MACHINES.key?(VM_NAME))

# Each folder keeps its path relative to the home, on the host and in the VM.
def machine_folders(name, folders)
  home = File.expand_path("~")
  list = folders.map do |path, mode|
    host = File.expand_path(path)
    label = "MACHINES[#{name.inspect}] folders #{path.inspect}"
    raise "#{label}: use \"ro\" or \"rw\", not #{mode.inspect}" unless %w[ro rw].include?(mode)
    raise "#{label}: must be a folder inside #{home}" unless host.start_with?("#{home}/")
    raise "#{label}: not found on the host" unless File.directory?(host)
    raise "#{label}: spaces and quotes are not supported" if host.match?(/[\s'"\\]/)

    { host: host, guest: host.sub(home, "/home/#{USERNAME}"), mode: mode }
  end
  list.permutation(2) do |a, b|
    raise "MACHINES[#{name.inspect}]: #{b[:host]} is inside #{a[:host]}" if "#{b[:host]}/".start_with?("#{a[:host]}/")
  end
  list
end

# Single addresses only: a range would open the network that `agents` closes. VirtualBox's NAT network is the
# host itself, and so is any loopback address.
def machine_allow(name, list)
  list.each do |entry|
    label = "MACHINES[#{name.inspect}] allow #{entry.inspect}"
    ip, port = entry.to_s.match(/\A(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})\z/)&.captures
    raise "#{label}: use \"<IPv4 address>:<port>\"" unless ip
    raise "#{label}: not a valid address or port" unless ip.split(".").all? { |n| n.to_i <= 255 } && port.to_i.between?(1, 65_535)
    raise "#{label}: that is the host" if ip.start_with?("10.0.2.", "127.", "0.")
  end
end

def machine_settings(name, opts)
  unknown = opts.keys - %i[ip hostname display_name cpus memory disk autostart folders dotfiles agents allow ssh_port]
  raise "MACHINES[#{name.inspect}]: unknown option(s) #{unknown.join(', ')}" unless unknown.empty?

  agents = opts.fetch(:agents, false)
  folders = machine_folders(name, opts.fetch(:folders, agents ? {} : DEFAULT_FOLDERS))
  if agents && folders.any? { |f| f[:mode] == "rw" }
    raise "MACHINES[#{name.inspect}]: a VM for agents can't write to host folders, use \"ro\" or none"
  end

  allow = machine_allow(name, opts.fetch(:allow, []))
  raise "MACHINES[#{name.inspect}]: allow only makes sense with agents: true" if allow.any? && !agents

  ssh_port = opts[:ssh_port]
  unless ssh_port.nil? || (ssh_port.is_a?(Integer) && ssh_port.between?(1024, 65_535))
    raise "MACHINES[#{name.inspect}]: ssh_port must be a number from 1024 to 65535"
  end
  raise "MACHINES[#{name.inspect}]: use ip or ssh_port, not both" if ssh_port && opts[:ip]

  {
    allow:        allow,
    ssh_port:     ssh_port,
    ip:           ssh_port ? nil : opts.fetch(:ip, NETWORK_MODE == "public_static" ? VM_BRIDGED_IP : VM_PRIVATE_IP),
    # Hostnames can't hold "_" or ".", the names often can
    hostname:     opts.fetch(:hostname, MULTI_MACHINE ? name.downcase.gsub(/[^a-z0-9-]+/, "-") : HOSTNAME),
    display_name: opts.fetch(:display_name, defined?(VM_DISPLAY_NAME) && !MULTI_MACHINE ? VM_DISPLAY_NAME : nil),
    cpus:         opts.fetch(:cpus, CPUs),
    memory:       opts.fetch(:memory, MEMORY).to_s,
    disk:         opts.fetch(:disk, DISK_SIZE),
    # With several VMs, a bare `vagrant up` starts none: name the one you want
    autostart:    opts.fetch(:autostart, !MULTI_MACHINE),
    folders:      folders,
    dotfiles:     DOTFILES_FROM_HOST && opts.fetch(:dotfiles, !agents),
    agents:       agents,
  }
end

MACHINE_SETTINGS = MACHINES.to_h { |name, opts| [name, machine_settings(name, opts)] }

ips = MACHINE_SETTINGS.values.map { |m| m[:ip] }.compact
if NETWORK_MODE != "public_dhcp" && ips.uniq.size != ips.size
  raise "Two machines share an IP (#{ips.tally.select { |_, n| n > 1 }.keys.join(', ')}): give each its own ip."
end

puts "=============================================================================="
puts "Configurations set:"
puts "  BOX_IMAGE:        #{BOX_IMAGE}"
puts "  USERNAME:         #{USERNAME}"
puts "  PASSWORD:         #{PASSWORD}"
puts "  NETWORK_MODE:     #{NETWORK_MODE}"
puts "  DOTFILES:         #{DOTFILES_MODE}"
puts "  GITHUB_HOST_KEYS: #{GITHUB_KNOWN_HOSTS_MODE}"
puts "  APT_MIRROR:       #{APT_MIRROR.empty? ? "box default" : APT_MIRROR}"
if NETWORK_MODE.start_with?("public")
  puts "  INTERFACE_PREFIX: #{NETWORK_INTERFACE_PREFIX}"
  puts "  GATEWAY_NETWORK:  #{GATEWAY_NETWORK}"
end
MACHINE_SETTINGS.each do |name, m|
  ip = if m[:ssh_port] then "127.0.0.1:#{m[:ssh_port]} (SSH only)"
       else NETWORK_MODE == "public_dhcp" ? "DHCP (Dynamic)" : m[:ip]
       end
  puts "  #{name}: #{ip}, hostname #{m[:hostname]}, #{m[:cpus]} CPUs, #{m[:memory]} MB, disk #{m[:disk]}" \
       "#{m[:autostart] ? '' : ', starts only by name'}"
  shares = m[:folders].map { |f| "#{f[:host]} (#{f[:mode]})" }
  puts "    folders: #{shares.empty? ? 'none' : shares.join(', ')}; dotfiles: #{m[:dotfiles] ? 'on' : 'off'}" \
       "#{m[:agents] ? '; agents: isolated' : ''}" \
       "#{m[:allow].any? ? ", except #{m[:allow].join(', ')}" : ''}"
end
puts "=============================================================================="


# ==============================================================================
# 6. VAGRANT CONFIGURATION
# ==============================================================================
Vagrant.configure("2") do |config|
  puts "Configuring Vagrant..."

  MACHINE_SETTINGS.each do |name, m|
    config.vm.define name, autostart: m[:autostart] do |host|
      puts "Defining VM: #{name}"
      host.vm.box      = BOX_IMAGE
      host.vm.hostname = m[:hostname]
      host.vm.disk :disk, size: m[:disk], primary: true

      # Share host folders (~/repos unless the machine says otherwise), for repos
      # cloned (and pushed) from the host via SSH. Git network access for these repos never happens inside the
      # VM itself — only the resulting working tree is visible here.
      #
      # uid/gid=1000: placeholder only. Synced folders are mounted before the
      # shell provisioner creates USERNAME, so owner:/group: can't be used
      # (Vagrant would run `id -u` on a user that doesn't exist yet) and the
      # real UID/GID can't be known here on the host. It also isn't reliably
      # 1000 on the guest: official Canonical boxes already have "vagrant"
      # (1000) and cloud-init's default "ubuntu" user (1001) before useradd
      # ever runs, so USERNAME can land on 1002 or higher. The provisioner
      # below detects the real UID/GID after creating USERNAME and remounts
      # this share with the correct values.
      writable, readonly = m[:folders].partition { |f| f[:mode] == "rw" }
      writable.each do |f|
        host.vm.synced_folder f[:host], f[:guest], create: true, mount_options: ["uid=1000", "gid=1000"]
      end
      # Vagrant's own default share exposes this folder, writable: only the listed ones count.
      host.vm.synced_folder ".", "/vagrant", disabled: true

    # The host's dotfiles checkout, read-only: chezmoi applies it, nothing is cloned.
    # Mounted outside the home, which does not exist yet; the provisioner links it into place.
    if m[:dotfiles]
      host.vm.synced_folder DOTFILES_HOST_DIR, DOTFILES_MOUNT, mount_options: ["ro", "dmode=755", "fmode=644"]
    end

      # Apply network configuration based on mode
      case m[:ssh_port] ? "ssh_only" : NETWORK_MODE
      when "ssh_only"
        host.vm.network "forwarded_port", id: "user-ssh", guest: 22, host: m[:ssh_port], host_ip: "127.0.0.1"
      when "private"
        puts "Configuring private network (Host-Only) with IP: #{m[:ip]}"
        host.vm.network "private_network", ip: m[:ip]
      when "public_dhcp"
        bridge_iface = detect_interface
        puts "Configuring public network (Bridge) via DHCP on #{bridge_iface}..."
        host.vm.network "public_network", type: "dhcp", bridge: bridge_iface
      when "public_static"
        bridge_iface = detect_interface
        puts "Configuring public network (Bridge) via Static IP #{m[:ip]} on #{bridge_iface}..."
        host.vm.network "public_network", ip: m[:ip], bridge: bridge_iface
      else
        raise "Invalid NETWORK_MODE: '#{NETWORK_MODE}'. Choose 'private', 'public_static' or 'public_dhcp'."
      end

      host.vm.provider "virtualbox" do |vb|
        vb.name   = m[:display_name] if m[:display_name]
        vb.memory = m[:memory]
        vb.cpus   = m[:cpus]
        # Vagrant can only ask the guest to mount "ro", which root there can undo. These
        # shares are read-only in VirtualBox itself. Transient: they need a running VM and
        # vanish at power off, so a changed list leaves nothing behind for the next boot.
        readonly.each_with_index do |f, i|
          vb.customize "post-boot", ["sharedfolder", "add", :id, "--name", "readonly_#{i}",
                                     "--hostpath", f[:host], "--readonly", "--transient"]
        end
      end

      unless readonly.empty?
        host.vm.provision "readonly-folders", type: "shell", run: "always", inline: <<-SHELL
          set -eu
          mount_readonly() {
            if mountpoint -q "$2"; then return 0; fi
            mkdir -p "$2"
            # The folders on the way to the mount point belong to the user, not to root
            parent=$(dirname "$2")
            while [ "$parent" != "/home/#{USERNAME}" ]; do
              mountpoint -q "$parent" || chown -h #{USERNAME}:#{USERNAME} "$parent"
              parent=$(dirname "$parent")
            done
            mount -t vboxsf -o "ro,uid=$(id -u #{USERNAME}),gid=$(id -g #{USERNAME})" "$1" "$2"
            echo "Mounted $2 (read-only)"
          }
          #{readonly.each_with_index.map { |f, i| "mount_readonly 'readonly_#{i}' '#{f[:guest]}'" }.join("\n          ")}
        SHELL
      end

      # Repos synced-folder ownership fix — runs on EVERY boot, not just --provision.
      #
      # The synced_folder mount_options above use a static placeholder uid/gid=1000,
      # since Vagrant mounts the share before USERNAME exists and the real UID/GID
      # depends on which regular users the box already ships with (e.g. "vagrant",
      # and cloud-init's default "ubuntu" user on official Canonical images) — so it
      # isn't reliably 1000. Vagrant re-applies that placeholder on every `vagrant
      # up`, which would lock USERNAME out of ~/repos until the next `--provision`.
      # run: "always" makes a plain `vagrant up` enough.
      unless writable.empty?
        host.vm.provision "fix-repos-ownership", type: "shell", run: "always", inline: <<-SHELL
          # Nothing to do until step 3 has created USERNAME. On first boot this
          # provisioner runs after the main one, so the user already exists by then.
          id #{USERNAME} &>/dev/null || exit 0

          REAL_UID=$(id -u #{USERNAME})
          REAL_GID=$(id -g #{USERNAME})
          for REPOS_MOUNT in #{writable.map { |f| f[:guest] }.join(" ")}; do
            # vboxsf never surfaces uid=/gid= in /proc/mounts (findmnt -o OPTIONS comes
            # back empty for them), so read the mapped owner off the mount point itself.
            CURRENT_UID=$(stat -c '%u' "$REPOS_MOUNT" 2>/dev/null || true)
            if [ -n "$CURRENT_UID" ] && [ "$CURRENT_UID" != "$REAL_UID" ]; then
              SHARE_NAME=$(awk -v mnt="$REPOS_MOUNT" '$2 == mnt {print $1}' /etc/fstab)
              echo "Remounting $REPOS_MOUNT with uid=$REAL_UID,gid=$REAL_GID (was uid=$CURRENT_UID) for #{USERNAME}..."
              # umount can fail with "target is busy" (e.g. a shell with its cwd inside
              # $REPOS_MOUNT). Only rewrite fstab if the remount actually succeeded —
              # otherwise fstab and the live mount end up out of sync, silently leaving
              # #{USERNAME} locked out of $REPOS_MOUNT.
              if sudo umount "$REPOS_MOUNT" && sudo mount -t vboxsf -o uid=$REAL_UID,gid=$REAL_GID "$SHARE_NAME" "$REPOS_MOUNT"; then
                sudo sed -i -E "\\|$REPOS_MOUNT|s/uid=[0-9]+,gid=[0-9]+/uid=$REAL_UID,gid=$REAL_GID/" /etc/fstab
              else
                echo "WARNING: failed to remount $REPOS_MOUNT (target busy?) — leave any shell whose cwd is inside it and re-run 'vagrant provision --provision-with fix-repos-ownership'." >&2
              fi
            fi
          done
        SHELL
      end

      # After the common provisioner, which creates USERNAME with a password and sudo: this takes both away.
      # The check runs on every boot, and fails `vagrant up` when the VM is not isolated.
      if m[:agents]
        host.vm.provision "agents", type: "shell", path: "provision/agents.sh", args: [USERNAME, *m[:allow]]
        host.vm.provision "check-agents", type: "shell", run: "always", path: "provision/check-agents.sh",
                                             args: [USERNAME, *m[:allow]]
      end
    end
  end

  # VirtualBox settings common to every machine
  config.vm.provider "virtualbox" do |vb|
    vb.customize ["modifyvm", :id, "--acpi", "on"]
    vb.customize ["modifyvm", :id, "--ioapic", "on"]
    # The cloud image writes its boot messages to the first serial port and may never finish booting without one
    vb.customize ["modifyvm", :id, "--uart1", "0x3F8", "4"]
    vb.customize ["modifyvm", :id, "--uartmode1", "file", File::NULL]
    # Resolve DNS via the host resolver so the VM follows the host VPN DNS
    vb.customize ["modifyvm", :id, "--natdnshostresolver1", "on"]
  end

  # Sync host terminfo (see section 5 above) so SSH from the host's terminal
  # doesn't get garbled input if the guest doesn't recognize the host's TERM.
  if HOST_TERMINFO_PATH
    config.vm.provision "file", source: HOST_TERMINFO_PATH, destination: "/tmp/host.terminfo"
  end

  # Shell Provisioning
  config.vm.provision "shell", inline: <<-SHELL
    echo "Starting shell provisioning..."

    # 1. SSH Password Authentication
    echo "Enabling password authentication for SSH..."
    if [ -f /etc/ssh/sshd_config.d/60-cloudimg-settings.conf ]; then
      sudo sed -i 's/PasswordAuthentication no/PasswordAuthentication yes/' /etc/ssh/sshd_config.d/60-cloudimg-settings.conf
    else
      sudo sed -i 's/#PasswordAuthentication yes/PasswordAuthentication yes/' /etc/ssh/sshd_config
      sudo sed -i 's/PasswordAuthentication no/PasswordAuthentication yes/' /etc/ssh/sshd_config
    fi
    sudo systemctl restart ssh    # 24.04+ uses ssh.service (sshd is only an alias)

    # 2. Bootstrap Package Installation
    # Only what's strictly required before the user exists and dotfiles can
    # take over: zsh (login shell), curl+ca-certificates (fetch chezmoi
    # itself), ncurses-term (terminfo entries for common terminal emulators).
    # Everything else lives in the dotfiles repo's run_once scripts.
    if [ -n "#{APT_MIRROR}" ] && [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then
      echo "Using apt mirror #{APT_MIRROR}..."
      sudo sed -i -E 's#^URIs: http://([a-z]+\\.)?archive\\.ubuntu\\.com/ubuntu/?$#URIs: #{APT_MIRROR}#' /etc/apt/sources.list.d/ubuntu.sources
    fi
    # On the first boot, Ubuntu itself may still be using apt: wait up to 5 minutes for it
    cloud-init status --wait >/dev/null 2>&1 || true
    for _ in $(seq 1 100); do
      sudo fuser /var/lib/apt/lists/lock /var/lib/dpkg/lock-frontend >/dev/null 2>&1 || break
      sleep 3
    done
    echo "Installing bootstrap packages..."
    # Stop here if this fails: the user's login shell is zsh, and every later step
    # runs as that user, so going on only piles up "zsh: command not found" errors.
    if ! { sudo apt-get update && sudo apt-get install -y zsh curl ca-certificates ncurses-term; }; then
      echo "ERROR: bootstrap packages failed to install (apt mirror unreachable?)." >&2
      echo "Set APT_MIRROR in Vagrantfile.local to a reachable mirror and run: vagrant provision <name>" >&2
      exit 1
    fi

    # 3. User Creation
    if ! id #{USERNAME} &>/dev/null; then
      echo "Creating user #{USERNAME}..."
      sudo useradd -m -s /usr/bin/zsh -G sudo #{USERNAME}
      echo "#{USERNAME}:#{PASSWORD}" | sudo chpasswd

      # useradd -m finds /home/#{USERNAME} already existing (created by root
      # by Vagrant as the mountpoint for the repos synced folder, before this
      # provisioner runs) and refuses to change its ownership or copy skel
      # files into it. Fix the home dir's ownership here — NOT recursive,
      # since /home/#{USERNAME}/repos is a separate vboxsf mount, fixed up
      # on its own in step 3.1 below.
      sudo chown #{USERNAME}:#{USERNAME} /home/#{USERNAME}

      echo "Copying default profiles..."
      sudo -u #{USERNAME} cp /etc/skel/.bashrc /home/#{USERNAME}/.bashrc
      sudo -u #{USERNAME} cp /etc/skel/.profile /home/#{USERNAME}/.profile
    else
      echo "User #{USERNAME} already exists."
    fi

    # 3.1. Repos synced-folder ownership
    # Handled by the dedicated "fix-repos-ownership" provisioner further down,
    # which runs on EVERY boot (run: "always"), not just under `--provision`.
    # Vagrant re-applies the placeholder uid/gid=1000 from the synced_folder
    # mount_options on each `vagrant up`, so the fix has to re-run every time.

    # 3.5. Host Terminfo Installation
    # Installs the host's TERM terminfo (copied in by the "file" provisioner
    # above, see section 5) into #{USERNAME}'s own ~/.terminfo, so SSH
    # sessions from the host's terminal emulator (e.g. Ghostty) don't get
    # garbled/duplicated input from unresolved cursor-control sequences.
    if [ -f /tmp/host.terminfo ]; then
      echo "Installing host terminfo for #{USERNAME}..."
      sudo -u #{USERNAME} -i tic -x /tmp/host.terminfo
      rm -f /tmp/host.terminfo
    fi

    # 4. SSH Credentials Configuration
    # Setup public key
    if [ -n "#{VM_SSH_PUB_KEY}" ]; then
      echo "Setting up SSH key for #{USERNAME}..."
      mkdir -p /home/#{USERNAME}/.ssh
      if ! grep -qF "#{VM_SSH_PUB_KEY}" /home/#{USERNAME}/.ssh/authorized_keys 2>/dev/null; then
        echo "#{VM_SSH_PUB_KEY}" >> /home/#{USERNAME}/.ssh/authorized_keys
      fi
      chmod 700 /home/#{USERNAME}/.ssh
      chmod 600 /home/#{USERNAME}/.ssh/authorized_keys
      chown -R #{USERNAME}:#{USERNAME} /home/#{USERNAME}/.ssh
    fi

    # GitHub host keys, copied from the host's known_hosts into #{USERNAME}'s only
    # (see read_github_known_hosts): Git over the forwarded agent needs them.
    if [ -n "#{GITHUB_KNOWN_HOSTS.strip.empty? ? '' : 'yes'}" ]; then
      USER_KNOWN_HOSTS=/home/#{USERNAME}/.ssh/known_hosts
      mkdir -p /home/#{USERNAME}/.ssh
      touch "$USER_KNOWN_HOSTS"
      while read -r line; do
        grep -qxF "$line" "$USER_KNOWN_HOSTS" || echo "$line" >> "$USER_KNOWN_HOSTS"
      done <<'KNOWN_HOSTS'
#{GITHUB_KNOWN_HOSTS}KNOWN_HOSTS
      chmod 700 /home/#{USERNAME}/.ssh
      chmod 600 "$USER_KNOWN_HOSTS"
      chown -R #{USERNAME}:#{USERNAME} /home/#{USERNAME}/.ssh
    else
      echo "WARNING: no github.com entry in the host's ~/.ssh/known_hosts; run 'ssh -T git@github.com' on the host once."
    fi

    # 5. Apply Dotfiles (chezmoi), optional
    if ! mountpoint -q "#{DOTFILES_MOUNT}"; then
      echo "Dotfiles: not shared with this VM, skipped."
    else
      echo "Applying dotfiles via chezmoi..."

      # Grant #{USERNAME} passwordless sudo only for this step: the dotfiles repo's
      # run_once scripts call plain "sudo apt-get install" internally, and this whole
      # provisioner runs non-interactively with no TTY, so sudo can't prompt for a
      # password here. Revoked immediately after chezmoi finishes, below — every other
      # step (AI CLI installs, interactive `vagrant ssh` sessions) never needs this.
      echo "#{USERNAME} ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/90-#{USERNAME}-nopasswd > /dev/null
      sudo chmod 440 /etc/sudoers.d/90-#{USERNAME}-nopasswd

      # The user's systemd instance, as after a login: dotfile scripts that enable user services
      # (systemctl --user) need it, and provisioning runs without a login session.
      sudo loginctl enable-linger #{USERNAME}
      USER_UID=$(id -u #{USERNAME})
      for _ in $(seq 1 30); do [ -S "/run/user/$USER_UID/bus" ] && break; sleep 1; done
      USER_BUS="XDG_RUNTIME_DIR=/run/user/$USER_UID DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$USER_UID/bus"

      # The host's checkout, shared read-only: link it as chezmoi's source dir and apply. Updates come from a
      # `git pull` on the host, then `vagrant provision` (or `chezmoi apply` in the VM).
      CHEZMOI_SRC="/home/#{USERNAME}/.local/share/chezmoi"
      echo "Applying dotfiles from the host's checkout (#{DOTFILES_SOURCE}, read-only)..."
      if [ -e "$CHEZMOI_SRC" ] && [ ! -L "$CHEZMOI_SRC" ]; then
        echo "Moving aside a chezmoi source dir cloned inside the VM..."
        mv "$CHEZMOI_SRC" "$CHEZMOI_SRC.cloned.$(date +%Y%m%d%H%M%S)"
      fi
      sudo -u #{USERNAME} mkdir -p "/home/#{USERNAME}/.local/share"
      sudo -u #{USERNAME} ln -sfn "#{DOTFILES_MOUNT}" "$CHEZMOI_SRC"
      if [ ! -x "/home/#{USERNAME}/.local/bin/chezmoi" ]; then
        sudo -u #{USERNAME} -i bash -c 'sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b ~/.local/bin'
      fi
      # --force: this runs with no TTY, so if a managed file (e.g. .zshrc) was touched
      # outside chezmoi since the last apply (the AI CLI installers below append PATH
      # lines to it), chezmoi would otherwise try to prompt on /dev/tty, fail to open it,
      # and abort before running the run_once_after scripts. This VM is disposable, so
      # the dotfiles state always wins.
      sudo -u #{USERNAME} -i env $USER_BUS bash -c '~/.local/bin/chezmoi init --apply --force'

      # Revoke passwordless sudo now that chezmoi (and any apt installs it triggered) is done.
      echo "Revoking passwordless sudo for #{USERNAME}..."
      sudo rm -f /etc/sudoers.d/90-#{USERNAME}-nopasswd
    fi

    # 6. AI CLI Tools (VM-only, not part of dotfiles)
    if ! sudo -u #{USERNAME} -i command -v agy &>/dev/null; then
      echo "Installing Antigravity CLI (agy) for #{USERNAME}..."
      sudo -u #{USERNAME} -i bash -c "curl -fsSL https://antigravity.google/cli/install.sh | bash"
    else
      echo "Antigravity CLI (agy) is already installed."
    fi

    if ! sudo -u #{USERNAME} -i command -v claude &>/dev/null; then
      echo "Installing Claude Code for #{USERNAME}..."
      sudo -u #{USERNAME} -i bash -c "curl -fsSL https://claude.ai/install.sh | bash"
    else
      echo "Claude Code is already installed."
    fi

    if ! sudo -u #{USERNAME} -i command -v codex &>/dev/null; then
      echo "Installing Codex CLI for #{USERNAME}..."
      sudo -u #{USERNAME} -i bash -c "curl -fsSL https://chatgpt.com/codex/install.sh | sh"
    else
      echo "Codex CLI is already installed."
    fi

  SHELL

  # Clock fix — runs on EVERY boot, not just --provision.
  #
  # When the host suspends with a VM running, the VM's clock resumes from where it
  # stopped and ends up hours behind. chrony sees it, but Ubuntu's default
  # "makestep 1 3" only lets it step the clock in its first three updates after
  # start; later it can only slew, which takes more than a day for a few hours.
  # A clock that far off breaks token expiry checks, TLS and package downloads.
  # "makestep 1 -1" steps whenever the offset passes 1 s, on any update.
  # run: "always" brings it to VMs created before this provisioner existed.
  # Undo: sudo rm /etc/chrony/conf.d/10-vm-clock.conf && sudo systemctl restart chrony
  config.vm.provision "clock", type: "shell", run: "always", inline: <<-SHELL
    command -v chronyc >/dev/null || { echo "chrony not installed: clock fix skipped" >&2; exit 0; }
    cat > /etc/chrony/conf.d/10-vm-clock.conf <<'EOF'
# Written by the Vagrant "clock" provisioner: step the clock on any update when it
# is more than 1 s off (a VM falls behind when the host suspends it).
makestep 1 -1
EOF
    systemctl restart chrony
    # Step right away instead of waiting for the next update.
    for i in 1 2 3 4 5 6; do chronyc -a makestep >/dev/null 2>&1 && chronyc waitsync 1 1 >/dev/null 2>&1 && break; sleep 5; done
    echo "clock: $(date -u '+%F %T UTC'), $(chronyc tracking | awk -F': ' '/System time/ {print $2}')"
  SHELL
end

puts "Vagrant configuration completed."
