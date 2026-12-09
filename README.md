# Deploy New Ubuntu Server

One command provisions a fresh Debian-family server. Add switches only for
the features you want.

## First run on a Raspberry Pi

1. Copy this entire folder to the Pi and open a terminal in it. Start with a
   working non-root administrator account that can use sudo. Use the Pi's
   local console if available. If using SSH, keep the current session open.
2. Run the non-provisioning smoke tests:

   ```bash
   bash tests/smoke.sh
   ```

3. If the tests pass, run the baseline, Pi updates, and login display:

   ```bash
   sudo --preserve-env=SSH_CONNECTION bash deploy.sh 192.168.1.0/24 myadmin --rpi --motd
   ```

   Replace `192.168.1.0/24` with your management subnet and `myadmin` with your
   existing administrator account. UFW allows SSH from that subnet, so use
   the subnet that contains the machine you connect from. Press Enter to skip
   the optional hostname and `snowdene` prompts.
4. Confirm you can open a second SSH login before closing the original
   session. Review the completion box and `/var/log/Initial_Bootstrap.log`.

For a base-only setup, omit the switches. Run `bash deploy.sh --help` to see
all options. Use a fresh firewall configuration. Existing custom rules are
additive, so review them before changing the management subnet.

Bootstrap validates the SSH configuration, starts SSH, and enables it at boot.
SSH allows either a public key or a password for non-root users. The SSH and
console authentication timeout is five minutes. If you opt into creating
`snowdene`, bootstrap adds the account to `root`, `wheel`, and `sudo` and asks
for a temporary password to change at the first console login.

## Optional add-ons

Run one command from the repository checkout. Without switches it runs only
the baseline. Add switches for the features you need. It runs the baseline
first, followed by the selected add-ons. Required steps stop on failure. The optional Matrix add-on logs a failure and lets deployment continue.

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

- Use `--matrix-lock` for an existing X11 desktop. It adds the Matrix animation
  and locks the admin desktop after one idle hour. If input remains idle for
  24 hours, the X11 session is terminated when managed by logind. An add-on
  failure is logged and does not fail the overall deployment.
  Use `sudo bash addons/matrix-lock.sh DESKTOP_USER` to configure another user.
  The first run backs up any existing `.xscreensaver` preferences, and the lock
  starts at the next X11 login. This add-on does not start under Wayland.

The recovered historical script is stored in `legacy/system-setup.sh`.

Bootstrap keeps an installed Chrony service and verifies it can synchronize.
On hosts without Chrony it installs and configures systemd-timesyncd.

## Automatic security updates

Bootstrap looks for a configured, release-matching Debian Security or Ubuntu
security repository before enabling daily APT refreshes and unattended
security updates. It validates the policy with a dry run and disables
automatic reboots. On Raspberry Pi OS this covers any matching Debian
Security repository. Raspberry Pi and Raspbian repositories without a
separate security pocket stay on the `--rpi` package-update path.

## SSH audit and Fail2ban

SSH shows a notice before authentication. Fail2ban monitors the SSH journal
and applies a one-hour UFW ban after five matched failures in ten minutes.
For a file-based SIEM collector, use `/var/log/deploy-ssh-auth.log` and
`/var/log/deploy-fail2ban.log`. No forwarding destination is configured.
Both logs use `root:adm` and `0640`.

## Log archives and retention

The logrotate timer rotates the two audit logs and `Initial_Bootstrap.log`
daily, appending a date to each closed file. A daily cron job bundles closed
Monday–Sunday weeks into gzip archives under `/var/log/deploy-archive/weekly`.
After a month ends, it combines the weekly archives whose Sundays fall in
that month under `/var/log/deploy-archive/monthly`. After each calendar year ends,
it bundles that year's monthly archives into `/var/log/deploy-archive/yearly/YYYY.tar.gz`.

The archiver verifies the replacement archive before removing copies it
consolidated. Yearly archives are kept indefinitely until an approved
retention policy is configured. Other services keep their own logrotate
rules. There is no wildcard rotation or deletion under `/var/log`.

Interactive Bash gets a two-line Kali-style prompt and the `ls -l` default. Bootstrap applies both to existing local Bash accounts and in `/etc/skel` for new users.

## Boot-time rootkit scan

Bootstrap installs `chkrootkit` and schedules a root-owned cron job at boot.
Review scan output with `sudo journalctl -b -t chkrootkit-boot`.

## Idle text terminals

Interactive Bash logins on a text console or over SSH warn after one hour
without keyboard input. Press any key during the ten-second countdown to
cancel logout. Otherwise the login shell is closed, including its active
terminal. Graphical terminal windows and noninteractive SSH commands are
excluded.

## Provisioning errors

With `debug=0` in `bootstrap.sh`, the launcher, baseline, and add-ons append critical failures to
`/var/log/Initial_Bootstrap.log`. Both modes append a final summary with the run status, start times, and elapsed time. Set `debug=1` to also log Bash command traces, command output, and script start and exit messages.
The error log is owned by the invoking sudo user (or the logged-in user when
run directly as root), with mode `0660` and the first available group among
`sudo`, `admin`, and `wheel`, with `root` as a fallback.
