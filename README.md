# Seerr User-Space Installer

Interactive Bash installer that builds, runs and updates [Seerr](https://github.com/seerr-team/seerr) in Linux user space (`systemd --user`) on shared Swizzin hosts. It needs no root access, can serve Seerr at `/<user>/ombi` through a subpath proxy, and can link Radarr, Sonarr and Tautulli for you.

![Seerr Installer](docs/images/menu.png)

## Quick Start

```bash
curl -fsSL https://raw.githubusercontent.com/seerriously/hdb-seerr/main/seerr.sh -o seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

Or with `wget`:

```bash
wget -qO seerr.sh https://raw.githubusercontent.com/seerriously/hdb-seerr/main/seerr.sh && chmod +x seerr.sh && ./seerr.sh
```

> [!IMPORTANT]
> Run the script directly in a terminal. Do not pipe it into `| bash`: it is interactive and needs the terminal for its menu and its questions.

Run the same command again to get the newest version of the script.

## What It Does

- **Installs and updates Seerr** to the latest release, with the Node version that release supports, as a `systemd --user` service.
- **Keeps what is already there.** An existing install is found and updated, never wiped. A backup is taken first, and a change that leaves Seerr worse than it was is undone.
- **Serves Seerr at `/<user>/ombi`**, if you want, through a small Node.js proxy on Ombi's port.
- **Makes Seerr's first sign-in.** Whoever signs in to a new Seerr first becomes its administrator, so the script does it for you, with your Plex, Jellyfin or Emby.
- **Links your apps.** Radarr, Sonarr and Tautulli are added to Seerr's settings when they are found, once Seerr is set up.
- **Checks itself.** Status / Help looks at every part, says what is wrong and names the fix.
- **Stays in your home folder.** The only privileged command is the host's own `sudo box`, used for Ombi and to ask the state of your media servers.

## Requirements

- A Linux host with `systemd --user` services, such as a shared Swizzin host.
- A terminal. The menu and every question need one.
- `curl`, `jq`, `tar`, `ss` and the usual core tools. The script names any that are missing and stops.
- To restore a backup that holds settings: `sqlite3`, with which the script reads whether anybody has signed in to Seerr.
- For the subpath proxy: the host's `box` command, which installs, stops and disables Ombi.

## The Menu

Options are switched with their key. Actions are chosen with the arrow keys or their number and run with Enter. `q` quits.

### Options

| Key | Option | What it does |
| :--- | :--- | :--- |
| `o` | **Use Ombi Subpath Proxy** | **OFF:** Seerr runs standalone at `http://<hostname>:<port>`, open to the web. **ON:** Seerr is served at `/<user>/ombi`. See [Subpath Proxy](#subpath-proxy-userombi). |
| `a` | **Auto-Configure Apps** | Shown when Radarr, Sonarr or Tautulli is detected, and Seerr is set up or the script can set it up. Links them into Seerr's settings. See [Auto-Configure Apps](#auto-configure-apps). |
| `s` | **Subnet Everywhere** | **OFF** unless you turn it on. While `o` is **OFF** it decides who can reach Seerr: **OFF** is anyone on the web, **ON** is your subnet only. While `o` is **ON** it puts Seerr and the proxy on your subnet IP. See [Subnet Everywhere](#subnet-everywhere). |
| `m` | **Media Server** | Always shown. Names the media server Seerr is signed in with, and opens a screen to choose it. See [Media Server](#media-server). |

### Actions

| Action | What it does |
| :--- | :--- |
| **Install Seerr** | Builds the latest release. An install that is already there keeps its settings and database: it is updated. |
| **Reinstall / Update** | Updates to the latest release, keeps your settings and repairs the service units. |
| **Configure Subpath Proxy** | Shown only while `o` is **ON**. Sets the proxy up again, with its port and settings, without rebuilding Seerr. Both service units are brought up to date as well, and Seerr is restarted once when its unit was not. |
| **Auto-Configure Apps Now** | Shown only while `a` is **ON** and Seerr is installed. Signs in to a Seerr that is not set up yet, then links the detected apps, without rebuilding Seerr. |
| **Status / Help** | Shows the address to open Seerr at. Checks the services, settings and proxy, says what is wrong and names the fix. It only looks: nothing is stopped, started or changed. |
| **Restore Backup** | Shown once there is a backup. Puts back the settings and database from an earlier backup. |
| **Uninstall Seerr** | Removes Seerr. You choose what else goes. See [Uninstall](#uninstall). |
| **Exit** | Ends the script. |

When an action is done, Enter brings the menu back, so you can go on to the next one without starting the script again. An action that fails or is interrupted ends the script, with what went wrong left on the screen.

The menu and every action are shown on a screen of their own, which the script leaves when it ends: your terminal is then as it was before, with nothing of the menu or of a finished action in it. Read what an action says before you press Enter: where it said more than fits in the window, you can scroll through it with the arrow keys or the mouse wheel first. Only what an action that failed or was interrupted had said is printed in your terminal, so that it is still there afterwards. What the host's `box` command printed is not part of that, so when `box` fails the script asks you to read what it said before it goes on.

While an action runs, what you type is not shown and is thrown away, and so is what the mouse wheel sends: it prints nothing between the action's lines and answers no question that comes later. What you type is shown only at a question of the script. While the host's `box` command runs it is not shown either: should `box` ask you something, your answer is taken as you type it, without being shown.

Messages that need your attention are drawn in a box with a title: **INFO**, **TIP**, **NOTICE**, **WARNING** or **ERROR**. The lines of a step in progress are plain lines.

> [!NOTE]
> Every question waits for Enter. Type `y` and press Enter to say yes; anything else means no. A question marked `[Y/n]` takes Enter alone as yes.

## Subpath Proxy (`/<user>/ombi`)

**OFF:** Seerr runs standalone. It listens on all interfaces, so you open it from anywhere at `http://<hostname>:<port>`, unless **Subnet Everywhere** is on: it then listens on your subnet IP alone.

Your subnet IP is read from `~/.install/subnet.lock`, cross-checked against a user-id lookup, your apps' listening sockets and the Radarr/Sonarr bind address, and saved in `install.conf` in case `subnet.lock` goes missing.

**ON:** the script provisions or reads Ombi's port (`~/.install/.ombi.lock`), stops and disables Ombi (`sudo box stop ombi`, `sudo box disable ombi`), and runs a local Node.js subpath proxy (`proxy.mjs`) on that port. Seerr and the proxy then listen on `127.0.0.1` alone, unless **Subnet Everywhere** is on. Ombi is turned off only after you say yes at the terminal.

On some hosts the web server keeps every address that holds `/jellyfin/` or `/emby/` for the media server itself, wherever in the address it stands. Seerr's own settings page for Jellyfin and Emby would then get `502 Bad Gateway` for its libraries, its scan and its users. So the proxy gives the browser those addresses of Seerr's API with a `~` behind the name (`/api/v1/settings/jellyfin~/library`) and turns them back before they reach Seerr. Your browser keeps Seerr's pages for a day: after an update of the script that changes the proxy, reload Seerr once with Ctrl+Shift+R.

> [!WARNING]
> Ombi has to stay off. Turning it back on in the Swizzin panel takes back the address Seerr is using, and Seerr stops answering there. Turn Ombi off again (`sudo box stop ombi`, `sudo box disable ombi`), then run **Configure Subpath Proxy**.

## Subnet Everywhere

The option is always on the menu, and means something else with the proxy than without it. Each has its own tick.

### Without the proxy

**OFF** is the default: Seerr listens on all interfaces, and anyone can open `http://<hostname>:<port>`.

**ON** keeps Seerr on your subnet IP. The web does not reach it there. From your own computer you open it through an SSH tunnel: run `ssh -L <port>:<ip>:<port> <user>@<hostname>`, leave it running and open `http://localhost:<port>`. The script prints the command with your values when it is done. When no subnet IP is found, Seerr stays on `127.0.0.1` and the script says that the option could not be applied.

The menu opens with the option as your install has it, so an update does not open a Seerr that was on your subnet IP alone. To open one, turn the option **OFF** and run **Reinstall / Update**.

> [!CAUTION]
> Open to the web means plain HTTP: a password typed at `http://<hostname>:<port>` crosses the network unencrypted. And whoever signs in to a new Seerr first becomes its administrator. The script makes that sign-in itself when it can (see [Media Server](#media-server)). When it cannot, it says so in red: sign in at once. The subpath proxy gives you HTTPS instead.

### Behind the proxy

**OFF** is the default and right for most hosts: Seerr and the proxy listen on `127.0.0.1` alone.

**ON** is for a host whose route for Ombi leads to your subnet IP:

- Seerr listens on your subnet IP, and the proxy connects to it there.
- The proxy listens on your subnet IP as well. It always keeps listening on `127.0.0.1` too, so turning this on does not break a host whose route leads there.
- Behind the proxy Seerr never listens on all interfaces. When no subnet IP is found, both stay on `127.0.0.1` and the script says that the option could not be applied.
- If the proxy cannot listen on the subnet IP, it says so in `~/.logs/seerr-proxy.log` and goes on serving on `127.0.0.1`.

The option takes effect when you run **Install Seerr**, **Reinstall / Update** or **Configure Subpath Proxy** (the last without a rebuild). It is saved in `install.conf`.

> [!CAUTION]
> With the option on behind the proxy, Seerr and the proxy can also be reached directly on your subnet IP over plain HTTP, at `http://<ip>:<port>` and `http://<ip>:<proxy port>/<user>/ombi`, without going through the host's web server. Seerr trusts forwarding headers behind the proxy, so someone who reaches it directly can claim any client address. Leave the option off unless your host needs it.

## Media Server

Seerr makes the first account that signs in to it its administrator. A new Seerr that nobody has signed in to can be taken by anyone who reaches it first, so the script makes that first sign-in itself, right after Seerr starts. It then stores the media server in Seerr, turns on every movie and TV library, starts the first scan and completes Seerr's setup.

The script finds the media servers the host runs for you. One that is found is chosen by itself, Plex before Jellyfin before Emby. `m` opens a screen to change that:

| Server | How the script signs in |
| :--- | :--- |
| **Plex** | With the account your Plex server is claimed by, read from `~/.plex/config/Preferences.xml`. Nothing is asked. |
| **Jellyfin**, **Emby** | With the name and password of one of the server's administrators, which you type on the screen. |

On the screen, the arrow keys and Tab move, Space chooses a server or switches the chosen one off, Enter keeps what is shown and Esc cancels. In the name and the password every character you type is taken as typed, so no letter is a command there: Backspace removes one character, Ctrl-U all of them, and Ctrl-R shows or hides the password. Tab, Esc and other control keys cannot be part of a name or a password.

- The name and the password are used once, to sign in. They are kept in memory until the script ends and are never written to a file or a log. On the screen the password is shown as dots unless you press Ctrl-R, and nothing of the screen stays in your terminal. The password is typed again in a later run, if a sign-in is still to be made.
- The sign-in is sent only to your own Seerr: the script first checks that the program answering on Seerr's port is the `seerr` service of your account.
- A server that is installed but neither enabled nor running cannot be chosen. Start it in the panel and open the screen again. The sign-in itself is made only while the chosen server is running.
- Once Seerr is set up, nothing on the screen is used, and the row on the menu says that Seerr is set up.
- For Jellyfin and Emby the script also gives Seerr the address at which a browser reaches the server, `https://<host>/<user>/jellyfin` or `https://<host>/<user>/emby` (**External URL** in Seerr's settings). Seerr's links to a film or a show then open there, and not at the address inside the host that Seerr itself asks the server at. It is written at the sign-in, and by every later action that brings `settings.json` up to date, such as **Reinstall / Update** and **Auto-Configure Apps Now**. It is written only where Seerr holds no such address, and only when that address answers as the same server: an address you typed yourself is kept. Plex needs none, as its links open at Plex's own site.

> [!WARNING]
> Without a sign-in, Seerr is not set up by the script: when no media server is found or chosen, Plex's account is not found, or no password is typed. Install still works. Open Seerr as soon as it runs and complete its setup yourself, since whoever signs in first becomes its administrator. Your apps are not linked until then, and **Auto-Configure Apps** stays off the menu until Seerr is set up.

When the sign-in fails, the install is kept, the script says why, and the apps are not linked. A password the server did not accept is forgotten at once and is not sent again: the row on the menu says that it was refused, and **Auto-Configure Apps** stays off the menu until you have typed it again. After any other failure, such as a server that did not answer, the password is kept. Correct it on the screen and run **Auto-Configure Apps Now** or **Reinstall / Update**, or set Seerr up in your browser.

### An install made by the original script

Where Seerr's data from the original script is found (see [Installs Made by the Original Script](#installs-made-by-the-original-script)), the screen has one more row, **Use the existing setup**, which is ticked:

- **Ticked:** the data is carried over and Seerr goes on with it. When its setup was never finished, the chosen server signs in after that.
- **Not ticked:** the data is set aside as `~/seerr/config.unused-<time>`, with a copy in the backup, and Seerr starts anew with the chosen server. The folder goes when the next Reinstall / Update replaces the app folder. The backup stays: later backups never push it out, and **Restore Backup** brings the setup back. Only **Install Seerr** and **Reinstall / Update** do this. **Configure Subpath Proxy** and **Auto-Configure Apps Now** are off the menu until the row is ticked again, or Install or Reinstall / Update has run.

## Auto-Configure Apps

Links Radarr, Sonarr and Tautulli into `~/.config/seerr/settings.json`.

- The apps are linked only to a Seerr that says it is set up. A new install starts without their API keys, so that nobody who takes over a Seerr without an administrator finds them there, and they are added after the first sign-in. See [Media Server](#media-server).
- A Seerr that somebody else set up while the script ran is not linked. The script says so and asks you to check who its administrator is.
- A Seerr that is not set up and already holds links, as an earlier install that nobody signed in to can, has them taken out by **Install Seerr**, **Reinstall / Update** and **Auto-Configure Apps Now**. The script names the apps, and the settings as they were are in the backup, which is kept and is listed under **Restore Backup** with "+ the links to the apps". The apps are linked again once Seerr is set up, as the script links them: a quality profile or folder you had chosen in Seerr is in the backup alone.
- Existing links that work are left as they are, and every change is listed.
- A link works when the app answers at its address with its API key. A redirect is not followed, as the key would be sent on to wherever it leads: a link that answered only through one, such as a Radarr stored without its URL base, is repaired to the address the app's own config names.
- An app that answers on every address (a bind address of `*` or `0.0.0.0`) is linked at your subnet IP when one is found, and at `127.0.0.1` when none is. An app that names an address of its own keeps it.
- When the apps are linked to a Seerr that the script has just set up, it is also set to sign-in through your media server alone, with local sign-in turned off. A Seerr that you set up keeps its sign-in options.
- Behind the subpath proxy, Seerr's proxy settings (`trustProxy` and the application URL) are set as well.

## Install and Update

**Install Seerr** and **Reinstall / Update** install or update to the latest Seerr release, with the Node version that release supports.

- Your settings and database are backed up first and put back if the new version does not start.
- Your saved choices (`~/.config/seerr/install.conf`) are kept, and so is the port, unless something else has taken it: a free one is then picked and shown.
- An install made by the original script is carried over to `~/.config/seerr`. See [Installs Made by the Original Script](#installs-made-by-the-original-script).
- Once Seerr answers, a Seerr that is not set up is signed in to and set up, and only then are your apps linked. See [Media Server](#media-server).
- The service units are written anew. They give Seerr and the proxy a umask of `0077`, so that what they write, `settings.json` with your API keys among it, stays readable by you alone. A Seerr that stops with an error is started again after five seconds, and a proxy after one, not at once. One that fails at every start is given up on after five starts, within a minute for Seerr and half a minute for the proxy, so that it does not fill its log for ever: **Status / Help** then shows it as failed, with what to run. A proxy whose port another program holds, as when Ombi was turned on again, does not fail: it stays up and takes the port as soon as it is free.
- Behind the subpath proxy, the proxy keeps running while Seerr is stopped and built, so its port is not left free for another account of the host to listen on. Until Seerr is back, a browser gets a short page that says Seerr is being installed or updated (HTTP 503). The proxy is started again, which takes a moment, only when its own files change. A first install starts it as soon as Ombi has made way, before the build, and takes it away again if the install fails. Only an install that is killed outright, as by a reboot, cannot: its proxy then stays on Ombi's port, with that page, until the next action that changes the install takes it away first. Where the build had begun when the install was killed, **Status / Help** names that proxy until then, with the command that stops it.

> [!NOTE]
> An existing install is never wiped. Install and Reinstall / Update find the Seerr that is already there and keep its settings and database. The one exception is your own choice: **Use the existing setup** not ticked on the Media Server screen sets the data aside, and keeps it.

## Status / Help

Checks every part of the install and lists each with a mark: the app, the data folder, the settings, the database, the service, Node.js, and behind the subpath proxy the Ombi route, the proxy and the public address. A problem comes with why it matters and how to fix it.

Whether Seerr is set up is asked only of your own `seerr` service. Where the program on Seerr's port is not known to be that service, or Seerr is not running, the row says "could not tell" and nothing is asked of it.

While Seerr or the proxy is down, as during a build, another account of the host can listen on its port. Status / Help names that as a problem: a port of Seerr's that another account holds is left by **Reinstall / Update**, which moves Seerr to a free one, and the proxy's port has to be free again before **Configure Subpath Proxy** can start the proxy on it. A program counts as another account's only where the host's list of sockets names another account for it, and as holding the port only where a connection meant for Seerr or the proxy would reach it: one that listens on the same port at another address is named beside the row as a note, and is no problem. The proxy itself checks every connection it makes to Seerr's port before it sends anything on it. It reads the host's list of sockets (`/proc/net/tcp` and `/proc/net/tcp6`) for the program that listens there and for the one that took the connection, and closes a connection that a program of another account took, or that no listed program took, without sending a request or your session cookie on it; your browser then gets a short page that names the program of another account, or says that Seerr does not answer. A list that cannot be read never lets a request through: where the proxy read the list as it started and cannot read it later, for whatever reason, it sends nothing to Seerr until it can read the list again, your browser gets a short page that says so, and `~/.logs/seerr-proxy.log` says why. Only on a host that gives the proxy no such list at all when it starts (the list is not there, or the account may not read it) can it not check: there it forwards as before, and says so once in that log.

Behind the subpath proxy, the page first states what is configured, then the checks:

```text
  SUBPATH PROXY
  Mode                    Subnet Everywhere
  Seerr listens on        10.0.0.5:12345
  Proxy listens on        10.0.0.5:5054
  Proxy serves            /<user>/ombi

  ✔  Ombi route           port 5054
  ✔  Ombi                 not enabled and not running
  ✔  Proxy service        enabled and running
  ✔  Proxy settings       match the configuration above
  ✔  Proxy port           port 5054 is held by this script's proxy
  ✔  Trust proxy          on
  ✔  Proxy answers        http://10.0.0.5:5054/<user>/ombi/api/v1/status
  ✔  Public address       https://<host>/<user>/ombi/api/v1/status

  FALLBACK
  ✔  Proxy on 127.0.0.1   http://127.0.0.1:5054/<user>/ombi/api/v1/status
```

Without **Subnet Everywhere** the mode is **Loopback**, every address is `127.0.0.1`, and there is no **FALLBACK** group.

> [!TIP]
> If your browser still shows a proxy error after everything passes, clear its cache and cookies for the site or try a private window. Browsers keep pages from Ombi and from the moments Seerr was still starting.

## Backups and Restore

A backup comes first. Before they change anything, these actions copy your data to `~/.config/seerr-backups/`:

| Action | What is backed up |
| :--- | :--- |
| Install Seerr on an existing install, Reinstall / Update, Restore Backup | Settings and database |
| Configure Subpath Proxy, Auto-Configure Apps | Settings. The database too when they carry over an install made by the original script, or find old data in `~/seerr/config` that Seerr was not using |
| Uninstall Seerr | Settings and database, unless **Backups** is ticked |

- A first install takes no backup: there is nothing to back up yet.
- Auto-Configure Apps takes no backup when it has nothing to change.
- If the change leaves Seerr worse than it was, it is undone from that backup.
- A change that was cut off half way, as when the run was killed, is dealt with first by the next action you run: as a rule it is undone from that backup. Files that Seerr saved in between are first copied to a `replaced-<time>` folder beside the backups, and the folder is named. Where the change is more than an hour old and Seerr runs and answers all the same, you are asked first; answer no and nothing is restored.
- Older backups are cleared away over time; the newest three are always kept, and so are the backup of a setup that was set aside, the backup from before the links to your apps were taken out, and the backup of the last uninstall that removed Seerr.

**Restore Backup** puts back the settings and database from a backup you pick. Your current data is backed up first. It is refused while Seerr still keeps its data in `~/seerr/config`: run **Reinstall / Update** first, which carries the data over, and then restore.

Before it restores settings, the script reads whether anybody has signed in to the Seerr they go to. A backup that holds its database is restored with it, so the backup's own database is read. A backup that holds settings and no database is restored over the database you have now, so that one is read.

- **Somebody has:** the backup is restored whole. This is also how a broken settings file is repaired.
- **Nobody has** (the database has no user, or you have none yet): the settings are restored as those of a Seerr that is not set up. Otherwise whoever signed in first would become its administrator and hold what the settings hold. The script says what it took out:
  - the media server and the links to your apps;
  - the passwords, tokens and webhook addresses of the notification agents, which are switched off: type them in again in Seerr's settings once it is set up;
  - the name and the password of a proxy in Seerr's network settings, which is switched off as well and keeps its address: type them in again there too. The first sign-in is made without that proxy, so it fails where Seerr reaches the media server only through it, and the script then names the proxy as the likely cause;
  - Seerr's own API key, Web Push keys and session secret, which are made anew: whatever used the old API key needs the new one, from Seerr's settings. An API key that `~/seerr/env.conf` sets (`API_KEY`) is the exception: Seerr takes that one each time it starts, so it stays, and the script says so.

  The script then signs in and links the apps as after an install. See [Media Server](#media-server).
- **It cannot tell** (`sqlite3` is not installed, the database cannot be read, or Seerr keeps its users in PostgreSQL): the restore is refused, nothing is changed, and the script says why.

> [!NOTE]
> Backups hold your API keys, so the folder is readable by you alone.

## Uninstall

**Uninstall Seerr** removes Seerr and keeps a backup of its settings and database. That backup is not cleared away by the backups of later changes: it stays until a later uninstall that removes Seerr takes one in its place. An uninstall that ends with nothing removed, as when you answer no to a question it asks, leaves its backup to be cleared away like any other. Only if no backup can be made does it ask whether to uninstall anyway, and a yes then removes Seerr without one. An older app folder that still holds data is kept too, and its new name is shown.

It opens with options for what else goes, all **OFF** until you press their key:

| Key | Option | What it removes as well |
| :--- | :--- | :--- |
| `b` | **Backups** | Takes no backup and removes every backup in `~/.config/seerr-backups/`. An uninstall that is refused because Seerr keeps its data in a folder of its own inside one that is removed goes ahead with this option, with no copy kept. |
| `l` | **Leftover files** | What earlier runs left beside the app: older app folders (`~/seerr.previous`, also when it still holds data, and `~/seerr.previous.kept-<time>`), failed builds (`~/seerr.failed-<time>`) and the installer's logs (`~/.logs/seerr.log`, `~/.logs/seerr.log.1`). |
| `m` | **Ombi** | Ombi itself (`sudo box remove ombi`, `~/Apps/Ombi`, `~/.config/ombi`). Offered while `o` is **ON**, when Seerr is installed behind the subpath proxy, or when `~/.install/.ombi.lock` is there. |

`a` turns all of them on or off, Enter goes on and `q` cancels. A box then lists exactly what this uninstall removes, every backup and folder by name, and what it keeps. Nothing is removed before you answer it with `y`.

> [!WARNING]
> Behind the subpath proxy, an uninstall that keeps Ombi leaves the host's route for it in place: the web server still sends `/<user>/ombi` to the proxy's port, where nothing of yours listens any more, and where another account of the host could. The uninstall says so at its end, and that Ombi is still disabled: the script does not turn it on again. Turn Ombi on again (`sudo box enable ombi`, `sudo box start ombi`), or run **Uninstall Seerr** again with **Ombi** ticked. The same is said after a **Reinstall / Update** that takes Seerr from behind the proxy to standalone.

> [!CAUTION]
> With **Backups** and **Leftover files** on, nothing of Seerr's settings, database or app folders is kept.

## Installs Made by the Original Script

[`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from brettpetch/hosted-scripts keeps the settings and database in `~/seerr/config`.

- The first Install, Reinstall / Update, subpath proxy setup or app auto-configuration carries them over to `~/.config/seerr`.
- The old folder is renamed to `~/seerr/config.adopted-<time>` and stays until the next Reinstall / Update replaces the app folder. A copy is in the backup.
- Data found there that Seerr was not using is not carried over: it is renamed to `~/seerr/config.unused-<time>`, and is in the backup too. The same is done with data you chose not to use, with **Use the existing setup** not ticked on the [Media Server](#media-server) screen.
- Without the subpath proxy, an install carried over keeps listening on every interface, as it did before.
- Auto-Configure Apps does not choose how Seerr is reached. When such an install is recorded as behind the subpath proxy, it changes nothing and names the two actions that carry the data over your way: Configure Subpath Proxy and Reinstall / Update.

## Known Limits

> [!NOTE]
> **Sign-in over plain HTTP.** Signing in at `http://<hostname>:<port>` can fail when your browser still has a `connect.sid` cookie that was set over HTTPS for the whole hostname, by an older version of the subpath proxy or by another app on the host. Firefox and Zen then say in their console: `Cookie "connect.sid" has been rejected because there is an existing "secure" cookie`. Seerr cannot remove that cookie, so delete it in the browser:
>
> 1. Open `https://<hostname>` and press F12.
> 2. Under **Storage** (**Application** in Chrome), then **Cookies**, delete every `connect.sid`.
> 3. Sign in again at `http://<hostname>:<port>`.
>
> A private window shows whether the cookie is the cause. Opening Seerr by its IP address avoids it too.

> [!NOTE]
> **A full disk quota.** Uninstall writes a small lock file before it removes anything, so it is refused while your account's disk quota is full.

## Paths & Commands

| What | Where |
| :--- | :--- |
| App | `~/seerr/` |
| Settings and database | `~/.config/seerr/` |
| Backups | `~/.config/seerr-backups/` |
| Logs | `~/.logs/seerr*.log` |

```bash
systemctl --user status seerr seerr-proxy
systemctl --user restart seerr seerr-proxy
tail -f ~/.logs/seerr-runtime.log
```

## Credits & Disclaimer

- Based on [`seerr.sh`](https://github.com/brettpetch/hosted-scripts/blob/master/seerr.sh) from [**brettpetch/hosted-scripts**](https://github.com/brettpetch/hosted-scripts) (with acknowledgements to `flyingsausages` & the Swizzin team).
- Reworked and modernized with **Google Antigravity** (**Gemini Carbon**) and **Claude Code** **(Fable 5.2)**
- Unofficial community script — unsupported by Seerr or Swizzin maintainers. Use at your own risk.
