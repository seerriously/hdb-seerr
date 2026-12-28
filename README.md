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

- **`[Space]` Use Ombi Subpath Proxy (`/<user>/ombi`)** — **OFF:** runs standalone on `http://<ip>:<port>`, bound to your subnet IP. The IP is read from `~/.install/subnet.lock`, cross-checked against a user-id lookup, your apps' listening sockets and the Radarr/Sonarr bind address, and saved in `install.conf` in case `subnet.lock` goes missing (all interfaces only if nothing is found). **ON:** provisions/reads Ombi's port (`~/.install/.ombi.lock`), stops & disables Ombi (`sudo box stop/disable ombi`), and runs a local Node.js subpath proxy (`proxy.mjs`).
- **`[a]` Auto-Configure Apps** — Shown when **Radarr**, **Sonarr**, or **Tautulli** is detected; auto-links them into `~/.config/seerr/settings.json` with safe login/proxy defaults.
- **Install / Reinstall & Update** — Installs or updates to the latest Seerr release while preserving `~/.config/seerr` and your saved choices (`~/.config/seerr/install.conf`).
- **Uninstall / Clean Start** — Removes Seerr (and purges Ombi too when **Clean Start** is run with the Ombi toggle **ON**).

## Paths & Commands

- **App / Config / Logs:** `~/seerr/` · `~/.config/seerr/` · `~/.logs/seerr*.log`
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
