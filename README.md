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

- **`[o]` Use Ombi Subpath Proxy (`/<user>/ombi`)** — **OFF:** runs standalone on `http://<ip>:<port>`, bound to your subnet IP. The IP is read from `~/.install/subnet.lock`, cross-checked against a user-id lookup, your apps' listening sockets and the Radarr/Sonarr bind address, and saved in `install.conf` in case `subnet.lock` goes missing (all interfaces only if nothing is found). **ON:** provisions/reads Ombi's port (`~/.install/.ombi.lock`), stops & disables Ombi (`sudo box stop/disable ombi`), and runs a local Node.js subpath proxy (`proxy.mjs`). Seerr and the proxy then listen on `127.0.0.1` alone, unless **Subnet Everywhere** is on. Ombi has to stay off: turning it back on in the Swizzin panel takes back the address Seerr is using, and Seerr stops answering there. Turn Ombi off again (`sudo box stop ombi`, `sudo box disable ombi`), then run **Configure Subpath Proxy**.
- **`[a]` Auto-Configure Apps** — Shown when **Radarr**, **Sonarr**, or **Tautulli** is detected; auto-links them into `~/.config/seerr/settings.json`. Existing links that work are left as they are, and every change is listed. An app that answers on every address (a bind address of `*` or `0.0.0.0`) is linked at your subnet IP when one is found, and at `127.0.0.1` when none is; an app that names an address of its own keeps it. Only when Seerr has no settings file yet, the new file is also set to sign-in through your media server alone, with local sign-in turned off; a settings file that is already there keeps its sign-in options. Behind the subpath proxy, Seerr's proxy settings (`trustProxy` and the application URL) are set as well.
- **`[s]` Subnet Everywhere** — Shown while the `[o]` toggle is **ON**, and **OFF** unless you turn it on. **OFF** is the default and right for most hosts: behind the subpath proxy, Seerr and the proxy listen on `127.0.0.1` alone. **ON** is for a host whose route for Ombi leads to your subnet IP: Seerr then listens on your subnet IP, the proxy connects to it there, and the proxy listens on your subnet IP as well. The proxy always keeps listening on `127.0.0.1` too, so turning this on does not break a host whose route leads there. With it on, Seerr and the proxy can also be reached directly on your subnet IP over plain HTTP, at `http://<ip>:<port>` and `http://<ip>:<proxy port>/<user>/ombi`, without going through the host's web server. Seerr trusts forwarding headers behind the proxy, so someone who reaches it directly can claim any client address: leave the option off unless your host needs it. Behind the proxy Seerr never listens on all interfaces: when no subnet IP is found, both stay on `127.0.0.1` and the script says that the option could not be applied. If the proxy cannot listen on the subnet IP, it says so in `~/.logs/seerr-proxy.log` and goes on serving on `127.0.0.1`; **Status / Help** then shows the mode **Subnet Everywhere** with the subnet IP as the address in use, asks the proxy there (**Proxy answers**), and lists the `127.0.0.1` listener apart, under **FALLBACK**. The option takes effect when you run **Install**, **Reinstall / Update** or **Configure Subpath Proxy** (the last without a rebuild), is saved in `install.conf`, and changes nothing without the proxy.
- **Install / Reinstall & Update** — Installs or updates to the latest Seerr release, with the Node version that release supports. Your settings and database are backed up first and put back if the new version does not start. An install made by the original script is carried over to `~/.config/seerr`. Your saved choices (`~/.config/seerr/install.conf`) are kept, and so is the port, unless something else has taken it: a free one is then picked and shown.
- **Configure Subpath Proxy** — Shown only while the `[o]` toggle is **ON**. Sets the subpath proxy up again, with its port and settings, without rebuilding Seerr.
- **Auto-Configure Apps Now** — Shown only while the `[a]` toggle is **ON** and Seerr is installed. Links the detected apps without rebuilding Seerr.
- **Status / Help** — Checks the services, settings and proxy, says what is wrong and names the fix. It only looks: nothing is stopped, started or changed.
- **Restore Backup** — Puts back the settings and database from an earlier backup. Shown once there is a backup. Your current data is backed up first. It is refused while Seerr still keeps its data in `~/seerr/config`: run Reinstall / Update first, which carries the data over, and then restore.
- **Uninstall Seerr** — Removes Seerr and keeps a backup of its settings and database. Only if no backup can be made does it ask whether to uninstall anyway, and a yes then removes Seerr without one. An older app folder that still holds data is kept too, and its new name is shown. It opens with three options for what else goes, all **OFF** until you press their key:
  - **`[b]` Backups** — takes no backup and removes every backup in `~/.config/seerr-backups/`. An uninstall that is refused because Seerr keeps its data in a folder of its own inside one that is removed goes ahead with this option, with no copy kept.
  - **`[l]` Leftover files** — removes what earlier runs left beside the app: older app folders (`~/seerr.previous`, also when it still holds data, and `~/seerr.previous.kept-<time>`), failed builds (`~/seerr.failed-<time>`) and the installer's logs (`~/.logs/seerr.log`, `~/.logs/seerr.log.1`).
  - **`[m]` Ombi** — also removes Ombi (`sudo box remove ombi`, `~/Apps/Ombi`, `~/.config/ombi`). Offered while the `[o]` toggle is **ON**, when Seerr is installed behind the subpath proxy, or when `~/.install/.ombi.lock` is there.

  `[a]` turns all of them on or off, Enter goes on and `q` cancels. A card then lists exactly what this uninstall removes, every backup and folder by name, and what it keeps. Nothing is removed before you answer it with `y`. With **Backups** and **Leftover files** on, nothing of Seerr's settings, database or app folders is kept.

