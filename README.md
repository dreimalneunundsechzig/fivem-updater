# FiveM Updater

A lightweight Bash script that keeps the FXServer artifacts of a FiveM server (txAdmin) up to date on Debian-based systems. Once a day it checks for a new build. If one is found, it posts a maintenance announcement to Discord and then installs the update at the scheduled time.

It is designed for servers installed with [Twe3x/fivem-installer](https://github.com/Twe3x/fivem-installer), but it works with any setup that uses the same directory layout.

## Features

- **Fully automatic updates**: checks for a new build every day and installs it at a fixed maintenance time (default `00:00`).
- **Discord announcements**: clean, professional embeds for scheduled maintenance, successful updates and failed updates. Branding, colour and logo are configurable, and a role can be pinged optionally.
- **Minimal downtime**: the new build is downloaded and unpacked while the server is still running. The server is stopped only to swap the files, which is an instant move on the same filesystem, and then restarted.
- **Automatic rollback**: if the new build does not come online (txAdmin and game port), the previous build is restored and started again.
- **Low resource usage**: there is no background daemon, just two short cron runs a day. Downloads and unpacking run with the lowest CPU and I/O priority (`nice 19`, `ionice idle`).
- **Safe for your data**: only the artifact files (`alpine/`, `run.sh`) are replaced. `txData`, `server-data`, resources and configs are never touched.
- **Legacy and Enhanced**: uses FiveM Legacy by default and can be switched to FiveM for GTA V Enhanced with one setting.

## Requirements

- Debian 11/12, Ubuntu or another Debian-based distribution
- Root access
- A FiveM server set up with txAdmin, for example via Twe3x/fivem-installer
- `curl`, `jq`, `screen`, `lsof`, `xz-utils`, `procps`, `util-linux` (already present after the Twe3x installer)

## Installation

```bash
cd /root
curl -fsSL -o fivem-updater.sh https://raw.githubusercontent.com/dreimalneunundsechzig/fivem-updater/main/fivem-updater.sh
nano fivem-updater.sh                     # set WEBHOOK_URL and branding
bash fivem-updater.sh install
```

`install` copies the script to `/usr/local/sbin/fivem-updater`, creates the cron jobs and records the currently released build as the installed one.

If your artifacts are older than the latest release, run an update once right away:

```bash
fivem-updater now --force
```

Make sure the server uses your local time zone, so that `00:00` is local midnight:

```bash
timedatectl set-timezone Europe/Berlin
```

## Commands

| Command | Description |
| :--- | :--- |
| `fivem-updater install` | Install the cron jobs and record the current build |
| `fivem-updater uninstall` | Remove the cron jobs |
| `fivem-updater check` | Look for a new build and announce it (runs via cron) |
| `fivem-updater run` | Apply a scheduled update (runs via cron at the update time) |
| `fivem-updater now [--force]` | Update immediately |
| `fivem-updater status` | Show the installed, pending and latest build |
| `fivem-updater test` | Send a test embed to the Discord webhook |

## Configuration

All settings are at the top of the script. You can also keep them in `/etc/fivem-updater.conf`, which overrides the script values, so the script can be updated without losing your settings.

```bash
WEBHOOK_URL="https://discord.com/api/webhooks/..."
MENTION_ROLE_ID=""                  # optional role to ping in announcements

FIVEM_EDITION="legacy"              # legacy | enhanced

CHECK_TIME="18:00"                  # daily check, announcement is sent then
UPDATE_TIME="00:00"                 # maintenance time
EXPECTED_DOWNTIME="Approx. 2-5 minutes"

BRAND_NAME="Your Server Name"
BRAND_TEAM="Your Server Name | Development"
BRAND_COLOR="#C9A227"
BRAND_LOGO_URL=""                   # optional PNG logo (https)
BRAND_WEBSITE=""                    # optional link
NOTIFY_RESULT=true                  # post a follow-up embed after the update
```

| Setting | Default | Description |
| :--- | :--- | :--- |
| `BASE_DIR` | `/home/FiveM` | Installation directory |
| `SERVER_DIR` | `/home/FiveM/server` | Artifact directory (`alpine/`, `run.sh`) |
| `START_SCRIPT` | `/home/FiveM/start.sh` | Script used to start the server |
| `SCREEN_NAME` | `fivem` | Screen session of the server |
| `TXADMIN_PORT` | `40120` | txAdmin port (health check) |
| `GAME_PORT` | `30120` | Game port (health check, `""` to disable) |

Run `fivem-updater install` again after changing `CHECK_TIME` or `UPDATE_TIME`.

## How it works

1. **Check (daily, `CHECK_TIME`)**: reads the latest artifact URL from the official FiveM download page and compares it with the installed build. If a new build is available, it is scheduled for the next `UPDATE_TIME` and announced in Discord.
2. **Update (`UPDATE_TIME`)**: if an update is pending, the script downloads and unpacks it into a staging folder. It then stops the server, swaps in the new files, keeps the old ones as a backup and starts the server again.
3. **Health check**: waits for txAdmin and the game port. On success, a "Maintenance Complete" embed is sent. On failure, the previous build is restored and a "Maintenance Postponed" embed is sent.

## Files

```text
/usr/local/sbin/fivem-updater          installed script
/etc/fivem-updater.conf                optional configuration
/etc/cron.d/fivem-updater              cron jobs
/var/lib/fivem-updater/                state (installed / pending build)
/var/log/fivem-updater.log             log file
/home/FiveM/server/.update-backup/     previous build (kept until the next update)
```

## Uninstall

```bash
fivem-updater uninstall
rm -f /usr/local/sbin/fivem-updater /etc/fivem-updater.conf
rm -rf /var/lib/fivem-updater /var/log/fivem-updater.log
```

## License

This project is licensed under the **GPL-3.0** license.

## Credits

- Artifact detection is based on [Twe3x/fivem-installer](https://github.com/Twe3x/fivem-installer) (GPL-3.0).
