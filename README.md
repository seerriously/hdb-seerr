# Seerr User-Space Installer

Interactive Bash installer for building, running, and updating [Seerr](https://github.com/seerr-team/seerr) in Linux user space (`systemd --user`), with optional `/<user>/ombi` subpath proxy and `*arr`/Tautulli auto-setup.

![Seerr Installer](https://gist.github.com/user-attachments/assets/8ec94a42-e9fd-4273-94af-7145332e75fd)

## Quick Start

```bash
curl -fsSL https://gist.githubusercontent.com/seerriously/b41630b5df5bac6eedc9a1d537914fe8/raw/seerr.sh -o seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

Or with `wget`:

```bash
wget -qO seerr.sh https://gist.githubusercontent.com/seerriously/b41630b5df5bac6eedc9a1d537914fe8/raw/seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

*(Run directly in a terminal — do not pipe into `| bash`.)*

## Toggles & Actions

- **`[o]` Use Ombi Subpath Proxy (`/<user>/ombi`)** — **OFF:** runs standalone on `http://<ip>:<port>`, bound to your subnet IP. The IP is read from `~/.install/subnet.lock`, cross-checked against a user-id lookup, your apps' listening sockets and the Radarr/Sonarr bind address, and saved in `install.conf` in case `subnet.lock` goes missing (all interfaces only if nothing is found). **ON:** provisions/reads Ombi's port (`~/.install/.ombi.lock`), stops & disables Ombi (`sudo box stop/disable ombi`), and runs a local Node.js subpath proxy (`proxy.mjs`).
- **`[a]` Auto-Configure Apps** — Shown when **Radarr**, **Sonarr**, or **Tautulli** is detected; auto-links them into `~/.config/seerr/settings.json` with safe login/proxy defaults. Existing links that work are left as they are, and every change is listed.
- **Install / Reinstall & Update** — Installs or updates to the latest Seerr release, with the Node version that release supports. Your settings and database are backed up first and put back if the new version does not start. An install made by the original script is carried over to `~/.config/seerr`. Your saved choices (`~/.config/seerr/install.conf`) and the port are kept.
- **Status / Help** — Checks the services, settings and proxy, says what is wrong and names the fix. It only looks: nothing is stopped, started or changed.
- **Restore Backup** — Puts back the settings and database from an earlier backup. Shown once there is a backup. Your current data is backed up first.
- **Uninstall / Clean Start** — **Uninstall** removes Seerr and keeps a backup of its settings and database; an older app folder that still holds data is kept too, and its new name is shown. **Clean Start** removes everything, the backups included, after listing them (and purges Ombi too when run with the Ombi toggle **ON**).

## Existing Installs & Backups

- **An existing install is never wiped.** Install and Reinstall / Update find the Seerr that is already there and keep its settings, database and port.
- **A backup comes first.** Install, Reinstall / Update, Configure Subpath Proxy, Auto-Configure Apps and Restore Backup copy your settings and database to `~/.config/seerr-backups/` before they change anything. If the change leaves Seerr worse than it was, it is undone from that backup. Older backups are cleared away over time; the newest three are always kept. Backups hold your API keys, so the folder is readable by you alone.
- **Installs made by the original script.** [`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from brettpetch/hosted-scripts keeps the settings and database in `~/seerr/config`. The first Install, Reinstall / Update, subpath proxy setup or app auto-configuration carries them over to `~/.config/seerr`. The old folder is renamed to `~/seerr/config.adopted-<time>`, not deleted, and a copy is in the backup.
- **Questions.** Every question waits for Enter. Type `y` and press Enter to say yes; anything else means no. A question marked `[Y/n]` takes Enter alone as yes.
- **Known limit: sign-in over plain HTTP.** After you have used Seerr over HTTPS behind the subpath proxy, opening it at `http://<hostname>:<port>` fails to sign in. Clear the cookies for that site, or open Seerr by its IP address.

## Paths & Commands

- **App / Config / Logs:** `~/seerr/` · `~/.config/seerr/` · `~/.logs/seerr*.log`
- **Backups:** `~/.config/seerr-backups/`
- **Manage services:**
  ```bash
  systemctl --user status seerr seerr-proxy
  systemctl --user restart seerr seerr-proxy
  tail -f ~/.logs/seerr-runtime.log
  ```

## Credits & Disclaimer

- Based on [`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from [**brettpetch/hosted-scripts**](https://github.com/brettpetch/hosted-scripts) (with acknowledgements to `flyingsausages` & the Swizzin team).
- Reworked and modernized with **Google Antigravity** (**Gemini Carbon**) and **Claude Code** **(Fable 5.2)**
- Unofficial community script — unsupported by Seerr or Swizzin maintainers. Use at your own risk.