When an action is done, any key brings the menu back, so you can go on to the next one without starting the script again; **Exit** ends it. An action that fails or is interrupted ends the script, with what went wrong left on the screen.

## Existing Installs & Backups

- **An existing install is never wiped.** Install and Reinstall / Update find the Seerr that is already there and keep its settings and database, and its port unless something else has taken it.
- **A backup comes first.** Before they change anything, Install, Reinstall / Update and Restore Backup copy your settings and database to `~/.config/seerr-backups/`. Configure Subpath Proxy and Auto-Configure Apps copy your settings, and the database too when they carry over an install made by the original script, or when they find old data in `~/seerr/config` that Seerr was not using. Auto-Configure Apps takes no backup when it has nothing to change. If the change leaves Seerr worse than it was, it is undone from that backup. Older backups are cleared away over time; the newest three are always kept. Backups hold your API keys, so the folder is readable by you alone.
- **Installs made by the original script.** [`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from brettpetch/hosted-scripts keeps the settings and database in `~/seerr/config`. The first Install, Reinstall / Update, subpath proxy setup or app auto-configuration carries them over to `~/.config/seerr`. The old folder is renamed to `~/seerr/config.adopted-<time>` and stays until the next Reinstall / Update replaces the app folder; a copy is in the backup. Data found there that Seerr was not using is not carried over: it is renamed to `~/seerr/config.unused-<time>`, and is in the backup too. Without the subpath proxy, an install carried over keeps listening on every interface, as it did before. Auto-Configure Apps does not choose how Seerr is reached: when such an install is recorded as behind the subpath proxy, it changes nothing and names the two actions that carry the data over your way, Configure Subpath Proxy and Reinstall / Update.
- **Questions.** Every question waits for Enter. Type `y` and press Enter to say yes; anything else means no. A question marked `[Y/n]` takes Enter alone as yes.
- **Known limit: sign-in over plain HTTP.** After you have used Seerr over HTTPS behind the subpath proxy, opening it at `http://<hostname>:<port>` fails to sign in. Clear the cookies for that site, or open Seerr by its IP address.
- **Known limit: a full disk quota.** Uninstall writes a small lock file before it removes anything, so it is refused while your account's disk quota is full.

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
