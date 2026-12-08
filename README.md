# Deploy New Ubuntu Server

Bash provisioning for a fresh Debian-family server with systemd. The baseline
installs missing packages through APT and leaves already installed baseline
packages alone. Start from a
console or keep your current SSH session open. Install and test an Ed25519 or
RSA-SHA2 public key for a non-root administrator before applying the baseline.

```bash
sudo --preserve-env=SSH_CONNECTION bash deploy.sh 192.168.1.0/24 myadmin
```

Replace the example subnet and user with your own. The base allows inbound
TCP 22 from that management network, denies other inbound and forwarded
traffic by default, and allows outbound traffic for APT and other clients.
It enables low-volume UFW logging. Use a fresh firewall configuration.
Existing custom UFW rules are additive, so review them before rerunning with
a different management subnet.

SSH uses OpenSSH's SSHv2-only implementation, public-key authentication, and
explicit algorithm allowlists. The base validates the effective configuration
before reloading SSH. Confirm a second login before closing the first session.

## Optional add-ons

Run one command from the repository checkout. Without switches it runs only
the baseline. Add switches for the features you need. It runs the baseline
first, followed by the selected add-ons, and stops if any step fails.

```bash
sudo --preserve-env=SSH_CONNECTION bash deploy.sh 192.168.1.0/24 myadmin --rpi --motd
bash deploy.sh --help
```

Use `--rpi-mdns LAN_CIDR` for Pi package updates plus Avahi and a scoped UFW
rule. Use `--k8s-worker CONTROL_PLANE_CIDR` or
`--k8s-control-plane CONTROL_PLANE_CIDR API_CLIENT_CIDR` for Kubernetes firewall
rules. The add-ons can also be run separately.

- Raspberry Pi OS or Debian on Raspberry Pi: `sudo bash addons/RaspberryPi.sh`.
  It refreshes APT, runs a full package upgrade against the configured release,
  installs CA certificates, and reports a pending reboot when the OS flags one.
  It does not change APT sources or reboot. If APT requires removals, review
  `sudo apt-get --simulate dist-upgrade`, then rerun the add-on interactively
  with `--allow-package-removals` if you want to approve APT's plan.
- To set up LAN mDNS on the Pi after the baseline, add `--mdns 192.168.1.0/24`
  with your own subnet. This installs Avahi and opens the scoped UFW rule.
- Kubernetes worker: `sudo bash addons/kubernetes.sh worker 10.20.0.0/24`.
  This opens TCP 10250 to the supplied control-plane network.
- Kubernetes control plane:
  `sudo bash addons/kubernetes.sh control-plane 10.20.0.0/24 10.21.0.0/24`.
  This also opens TCP 6443 to the supplied API client network. Specify any
  remaining CNI, forwarding, etcd, or NodePort rules for your actual topology.
  The add-on configures host firewall rules. Cluster installation is separate.
- The MOTD add-on installs a plain-text SSH pre-login notice and a post-login
  hostname and uptime display. Review the notice for your site's actual
  logging practices and legal requirements.

The recovered historical script is stored in `legacy/system-setup.sh`.

## Provisioning errors

With `debug=0` in `bootstrap.sh`, the launcher, baseline, and add-ons append critical failures to
`/var/log/Initial_Bootstrap.log`. Both modes append a final summary with the run status, start times, and elapsed time. Set `debug=1` to also log Bash command traces, command output, and script start and exit messages.
The error log is owned by the invoking sudo user (or the logged-in user when
run directly as root), with mode `0660` and the first available group among
`sudo`, `admin`, and `wheel`, with `root` as a fallback.
