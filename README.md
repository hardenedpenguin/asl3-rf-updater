# ASL3 RF Updater

![GitHub total downloads](https://img.shields.io/github/downloads/hardenedpenguin/asl3-rf-updater/total?style=flat-square)
[![Latest release](https://img.shields.io/github/v/release/hardenedpenguin/asl3-rf-updater?style=flat-square)](https://github.com/hardenedpenguin/asl3-rf-updater/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/hardenedpenguin/asl3-rf-updater/package.yml?branch=main&style=flat-square)](https://github.com/hardenedpenguin/asl3-rf-updater/actions/workflows/package.yml)
[![License: GPL-2+](https://img.shields.io/badge/license-GPL--2%2B-blue?style=flat-square)](debian/copyright)

A Debian package for AllStarLink V3 nodes that lets a control operator check for and install system updates from the radio using DTMF. It is packaged the same way as [sayip-node-utils](https://github.com/hardenedpenguin/sayip-reboot-halt-saypublicip).

---

## 🔧 Installation

Packages are published in the [hardenedpenguin APT repository](https://github.com/hardenedpenguin/hardenedpenguin-apt). One-time setup:

```bash
cd /tmp
curl -fsSLO https://hardenedpenguin.github.io/hardenedpenguin-apt/pool/main/h/hardenedpenguin-archive-keyring/hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt install ./hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt update
```

Install **asl3-rf-updater**:

```bash
sudo apt install asl3-rf-updater
```

No node number is needed. Announcements go to every node on the box (from `asterisk -rx "rpt localnodes"`) unless you set `NODE` in `/etc/default/asl3-rf-updater`.

A fresh install reloads app_rpt so the DTMF commands work right away. Upgrades never reload; if you edit the DTMF include, reload yourself with `sudo asterisk -rx "module reload app_rpt.so"`.

### What gets installed

- The `asl3-rf-updater` Ruby script at `/usr/sbin/asl3-rf-updater` and its library in `/usr/lib/asl3-rf-updater/`
- `/etc/default/asl3-rf-updater` (runtime settings)
- `/etc/asterisk/custom/rpt/asl3-rf-updater.conf`, which appends the DTMF commands to `[functions]` and to the `functions-main` template (`[functions-main](+TEMPLATES=include)`)
- `/etc/sudoers.d/asl3-rf-updater`, allowing the `asterisk` user to run exactly `asl3-rf-updater check`, `approve`, and `cancel` as root
- `/etc/logrotate.d/asl3-rf-updater`

`/etc/asterisk/rpt.conf` is **not modified**. The stock ASL3 `rpt.conf` already loads `custom/rpt/*.conf` after `[functions]`, and the commands ride along there. The installer warns if that include is missing.

Stock nodes use `[functions]` directly. Nodes with their own table, such as sayip's `[functions-NODE](functions-main,...)`, are parsed after the include and inherit the commands from `functions-main`. A node table that does not inherit `functions-main`, or that is defined above the `custom/rpt` include, will not see them. The commands are available to every node on the box and to linked nodes (`link_functions` normally shares the same table), so anyone who can send DTMF through a link can run `*860` and `*861`.

---

## 🎛️ Operation

| Command | Action |
|---------|--------|
| `*860`  | Refresh package lists and announce how many updates are available |
| `*861`  | Approve and install the updates found by the last check |
| `*862`  | Cancel the pending request |

A check opens a confirmation window (`CONFIRM_TIMEOUT`, default 120 seconds). Approving after the window closes, or without a check, is refused. Each approval is consumed before installing, so it cannot be replayed.

Approved upgrades run in a transient `asl3-rf-updater-upgrade.service` unit. Upgrading `asl3-asterisk` restarts Asterisk; because apt is not running inside Asterisk's service, that restart cannot interrupt dpkg. The final announcement waits for Asterisk to come back (`ASTERISK_WAIT`). Existing config files are always kept (`--force-confdef --force-confold`).

Progress and apt output are logged to `/var/log/asl3-rf-updater.log`:

```bash
sudo tail -f /var/log/asl3-rf-updater.log
```

---

## 🔧 Configuration

### DTMF codes

Edit `/etc/asterisk/custom/rpt/asl3-rf-updater.conf`, then reload app_rpt. Spoken instructions read the codes from this file, so they always match. Avoid codes that are a prefix of another function key (app_rpt matches the shortest key first).

### Runtime settings (`/etc/default/asl3-rf-updater`)

| Variable | Purpose |
|----------|---------|
| `NODE` | Node that speaks announcements; empty means every local node |
| `CONFIRM_TIMEOUT` | Seconds allowed between check and approve (30-900) |
| `UPGRADE_MODE` | `upgrade` (default) or `dist-upgrade` |
| `LOG_FILE` | Log path |
| `APT_LOCK_TIMEOUT` | Seconds to wait for another apt/dpkg process |
| `ASTERISK_WAIT` | Seconds to wait for Asterisk before the final announcement |

Settings are read on every command, so edits take effect without a reload.

---

## 🔍 Manual Usage

```bash
sudo asl3-rf-updater check
sudo asl3-rf-updater approve
sudo asl3-rf-updater cancel
sudo asl3-rf-updater status
```

---

## 🗑️ Uninstall

```bash
sudo apt remove asl3-rf-updater
sudo asterisk -rx "module reload app_rpt.so"
```

`rpt.conf` is never touched. `apt purge` also deletes `/etc/default/asl3-rf-updater`, `custom/rpt/asl3-rf-updater.conf`, and the log.

---

## 🧪 Development

```bash
for f in test/test_*.rb; do ruby -Itest "$f"; done
rubocop lib/ asl3-rf-updater.rb test/
shellcheck debian/postinst debian/postrm
```

---

## 📝 License

This package is licensed under the GPL-2+ license.

## 👤 Maintainer

Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
