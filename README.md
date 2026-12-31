# Seerr User-Space Installer

**Install, update and run [Seerr](https://github.com/seerr-team/seerr) on a shared Swizzin host, without root.**

One interactive Bash script builds Seerr, runs it as your own `systemd --user` service, signs it in to your media server and links your apps.

![The menu of the installer](docs/images/menu.png)

**[Quick start](#quick-start)** · **[Opening Seerr](#opening-seerr)** · **[Menu](#the-menu)** · **[Media server](#media-server)** · **[Apps](#radarr-sonarr-and-tautulli)** · **[Backups](#backups-and-restore)** · **[Uninstall](#uninstall)** · **[Troubleshooting](#troubleshooting)**

## Quick Start

```bash
curl -fsSL https://raw.githubusercontent.com/seerriously/hdb-seerr/main/seerr.sh -o seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

<details>
<summary>Use <code>wget</code> instead</summary>

```bash
wget -qO seerr.sh https://raw.githubusercontent.com/seerriously/hdb-seerr/main/seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

</details>

1. Choose [how you want to open Seerr](#opening-seerr): <kbd>o</kbd> and <kbd>s</kbd>.
2. Check the [media server](#media-server): <kbd>m</kbd>.
3. Run **Install Seerr**. The address to open is shown at the end.

Run the same command again to get the newest version of the script.

> [!IMPORTANT]
> Run the script in a terminal, as shown. Do not pipe it into `| bash`: its menu and questions need the terminal.

### What you get

- 🚀 **The latest Seerr**, with the Node.js version it supports.
- 🛟 **Safe updates.** Your data is backed up first, and a change that leaves Seerr worse off is undone.
- 🔐 **The administrator account is yours.** The script makes the first sign-in with your Plex, Jellyfin or Emby.
- 🔗 **Linked apps.** Radarr, Sonarr and Tautulli are found and added.
- 🩺 **Built-in checks** that say what is wrong and how to fix it.
- 🏠 **No root.** Everything stays in your home folder. Only the host's own `sudo box` is used, for Ombi and to see which media servers run.

### Requirements

| Needed for | What |
| :--- | :--- |
| Everything | Linux with `systemd --user`, a terminal, `curl`, `jq`, `tar`, `ss` and the usual core tools. The script names any that are missing. |
| The subpath proxy | The host's `box` command |
| Restoring settings | `sqlite3` |

## Opening Seerr

Two options decide where Seerr is and who can reach it. Both are **OFF** on a new install.

| <kbd>o</kbd> Ombi Subpath Proxy | <kbd>s</kbd> Subnet Everywhere | Open Seerr at | Who can reach it |
| :---: | :---: | :--- | :--- |
| OFF | OFF | `http://<hostname>:<port>` | Anyone on the web, **unencrypted** |
| OFF | **ON** | `http://localhost:<port>`, through an SSH tunnel | Your host's own network |
| **ON** | OFF | `https://<hostname>/<user>/ombi` | Anyone on the web, over HTTPS |
| **ON** | **ON** | `https://<hostname>/<user>/ombi` | As above, for hosts that route Ombi to your subnet IP |

To change it later, set the options and run **Reinstall / Update**. An update never opens a Seerr that was on your subnet only.

> [!WARNING]
> Without the proxy, Seerr uses plain HTTP: a password typed there crosses the network unencrypted. Use the proxy to get HTTPS.

### Through an SSH tunnel

With <kbd>s</kbd> **ON** and no proxy, run this on your own computer and leave it running. **Status / Help** shows it with your values filled in.

```bash
ssh -L <port>:<subnet-ip>:<port> <user>@<hostname>
```

Then open `http://localhost:<port>`.

### Behind the subpath proxy

Seerr takes over the web address that your host already has for Ombi:

```mermaid
flowchart LR
    A[Your browser] -->|HTTPS| B["Host's web server"]
    B -->|"Ombi's port"| C[Subpath proxy]
    C --> D[Seerr]
```

The script installs Ombi if it is missing, then turns it off, after asking you, to use its port.

> [!WARNING]
> **Leave Ombi off.** If it is turned on again in the Swizzin panel, Seerr stops answering. To fix it, run `sudo box stop ombi` and `sudo box disable ombi`, then **Configure Subpath Proxy**.

<details>
<summary><b>More about the proxy and Subnet Everywhere</b></summary>

**During an update** the proxy keeps running, so its port stays yours. Browsers get a short page saying that Seerr is being installed or updated.

**Other accounts on the host.** While Seerr is down, another account could listen on its port. The proxy checks who took each connection before it sends anything, so your session cookie does not go to someone else's program. On a host that does not let the proxy read its list of sockets it cannot check, and says so in `~/.logs/seerr-proxy.log`.

**Jellyfin and Emby addresses.** Some hosts keep every address with `/jellyfin/` or `/emby/` in it for the media server. The proxy gives Seerr's own ones a `~` (`/jellyfin~/`), so that Seerr's settings page works.

**Subnet Everywhere behind the proxy** is only for hosts whose Ombi route leads to your subnet IP.

- Seerr then listens on that IP. The proxy listens there and on `127.0.0.1`.
- Both can then also be reached directly on that IP over plain HTTP, and someone who does so can claim any client address. Leave it off unless your host needs it.

**No subnet IP found?** Seerr stays on `127.0.0.1`, and the script says so.

</details>

## The Menu

Press a key to switch an option. Pick an action with the arrow keys or its number, and run it with <kbd>Enter</kbd>. <kbd>q</kbd> quits.

| Key | Option | What it does |
| :---: | :--- | :--- |
| <kbd>o</kbd> | **Use Ombi Subpath Proxy** | Serves Seerr at `/<user>/ombi` over HTTPS |
| <kbd>s</kbd> | **Subnet Everywhere** | Uses your subnet IP. See [Opening Seerr](#opening-seerr). |
| <kbd>a</kbd> | **Auto-Configure Apps** | Links Radarr, Sonarr and Tautulli. Shown when one is found and Seerr is set up, or the script can set it up. |
| <kbd>m</kbd> | **Media Server** | Chooses the server for the first sign-in |

| Action | What it does |
| :--- | :--- |
| **Install Seerr** | Builds the latest release. An existing install is updated and keeps its data. |
| **Reinstall / Update** | Updates to the latest release, keeps your settings and repairs the services |
| **Configure Subpath Proxy** | Sets the proxy up again without rebuilding Seerr. Shown while <kbd>o</kbd> is **ON**. |
| **Auto-Configure Apps Now** | Signs in if Seerr is not set up, then links your apps, without rebuilding. Shown while <kbd>a</kbd> is **ON** and Seerr is installed. |
| **Status / Help** | Shows the address to open, checks every part and names the fix for each problem. Changes nothing. |
| **Restore Backup** | Puts back earlier settings and data. Shown once there is a backup. |
| **Uninstall Seerr** | Removes Seerr. You choose what else goes. |

Questions wait for <kbd>Enter</kbd>: type `y` for yes, anything else is no. At `[Y/n]`, <kbd>Enter</kbd> alone means yes.

<details>
<summary><b>How the screen behaves</b></summary>

- The menu and the actions have a screen of their own. When the script ends, your terminal is as it was.
- When an action is done, read or scroll through what it said, then press <kbd>Enter</kbd> for the menu.
- An action that fails or is interrupted ends the script, and what it said stays in your terminal.
- While an action runs, what you type is not shown. It is thrown away, unless the host's `box` command asks you something: it then gets your answer, still not shown.

</details>

## Media Server

**Whoever signs in to a new Seerr first becomes its administrator.** So the script does it for you as soon as Seerr runs. It then adds your movie and TV libraries, starts the first scan and completes the setup.

The first server found is chosen: Plex, then Jellyfin, then Emby. Press <kbd>m</kbd> to change it.

| Server | What you need to do |
| :--- | :--- |
| **Plex** | Nothing. The account that your Plex server is claimed by is used. |
| **Jellyfin** or **Emby** | Type the name and password of one of its administrators |

Your password is used for the sign-in only. It is kept in memory until the script ends, and is never written to a file or a log.

> [!CAUTION]
> If the script cannot sign in, it says so. **Open Seerr at once and complete the setup yourself**, before someone else does.

<details>
<summary><b>If the sign-in fails, and other details</b></summary>

- **Seerr stays installed** and your apps are not linked yet. Correct the password with <kbd>m</kbd> and run **Auto-Configure Apps Now** or **Reinstall / Update**, or set Seerr up in your browser.
- **The server has to be running.** One that is neither enabled nor running cannot be chosen: start it in the panel first.
- **Keys on the screen:** <kbd>Tab</kbd> and arrows move, <kbd>Space</kbd> chooses, <kbd>Ctrl</kbd>+<kbd>R</kbd> shows the password, <kbd>Ctrl</kbd>+<kbd>U</kbd> empties the field, <kbd>Enter</kbd> keeps and <kbd>Esc</kbd> cancels.
- **Links to films and shows.** For Jellyfin and Emby, the script also fills in Seerr's **External URL**, if it is empty and the public address answers as the same server.
- **Once Seerr is set up**, nothing on this screen is used any more.

</details>

## Radarr, Sonarr and Tautulli

With <kbd>a</kbd> **ON**, the apps that are found are linked in Seerr once it is set up.

- Links that work are left alone, broken ones are repaired, and every change is listed.
- API keys are never put into a Seerr that nobody has signed in to. Links already in one are taken out, with a copy in the backup.

<details>
<summary><b>More details</b></summary>

- A link works when the app answers at its address with its API key. Redirects are not followed, so that the key is not sent elsewhere.
- An app that listens on every address is linked at your subnet IP, or at `127.0.0.1` when there is none.
- When the script set Seerr up itself, it also turns off local sign-in, which leaves the media server's. A Seerr that you set up keeps its sign-in options.
- If someone else set Seerr up while the script ran, nothing is linked, and you are asked to check who the administrator is.
- Behind the subpath proxy, Seerr's `trustProxy` and application URL are set too.

</details>

## Backups and Restore

Every action that changes an existing install makes a backup in `~/.config/seerr-backups/` first. Only you can read that folder, as backups hold your API keys.

| Action | What is backed up |
| :--- | :--- |
| Install over an existing Seerr, Reinstall / Update, Restore Backup | Settings and database |
| Configure Subpath Proxy, Auto-Configure Apps | Settings[^old-data] |
| Uninstall Seerr | Settings and database, unless you tick **Backups** |

[^old-data]: And the database, when there is data from the [original script](#coming-from-the-original-script) to deal with.

The newest three are always kept, and so is the backup of your last uninstall. If a run is cut off half way, the next action deals with that first.

**Restore Backup** depends on whether anyone has signed in to the Seerr that the settings go to:

| Signed in? | What happens |
| :--- | :--- |
| **Yes** | The whole backup is restored |
| **No** | Settings are restored without passwords, keys and links, and Seerr is set up as after an install |
| **Cannot tell** | Nothing is changed, and the script says why, such as a missing `sqlite3` |

<details>
<summary><b>What is taken out when nobody has signed in</b></summary>

Otherwise the first person to sign in would get everything the settings hold. The script lists what it took out:

- **The media server and the app links.** The script adds them again once Seerr is set up.
- **Passwords, tokens and webhook addresses of notifications**, which are switched off. Type them in again in Seerr.
- **The name and password of a network proxy**, which is switched off too. Type them in again in Seerr.
- **Seerr's API key, Web Push keys and session secret**, which are made anew. An `API_KEY` in `~/seerr/env.conf` stays.

A backup with a database is judged by that database, and one without by the database you have now.

</details>

## Uninstall

**Uninstall Seerr** removes Seerr and keeps a backup. These options, all **OFF** at first, remove more:

| Key | Option | What it removes as well |
| :---: | :--- | :--- |
| <kbd>b</kbd> | **Backups** | Every backup, and takes no new one |
| <kbd>l</kbd> | **Leftover files** | Older app folders, failed builds and the installer's logs |
| <kbd>m</kbd> | **Ombi** | Ombi itself, with its settings |

You see exactly what goes and what stays, and nothing is removed until you answer `y`.

> [!CAUTION]
> With **Backups** and **Leftover files** both on, nothing of your Seerr settings or database is kept.

**If you used the proxy and keep Ombi:** the web server still sends `/<user>/ombi` to a port where nothing of yours listens, and another account could take it. Turn Ombi on again (`sudo box enable ombi`, `sudo box start ombi`) or remove it too. The same goes for a change from the proxy to standalone.

## Troubleshooting

**Start with Status / Help.** It checks every part and names the fix for each problem.

| Problem | What to do |
| :--- | :--- |
| Seerr does not answer | Read `~/.logs/seerr-runtime.log` |
| Seerr stopped answering behind the proxy | Ombi is probably on again. See [Leave Ombi off](#behind-the-subpath-proxy). |
| All checks pass, but the browser shows a proxy error or an old page | Reload with <kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>R</kbd>, clear the site's cache and cookies, or try a private window |
| Signing in at `http://<hostname>:<port>` fails | Delete the old cookie, as below |
| Uninstall is refused | Your disk quota may be full: free some space first |

<details>
<summary><b>Cookie “connect.sid” has been rejected</b></summary>

Your browser still has a `connect.sid` cookie that was set over HTTPS for the whole hostname, by an older version of the proxy or by another app. Seerr cannot remove it, so delete it yourself:

1. Open `https://<hostname>` and press <kbd>F12</kbd>.
2. Under **Storage** (**Application** in Chrome), then **Cookies**, delete every `connect.sid`.
3. Sign in again at `http://<hostname>:<port>`.

A private window shows whether the cookie is the cause.

</details>

### Files and commands

| What | Where |
| :--- | :--- |
| App | `~/seerr/` |
| Settings and database | `~/.config/seerr/` |
| Backups | `~/.config/seerr-backups/` |
| Logs | `~/.logs/seerr*.log` |

```bash
systemctl --user status seerr seerr-proxy    # is it running?
systemctl --user restart seerr               # restart Seerr
tail -f ~/.logs/seerr-runtime.log            # follow Seerr's log
```

## Coming from the Original Script

[`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from brettpetch/hosted-scripts keeps its data in `~/seerr/config`. Run **Install Seerr** or **Reinstall / Update**: the data is backed up and moved to `~/.config/seerr`.

<details>
<summary><b>Starting fresh, and where the old data goes</b></summary>

- **To start fresh**, press <kbd>m</kbd> and untick **Use the existing setup**. The old data is set aside, and its backup is never cleared away, so **Restore Backup** can bring it back.
- **The old folder** is renamed to `~/seerr/config.adopted-<time>`, or `config.unused-<time>` when its data was not used. It goes at the next Reinstall / Update.
- **Without the proxy**, Seerr stays open on every interface, as it was.
- **Restore Backup** is refused until the data has been moved.

</details>

## Credits & Disclaimer

- Based on [`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from [**brettpetch/hosted-scripts**](https://github.com/brettpetch/hosted-scripts) (with acknowledgements to `flyingsausages` & the Swizzin team).
- Reworked and modernized with **Google Antigravity** (**Gemini Carbon**) and **Claude Code** **(Fable 5.2)**
- Unofficial community script — unsupported by Seerr or Swizzin maintainers. Use at your own risk.
