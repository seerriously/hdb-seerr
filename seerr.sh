#!/bin/bash
# thx flyingsausages and swizzin team
# based on the overseerr install script
set -uo pipefail

# As root everything would be made for root, and in the user's home folder as root's files where sudo
# keeps HOME. Asked before anything is made.
if [[ "$(id -u)" == "0" ]]; then
	printf '%s\n' "seerr.sh must not be run as root or with sudo: it installs Seerr for the user who runs it. Run it as that user: ./seerr.sh" >&2
	exit 1
fi

readonly SEERR_DIR="$HOME/seerr"
readonly SEERR_PREVIOUS_DIR="$HOME/seerr.previous"
readonly CONFIG_DIR="$HOME/.config/seerr"
readonly SYSTEMD_DIR="$HOME/.config/systemd/user"
readonly LOG_DIR="$HOME/.logs"
readonly INSTALL_DIR="$HOME/.install"
readonly LEDGER_FILE="$CONFIG_DIR/install.conf"
readonly SEERR_NVM_REPO="nvm-sh/nvm"
# Seconds that nvm's installer is given to install or update nvm
NVM_INSTALL_LIMIT=300
readonly SEERR_BUILD_CPUS="6"
readonly SEERR_REPO="seerr-team/seerr"
# Where the base script's installs keep their data: inside the app folder
readonly LEGACY_CONFIG_DIR="$SEERR_DIR/config"
readonly BACKUP_ROOT="$HOME/.config/seerr-backups"
readonly LOCK_FILE="$BACKUP_ROOT/.lock"
readonly MARKER_FILE="$BACKUP_ROOT/.in-progress"
# An unfinished change older than this many minutes is not undone unasked while Seerr works
readonly RECOVER_ASK_MINUTES=60
# Every temporary file this script makes in a data folder begins with this: a name that no user and
# no Seerr gives a file. A clean-up removes files with this name and no others.
readonly WORK_PREFIX=".seerr-work."
# A build writes this file into the app folder it makes and removes it when it has finished, so an
# unfinished build says so itself
readonly BUILD_FLAG="$SEERR_DIR/.seerr-build-unfinished"
# jq: write a path the way a setting is named to the user: network.trustProxy, radarr[1],
# radarr[1].tags[0]. Everything that names a changed setting uses it.
# shellcheck disable=SC2016 # jq's variables, not the shell's
readonly JQ_PATH_NAME='def path_name: reduce .[] as $s ("";
    if ($s | type) == "number" then . + "[\($s)]" elif . == "" then $s else . + "." + $s end);'
# jq: the secrets that Seerr's settings hold besides the links to the apps and the media server, as
# Seerr v3.5.2 names them (server/lib/settings/index.ts: the interfaces NotificationAgent*, and the
# settings of a new install in the constructor of Settings). For each notification agent: "blank"
# are the fields with a password, a token or an address to send to that a new install holds as "",
# "gone" those a new install does not hold, and "also" what means nothing once they are gone.
# agent_fate says what becomes of one agent, which is its input: "clear" when it holds one of those
# fields, "drop" when it is no agent of that version or not in the shape Seerr writes, as anything
# can be in it then, and "keep" otherwise. without_secrets gives the settings without them: an agent
# to clear is switched off as well, as a new install has it, and keeps what is no secret; one to
# drop is removed, and Seerr writes its own for a new install in its place as it starts, as for
# every setting that is missing (load()). Seerr's own API key becomes the one made of JQ_KEY, as
# Seerr makes one (generateApiKey). The Web Push keys and the secret that signs the sessions become
# "", as in a new install: Seerr makes each of them anew when it starts without one (load()).
# secrets_named prints the agents that are cleared or dropped, by the names Seerr shows them under.
# proxy_fate says the same of the proxy among the network settings (the interface ProxySettings),
# which signs in with a name and a password: "clear" when it holds either, "drop" when it is not in
# the shape Seerr writes, and "keep" otherwise. One to clear loses both and is switched off, as a new
# install has it, and keeps its address and the rest.
# shellcheck disable=SC2016 # jq's variables, not the shell's
readonly JQ_SECRETS='
    def held: . != null and . != "" and . != false and . != [] and . != {};
    def agent_secrets: {
        discord: {name: "Discord", blank: ["webhookUrl"]},
        email: {name: "Email", gone: ["authPass", "pgpPrivateKey", "pgpPassword"]},
        gotify: {name: "Gotify", blank: ["url", "token"]},
        ntfy: {name: "ntfy", blank: ["url", "topic"], gone: ["username", "password", "token"],
            also: ["authMethodUsernamePassword", "authMethodToken"]},
        pushbullet: {name: "Pushbullet", blank: ["accessToken"]},
        pushover: {name: "Pushover", blank: ["accessToken", "userToken"]},
        slack: {name: "Slack", blank: ["webhookUrl"]},
        telegram: {name: "Telegram", blank: ["botAPI"]},
        webhook: {name: "Webhook", blank: ["webhookUrl"], gone: ["authHeader", "customHeaders"]},
        webpush: {name: "Web Push"}
    };
    def agent_fate($key):
        agent_secrets[$key] as $known |
        if $known == null or type != "object" or (.options != null and (.options | type) != "object") then
            (if held then "drop" else "keep" end)
        elif any((($known.blank // []) + ($known.gone // []))[] as $field | (.options // {})[$field]; held) then "clear"
        else "keep" end;
    def agent_fates:
        if (.notifications | type) != "object" then (if (.notifications | held) then {"": "drop"} else {} end)
        elif (.notifications.agents | type) != "object" then (if (.notifications.agents | held) then {"": "drop"} else {} end)
        else .notifications.agents | with_entries(.key as $key | .value |= agent_fate($key)) end;
    def secrets_named:
        agent_fates as $fates |
        [agent_secrets | to_entries[] | select(($fates[.key] // "keep") != "keep") | .value.name]
        + (if any($fates | to_entries[]; .value == "drop" and agent_secrets[.key] == null)
            then ["others that this script does not know"] else [] end)
        | join(", ");
    def proxy_fate:
        if (.network | type) != "object" then "keep"
        elif (.network.proxy | type) != "object" then (if (.network.proxy | held) then "drop" else "keep" end)
        elif (.network.proxy | (.user | held) or (.password | held)) then "clear"
        else "keep" end;
    def without_secrets:
        (if (.notifications | type) != "object" then (if (.notifications | held) then del(.notifications) else . end)
        elif (.notifications.agents | type) != "object" then
            (if (.notifications.agents | held) then del(.notifications.agents) else . end)
        else .notifications.agents |= with_entries(
            .key as $key | agent_secrets[$key] as $known | (.value | agent_fate($key)) as $fate |
            if $fate == "drop" then empty
            elif $fate == "clear" then
                .value.enabled = false |
                .value.options |= (reduce ($known.blank // [])[] as $field (.; .[$field] = "")
                    | reduce (($known.gone // []) + ($known.also // []))[] as $field (.; del(.[$field])))
            else . end)
        end)
        | (proxy_fate as $fate |
            if $fate == "clear" then .network.proxy |= (.user = "" | .password = "" | .enabled = false)
            elif $fate == "drop" then del(.network.proxy)
            else . end)
        | .main.apiKey = (env.JQ_KEY | @base64)
        | (if (.vapidPrivate | held) or (.vapidPublic | held) then .vapidPrivate = "" | .vapidPublic = "" else . end)
        | (if (.sessionSecret | held) then .sessionSecret = "" else . end);'
# The tests point this at a folder of their own
SEERR_PROC_ROOT="${SEERR_PROC_ROOT:-/proc}"
# The host's Nginx serves the Ombi route at /<username>/ombi, so that is where Seerr is proxied
OMBI_BASE_PATH="/$(whoami)/ombi"
readonly OMBI_BASE_PATH

export log="$LOG_DIR/seerr.log"
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0

# 256-color modern ANSI palette
readonly C_RESET=$'\033[0m'
readonly C_BOLD=$'\033[1m'
readonly C_ACCENT=$'\033[1;38;5;141m' # Soft violet/indigo
readonly C_CYAN=$'\033[1;38;5;81m'    # Electric sky cyan
readonly C_BLUE=$'\033[1;38;5;75m'    # Clear blue
readonly C_GREEN=$'\033[1;38;5;48m'   # Emerald green
readonly C_AMBER=$'\033[1;38;5;214m'  # Warm amber
readonly C_RED=$'\033[1;38;5;203m'    # Coral red
readonly C_TEXT=$'\033[38;5;252m'     # Off-white (Zinc-200)
readonly C_MUTED=$'\033[38;5;244m'    # Slate muted (Zinc-400)
readonly C_BORDER=$'\033[38;5;239m'   # Subtle card border (Zinc-700)
readonly C_ROW_BG=$'\033[48;5;236m'   # Active row highlight
readonly C_BADGE_ON=$'\033[1;48;5;22;38;5;48m'
readonly C_BADGE_OFF=$'\033[48;5;52;38;5;174m' # A faded red
readonly C_KEY=$'\033[1;48;5;237;38;5;253m'
readonly C_URL=$'\033[4;38;5;81m' # Every address: cyan, underlined
readonly C_PATH=$'\033[38;5;147m' # Every file and folder: soft blue-violet

# Pure-ASCII-encoded UTF-8 glyphs (keeps source ASCII-clean while rendering modern TUI)
readonly G_TL=$'\xe2\x95\xad'      # ╭
readonly G_BL=$'\xe2\x95\xb0'      # ╰
readonly G_HZ=$'\xe2\x94\x80'      # ─
readonly G_VT=$'\xe2\x94\x82'      # │
readonly G_DIAMOND=$'\xe2\x97\x86' # ◆
readonly G_DOT=$'\xe2\x97\x8f'     # ●
readonly G_RING=$'\xe2\x97\x8b'    # ○
readonly G_CHECK=$'\xe2\x9c\x94'   # ✔
readonly G_CROSS=$'\xe2\x9c\x96'   # ✖
readonly G_WARN=$'\xe2\x9a\xa0'    # ⚠  (WARNING)
readonly G_INFO=$'\xe2\x84\xb9'    # ℹ  (the mark of an INFO box)
readonly G_TIP=$'\xe2\x98\xbc'     # ☼  (TIP)
readonly G_NOTICE=$'\xe2\x80\xbc'  # ‼  (NOTICE)
readonly G_DANGER=$'\xe2\x9c\x98'  # ✘  (DANGER)
readonly G_PTR=$'\xe2\x9d\xaf'     # ❯
readonly G_BULLET=$'\xe2\x80\xa2'  # •
readonly G_UD=$'\xe2\x86\x95'      # ↕

TMP_TARBALL=""
SUBNET_IP=""
# The menu's option "Subnet Everywhere", 0 by default. Behind the proxy 1 puts Seerr, and the proxy, on
# this user's subnet address as well, and 0 has both on 127.0.0.1. Without the proxy 1 has Seerr on the
# subnet address alone, and 0 on every interface, where it is open to the web. Set by the menu,
# applied by the actions that write env.conf and the proxy's unit.
USE_SUBNET_ALL=0
LATEST_RELEASE_TAG=""
LOG_STARTED=0
# The folder of the backup taken last
BACKUP_DIR=""

# The menu, the options of an uninstall, Status / Help and every action are shown on the terminal's
# alternate screen, as a pager shows a file. Erasing the terminal's own screen for them would push
# what it shows into the scrollback, as a block of blank rows when little was on it. There
# nothing is pushed anywhere, nothing of them is left behind, and the terminal's own screen is back
# as it was when the alternate one is left: the row above the cursor there is what it was, so
# GAP_OPEN is kept. A terminal without an alternate screen ignores the switch and is erased as
# before, also on the way out, so that what follows starts at its top.

# How many screens deep the alternate screen is shown: 0 when it is not. The menu that Status / Help
# comes back to is a screen inside a screen, and only the outermost one switches.
ALT_SCREEN=0
# What GAP_OPEN was when the alternate screen was entered
SCREEN_GAP=0
# The process that switched to the alternate screen. Only it switches back: the process of an action
# is shown on the screen of the run, and ends before the run does.
SCREEN_PID=""

# The count is raised before the switch and set to 0 after the switch back: a run that is
# interrupted between the two then switches back once too often, never once too rarely, which would
# leave the user on the alternate screen.
_screen_enter() {
	if ((ALT_SCREEN == 0)); then
		SCREEN_GAP="${GAP_OPEN:-0}"
		ALT_SCREEN=1
		SCREEN_PID="$BASHPID"
		printf '\033[?1049h'
	else
		ALT_SCREEN=$((ALT_SCREEN + 1))
	fi
	printf '\033[2J\033[H'
	tput civis 2> /dev/null || true
}

# Leave a screen. The outermost one goes back to the terminal's own screen, with the cursor shown
# and lines wrapping as they do there. Nothing when the alternate screen is not shown: a second
# switch back would erase the terminal's own screen, and move the cursor to where the first switch
# had found it.  $1 = all to leave however many screens deep, as a run that ends does (optional)
_screen_leave() {
	((ALT_SCREEN > 0)) || return 0
	if ((ALT_SCREEN > 1)) && [[ ${1:-} != "all" ]]; then
		ALT_SCREEN=$((ALT_SCREEN - 1))
		return 0
	fi
	[[ $SCREEN_PID == "$BASHPID" ]] || return 0
	printf '\033[?7h\033[2J\033[H\033[?1049l'
	ALT_SCREEN=0
	tput cnorm 2> /dev/null || true
	GAP_OPEN="$SCREEN_GAP"
}

# --- What an action says, kept for a run that ends badly ----------------------
# An action is shown on the alternate screen, where nothing of it stays. What one that fails or is
# interrupted has said must not go with that screen, so at a terminal all an action prints goes
# through a pipe that also writes it to a file, the record. A run that ends with a record prints it
# on the terminal's own screen, where it stays. The record of an action that ended well is removed.

# True when what the run prints is shown on a terminal
_screen_is_terminal() {
	[[ -t 1 ]]
}

# The terminal itself, as a file descriptor, while actions are recorded: "" elsewhere
SCREEN_FD=""
# The record of the action that runs, "" without one, and the process that keeps it
SCREEN_RECORD=""
SCREEN_RECORD_PID=""
# The pipe to the record, as a file descriptor of the process that keeps the record, and the
# process that reads it and writes the record
SCREEN_PIPE=""
SCREEN_TEE_PID=""
# 1 in the process of an action that is recorded
SCREEN_RECORDED=0

# True when a file descriptor of this process is the pipe to the record. The process of an action
# keeps no file descriptor of its own to compare with: every program it starts would inherit that
# one, and one that lives on would hold the pipe open with it. It compares with the one of the
# process that keeps the record.  $1 = file descriptor
_screen_recorded() {
	[[ $SCREEN_RECORDED -eq 1 && /dev/fd/$1 -ef /proc/$SCREEN_RECORD_PID/fd/$SCREEN_PIPE ]]
}

# Let go of the pipe to the record and wait until all that was printed is in the record: what writes
# it ends when the last process that could print has ended. Two seconds at most, as a program that
# an action started and that lives on with the pipe open must not hold the run up.
_screen_record_end() {
	[[ -n $SCREEN_PIPE && $SCREEN_RECORD_PID == "$BASHPID" ]] || return 0
	exec {SCREEN_PIPE}>&-
	SCREEN_PIPE=""
	[[ -z $SCREEN_TEE_PID ]] || timeout 2 tail --pid="$SCREEN_TEE_PID" -f /dev/null 2> /dev/null || true
}

# Start an empty screen for what an action says, with the cursor shown: its questions are answered
# there. Printed on the terminal itself, not into the record. Nothing is erased where the alternate
# screen is not shown.
_screen_fresh() {
	if ((ALT_SCREEN > 0)); then
		printf '\033[2J\033[H' 1>&"${SCREEN_FD:-1}"
		GAP_OPEN=0
	fi
	tput cnorm 2> /dev/null 1>&"${SCREEN_FD:-1}" || true
}

# Remove the record. Only the process that keeps it does.
_screen_record_drop() {
	[[ -n $SCREEN_RECORD && $SCREEN_RECORD_PID == "$BASHPID" ]] || return 0
	rm -f "$SCREEN_RECORD"
	SCREEN_RECORD=""
}

# Print the record where the run ends, and remove it. It starts with the blank row that stands above
# what the action said, which is left out under a row that is blank already.
# A record that ends in the middle of a row, as after Ctrl-C at a question, has that row ended: the
# prompt of the user's shell then starts on a row of its own.
_screen_record_print() {
	[[ -n $SCREEN_RECORD && $SCREEN_RECORD_PID == "$BASHPID" ]] || return 0
	if [[ -s $SCREEN_RECORD ]]; then
		if [[ $GAP_OPEN -eq 1 ]]; then
			tail -n +2 "$SCREEN_RECORD"
		else
			cat "$SCREEN_RECORD"
		fi
		[[ -z "$(tail -c 1 "$SCREEN_RECORD")" ]] || printf '\n'
		GAP_OPEN=0
	fi
	_screen_record_drop
}

# Run the host's box command. It can ask for a password and draw as it likes, so where what an
# action prints is recorded, box still has the terminal itself as its output: it runs as it does
# without a record, and nothing of it is in one. Output that the caller sent elsewhere stays there.
# The terminal's echo stays off while box runs, as it is for the rest of an action: box can run for
# minutes, and what a mouse wheel sends would be printed between its lines. sudo asks for a password
# without echo anyway; a question of box's own is answered unseen. What was typed before box started
# is no answer to it and is thrown away, in the foreground only: reading the terminal from the
# background would stop the run, as while a run that was stopped there undoes its change.
# $1... = what box is told
_host_box() {
	local out=1 err=2 rc=0
	! _screen_recorded 1 || out="$SCREEN_FD"
	! _screen_recorded 2 || err="$SCREEN_FD"
	! _tty_in_foreground || _discard_typed
	sudo box "$@" 1>&"$out" 2>&"$err" || rc=$?
	[[ $rc -eq 0 || $out == 1 || $err == 2 ]] || _host_box_said
	return "$rc"
}

# box ended with an error, and what it said of it is on the alternate screen alone: it is in no
# record, and the action may end the run with its next step, which takes that screen away. So the
# user is asked to read it first. Not where nothing may be asked, as while a run that was
# interrupted undoes its change.
_host_box_said() {
	[[ ${ROLLBACK_INTERACTIVE:-1} -eq 1 ]] && _can_ask || return 0
	printf '  %bbox ended with an error. What it said above is not kept: read it, then press Enter to go on%b\n' \
		"$C_MUTED" "$C_RESET" 1>&"$SCREEN_FD"
	_discard_typed
	_read_go_on || return 0
	printf '\033[1A\033[2K' 1>&"$SCREEN_FD"
}

# The terminal's modes as they were when the run started: "" when they could not be read, as
# without a terminal
TTY_MODES=""
_tty_save() {
	TTY_MODES="$(stty -g 2> /dev/null)" || TTY_MODES=""
}

# A key is read with the terminal's echo turned off. bash turns it on again when the run ends at
# such a read, but not when the process of an action ends there (Ctrl-C at the options of an
# uninstall): the user's prompt then shows nothing that is typed. So the modes are put back by
# every process of the run as it ends: last of all, and never from the background. stty stops a
# process there (Ctrl-Z, then a kill), which must have undone its change by then, and the terminal
# is the user's shell's while the run is in the background.
_tty_restore() {
	[[ -n $TTY_MODES ]] || return 0
	_tty_in_foreground || return 0
	(
		trap '' TTOU
		stty "$TTY_MODES"
	) 2> /dev/null || true
}

# True when this process is in the foreground of its terminal, or that cannot be told
_tty_in_foreground() {
	local pgid="" tpgid=""
	read -r pgid tpgid < <(ps -o pgid=,tpgid= -p "$BASHPID" 2> /dev/null) || return 0
	[[ -z $pgid || -z $tpgid || $pgid == "$tpgid" ]]
}

# While an action runs nothing reads the keyboard, and a terminal that echoes prints what is typed
# then between the action's lines: stray keys, and on the alternate screen the arrow keys a mouse
# wheel is sent as, by the hundred. So the run keeps the terminal's echo off from its start to its
# end, and only a question (_read_answer) has the terminal as it was: not the host's box command
# either (_host_box). A key is read without echo by bash itself, so the menu, the options and the
# pager are as they were. What was typed unseen waits until the next screen or question throws it
# away (_discard_typed). Ctrl-C does not depend on the echo and ends the run as before.

# 1 while this run keeps the terminal from showing what is typed
TTY_SILENT=0

# Turn the terminal's echo off. Not where its modes could not be read, as they could not be put
# back then, and never from the background, as they are not put back from there either.
_tty_silence() {
	[[ -n $TTY_MODES ]] || return 0
	_tty_in_foreground || return 0
	(
		trap '' TTOU
		stty -echo
	) 2> /dev/null || return 0
	TTY_SILENT=1
}

# Let the terminal show what is typed again, with its modes as they were when the run started.
# Nothing where the run does not keep the echo off.
_tty_show_typed() {
	[[ $TTY_SILENT -eq 1 ]] || return 0
	TTY_SILENT=0
	_tty_restore
}

# A run that was stopped (Ctrl-Z) and is brought back finds the terminal as the user's shell has it,
# which shows what is typed: the echo is turned off again, unless a question is being answered.
# shellcheck disable=SC2329 # Invoked indirectly via trap
_tty_resumed() {
	[[ $TTY_SILENT -ne 1 ]] || _tty_silence
}

# --- Keys ----------------------------------------------------------------------
# A terminal sends one byte for most keys and several for the rest: Esc, then [ or O, then up to the
# byte that ends the key. On the alternate screen it also turns a mouse wheel into arrow keys, by
# the hundred. So a key is always read whole, by _read_key, and a screen acts only on the keys it
# knows by name: no byte of a longer key is ever taken for a key of its own.

# True when the keys come from a terminal, and not from a script that feeds them
_keys_from_terminal() {
	[[ -t 0 ]]
}

# Throw away what was typed before a screen or a question asked for it: keys pressed while an action
# ran, or the arrow keys a mouse wheel left behind, must not answer what the user has not seen yet.
# Only at a terminal. It ends when nothing has come for a hundredth of a second.
_discard_typed() {
	local n=0
	_keys_from_terminal || return 0
	while ((n < 8192)) && IFS= read -rsn1 -t 0.01 _; do
		n=$((n + 1))
	done
	return 0
}

# How long the rest of a key that began with Esc is waited for, in seconds. Esc alone is known only
# by nothing following it, and over a slow connection the bytes of one key can arrive apart.
readonly KEY_WAIT=0.25

# The key read last, by its name: up, down, pgup, pgdn, home, end, enter, esc, the character of a
# key that sends one, or "" for any other key
KEY=""

# Read one key, whole, and set KEY. Status 1 when the input is closed (a dropped session).
_read_key() {
	local byte seq="" final="" other=0 n=0
	KEY=""
	IFS= read -rsn1 byte || return 1
	case "$byte" in
		"")
			KEY="enter"
			return 0
			;;
		$'\x1b') ;;
		*)
			KEY="$byte"
			return 0
			;;
	esac
	# What follows Esc. One more Esc is Alt held with the key, as PuTTY sends it: the key is what
	# follows that one.
	while :; do
		if ! IFS= read -rsn1 -t "$KEY_WAIT" byte || [[ -z $byte ]]; then
			KEY="esc"
			return 0
		fi
		[[ $byte == $'\x1b' ]] || break
		n=$((n + 1))
		((n < 8)) || return 0
	done
	case "$byte" in
		"[") ;;
		O)
			# A cursor key in the terminal's other mode, or F1 to F4: one more byte
			IFS= read -rsn1 -t "$KEY_WAIT" byte || return 0
			case "$byte" in
				A) KEY="up" ;;
				B) KEY="down" ;;
				H) KEY="home" ;;
				F) KEY="end" ;;
			esac
			return 0
			;;
		# Alt with a key
		*) return 0 ;;
	esac
	# Numbers and what separates them, then the byte that ends the key. A key with other bytes
	# before that one is none the script knows, and is read to its end all the same. So is one
	# longer than any terminal sends.
	n=0
	while ((n < 1024)); do
		IFS= read -rsn1 -t "$KEY_WAIT" byte || return 0
		n=$((n + 1))
		case "$byte" in
			[0-9] | ";" | ":" | "<" | "=" | ">" | "?") ((n > 64)) || seq+="$byte" ;;
			" " | "!" | '"' | "#" | "$" | "%" | "&" | "'" | "(" | ")" | "*" | "+" | "," | "-" | "." | "/") other=1 ;;
			*)
				final="$byte"
				break
				;;
		esac
	done
	[[ $other -eq 0 && $n -le 64 ]] || return 0
	case "$final" in
		A) KEY="up" ;;
		B) KEY="down" ;;
		H) KEY="home" ;;
		F) KEY="end" ;;
		"~")
			case "${seq%%;*}" in
				1 | 7) KEY="home" ;;
				4 | 8) KEY="end" ;;
				5) KEY="pgup" ;;
				6) KEY="pgdn" ;;
			esac
			;;
		M)
			# A mouse report of the older form: three more bytes follow it, which need not be
			# characters, so they are read as bytes
			[[ -n $seq ]] || LC_ALL=C IFS= read -rsn3 -t "$KEY_WAIT" byte || true
			;;
	esac
	return 0
}

# Ask for Enter under what an action printed. Once it came, the row that asked is taken away again:
# the cursor goes up into it, and the row is erased. The blank row above it is then the row above.
# Status 1, with the row left, when the input is closed (a dropped session).
_wait_for_key() {
	printf '  %bPress Enter to return to the menu%b\n' "$C_MUTED" "$C_RESET"
	GAP_OPEN=0
	_discard_typed
	_read_go_on || return 1
	printf '\033[1A\033[2K'
	GAP_OPEN=1
}

# Read keys until one that means "go on": Enter, q or Esc, as on every screen that is only read.
# No other key does, so that the arrow keys a mouse wheel sends take nothing away that has not
# been read. Status 1 when the input is closed.
_read_go_on() {
	while _read_key; do
		case "$KEY" in
			enter | q | Q | esc) return 0 ;;
		esac
	done
	return 1
}

# Runs on every exit. A change that is still in progress was not finished, so it is undone, without
# asking anything: the run may have been interrupted.
# shellcheck disable=SC2329 # Invoked indirectly via trap
_cleanup() {
	local rc=$? was_stopped running="" when="after Ombi was removed"
	# What is printed here can have lost its reader, as when the terminal is gone: printing then
	# fails, and must not end this before it has undone and let go
	trap '' PIPE
	# At a terminal an interrupt leaves "^C" in the row the cursor is in, which is then no blank row
	# any more: what is said next starts below it. Not while the run keeps the terminal's echo off.
	[[ $rc -ne 130 ]] || ! _style_rich 1 || [[ $TTY_SILENT -eq 1 ]] || GAP_OPEN=0
	# The terminal's own screen comes back, and with it the row above the cursor as it was, since
	# the "^C" went with the alternate screen. What an action that ended badly had said went with it
	# too, and is printed here.
	_screen_leave all
	_screen_record_end
	_screen_record_print
	# The file that tells the menu of a refused password goes with the process that made it
	[[ -z ${MEDIA_REFUSED_FILE:-} ]] || _media_refused_drop
	# On the terminal itself: in the process of an action it would end the record in the middle of a row
	tput cnorm 2> /dev/null 1>&"${SCREEN_FD:-1}" || true
	if [[ -n ${TMP_TARBALL:-} && -f $TMP_TARBALL ]]; then
		rm -f "$TMP_TARBALL"
	fi
	# The copy of a backup's database that this run was ended over while it counted its users
	[[ -z ${DB_COPY_DIR:-} ]] || _sqlite_copy_drop
	# nvm's installer, which this run was ended over while it waited for it
	[[ -z ${NVM_INSTALLER_PID:-} ]] || _nvm_installer_stop
	# Without its marker a change was concluded already, or had not started. The flag of a failure
	# inside $( ) says otherwise: the marker went with that subshell and the run has gone on since.
	if [[ ${TXN_ACTIVE:-0} -eq 1 && ${ROLLBACK_RUNNING:-0} -eq 0 && (-f $MARKER_FILE || -e $FAILED_FILE) ]]; then
		ROLLBACK_INTERACTIVE=0 _rollback "interrupted"
	fi
	# Stopped for a backup, and then nothing was changed
	was_stopped="${TXN_STOPPED:-0}"
	[[ ${TXN_STOPPED:-0} -ne 1 ]] || _txn_restart_stopped
	# An uninstall that was interrupted after the host had removed Ombi, before anything of Seerr,
	# or while the host was at it: the host can have finished all the same, so that Ombi is gone is
	# not said then. Seerr is said to run again only where it was stopped and now runs.
	if [[ ${UNINSTALL_OMBI_GONE:-0} -eq 1 || ${UNINSTALL_OMBI_STARTED:-0} -eq 1 ]]; then
		[[ ${UNINSTALL_OMBI_GONE:-0} -eq 1 ]] || when="while the host was removing Ombi, which may or may not be gone"
		[[ $was_stopped -ne 1 ]] || ! systemctl --user is-active --quiet seerr 2> /dev/null \
			|| running="Seerr is running again and "
		_warn "The uninstall was interrupted ${when}: ${running}nothing of Seerr was removed. Run Uninstall Seerr again to finish it."
	fi
	# A working copy of settings.json that this run was interrupted over holds API keys. Only under
	# the lock, and only while the lock still names this run: otherwise one that is there can belong
	# to another copy that is still running.
	[[ ${LOCK_HELD:-0} -ne 1 ]] || ! _lock_names_this_run || _txn_drop_work_files
	_lock_release
	# What was typed unseen while the run kept the echo off is not left for the user's shell, which
	# would take it for a command, and the arrow keys of a mouse wheel for a walk through its history.
	# Not from the background, where reading the terminal would stop this.
	[[ $TTY_SILENT -ne 1 ]] || ! _tty_in_foreground || _discard_typed
	_tty_restore
}
trap _cleanup EXIT
# Exit on Ctrl-C / SIGTERM (the EXIT trap then runs _cleanup) instead of carrying on with the next step
trap 'exit 130' INT
trap 'exit 143' TERM
trap _tty_resumed CONT

mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR" 2> /dev/null || true

# Start a fresh log for an action that writes one. The previous run's log is kept as seerr.log.1,
# so opening the menu again after a failed build does not throw the build output away.
_start_log() {
	if [[ -s $log ]]; then
		mv -f "$log" "$log.1" 2> /dev/null || true
	fi
	: > "$log"
	LOG_STARTED=1
}

# --- How messages are styled -------------------------------------------------
# Everything the script says goes through the helpers below, so that it looks the same everywhere:
# an address is always in C_URL and a file or folder always in C_PATH, a warning is always _warn and
# a notice always _note, each in its box, and a line too long for the terminal is folded with what
# follows set in under the text. The colouring of addresses and files and the folding are for a
# terminal only: what goes to a file or into a variable is left as it was written.

# "" = styled at a terminal only. 1 or 0 = always or never.
STYLE_RICH="${STYLE_RICH:-}"
# A word with the spaces before it, and what follows
readonly STYLE_RE_WORD='^( *)([^ ]+)(.*)$'
# The brackets and quotes before a word, and the ones after it with the punctuation of the sentence
readonly STYLE_RE_LEAD="^([([{\"']+)(.+)\$"
readonly STYLE_RE_TRAIL="^(.*[^].,;:!?)}\"'])([].,;:!?)}\"']+)\$"
readonly STYLE_RE_URL='^https?://[^/]'
# A path from the root, the home folder or a folder beside: /x, ~/x, ./x, ../x
readonly STYLE_RE_PATH='^(~|\.\.?)?/[[:alnum:]._<~-]'
# A file known by its name alone: seerr.sh, env.conf, settings.json, db.sqlite3-wal
readonly STYLE_RE_FILE='^[[:alnum:]_.-]+\.(sh|mjs|json|conf|service|log|lock|sqlite3(-wal|-shm)?)$'
# The colour a line of a card begins in
readonly STYLE_RE_COLOR=$'^(\033\\[[0-9;]*m)+'

# True when what is written to a file descriptor is styled for a terminal  $1 = file descriptor
_style_rich() {
	case "$STYLE_RICH" in
		1) return 0 ;;
		0) return 1 ;;
	esac
	# What an action prints is recorded on its way to the terminal
	[[ -t $1 ]] || _screen_recorded "$1"
}

# Set REPLY to a text as it is printed. At a terminal every address and every file or folder in it
# gets its colour, and the text is folded at the width of the terminal (110 columns at most), the
# lines after the first set in to where the text starts. Elsewhere it is left as it is.
# $1 = text  $2 = the colour the text is printed in, "" for none  $3 = the column the text starts
# in, or - for a text that is not folded  $4 = columns of the first line that a label before the
# text takes (optional)  $5 = the file descriptor it is printed to (optional, 1)  $6 = the most
# columns it is folded at, for a text inside a box (optional, 110)
_style_text() {
	local text="$1" base="$2" indent="$3" col="${4:-0}" fd="${5:-1}" most="${6:-110}"
	local width=0 pad="" out="" line gap word pre post color first=1
	REPLY="$text"
	_style_rich "$fd" || return 0
	if [[ $indent != "-" ]]; then
		width="$(_term_size cols)"
		((width <= most)) || width=$most
		width=$((width - indent - 1))
		((width >= 20)) || width=20
		printf -v pad '%*s' "$indent" ''
	fi
	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $first -eq 0 ]]; then
			out+=$'\n'"$pad"
			col=0
		fi
		first=0
		while [[ $line =~ $STYLE_RE_WORD ]]; do
			gap="${BASH_REMATCH[1]}" word="${BASH_REMATCH[2]}" line="${BASH_REMATCH[3]}"
			if ((width > 0 && col > 0 && col + ${#gap} + ${#word} > width)); then
				out+=$'\n'"$pad"
				gap="" col=0
			fi
			col=$((col + ${#gap} + ${#word}))
			# The brackets, quotes and full stops around a word are not part of an address or a name
			pre="" post="" color=""
			if [[ $word =~ $STYLE_RE_LEAD ]]; then
				pre="${BASH_REMATCH[1]}" word="${BASH_REMATCH[2]}"
			fi
			if [[ $word =~ $STYLE_RE_TRAIL ]]; then
				word="${BASH_REMATCH[1]}" post="${BASH_REMATCH[2]}"
			fi
			if [[ $word =~ $STYLE_RE_URL ]]; then
				color="$C_URL"
			elif [[ $word =~ $STYLE_RE_PATH || $word =~ $STYLE_RE_FILE ]]; then
				color="$C_PATH"
			fi
			if [[ -n $color ]]; then
				out+="${gap}${pre}${color}${word}${C_RESET}${base}${post}"
			else
				out+="${gap}${pre}${word}${post}"
			fi
		done
	done <<< "$text"
	REPLY="$out"
}

# One line of a message: a mark in column 2 and the text from column 5
# $1 = the colour of the mark  $2 = the mark  $3 = the colour of the text  $4 = text
_say() {
	_style_text "$4" "$3" 5
	printf '  %b%s%b  %b%s%b\n' "$1" "$2" "$C_RESET" "$3" "$REPLY" "$C_RESET"
	GAP_OPEN=0
}

# Every line of a step has one mark, the diamond, and its colour says what the line is. The mark
# and its colours are set here and nowhere else: a new kind of line is one more row below.
# $1 = step (a step that begins) | ok (a step that went well)   REPLY = the colour of its mark
_step_colour() {
	case "$1" in
		ok) REPLY="$C_GREEN" ;;
		*) REPLY="$C_ACCENT" ;;
	esac
}

# One line of a step: the mark, and the text in the colour of every text  $1 = step | ok  $2 = text
_step_line() {
	_step_colour "$1"
	_say "$REPLY" "$G_DIAMOND" "$C_TEXT" "$2"
}

# A heading of a step: the mark and the heading in one colour, and what follows printed as it is
# $1 = step | ok  $2 = the heading  $3 = what follows it (optional)
_step_head() {
	_step_colour "$1"
	printf '  %b%s  %s%b%s\n' "$REPLY" "$G_DIAMOND" "$2" "$C_RESET" "${3:-}"
	GAP_OPEN=0
}

# A step that begins, a step that went well, and a detail of either
_step() { _step_line step "$1"; }
_ok() { _step_line ok "$1"; }
_info() {
	_style_text "$1" "$C_MUTED" 5
	printf '     %b%s%b\n' "$C_MUTED" "$REPLY" "$C_RESET"
	GAP_OPEN=0
}

# --- The box of an admonition -------------------------------------------------
# Whatever tells the user something beyond the progress of a step is drawn in one box, by
# _admonition: a title behind a mark, each text behind the border, a closing rule. Five kinds, each
# with a title, a mark and a colour of its own. A box always starts in the same column, its text
# always starts in the same column behind the border, and one blank row stands above it and one
# below it, never two.

# 1 while the row printed last is a blank one. What prints a row that is not blank sets it to 0.
GAP_OPEN=0

# A blank row, unless the row above is one already. What wants a blank row beside a box asks for it
# here, so that there are never two.
_gap() {
	[[ $GAP_OPEN -eq 1 ]] || printf '\033[K\n'
	GAP_OPEN=1
}

# Run a command with nothing shown. What it would have printed is no row on the screen, so the row
# above stays what it was.  $1... = the command
_quietly() {
	local gap="$GAP_OPEN" rc=0
	"$@" > /dev/null 2>&1 || rc=$?
	GAP_OPEN="$gap"
	return "$rc"
}

# The last lines of a log, as they are. A log that is empty or not there prints nothing, and then
# the row above stays what it was.  $1 = how many lines  $2 = the log
_log_lines() {
	[[ -s $2 ]] || return 0
	tail -n "$1" "$2" 2> /dev/null
	GAP_OPEN=0
}

# Draw a box: the one place that does. At a terminal it is never wider than the terminal, and a text
# too long for it is folded, what follows behind the border as well and, for a bullet, under its text.
# A text that begins in a colour keeps it; any other is in C_TEXT. Elsewhere every text is one row.
# $1 = the colour of the border  $2 = the colour of the title  $3 = the title, with its mark
# $4 = 1 to fold, 0 for rows that stay as they were written  $5... = the texts, a row each
_box() {
	local border="$1" title_color="$2" title="$3" fold="$4"
	shift 4
	local edge=74 cols text base bullet hang pad rest
	if _style_rich 1; then
		cols="$(_term_size cols)"
		((cols >= edge)) || edge=$cols
		((edge >= 30)) || edge=30
	fi

	printf '  %b%s%s%b %b%s%b\033[K\n' \
		"$border" "$G_TL" "$G_HZ" "$C_RESET" "$title_color" "$title" "$C_RESET"
	for text in "$@"; do
		base="$C_TEXT"
		if [[ $text =~ $STYLE_RE_COLOR ]]; then
			base="${BASH_REMATCH[0]}"
			text="${text#"$base"}"
		fi
		text="${text%"$C_RESET"}"
		# The text of a bullet starts two columns further in, and so does what is folded of it
		bullet="" hang=""
		case "$text" in
			"$G_BULLET "*) bullet="$G_BULLET " ;;
			"- "*) bullet="- " ;;
		esac
		if [[ -n $bullet ]]; then
			text="${text#"$bullet"}"
			hang="  "
		fi
		pad=""
		if [[ $fold -eq 1 ]]; then
			_style_text "$text" "$base" "$((5 + ${#hang}))" 0 1 "$edge"
			! _style_rich 1 || printf -v pad '%*s' "$((5 + ${#hang}))" ''
		else
			_style_text "$text" "$base" -
		fi
		# Every row that the text takes after its first starts behind the border too
		rest=$'\033[K\n'"  ${border}${G_VT}${C_RESET}  ${hang}${base}"
		printf '  %b%s%b  %b%s%s%b\033[K\n' \
			"$border" "$G_VT" "$C_RESET" "$base" "$bullet" "${REPLY//$'\n'"$pad"/$rest}" "$C_RESET"
	done
	printf '  %b%s%s%b\033[K\n' \
		"$border" "$G_BL" "$(_repeat_char "$G_HZ" "$((edge - 4))")" "$C_RESET"
	GAP_OPEN=0
}

# Draw the box of an admonition, with one blank row above it and one below it.
# _admonition <kind> [-t <title>] [-r] [--] <text>...
#   kind  info (worth knowing, nothing to do), tip (advice the user can act on), notice (to be read
#         before going on), warning (something is wrong, or will be unless the user acts) or danger
#         (data is removed, or the run ends)
#   -t    a title in place of the kind's own
#   -r    the rows stay as they were written: for a screen that counts its rows
#   --    what follows is text, whatever it begins with
# Each text is a row of its own. It is written to standard output: a caller that sends its messages
# elsewhere redirects it.
_admonition() {
	local kind="$1" color mark title fold=1
	shift
	case "$kind" in
		info) color="$C_BLUE" mark="$G_INFO" title="INFO" ;;
		tip) color="$C_GREEN" mark="$G_TIP" title="TIP" ;;
		notice) color="$C_ACCENT" mark="$G_NOTICE" title="NOTICE" ;;
		danger) color="$C_RED" mark="$G_DANGER" title="DANGER" ;;
		*) color="$C_AMBER" mark="$G_WARN" title="WARNING" ;;
	esac
	while (($# > 0)); do
		case "$1" in
			-t)
				title="${2:-}"
				shift 2 || shift
				;;
			-r)
				fold=0
				shift
				;;
			--)
				shift
				break
				;;
			*) break ;;
		esac
	done
	_gap
	_box "$color" "$color" "${mark}  ${title}" "$fold" "$@"
	_gap
}
# The short forms of the five kinds, from the lightest to the heaviest  $1... = the texts, a row each
_note() { _admonition info -- "$@"; }
_tip() { _admonition tip -- "$@"; }
_notice() { _admonition notice -- "$@"; }
_warn() { _admonition warning -- "$@"; }
# shellcheck disable=SC2329 # the fifth short form: what the script itself says of a danger has a title of its own each time
_danger() { _admonition danger -- "$@"; }

# A name and what it stands for, the values of the lines that follow each other in one column
# $1 = name  $2 = value
_field() {
	_style_text "$2" "" 18
	printf '  %b%-15s%b %s\n' "$C_TEXT" "$1:" "$C_RESET" "$REPLY"
	GAP_OPEN=0
}

# A heading over a group of lines  $1 = heading
_heading() {
	printf '  %b%s%b\n' "$C_BOLD" "$1" "$C_RESET"
	GAP_OPEN=0
}

# 1 once _fail has said why the run ends. What is printed as the run ends was then printed at a
# terminal that had just been written to, not after an interrupt, whose terminal can be gone.
FAIL_SAID=0
# What an action has done already that stays, as a sentence, while it can still end with nothing
# else done: "" for nothing. An action that ends saying "Nothing was changed." would then say what is
# not so, and says this sentence in its place.
FAIL_KEPT_CHANGE=""
# What this run installed or updated of nvm, Node and pnpm for a build it has not begun, as a list
# for a sentence: "" for nothing. They are outside the install and stay when the run ends before
# the build, so a run that ends there saying that nothing was changed names them with it
# (_unchanged_now). Emptied where the build begins to change Seerr (_build_make_way).
BUILD_TOOLS_ADDED=""

# Note one of them  $1 = what was installed or updated, as it is named in that list
_build_tool_added() {
	BUILD_TOOLS_ADDED+="${BUILD_TOOLS_ADDED:+, }$1"
}

# Print a sentence that ends saying that nothing, or nothing else, was changed, as it is true now:
# said of Seerr alone, and followed by what this run installed for the build, where it installed
# anything.  $1 = the sentence
_unchanged_now() {
	local said="$1"
	if [[ -n $BUILD_TOOLS_ADDED ]]; then
		said="${said/%othing was changed./othing of Seerr was changed.}"
		said="${said/%othing else was changed./othing else of Seerr was changed.}"
		said+=" Installed for the build before that, and left in place: ${BUILD_TOOLS_ADDED}."
	fi
	printf '%s\n' "$said"
}

_fail() {
	local message="$1"
	FAIL_SAID=1
	if [[ -n $FAIL_KEPT_CHANGE ]]; then
		message="${message/%Nothing was changed./$FAIL_KEPT_CHANGE}"
	elif [[ $message == *"Nothing was changed." ]]; then
		message="$(_unchanged_now "$message")"
	fi
	# Said on the terminal's own screen, where it stays. The process of an action stays where it is:
	# the run prints what it said as it ends.
	_screen_leave all
	_admonition danger -t "ERROR" -- "$message" >&2
	if [[ $LOG_STARTED -eq 1 && -s $log ]]; then
		_log_tail
		TXN_LOG_SHOWN=1
	fi
	_note_failure
	if [[ ${TXN_ACTIVE:-0} -eq 1 && ${ROLLBACK_RUNNING:-0} -eq 0 ]]; then
		_rollback "$message"
	fi
	_lock_release
	exit 1
}

_log_tail() {
	_style_text "--- Last 20 lines of $log ---" "$C_MUTED" 2 0 2
	printf '  %b%s%b\n' "$C_MUTED" "$REPLY" "$C_RESET" >&2
	tail -n 20 "$log" >&2
	GAP_OPEN=0
}

_repeat_char() {
	local char="$1" count="$2" out="" i
	for ((i = 0; i < count; i++)); do
		out+="$char"
	done
	printf '%s' "$out"
}

_preflight() {
	local missing=()
	local cmd
	for cmd in curl jq tar ss systemctl awk sed grep comm seq shuf cmp find ln mktemp timeout; do
		if ! command -v "$cmd" > /dev/null 2>&1; then
			missing+=("$cmd")
		fi
	done
	if ((${#missing[@]} > 0)); then
		_fail "Missing required system commands: ${missing[*]}"
	fi
}

_save_ledger() {
	local use_proxy="${1:-0}"
	local seerr_port="${2:-}"
	local seerr_host="${3:-}"
	local proxy_port="${4:-}"
	local base_path="${5:-}"
	local auto_apps="${6:-${AUTO_CONFIG_APPS:-0}}"

	# Keep the subnet IP found this run; if none was looked up, keep the one already on file
	local subnet_ip="$SUBNET_IP"
	if [[ -z $subnet_ip && -f $LEDGER_FILE ]]; then
		subnet_ip="$(grep -E '^SUBNET_IP=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	fi

	# "Listens on every interface" is kept from the file unless given, and only without the proxy:
	# behind it Seerr listens on the one address the proxy connects to
	local listen_all="${7:-}"
	if [[ -z $listen_all && -f $LEDGER_FILE ]]; then
		listen_all="$(grep -E '^LISTEN_ALL=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	fi
	if [[ $use_proxy == "1" || $listen_all != "1" ]]; then
		listen_all=0
	fi

	# The option "Subnet Everywhere" is kept from the file unless given
	local subnet_all="${8:-}"
	if [[ -z $subnet_all && -f $LEDGER_FILE ]]; then
		subnet_all="$(grep -E '^SUBNET_ALL=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	fi
	[[ $subnet_all == "1" ]] || subnet_all=0

	# Status 1 when the file could not be written: what it held before is then still there, because
	# the new content is written beside it and moved into place whole. mktemp makes it with mode 600.
	local tmp
	mkdir -p "$CONFIG_DIR" || return 1
	chmod 700 "$CONFIG_DIR" 2> /dev/null || true
	tmp="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}ledger.XXXXXX")" || return 1
	cat > "$tmp" << EOF || {
# Seerr installer choices ledger (used by update/reinstall)
USE_OMBI_PROXY=${use_proxy}
AUTO_CONFIG_APPS=${auto_apps}
SEERR_PORT=${seerr_port}
SEERR_HOST=${seerr_host}
PROXY_PORT=${proxy_port}
BASE_PATH=${base_path}
SUBNET_IP=${subnet_ip}
LISTEN_ALL=${listen_all}
SUBNET_ALL=${subnet_all}
EOF
		rm -f "$tmp"
		return 1
	}
	# -T: a folder of that name is not a place to move the file into
	mv -fT "$tmp" "$LEDGER_FILE" 2> /dev/null || {
		rm -f "$tmp"
		return 1
	}
}

_load_ledger() {
	LEDGER_USE_OMBI_PROXY=""
	LEDGER_AUTO_CONFIG_APPS=""
	LEDGER_SEERR_PORT=""
	LEDGER_SEERR_HOST=""
	LEDGER_SUBNET_IP=""
	LEDGER_LISTEN_ALL=""
	LEDGER_SUBNET_ALL=""

	if [[ -f $LEDGER_FILE ]]; then
		LEDGER_USE_OMBI_PROXY="$(grep -E '^USE_OMBI_PROXY=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		LEDGER_AUTO_CONFIG_APPS="$(grep -E '^AUTO_CONFIG_APPS=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		LEDGER_SEERR_PORT="$(grep -E '^SEERR_PORT=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		LEDGER_SEERR_HOST="$(grep -E '^SEERR_HOST=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		LEDGER_SUBNET_IP="$(grep -E '^SUBNET_IP=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		# shellcheck disable=SC2034 # a record: what Seerr does is read from HOST in env.conf
		LEDGER_LISTEN_ALL="$(grep -E '^LISTEN_ALL=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
		LEDGER_SUBNET_ALL="$(grep -E '^SUBNET_ALL=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	fi
}

# --- Detection -------------------------------------------------------------
# Reads what is already installed. Nothing here writes, starts or stops anything.

# True when the folder has settings or a database in it. Folders alone do not count: every Seerr
# release ships empty config/db and config/logs folders.
_holds_data() {
	[[ -f "$1/settings.json" || -f "$1/db/db.sqlite3" ]]
}

# Print the value of the last KEY= line (systemd lets a later assignment win), without surrounding
# spaces (CR included) or one pair of quotes. Returns 1 when the file or the key is missing.
# $1 = key  $2 = file (default env.conf)
_env_conf_get() {
	local key="$1" file="${2:-$SEERR_DIR/env.conf}" line value="" found=1
	[[ -f $file ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $line =~ ^[[:space:]]*${key}[[:space:]]*=(.*)$ ]]; then
			value="${BASH_REMATCH[1]}"
			found=0
		fi
	done < "$file"
	[[ $found -eq 0 ]] || return 1
	value="${value#"${value%%[![:space:]]*}"}"
	value="${value%"${value##*[![:space:]]}"}"
	if [[ $value == \"*\" || $value == \'*\' ]]; then
		value="${value:1:${#value}-2}"
	fi
	printf '%s\n' "$value"
}

# Print a variable from the environment a running process was started with. Returns 1 when it is
# not set, and 2 when the environment cannot be read. An empty one counts as unreadable: a service
# process always has some variables, and a process that is exiting reads as empty.  $1 = pid  $2 = key
_proc_env_get() {
	local file="$SEERR_PROC_ROOT/$1/environ" key="$2" entry
	local -a entries=()
	{
		while IFS= read -r -d '' entry; do
			entries+=("$entry")
		done < "$file"
	} 2> /dev/null
	((${#entries[@]} > 0)) || return 2
	for entry in "${entries[@]}"; do
		if [[ $entry == "$key="* ]]; then
			printf '%s\n' "${entry#*=}"
			return 0
		fi
	done
	return 1
}

# Print a folder path without its trailing slashes
_trim_slashes() {
	local dir="$1"
	while [[ $dir == ?*/ ]]; do
		dir="${dir%/}"
	done
	printf '%s\n' "$dir"
}

# True when both paths name the same folder: trailing slashes aside, or through a link
_same_dir() {
	[[ "$(_trim_slashes "$1")" == "$(_trim_slashes "$2")" || $1 -ef $2 ]]
}

# Print the words of an Environment= value one per line, as systemd splits them: spaces separate
# them, and quotes group and are removed. Returns 1 for a quote left open, and for a backslash,
# whose escapes and line continuations are not read here.
_unit_words() {
	local text="$1" word="" quote="" started=0 ch i
	[[ $text != *\\* ]] || return 1
	for ((i = 0; i < ${#text}; i++)); do
		ch="${text:i:1}"
		if [[ -n $quote ]]; then
			if [[ $ch == "$quote" ]]; then
				quote=""
			else
				word+="$ch"
			fi
		elif [[ $ch == \" || $ch == \' ]]; then
			quote="$ch" started=1
		elif [[ $ch != [[:space:]] ]]; then
			word+="$ch" started=1
		elif [[ $started -eq 1 ]]; then
			printf '%s\n' "$word"
			word="" started=0
		fi
	done
	[[ -z $quote ]] || return 1
	[[ $started -eq 0 ]] || printf '%s\n' "$word"
}

# Print the CONFIG_DIRECTORY that seerr.service sets itself (the last one wins, as in systemd, and
# an empty Environment= drops what came before). %h is the home folder; other specifiers are not
# expanded. Returns 1 when it sets none, and 2 when the last line that names it cannot be read.
_unit_config_directory() {
	local file="$SYSTEMD_DIR/seerr.service" line value words word rc=1 dir=""
	[[ -f $file ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		line="${line%"${line##*[![:space:]]}"}"
		[[ $line =~ ^[[:space:]]*Environment[[:space:]]*=(.*)$ ]] || continue
		value="${BASH_REMATCH[1]}"
		if [[ $value =~ ^[[:space:]]*$ ]]; then
			rc=1 dir=""
			continue
		fi
		if ! words="$(_unit_words "$value")"; then
			[[ $value != *CONFIG_DIRECTORY=* ]] || rc=2
			continue
		fi
		while IFS= read -r word; do
			[[ $word == CONFIG_DIRECTORY=* ]] || continue
			dir="${word#*=}"
			rc=0
			word="${dir//\%h/}"
			[[ $word != *%* ]] || rc=2
			dir=${dir//\%h/"$HOME"}
		done <<< "$words"
	done < "$file"
	[[ $rc -ne 0 ]] || printf '%s\n' "$dir"
	return "$rc"
}

# Set DET_DATA_SOURCE and DET_DATA_DIR: the data folder the installed Seerr really uses, asked
# first of the running process, then of the service's configuration, then of the disk
_detect_data_dir() {
	local pid value="" rc

	if [[ $DET_SEERR_ACTIVE -eq 1 ]]; then
		pid="$(systemctl --user show --property=MainPID --value seerr 2> /dev/null)"
		if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
			value="$(_proc_env_get "$pid" CONFIG_DIRECTORY)"
			rc=$?
			if [[ $rc -ne 2 ]]; then
				DET_DATA_SOURCE=process
				DET_DATA_DIR="$(_trim_slashes "${value:-$LEGACY_CONFIG_DIR}")"
				return 0
			fi
		fi
	fi

	# env.conf (EnvironmentFile) overrides an Environment= line of the unit. Seerr treats an empty
	# value as not set.
	value="$(_env_conf_get CONFIG_DIRECTORY)" || value="$(_unit_config_directory)"
	rc=$?
	if [[ $rc -eq 2 ]]; then
		# The unit names a folder that cannot be read: not one this script manages, and no guessing
		DET_DATA_SOURCE=config
		DET_DATA_KIND=other
	elif [[ $rc -eq 0 || -f "$SEERR_DIR/env.conf" ]]; then
		DET_DATA_SOURCE=config
		DET_DATA_DIR="$(_trim_slashes "${value:-$LEGACY_CONFIG_DIR}")"
	elif [[ $DET_HOME_HAS_DATA -eq 1 ]]; then
		DET_DATA_SOURCE=disk
		DET_DATA_DIR="$CONFIG_DIR"
	elif [[ $DET_LEGACY_HAS_DATA -eq 1 ]]; then
		DET_DATA_SOURCE=disk
		DET_DATA_DIR="$LEGACY_CONFIG_DIR"
	fi
}

# True when the data folder holds data, or holds some of it behind something that cannot be read.
# A folder that cannot be examined is named in DET_UNREADABLE (the first one).  $1 = data folder
_detect_holds_data() {
	local state
	_data_state "$1" > /dev/null
	state=$?
	[[ $state -eq 2 ]] || return "$state"
	DET_UNREADABLE="${DET_UNREADABLE:-$1}"
	_holds_data "$1"
}

# Read the facts about an existing install into the DET_* variables. Always succeeds.
_detect() {
	DET_INSTALLED=0 DET_HOME_HAS_DATA=0 DET_LEGACY_HAS_DATA=0
	# shellcheck disable=SC2034 # read by the actions
	DET_DATA_SOURCE=none DET_DATA_DIR="" DET_DATA_KIND=none
	DET_MODE=0 DET_PORT="" DET_HOST="" DET_VERSION=""
	DET_SEERR_ACTIVE=0 DET_PROXY_ACTIVE=0 DET_UNREADABLE=""

	if _detect_holds_data "$CONFIG_DIR"; then
		DET_HOME_HAS_DATA=1
	fi
	if _detect_holds_data "$LEGACY_CONFIG_DIR"; then
		DET_LEGACY_HAS_DATA=1
	fi
	if [[ -e "$SEERR_DIR/dist" || -f "$SYSTEMD_DIR/seerr.service" ]] \
		|| [[ $DET_HOME_HAS_DATA -eq 1 || $DET_LEGACY_HAS_DATA -eq 1 ]]; then
		# shellcheck disable=SC2034 # read by the actions
		DET_INSTALLED=1
	fi

	if systemctl --user is-active --quiet seerr 2> /dev/null; then
		DET_SEERR_ACTIVE=1
	fi
	if systemctl --user is-active --quiet seerr-proxy 2> /dev/null; then
		# shellcheck disable=SC2034 # read by the actions
		DET_PROXY_ACTIVE=1
	fi

	_detect_data_dir
	if [[ -n $DET_DATA_DIR ]]; then
		if _same_dir "$DET_DATA_DIR" "$CONFIG_DIR"; then
			DET_DATA_KIND=home
		elif _same_dir "$DET_DATA_DIR" "$LEGACY_CONFIG_DIR"; then
			DET_DATA_KIND=legacy
		else
			DET_DATA_KIND=other
		fi
	fi
	# One folder reached by both paths: there is nothing to tell apart, and nothing safe to move
	if [[ $DET_DATA_KIND != "other" && $CONFIG_DIR -ef $LEGACY_CONFIG_DIR ]]; then
		DET_DATA_KIND=linked
		DET_DATA_DIR="$(cd -P -- "$CONFIG_DIR" 2> /dev/null && pwd -P)" || DET_DATA_DIR="$CONFIG_DIR"
	fi

	if [[ "$(_installed_proxy_mode)" == "1" ]]; then
		# shellcheck disable=SC2034 # read by the actions
		DET_MODE=1
	fi

	# What Seerr is using comes first, then what the installer recorded
	_load_ledger
	DET_PORT="$(_env_conf_get PORT)"
	DET_PORT="${DET_PORT:-$LEDGER_SEERR_PORT}"
	DET_HOST="$(_env_conf_get HOST)"
	DET_HOST="${DET_HOST:-$LEDGER_SEERR_HOST}"

	if [[ -f "$SEERR_DIR/committag.json" ]]; then
		# shellcheck disable=SC2034 # read by the actions
		DET_VERSION="$(jq -r '.commitTag // empty' "$SEERR_DIR/committag.json" 2> /dev/null)" || DET_VERSION=""
	fi
	return 0
}

# Stop a changing action when the data is somewhere this script does not manage, or cannot be read
_refuse_other_data_dir() {
	if [[ -n $DET_UNREADABLE ]]; then
		_fail "The contents of ${DET_UNREADABLE} cannot be read, so nothing will be changed until the folder's permissions (or the missing storage behind a link) are fixed. Nothing was changed."
	elif [[ $DET_DATA_KIND == "linked" ]]; then
		_fail "${CONFIG_DIR} and ${LEGACY_CONFIG_DIR} are one folder through a link, and this script will not change it. To use this script: stop Seerr, remove the link and move the real folder to ${CONFIG_DIR}, then run this script again before starting Seerr. Nothing was changed."
	elif [[ $DET_DATA_KIND == "other" && -z $DET_DATA_DIR ]]; then
		_fail "${SYSTEMD_DIR}/seerr.service sets CONFIG_DIRECTORY in a way this script cannot read. Nothing was changed."
	elif [[ $DET_DATA_KIND == "other" ]]; then
		_fail "Seerr keeps its data in ${DET_DATA_DIR}, which this script does not manage. Nothing was changed."
	fi
}

# --- Backups ---------------------------------------------------------------
# A backup is a folder of copies, one subfolder per place the files came from, and a manifest. It is
# built as <folder>.partial and renamed once it is complete, so a half-made one is never a backup.

# Says whether a path exists: 0 it does, 1 it provably does not, 2 cannot tell. A plain -e is also
# false behind a folder that cannot be searched, behind a link that leads nowhere and on a dead
# mount. Absent is proved by the nearest folder that exists not listing the next name.  $1 = path
_path_state() {
	local path="$1" name="" listed entry
	[[ ! -e $path ]] || return 0
	while [[ ! -e $path && ! -L $path && $path == */* ]]; do
		name="${path##*/}"
		path="${path%/*}"
		path="${path:-/}"
	done
	[[ -d $path && -x $path && -r $path ]] || return 2
	listed="$(ls -A1 -- "$path" 2> /dev/null)" || return 2
	while IFS= read -r entry; do
		[[ $entry != "$name" ]] || return 2
	done <<< "$listed"
	return 1
}

# _holds_data with a third answer: 0 the data folder holds data, 1 it does not, 2 cannot tell
# $1 = data folder
_data_state() {
	local name state=1
	for name in settings.json db/db.sqlite3; do
		_path_state "$1/$name"
		case $? in
			0) [[ ! -f "$1/$name" ]] || state=0 ;;
			2)
				_warn "Could not read $1/$name"
				return 2
				;;
		esac
	done
	return "$state"
}

# Print "relative-path<TAB>real-path" for every file a backup tracks in one part of it
# $1 = settings (leaves the database out) or full  $2 = config-home|app-config|app|units
_backup_paths() {
	local kind="$1" part="$2" base name
	local -a names=()
	case "$part" in
		config-home | app-config)
			base="$CONFIG_DIR"
			[[ $part == "config-home" ]] || base="$LEGACY_CONFIG_DIR"
			names=(settings.json settings.old.json)
			if [[ $kind != "settings" ]]; then
				names+=(db/db.sqlite3 db/db.sqlite3-wal db/db.sqlite3-shm)
			fi
			[[ $part != "config-home" ]] || names+=(install.conf)
			;;
		app)
			base="$SEERR_DIR"
			names=(env.conf proxy.mjs)
			;;
		units)
			base="$SYSTEMD_DIR"
			names=(seerr.service seerr-proxy.service)
			;;
		*) return 1 ;;
	esac
	for name in "${names[@]}"; do
		printf '%s\t%s\n' "$name" "$base/$name"
	done
}

# Copy one part into the backup being made, comparing each copy with its source. Adds an ABSENT line
# to the caller's "absent" for a file that does not exist.  $1 = backup folder  $2 = kind  $3 = part
_backup_part() {
	local dir="$1" kind="$2" part="$3" rel src dest
	while IFS=$'\t' read -r rel src; do
		_path_state "$src"
		case $? in
			1)
				absent+="ABSENT=$part/$rel"$'\n'
				continue
				;;
			2)
				_warn "Could not read $src"
				return 1
				;;
		esac
		dest="$dir/$part/$rel"
		# cp follows a link, so the backup holds the file itself
		if ! { [[ -f $src ]] && mkdir -p "${dest%/*}" && chmod 700 "$dir/$part" "${dest%/*}" \
			&& cp -p "$src" "$dest" && chmod 600 "$dest" && cmp -s "$src" "$dest"; }; then
			_warn "Could not back up $src"
			return 1
		fi
	done < <(_backup_paths "$kind" "$part")
}

# Fill the folder of a new backup and write its manifest  $1 = folder  $2 = action  $3 = kind
# $4 = time stamp
_backup_fill() {
	local dir="$1" action="$2" kind="$3" stamp="$4"
	local absent="" used="" part part_kind folder state in_use=none unused=0 seerr_enabled=0 proxy_enabled=0 text
	local marks=""
	local recorded="PART=app $kind"$'\n'"PART=units $kind"$'\n'

	chmod 700 "$BACKUP_ROOT" "$dir" || return 1

	case "$DET_DATA_KIND" in
		home | linked) used=config-home in_use=config-home ;;
		legacy) used=app-config in_use=app-config ;;
		none) used=config-home ;;
	esac
	_backup_part "$dir" "$kind" app || return 1
	_backup_part "$dir" "$kind" units || return 1
	for part in config-home app-config; do
		folder="$CONFIG_DIR"
		[[ $part == "config-home" ]] || folder="$LEGACY_CONFIG_DIR"
		part_kind="$kind"
		_data_state "$folder"
		state=$?
		[[ $state -ne 2 ]] || return 1
		if [[ $part != "$used" && $DET_DATA_KIND != "linked" && $state -eq 0 ]]; then
			# Data that is not in use may be the only copy there is, so it is always taken whole
			part_kind=full
			unused=1
		elif [[ $part == "app-config" && $part != "$used" ]]; then
			continue
		fi
		# ~/.config/seerr is always recorded, even when empty: install.conf lives there
		_backup_part "$dir" "$part_kind" "$part" || return 1
		recorded+="PART=$part $part_kind"$'\n'
	done

	[[ "$(systemctl --user is-enabled seerr 2> /dev/null)" != "enabled" ]] || seerr_enabled=1
	[[ "$(systemctl --user is-enabled seerr-proxy 2> /dev/null)" != "enabled" ]] || proxy_enabled=1

	# The backup of an uninstall says, from the start, that the removal is marked in it when it
	# comes (UNINSTALLED=1, _backup_mark_uninstalled). A backup of an uninstall without this line is
	# one from before that mark, of which it is not known whether Seerr was removed
	# (_backup_of_the_last_uninstall). It is a key of its own, not UNINSTALLED=0: _manifest_get
	# reads the first line of a key, and the mark is a line that is added.
	[[ $action != "uninstall" ]] || marks="REMOVAL_IS_MARKED=1"$'\n'

	text="ACTION=$action
TIME=$stamp
KIND=$kind
VERSION=$DET_VERSION
MODE=$DET_MODE
DATA_IN_USE=$in_use
DATA_SOURCE=$DET_DATA_SOURCE
HAS_UNUSED_DATA=$unused
SEERR_ENABLED=$seerr_enabled
SEERR_ACTIVE=${TXN_SEERR_WAS_ACTIVE:-$DET_SEERR_ACTIVE}
PROXY_ENABLED=$proxy_enabled
PROXY_ACTIVE=${TXN_PROXY_WAS_ACTIVE:-$DET_PROXY_ACTIVE}
OMBI_ENABLED=${TXN_OMBI_WAS_ENABLED:-unknown}
OMBI_RUNNING=${TXN_OMBI_WAS_RUNNING:-unknown}
CHECKS_OK=${TXN_BASELINE_OK:-0}
BUILD=${TXN_BUILD:-0}
$marks$recorded$absent"
	# Written under another name first, so that a manifest is always whole
	printf '%s' "$text" > "$dir/manifest.tmp" && chmod 600 "$dir/manifest.tmp" \
		&& mv "$dir/manifest.tmp" "$dir/manifest"
}

# Remove a half-made backup, and say so when it stays: it can hold API keys  $1 = folder
_remove_partial() {
	rm -rf "$1" || _warn "Could not remove $1, which can hold API keys"
}

# True when systemd says a unit is not running now. _detect's answer can be out of date: the callers
# stop units after it, and anything can start them again. No answer counts only when there is no
# unit.  $1 = unit name without .service
_unit_is_stopped() {
	case "$(systemctl --user is-active "$1.service" 2> /dev/null)" in
		inactive | failed | unknown) return 0 ;;
		"") [[ ! -f "$SYSTEMD_DIR/$1.service" ]] ;;
		*) return 1 ;;
	esac
}

_seerr_is_stopped() {
	_unit_is_stopped seerr
}

# Make a backup and set BACKUP_DIR to its folder. On failure nothing is left, BACKUP_DIR is empty
# and the status is 1. Needs _detect first. Seerr must already be stopped for a full backup, as a
# copy of a database in use can be corrupt.  $1 = action  $2 = full|settings
_backup_create() {
	local action="$1" kind="$2" stamp dir partial n=2
	BACKUP_DIR=""

	# What a killed run left half made
	for partial in "$BACKUP_ROOT"/*.partial; do
		[[ ! -d $partial ]] || _remove_partial "$partial"
	done

	if [[ $kind != "full" && $kind != "settings" ]]; then
		_warn "Unknown kind of backup: $kind"
		return 1
	fi
	if [[ $kind == "full" ]] && ! _seerr_is_stopped; then
		_warn "Seerr is not stopped, so its database cannot be copied safely"
		return 1
	fi

	stamp="$(date +%Y%m%d-%H%M%S)" || return 1
	if ! mkdir -p "$BACKUP_ROOT"; then
		_warn "Could not create $BACKUP_ROOT"
		return 1
	fi
	dir="$BACKUP_ROOT/$stamp-$action"
	while [[ -e $dir || -e "$dir.partial" ]]; do
		dir="$BACKUP_ROOT/$stamp-$action-$n"
		n=$((n + 1))
	done
	partial="$dir.partial"
	if ! mkdir "$partial"; then
		_warn "Could not create $partial"
		return 1
	fi

	if ! { _backup_fill "$partial" "$action" "$kind" "$stamp" && mv "$partial" "$dir"; }; then
		_remove_partial "$partial"
		_warn "The backup was not made"
		return 1
	fi
	# shellcheck disable=SC2034 # read by the actions
	BACKUP_DIR="$dir"
}

# Print the value of the first KEY= line of a backup's manifest. Returns 1 when there is none.
# $1 = backup folder  $2 = key
_manifest_get() {
	local file="$1/manifest" key="$2" line
	[[ -f $file ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $line == "$key="* ]]; then
			printf '%s\n' "${line#*=}"
			return 0
		fi
	done < "$file"
	return 1
}

# Record in a backup's manifest, as one line KEY=1, that it holds something no other place does.
# _backup_prune never removes a backup with one of the two keys SETUP_SET_ASIDE and LINKS_TAKEN_OUT,
# and _backup_describe says what such a backup holds. The manifest is written under another
# name first, so that it is always whole. Status 1 when it could not be written, and the manifest
# is then as it was.  $1 = backup folder  $2 = the key, in capital letters and underscores
_backup_mark() {
	local dir="$1" key="$2" line text=""
	_is_backup "$dir" && [[ $key =~ ^[A-Z][A-Z_]*$ ]] || return 1
	[[ "$(_manifest_get "$dir" "$key")" != "1" ]] || return 0
	while IFS= read -r line || [[ -n $line ]]; do
		text+="$line"$'\n'
	done < "$dir/manifest"
	if ! { printf '%s%s=1\n' "$text" "$key" > "$dir/manifest.tmp" && chmod 600 "$dir/manifest.tmp" \
		&& mv "$dir/manifest.tmp" "$dir/manifest"; }; then
		rm -f "$dir/manifest.tmp"
		return 1
	fi
}

# Record in a backup's manifest that it holds a setup the user chose not to use (SETUP_SET_ASIDE=1).
# The folder that setup was renamed to goes with the next build, and from then on the backup is its
# only copy. The key is one of its own, as HAS_UNUSED_DATA says something else to Restore Backup:
# that the backup holds a second set of data.  $1 = backup folder
_backup_mark_set_aside() {
	_backup_mark "$1" SETUP_SET_ASIDE
}

# Record in a backup's manifest that the change it was taken for took the links to the apps out of
# the settings of a Seerr that is not set up (LINKS_TAKEN_OUT=1). The apps are linked anew once Seerr
# is set up, as they are found then: what the user had chosen for them in Seerr, a quality profile
# and a folder for instance, is in this backup alone, and the box that says the links were taken out
# names it.  $1 = backup folder
_backup_mark_links_taken_out() {
	_backup_mark "$1" LINKS_TAKEN_OUT
}

# Record in a backup's manifest that the uninstall it was taken for went on to remove Seerr
# (UNINSTALLED=1). Until then the backup is one of an install that is still there: an uninstall can
# end after its backup with nothing removed. Unlike the two marks above, this one keeps only the
# newest backup that has it (_backup_of_the_last_uninstall).  $1 = backup folder
_backup_mark_uninstalled() {
	_backup_mark "$1" UNINSTALLED
}

# Print, one per line, the part/path of every tracked file that did not exist  $1 = backup folder
_manifest_absent() {
	local file="$1/manifest" line
	[[ -f $file ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		[[ $line != ABSENT=* ]] || printf '%s\n' "${line#*=}"
	done < "$file"
}

# True when $1 names a folder directly in the backup folder
_in_backup_root() {
	local name="${1##*/}"
	[[ -n $BACKUP_ROOT && $1 == "$BACKUP_ROOT/$name" && -n $name && $name != "." && $name != ".." ]]
}

# True when $1 is a finished backup: its manifest names the kind  $1 = backup folder
_is_backup() {
	local kind
	_in_backup_root "$1" && [[ $1 != *.partial && -d $1 ]] || return 1
	kind="$(_manifest_get "$1" KIND)" && [[ -n $kind ]]
}

# True when a backup still has the name _backup_create gave it, which starts with the time
_is_dated() {
	[[ ${1##*/} == [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-* ]]
}

# Print the folder of every finished backup: the dated ones newest first, then any that were renamed
_backup_list() {
	local dir
	local -a dated=() renamed=()
	for dir in "$BACKUP_ROOT"/*; do
		[[ $dir != *.partial && -f "$dir/manifest" ]] || continue
		if _is_dated "$dir"; then
			dated+=("$dir")
		else
			renamed+=("$dir")
		fi
	done
	[[ ${#dated[@]} -eq 0 ]] || printf '%s\n' "${dated[@]}" | sort -rV
	[[ ${#renamed[@]} -eq 0 ]] || printf '%s\n' "${renamed[@]}" | sort -rV
}

# Print the backup of the last uninstall, which _backup_prune keeps: the newest one whose uninstall
# went on to remove Seerr (UNINSTALLED=1). A backup that an uninstall took before that mark was
# written has none: where no backup has the mark, the newest one that such an uninstall took stands
# in (ACTION=uninstall in the manifest, and no REMOVAL_IS_MARKED line, which every uninstall has
# since the mark). An uninstall since then that has no mark removed nothing, and never stands in:
# it would take the place of the backup of a real uninstall from before the mark. Nothing where
# there is neither.
_backup_of_the_last_uninstall() {
	local dir by_action=""
	while IFS= read -r dir; do
		[[ -n $dir && ! -L $dir ]] || continue
		_is_dated "$dir" || continue
		if [[ "$(_manifest_get "$dir" UNINSTALLED)" == "1" ]]; then
			printf '%s\n' "$dir"
			return 0
		fi
		[[ -z $by_action && "$(_manifest_get "$dir" ACTION)" == "uninstall" ]] || continue
		_manifest_get "$dir" REMOVAL_IS_MARKED > /dev/null || by_action="$dir"
	done < <(_backup_list)
	[[ -z $by_action ]] || printf '%s\n' "$by_action"
}

# Remove the backups that are no longer needed. Kept: the newest three of each kind, the newest full
# one taken while the checks passed, all that hold data from a folder that was not in use, all that
# hold a setup the user chose not to use, all from before the links to the apps were taken out of a
# Seerr that is not set up, the backup of the last uninstall, and the one taken last. An uninstall
# leaves nothing of Seerr but its backup, which can be the only copy of the user's data: it stays
# until a later uninstall that removes Seerr takes one in its place. The backup of an uninstall that
# ended with nothing removed is one of an install that is still there, and goes by the other rules.
# A link, a renamed folder and a folder of a kind this script does not know are left alone and not
# counted.
_backup_prune() {
	local dir keep full=0 settings=0 passed=0 uninstalled
	uninstalled="$(_backup_of_the_last_uninstall)"
	while IFS= read -r dir; do
		[[ -n $dir && ! -L $dir ]] || continue
		_is_dated "$dir" || continue
		keep=0
		[[ $dir != "$uninstalled" ]] || keep=1
		case "$(_manifest_get "$dir" KIND)" in
			full)
				full=$((full + 1))
				((full > 3)) || keep=1
				if [[ $passed -eq 0 && "$(_manifest_get "$dir" CHECKS_OK)" == "1" ]]; then
					passed=1 keep=1
				fi
				;;
			settings)
				settings=$((settings + 1))
				((settings > 3)) || keep=1
				;;
			*) keep=1 ;;
		esac
		[[ "$(_manifest_get "$dir" HAS_UNUSED_DATA)" != "1" ]] || keep=1
		[[ "$(_manifest_get "$dir" SETUP_SET_ASIDE)" != "1" ]] || keep=1
		[[ "$(_manifest_get "$dir" LINKS_TAKEN_OUT)" != "1" ]] || keep=1
		[[ -z $BACKUP_DIR || ! $dir -ef $BACKUP_DIR ]] || keep=1
		[[ $keep -eq 1 ]] || _backup_remove "$dir"
	done < <(_backup_list)
}

# Delete one backup, after making sure that it is nothing but a folder in the backup folder
_backup_remove() {
	# Renamed first, so that whatever an interrupted removal leaves no longer counts as a backup.
	# The next _backup_create clears it away.
	if _in_backup_root "$1" && [[ $BACKUP_ROOT == "$HOME/.config/seerr-backups" && -d $1 && ! -L $1 ]] \
		&& [[ ! -e "$1.partial" && ! -L "$1.partial" ]] && mv "$1" "$1.partial"; then
		rm -rf "$1.partial" \
			|| _warn "Could not remove the old backup $1: what is left of it is in $1.partial, which can hold API keys"
	else
		_warn "Could not remove the old backup $1"
	fi
}

# Drop the temporary copy made beside a destination  $1 = destination
_restore_discard() {
	local tmp="$1.restore-tmp"
	rm -f "$tmp" 2> /dev/null
	[[ ! -e $tmp ]] || _warn "Could not remove $tmp, which can hold API keys"
}

# Copy a stored file to a temporary name beside its destination and compare the two. The destination
# is not touched.  $1 = stored file  $2 = destination
_restore_stage() {
	local src="$1" dest="$2" tmp="$2.restore-tmp"
	# mv would put the file inside a folder instead of over it
	if [[ -f $src && ! -d $dest ]] && (umask 077 && mkdir -p "${dest%/*}") \
		&& rm -f "$tmp" && cp -p "$src" "$tmp" && cmp -s "$src" "$tmp"; then
		return 0
	fi
	_restore_discard "$dest"
	_warn "Could not restore $dest"
	return 1
}

# Move a staged copy over its destination  $1 = destination
_restore_commit() {
	mv -f "$1.restore-tmp" "$1" && return 0
	_restore_discard "$1"
	_warn "Could not restore $1"
	return 1
}

_restore_file() {
	_restore_stage "$1" "$2" && _restore_commit "$2"
}

# Remove one tracked file that did not exist when the backup was made. Never a folder.
_restore_remove() {
	_path_state "$1"
	case $? in
		0) rm -f "$1" && return 0 ;;
		1) return 0 ;;
	esac
	_warn "Could not remove $1"
	return 1
}

# Put a stored database back. Its files are all copied and compared first. Only then are the current
# -wal and -shm set aside, so that a newer one is never left beside an older database, and the
# database itself is replaced. They are deleted once it has been, and put back when it could not be.
# $1 = part folder of the backup  $2 = data folder
_restore_database() {
	local from="$1" to="$2" rel dest replaced=0 rc=0 stale=0
	local -a staged=() aside=()
	# What a restore that was killed half way had set aside goes back to its own name first. When the
	# database had been replaced already, it belongs to the one that is gone and is removed instead:
	# beside the restored database it would corrupt it.
	! cmp -s "$from/db/db.sqlite3" "$to/db/db.sqlite3" || stale=1
	for rel in db/db.sqlite3-wal db/db.sqlite3-shm; do
		dest="$to/$rel"
		[[ -f "$dest.restore-old" && ! -e $dest && ! -L $dest ]] || continue
		if [[ $stale -eq 1 ]]; then
			rm -f "$dest.restore-old" || _warn "Could not remove $dest.restore-old"
		elif ! mv "$dest.restore-old" "$dest"; then
			_warn "Could not put $dest back: it is still $dest.restore-old"
			return 1
		fi
	done
	for rel in db/db.sqlite3 db/db.sqlite3-wal db/db.sqlite3-shm; do
		_path_state "$from/$rel"
		case $? in
			1) continue ;;
			0) if _restore_stage "$from/$rel" "$to/$rel"; then
				staged+=("$to/$rel")
				continue
			fi ;;
			*) _warn "Could not read $from/$rel" ;;
		esac
		rc=1
		break
	done
	for rel in db/db.sqlite3-shm db/db.sqlite3-wal; do
		[[ $rc -eq 0 ]] || break
		_path_state "$to/$rel"
		case $? in
			1) continue ;;
			0) if [[ ! -d "$to/$rel" && ! -d "$to/$rel.restore-old" ]] \
				&& mv -f "$to/$rel" "$to/$rel.restore-old"; then
				aside+=("$to/$rel")
				continue
			fi ;;
		esac
		_warn "Could not move $to/$rel out of the way"
		rc=1
	done
	# The database is first in the list: when it cannot be moved, its -wal must not be either
	for dest in ${staged[@]+"${staged[@]}"}; do
		if [[ $rc -ne 0 ]]; then
			_restore_discard "$dest"
		elif _restore_commit "$dest"; then
			replaced=1
		else
			rc=1
		fi
	done
	for dest in ${aside[@]+"${aside[@]}"}; do
		if [[ $replaced -eq 1 ]]; then
			rm -f "$dest.restore-old" || _warn "Could not remove $dest.restore-old"
		elif ! mv -f "$dest.restore-old" "$dest"; then
			_warn "Could not put $dest back: it is now $dest.restore-old"
		fi
	done
	return "$rc"
}

# True when the lines of $1 include $2
_has_line() {
	[[ $'\n'"$1"$'\n' == *$'\n'"$2"$'\n'* ]]
}

# True for settings or a database file of a data folder  $1 = part  $2 = relative path
_is_data_file() {
	[[ ($1 == "config-home" || $1 == "app-config") && $2 != "install.conf" ]]
}

# Print "part kind" for every part a backup accounts for, as its manifest recorded them. The kind is
# full when the part was taken with its database. Returns 1 when the manifest names none, or one that
# is not known.  $1 = backup folder
_backup_parts() {
	local file="$1/manifest" line part kind parts=""
	[[ -f $file ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		[[ $line == PART=* ]] || continue
		read -r part kind <<< "${line#PART=}"
		case "$part" in
			config-home | app-config | app | units) ;;
			*) return 1 ;;
		esac
		[[ $kind == "full" || $kind == "settings" ]] || return 1
		parts+="$part $kind"$'\n'
	done < "$file"
	[[ -n $parts ]] || return 1
	printf '%s' "$parts"
}

# True when a backup holds, or lists as absent, every file it should account for. Names the first one
# it does not.  $1 = backup folder  $2 = the lines of _backup_parts  $3 = only this part (optional)
_backup_is_complete() {
	local backup="$1" parts="$2" only="${3:-}" absent part kind rel file
	absent="$(_manifest_absent "$backup")"
	while read -r part kind; do
		[[ -z $only || $part == "$only" ]] || continue
		while IFS=$'\t' read -r rel _; do
			file="$backup/$part/$rel"
			_path_state "$file"
			case $? in
				0) [[ ! -f $file || ! -r $file ]] || continue ;;
				1) ! _has_line "$absent" "$part/$rel" || continue ;;
			esac
			_warn "The backup is incomplete, so nothing was restored: $file is missing or cannot be read"
			return 1
		done < <(_backup_paths "$kind" "$part")
	done <<< "$parts"
}

# Copy back the files of one part that the backup holds. The database is put back as a whole; a stored
# -wal or -shm goes on its own only where the backup says there was no database. Sets the caller's
# "data_failed" when settings or a database could not be copied.
# $1 = backup folder  $2 = part  $3 = the manifest's ABSENT entries
_restore_copies() {
	local backup="$1" part="$2" absent="$3" rel dest folder="$CONFIG_DIR" database=leave rc=0
	[[ $part != "app-config" ]] || folder="$LEGACY_CONFIG_DIR"

	if [[ $part == "config-home" || $part == "app-config" ]]; then
		_path_state "$backup/$part/db/db.sqlite3"
		case $? in
			0) _restore_database "$backup/$part" "$folder" || { rc=1 data_failed=1; } ;;
			1) ! _has_line "$absent" "$part/db/db.sqlite3" || database=files ;;
			*)
				_warn "Could not read $backup/$part/db/db.sqlite3"
				rc=1 data_failed=1
				;;
		esac
	fi

	while IFS=$'\t' read -r rel dest; do
		[[ $rel != db/* || $database == "files" ]] || continue
		_path_state "$backup/$part/$rel"
		case $? in
			0) _restore_file "$backup/$part/$rel" "$dest" && continue ;;
			1) continue ;;
			*) _warn "Could not read $backup/$part/$rel" ;;
		esac
		rc=1
		! _is_data_file "$part" "$rel" || data_failed=1
	done < <(_backup_paths full "$part")
	return "$rc"
}

# Remove the files of one part that did not exist when the backup was made
# $1 = backup folder  $2 = part  $3 = the manifest's ABSENT entries  $4 = 1 to leave all data files
_restore_removals() {
	local backup="$1" part="$2" absent="$3" keep_data="$4" rel dest database=leave rc=0

	_path_state "$backup/$part/db/db.sqlite3"
	[[ $? -ne 1 ]] || ! _has_line "$absent" "$part/db/db.sqlite3" || database=files

	while IFS=$'\t' read -r rel dest; do
		[[ $rel != db/* || $database == "files" ]] || continue
		_has_line "$absent" "$part/$rel" || continue
		[[ $keep_data -eq 0 ]] || ! _is_data_file "$part" "$rel" || continue
		# A stored file was copied back, and one that cannot be examined was reported there
		_path_state "$backup/$part/$rel"
		[[ $? -eq 1 ]] || continue
		if ! _restore_remove "$dest"; then
			rc=1
			# A database that stays keeps its -wal
			[[ $rel != "db/db.sqlite3" ]] || database=leave
		fi
	done < <(_backup_paths full "$part")
	return "$rc"
}

# True when restoring all of a backup would replace or remove a database
# $1 = backup folder  $2 = the manifest's ABSENT entries
_restore_changes_database() {
	local backup="$1" absent="$2" part rel dest
	for part in config-home app-config; do
		while IFS=$'\t' read -r rel dest; do
			[[ $rel == db/* ]] || continue
			_path_state "$backup/$part/$rel"
			[[ $? -eq 1 ]] || return 0
			_has_line "$absent" "$part/$rel" || continue
			_path_state "$dest"
			[[ $? -eq 1 ]] || return 0
		done < <(_backup_paths full "$part")
	done
	return 1
}

# Return every tracked path of a backup to its recorded state: stored files are copied back, and then
# files that did not exist are removed. Nothing is changed unless the backup is complete. No data file
# is removed unless all the data could be copied back. Services are not touched, so Seerr must already
# be stopped when a database is involved. Status 1 when anything could not be done.  $1 = backup folder
_backup_restore_all() {
	local backup="$1" absent parts part data_failed=0 rc=0
	if ! _is_backup "$backup"; then
		_warn "Not a backup, so nothing was restored: $backup"
		return 1
	fi
	if ! parts="$(_backup_parts "$backup")"; then
		_warn "The manifest of $backup is damaged, so nothing was restored"
		return 1
	fi
	_backup_is_complete "$backup" "$parts" || return 1
	absent="$(_manifest_absent "$backup")"
	# A link made since the backup would let one data part overwrite or remove the other's files
	if [[ $CONFIG_DIR -ef $LEGACY_CONFIG_DIR ]] \
		&& { [[ -e "$backup/app-config" ]] || [[ $'\n'"$absent" == *$'\n'app-config/* ]]; }; then
		_warn "$CONFIG_DIR and $LEGACY_CONFIG_DIR are now one folder through a link, so nothing was restored"
		return 1
	fi
	if _restore_changes_database "$backup" "$absent" && ! _seerr_is_stopped; then
		_warn "Seerr is not stopped, so nothing was restored: the database cannot be replaced safely"
		return 1
	fi
	for part in config-home app-config app units; do
		_restore_copies "$backup" "$part" "$absent" || rc=1
	done
	[[ $data_failed -eq 0 ]] \
		|| _warn "Files that are not in the backup were left in the data folders, as not all data could be copied back"
	for part in config-home app-config app units; do
		_restore_removals "$backup" "$part" "$absent" "$data_failed" || rc=1
	done
	return "$rc"
}

# Copy the data of one part of a backup into ~/.config/seerr: the settings and, when the backup has
# it, the database. Nothing else is touched, and nothing at all unless that part of the backup is
# complete.  $1 = backup folder  $2 = config-home|app-config
_backup_restore_data() {
	local backup="$1" part="$2" parts from name database found=0 rc=0
	if ! _is_backup "$backup" || [[ $part != "config-home" && $part != "app-config" ]]; then
		_warn "Not the data of a backup, so nothing was restored: $backup $part"
		return 1
	fi
	if ! parts="$(_backup_parts "$backup")"; then
		_warn "The manifest of $backup is damaged, so nothing was restored"
		return 1
	fi
	if [[ $'\n'"$parts" != *$'\n'"$part "* ]]; then
		_warn "The backup holds no data in $part, so nothing was restored"
		return 1
	fi
	_backup_is_complete "$backup" "$parts" "$part" || return 1
	from="$backup/$part"
	_path_state "$from/db/db.sqlite3"
	database=$?
	if [[ $database -ne 1 ]] && ! _seerr_is_stopped; then
		_warn "Seerr is not stopped, so nothing was restored: the database cannot be replaced safely"
		return 1
	fi
	for name in settings.json settings.old.json; do
		_path_state "$from/$name"
		case $? in
			0)
				found=1
				_restore_file "$from/$name" "$CONFIG_DIR/$name" || rc=1
				;;
			1) ;;
			*)
				_warn "Could not read $from/$name"
				rc=1
				;;
		esac
	done
	case "$database" in
		0)
			found=1
			_restore_database "$from" "$CONFIG_DIR" || rc=1
			;;
		1) ;;
		*)
			_warn "Could not read $from/db/db.sqlite3"
			rc=1
			;;
	esac
	if [[ $found -eq 0 && $rc -eq 0 ]]; then
		_warn "The backup holds no data in $part, so nothing was restored"
		return 1
	fi
	return "$rc"
}

# What the release being installed asks for, set by _release_fetch
REL_TAG=""
REL_NODE_RANGE=""
REL_PNPM_VERSION=""
# The Node chosen for it, set by _deps
SEERR_NODE_VERSION=""
SEERR_NODE_BIN=""

# Set SEMVER_NUM to the number that orders MAJOR.MINOR.PATCH  $1 $2 $3
_semver_num() {
	SEMVER_NUM=$(((10#$1 * 1000000 + 10#$2) * 1000000 + 10#$3))
}

# Whether a Node version fits an engines.node range, in Bash alone, as it runs before Node is
# installed. $1 = version, with or without "v"  $2 = range: alternatives split by "||", each one or
# more space-separated comparators (^ ~ >= > <= < = or none, then X, X.Y or X.Y.Z, x or * for any).
# Status 0 fits, 1 does not (as no pre-release does), 2 the range cannot be read.
_semver_satisfies() {
	local version="${1#v}" range="$2" have="" alternative token op fits matched=0 more=1
	local -a tokens
	local comparator='^(\^|~|>=|>|<=|<|=)?v?([0-9]{1,6}|x|X|\*)(\.([0-9]{1,6}|x|X|\*))?(\.([0-9]{1,6}|x|X|\*))?$'
	local major minor patch parts low high exact next_major next_minor SEMVER_NUM
	if [[ $version =~ ^([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})$ ]]; then
		_semver_num "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
		have="$SEMVER_NUM"
	fi
	while [[ $more -eq 1 ]]; do
		if [[ $range == *"||"* ]]; then
			alternative="${range%%"||"*}"
			range="${range#*"||"}"
		else
			alternative="$range"
			more=0
		fi
		read -r -d '' -a tokens <<< "$alternative"
		[[ ${#tokens[@]} -gt 0 ]] || return 2
		fits=1
		op=""
		for token in "${tokens[@]}"; do
			# ">= 22" is one comparator
			if [[ $token =~ ^(\^|~|\>=|\>|\<=|\<|=)$ ]]; then
				[[ -z $op ]] || return 2
				op="$token"
				continue
			fi
			token="$op$token"
			op=""
			[[ $token =~ $comparator ]] || return 2
			op="${BASH_REMATCH[1]}"
			major="${BASH_REMATCH[2]}" minor="${BASH_REMATCH[4]}" patch="${BASH_REMATCH[6]}"
			# A number after a wildcard (2.x.22) is not a range, as npm reads them
			[[ $major == [0-9]* || $minor != [0-9]* ]] || return 2
			[[ $minor == [0-9]* || $patch != [0-9]* ]] || return 2
			# parts = how many leading numbers are given
			parts=0
			if [[ $major == [0-9]* ]]; then
				parts=1
				if [[ $minor == [0-9]* ]]; then
					parts=2
					[[ $patch != [0-9]* ]] || parts=3
				fi
			fi
			((parts >= 1)) || major=0
			((parts >= 2)) || minor=0
			((parts >= 3)) || patch=0
			_semver_num "$major" "$minor" "$patch"
			exact="$SEMVER_NUM"
			_semver_num "$((10#$major + 1))" 0 0
			next_major="$SEMVER_NUM"
			_semver_num "$major" "$((10#$minor + 1))" 0
			next_minor="$SEMVER_NUM"
			# The first version above what was written: 22 -> 23.0.0, 22.1 -> 22.2.0
			case $parts in
				1) high="$next_major" ;;
				2) high="$next_minor" ;;
				*) high=$((exact + 1)) ;;
			esac
			low="$exact"
			# From here low is the lowest version that fits and high the first above that does not
			case "$op" in
				"" | "=") ;;
				"~") ((parts < 2)) || high="$next_minor" ;;
				"^")
					if ((10#$major > 0 || parts == 1)); then
						high="$next_major"
					elif ((10#$minor > 0 || parts == 2)); then
						high="$next_minor"
					fi
					;;
				">=") high="" ;;
				">") low="$high" high="" ;;
				"<=") low=0 ;;
				"<") low=0 high="$exact" ;;
			esac
			# A bare wildcard allows every version, except that nothing is above or below "any"
			if ((parts == 0)); then
				low=0 high=""
				[[ $op != ">" && $op != "<" ]] || high=0
			fi
			op=""
			if [[ -z $have ]] || ((have < low)) || { [[ -n $high ]] && ((have >= high)); }; then
				fits=0
			fi
		done
		[[ -z $op ]] || return 2
		[[ $fits -eq 0 ]] || matched=1
	done
	[[ $matched -eq 1 ]]
}

# Print the newest Node LTS version nvm offers that fits the range  $1 = range
# Status 1 when none fits, 2 when nvm gave no list, 3 when the range cannot be read.
_node_pick_version() {
	local range="$1" listing line version best="" best_num=-1 listed=0 SEMVER_NUM
	# Not every nvm is written for "set -u": v0.40.3 reads a variable nothing set when it lists only
	# LTS versions, and an nvm that old is still met, as one that cannot be updated is kept. It is
	# switched off inside the substitution only.
	listing="$(
		set +u
		nvm ls-remote --lts 2>> "$log"
	)" || return 2
	while IFS= read -r line; do
		[[ $line =~ v([0-9]+)\.([0-9]+)\.([0-9]+) ]] || continue
		listed=1
		version="${BASH_REMATCH[0]}"
		_semver_num "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
		((SEMVER_NUM > best_num)) || continue
		local num="$SEMVER_NUM"
		_semver_satisfies "$version" "$range"
		case $? in
			0) best="$version" best_num="$num" ;;
			2) return 3 ;;
		esac
	done <<< "$listing"
	[[ $listed -eq 1 ]] || return 2
	[[ -n $best ]] || return 1
	printf '%s\n' "$best"
}

# Fail with the message, without leaving the download behind  $1 = message
_release_refuse() {
	rm -f "$TMP_TARBALL"
	TMP_TARBALL=""
	_fail "$1"
}

# Download the newest release and read what it needs to be built. Nothing in the install is
# touched, so a release this script cannot satisfy is refused before anything is stopped.
_release_fetch() {
	_step "Finding the latest Seerr release..."
	local dlurl tag top manifest pnpm_spec
	_resolve_latest_tag || _fail "Could not find the latest Seerr release (GitHub API and releases page gave no answer)"
	tag="$LATEST_RELEASE_TAG"
	# The tag archive is served by github.com itself, so the download does not use the API either
	dlurl="https://github.com/${SEERR_REPO}/archive/refs/tags/${tag}.tar.gz"

	TMP_TARBALL="$(mktemp "${TMPDIR:-/tmp}/seerr.XXXXXX.tar.gz")" \
		|| _fail "Could not create a temporary file in ${TMPDIR:-/tmp}. Nothing was changed."
	_step "Downloading Seerr ${tag}..."
	curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 "$dlurl" -o "$TMP_TARBALL" >> "$log" 2>&1 \
		|| _release_refuse "Download failed"

	# head closes the pipe early, so the result is judged by what was read, not by the status
	top="$(tar -tzf "$TMP_TARBALL" 2> /dev/null | head -n 1)"
	top="${top%%/*}"
	manifest="$(tar -xzOf "$TMP_TARBALL" "$top/package.json" 2>> "$log")" \
		|| _release_refuse "Could not read package.json from the Seerr ${tag} download"
	REL_TAG="$tag"
	REL_NODE_RANGE="$(jq -r '.engines.node // empty' <<< "$manifest" 2>> "$log")"
	pnpm_spec="$(jq -r '.packageManager // empty' <<< "$manifest" 2>> "$log")"
	REL_PNPM_VERSION=""
	if [[ $pnpm_spec =~ ^pnpm@([0-9][0-9A-Za-z.-]*)(\+.*)?$ ]]; then
		REL_PNPM_VERSION="${BASH_REMATCH[1]}"
	fi
	[[ -n $REL_NODE_RANGE && -n $REL_PNPM_VERSION ]] \
		|| _release_refuse "Seerr ${tag} does not say which Node and pnpm versions it needs. Nothing was changed."
}

# Load sqlite3 under the Node that will run Seerr, and build it from source only when it does not
# load: whether the prebuilt binary works depends on the host's glibc, not on the Node version.
_sqlite_ensure() {
	if (cd "$SEERR_DIR" && "$SEERR_NODE_BIN" -e "require('sqlite3')") > /dev/null 2>&1; then
		return 0
	fi
	_step "Rebuilding sqlite3 native bindings from source..."
	npm_config_build_from_source=true pnpm --dir "$SEERR_DIR" rebuild sqlite3 < /dev/null >> "$log" 2>&1 || return 1
	(cd "$SEERR_DIR" && "$SEERR_NODE_BIN" -e "require('sqlite3')") >> "$log" 2>&1 || return 1
	_ok "sqlite3 native addon rebuilt"
}

_load_nvm() {
	NVM_DIR="$([ -z "${XDG_CONFIG_HOME-}" ] && printf %s "${HOME}/.nvm" || printf %s "${XDG_CONFIG_HOME}/nvm")"
	export NVM_DIR
	[[ -s "$NVM_DIR/nvm.sh" ]] || return 1
	# nvm is not written for "set -u", and this script moves to each new release of it: an nvm.sh
	# that reads an unset variable while it is loaded would end the script here, on every run. It
	# has to be loaded into this shell, so "set -u" is switched off for the load and on again
	# whatever the load came to. What it says as it is loaded goes to the log.
	local loaded=0
	set +u
	# shellcheck disable=SC1091
	\. "$NVM_DIR/nvm.sh" >> "$log" 2>&1 || loaded=$?
	set -u
	return "$loaded"
}

# True when the nvm.sh that is there is a whole one and gave this shell its nvm. A download that was
# cut off leaves a part of the file, which is not empty either. What loading it returned says
# nothing of that: nvm.sh also returns an error where its default Node version is not installed.
# Needs _load_nvm.
_nvm_works() {
	[[ -s "$NVM_DIR/nvm.sh" ]] && bash -n "$NVM_DIR/nvm.sh" 2>> "$log" && declare -F nvm > /dev/null
}

# Print the version the loaded nvm says it is, without a "v". Nothing when it does not say.
_nvm_version() {
	local said=""
	# nvm is not written for "set -u", which is switched off inside the substitution only
	said="$(
		set +u
		nvm --version 2>> "$log"
	)" || true
	[[ ! $said =~ ^v?([0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6})$ ]] || printf '%s\n' "${BASH_REMATCH[1]}"
}

# The process that runs nvm's installer while this run waits for it, "" otherwise. It is timeout,
# which leads a process group of its own: the installer and all it started are in that group.
NVM_INSTALLER_PID=""

# Wait until nothing of nvm's installer runs any more, and kill what still does after five seconds:
# what was told to end is given the time to put its files in order, as git does with its lock
# files.  $1 = the process group of the installer
_nvm_installer_gone() {
	local group="$1" tries
	[[ $group =~ ^[1-9][0-9]*$ ]] || return 0
	for ((tries = 0; tries < 50; tries++)); do
		kill -0 -- "-$group" 2> /dev/null || return 0
		sleep 0.1
	done
	kill -KILL -- "-$group" 2> /dev/null || true
}

# End nvm's installer and all it started, where this run ends while it waits for it (_cleanup).
# timeout passes the signal on to its whole group.
_nvm_installer_stop() {
	local pid="$NVM_INSTALLER_PID"
	NVM_INSTALLER_PID=""
	[[ $pid =~ ^[1-9][0-9]*$ ]] || return 0
	kill -TERM "$pid" 2> /dev/null || true
	_nvm_installer_gone "$pid"
}

# Run nvm's installer, for NVM_INSTALL_LIMIT seconds at most: it fetches with git, which can wait
# for ever on a network that says nothing. Status 0: it ended well. 124: time was up, and it was
# stopped. Anything else: it ended with an error or was killed. Nothing that it started is left
# running after a status that is not 0.  $1 = the installer
#
# It runs in the background, and this run waits for it: bash runs a trap at once while it waits
# with "wait", and only once the command has ended while it waits for a command in the foreground.
# So Ctrl-C ends the run at once, and _cleanup ends the installer. timeout is not given
# --foreground: it then makes a process group of its own, and signals all of it when time is up.
# With --foreground it signals the installer's shell alone, and the git that the shell had started
# would run on. The shell between timeout and the installer has no trap, so it ends at once when
# time is up: timeout then says 124, and never the 137 of an installer that was killed by
# something else. An installer that does not end when told to is killed by _nvm_installer_gone.
_nvm_installer_run() {
	local rc pid again
	# shellcheck disable=SC2016 # expanded by the shell that is started here
	timeout -k 10 "$NVM_INSTALL_LIMIT" bash -c 'bash "$1"; exit "$?"' nvm-install "$1" >> "$log" 2>&1 &
	pid=$!
	NVM_INSTALLER_PID="$pid"
	while :; do
		rc=0
		# Without the shell's own word on a job that was killed
		wait "$pid" 2> /dev/null || rc=$?
		# A signal that this run traps and goes on after, as the one that follows Ctrl-Z and fg,
		# ends the wait early, with the installer still running
		((rc > 128)) || break
		if ! kill -0 "$pid" 2> /dev/null; then
			# It has ended. Where it ended while such a trap still ran, the shell took its status
			# then, and rc is that of the signal: asked again, wait gives the installer's own. A
			# shell that no longer knows the installer says 127, and the first status stands.
			again=0
			wait "$pid" 2> /dev/null || again=$?
			[[ $again -eq 127 ]] || rc=$again
			break
		fi
	done
	[[ $rc -eq 0 ]] || _nvm_installer_gone "$pid"
	NVM_INSTALLER_PID=""
	return "$rc"
}

# Install nvm, or bring the one that is there up to nvm's latest release: nvm's own installer does
# both, and leaves the Node versions where they are. The latest release is looked up on every run,
# so no version of nvm is named in this script. An nvm that is there is never a reason to stop: it is
# kept as it is when the latest release cannot be found or does not install, and a newer one is never
# replaced by an older one.
_nvm_ensure() {
	local present=0 have="" kept="The nvm that is installed" tag="" latest="" now="" failed=""
	local nvm_script latest_num SEMVER_NUM installer_rc=0 unread=""
	_load_nvm
	if [[ -s "${NVM_DIR}/nvm.sh" ]]; then
		present=1
		have="$(_nvm_version)"
		[[ -z $have ]] || kept="nvm ${have}"
	fi

	_step "Finding the latest nvm release..."
	tag="$(_github_latest_tag "$SEERR_NVM_REPO")" || tag=""
	# The tag goes into the address of the installer, so only nvm's own form of it is taken
	if [[ ! $tag =~ ^v([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})$ ]]; then
		# No tag is no answer. A tag of another form is an answer that cannot be used, and is said
		# as that: _github_latest_tag lets only letters, digits and . _ + - through, so it can be
		# shown.
		unread="Could not find the latest nvm release (GitHub API and releases page gave no answer)."
		if [[ -n $tag ]]; then
			unread="Could not read the latest nvm release: GitHub names \"${tag}\", which is not a version of the form v1.2.3."
			printf 'The latest nvm release as GitHub names it: %s\n' "$tag" >> "$log"
		fi
		[[ $present -eq 1 ]] || _fail "${unread} Nothing was changed."
		_warn "$unread" "${kept} is kept as it is."
		return 0
	fi
	latest="${tag#v}"
	_semver_num "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
	latest_num="$SEMVER_NUM"
	# An nvm that does not say which version it is may be a broken one: the installer runs over it
	if [[ $have =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
		_semver_num "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
		if ((SEMVER_NUM == latest_num)); then
			_ok "nvm ${have} is the latest release"
			return 0
		fi
		if ((SEMVER_NUM > latest_num)); then
			_ok "nvm ${have} is newer than the latest release (${latest})"
			return 0
		fi
	fi

	if [[ $present -eq 1 ]]; then
		_step "Updating nvm${have:+ from ${have}} to ${latest}..."
	else
		_step "Installing nvm ${latest}..."
	fi
	# Neither step may hold the run up for ever
	if ! nvm_script="$(mktemp)"; then
		failed="No temporary file could be made for the nvm installer"
		printf '%s.\n' "$failed" >> "$log"
	elif ! curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 60 \
		"https://raw.githubusercontent.com/${SEERR_NVM_REPO}/${tag}/install.sh" \
		-o "$nvm_script" >> "$log" 2>&1; then
		failed="Failed to download nvm installer"
	else
		_nvm_installer_run "$nvm_script" || installer_rc=$?
		case "$installer_rc" in
			0) ;;
			# timeout's own word for "time was up". An installer that died of anything else did
			# not run out of time.
			124)
				failed="The nvm installer did not finish within ${NVM_INSTALL_LIMIT} seconds"
				printf '%s and was stopped.\n' "$failed" >> "$log"
				;;
			*) failed="nvm failed to install" ;;
		esac
	fi
	[[ -z $nvm_script ]] || rm -f "$nvm_script"
	# Also after an update: until it is loaded again, nvm is still the old one in this shell
	_load_nvm
	if [[ $present -eq 0 ]]; then
		[[ -z $failed && -s "${NVM_DIR}/nvm.sh" ]] || _fail "${failed:-nvm failed to install}"
		_nvm_works || _fail "The nvm installer left an nvm that does not load; see ${log}. Remove ${NVM_DIR}, then run this again."
		# Only a version that nvm itself says is named as its version
		now="$(_nvm_version)"
		if [[ -n $now ]]; then
			_ok "nvm ${now} installed"
		else
			_ok "nvm installed by the installer of ${latest} (it does not say which version it is)"
		fi
		_build_tool_added "nvm${now:+ ${now}}"
		return 0
	fi

	_nvm_works || _fail "The update of nvm to ${latest} failed and left no nvm that works; see ${log}."
	now="$(_nvm_version)"
	# Noted where nvm now says another version than before: one that says the same was kept
	[[ -z $now || $now == "$have" ]] || _build_tool_added "nvm ${now} (updated${have:+ from ${have}})"
	if [[ -z $failed && $now == "$latest" ]]; then
		_ok "nvm updated${have:+ from ${have}} to ${latest}"
		return 0
	fi
	kept="The nvm that is installed"
	[[ -z $now ]] || kept="nvm ${now}"
	if [[ $now == "$latest" ]]; then
		_warn "nvm is now ${latest}, but its installer ended with an error; see ${log}."
	elif [[ -n $failed ]]; then
		_warn "nvm could not be updated to ${latest}; see ${log}." "${kept} is kept as it is."
	else
		_warn "The installer of nvm ${latest} ended without an error, but nvm says it is ${now:-an unknown version}; see ${log}." \
			"${kept} is kept as it is."
	fi
}

_deps() {
	_nvm_ensure

	_step "Finding a Node LTS version for ${REL_NODE_RANGE}..."
	# The log's size tells whether nvm wrote anything that a message could send the user to
	local picked=0 log_size
	log_size="$(wc -c 2> /dev/null < "$log")"
	SEERR_NODE_VERSION="$(_node_pick_version "$REL_NODE_RANGE")" || picked=$?
	case "$picked" in
		0) ;;
		2)
			[[ "$(wc -c 2> /dev/null < "$log")" != "$log_size" ]] \
				|| _fail "Could not read the list of Node versions: the download server could not be reached. Nothing was changed."
			_fail "Could not read the list of Node versions from nvm; see ${log}. Nothing was changed."
			;;
		3) _fail "This Seerr release names the Node it needs as \"${REL_NODE_RANGE}\", which this script cannot read as a range of versions, so no Node was chosen. Nothing was changed." ;;
		*) _fail "This Seerr release needs Node ${REL_NODE_RANGE}, and no Node LTS version matches. Nothing was changed." ;;
	esac

	# Older versions and the user's default are left alone: other apps may use them
	_step "Ensuring Node.js ${SEERR_NODE_VERSION}..."
	# nvm reads unset variables on some paths (a failed download is one), which under "set -u" ends
	# the whole script with its message only in the log. "use" changes PATH, so no subshell here.
	# -b: a binary or nothing. Without it nvm compiles Node from source when the download fails,
	# with more memory and CPUs than the shared host allows the account.
	local installed=0 activated=0 said_nothing=0 node_was_there=0
	# Asked before the install, only to tell afterwards whether this run installed that Node
	[[ ! -x "$(
		set +u
		nvm which "$SEERR_NODE_VERSION" 2> /dev/null
	)" ]] || node_was_there=1
	log_size="$(wc -c 2> /dev/null < "$log")"
	set +u
	if nvm install -b "$SEERR_NODE_VERSION" >> "$log" 2>&1; then
		installed=1
		nvm use "$SEERR_NODE_VERSION" >> "$log" 2>&1 && activated=1
	fi
	set -u
	[[ "$(wc -c 2> /dev/null < "$log")" != "$log_size" ]] || said_nothing=1
	SEERR_NODE_BIN="$(
		set +u
		nvm which "$SEERR_NODE_VERSION" 2>> "$log"
	)"
	# With -b a failed download can still report success, so what counts is whether Node is there
	if [[ ($installed -eq 0 || $activated -eq 0) && ! -x $SEERR_NODE_BIN ]]; then
		[[ $said_nothing -eq 0 ]] \
			|| _fail "The Node ${SEERR_NODE_VERSION} download failed: the download server could not be reached. Nothing was changed."
		_fail "The Node ${SEERR_NODE_VERSION} download failed; see ${log}. Nothing was changed."
	fi
	# The download is there and nvm will not work with it, for example because of an npm "prefix" in
	# ~/.npmrc. Its explanation is in the log.
	[[ $installed -eq 1 ]] || _fail "Node ${SEERR_NODE_VERSION} failed to install; see ${log}."
	[[ $activated -eq 1 ]] || _fail "Failed to activate Node ${SEERR_NODE_VERSION}; see ${log}."
	[[ -x $SEERR_NODE_BIN ]] || _fail "nvm did not say where Node ${SEERR_NODE_VERSION} is; see ${log}."
	[[ $node_was_there -eq 1 ]] || _build_tool_added "Node ${SEERR_NODE_VERSION}"
	local active_node=""
	active_node="$(node -v 2>> "$log" || true)"
	_semver_satisfies "$active_node" "$REL_NODE_RANGE" \
		|| _fail "Expected a Node that fits ${REL_NODE_RANGE}, got '${active_node:-none}'"
	_ok "Node ${active_node} active"

	_step "Ensuring pnpm ${REL_PNPM_VERSION}..."
	if ! command -v pnpm > /dev/null 2>&1 || [[ "$(pnpm -v 2> /dev/null)" != "$REL_PNPM_VERSION" ]]; then
		npm install -g --force "pnpm@${REL_PNPM_VERSION}" >> "$log" 2>&1 \
			|| (corepack enable && corepack prepare "pnpm@${REL_PNPM_VERSION}" --activate) >> "$log" 2>&1 \
			|| _fail "pnpm failed to install"
		_build_tool_added "pnpm ${REL_PNPM_VERSION}"
	fi
	# An install that reports success can still leave no pnpm on the PATH
	pnpm -v > /dev/null 2>&1 \
		|| _fail "pnpm ${REL_PNPM_VERSION} was set up, but the pnpm command does not run; see ${log}."
	_ok "pnpm $(pnpm -v) active"
}

# --- Lock and marker -------------------------------------------------------
# The lock stops two copies of the script changing the install at once. The marker names the backup
# of a change in progress, so that the next run can tell that one was killed half way.

LOCK_HELD=0
# Names the units stopped for a backup until the marker is written: a run killed there leaves no
# other trace. Only the code that has started them again, or that has a marker instead, removes it,
# so an interrupted run leaves it whatever ended it (the status the EXIT trap sees after a hangup
# is no sign of how the run ended).
STOPPED_FILE="$BACKUP_ROOT/.stopped-by-run"
# Names what turns Ombi on again (enable, start or both: the words of the marker's OMBI_OFF), from
# just before a run turns Ombi off. It is removed once Ombi is meant to stay off, and once the user
# was told at a terminal that it is off. A run that ends with nobody to tell, its terminal gone or
# the run killed, leaves it, and the next run then says it.
OMBI_OFF_FILE="$BACKUP_ROOT/.ombi-off"

# Print when a process started, in clock ticks since boot: field 22 of /proc/<pid>/stat. The fields
# are counted from the last ")", as the name of the program, field 2, can itself hold spaces and
# brackets. Status 1 when it cannot be read.  $1 = pid
_pid_start_time() {
	local stat
	local -a fields=()
	[[ $1 =~ ^[1-9][0-9]*$ ]] || return 1
	stat="$(cat "$SEERR_PROC_ROOT/$1/stat" 2> /dev/null)" || return 1
	[[ $stat == *")"* ]] || return 1
	read -r -a fields <<< "${stat##*)}"
	# The first field after the name is field 3
	[[ ${fields[19]:-} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${fields[19]}"
}

# Print what the lock holds while this run has it: the pid of the run and when that process started.
# Status 1 when the start time cannot be read.
_lock_own() {
	local start
	start="$(_pid_start_time "$$")" || return 1
	printf '%s %s\n' "$$" "$start"
}

# True when the run that wrote a lock is still going: its pid is alive and started when the lock
# says. A live pid alone proves nothing, as the one a killed run left can belong to another program
# by now. Neither does the name of a program: this script can be saved under any name. A lock that
# does not hold both numbers, as one written by an earlier version of this script, is held by
# nobody.  $1 = what the lock holds
_lock_holder_runs() {
	local pid start
	# A pid of 0 would make kill test a process group
	[[ $1 =~ ^([1-9][0-9]*)\ ([0-9]+)$ ]] || return 1
	pid="${BASH_REMATCH[1]}" start="${BASH_REMATCH[2]}"
	kill -0 "$pid" 2> /dev/null || return 1
	[[ "$(_pid_start_time "$pid")" == "$start" ]]
}

# Create the lock file, failing when there is one already. The pid and its start time are written
# under another name and the file is then linked into place, so the lock is never seen without them.
_lock_write() {
	local tmp own rc=1
	own="$(_lock_own)" || return 1
	tmp="$(mktemp "$LOCK_FILE.XXXXXX")" || return 1
	if printf '%s\n' "$own" > "$tmp" && ln -T "$tmp" "$LOCK_FILE" 2> /dev/null; then
		rc=0
	fi
	rm -f "$tmp"
	return "$rc"
}

# True, and says so, when the lock names another copy of this script that is running
# $1 = what the lock holds
_lock_is_taken() {
	_lock_holder_runs "$1" || return 1
	_warn "Another copy of this script is running (process ${1%% *})"
}

# Replace a lock left by a run that is gone. Only one copy at a time does this, and it reads the lock
# again first: another copy may have taken it over meanwhile. Status as _lock_acquire.
_lock_take_over() {
	local guard="$LOCK_FILE.takeover" holder rc=1
	# One left by a copy that was killed here
	if [[ -n "$(find "$guard" -maxdepth 0 -mmin +1 2> /dev/null)" ]]; then
		rmdir "$guard" 2> /dev/null
	fi
	if ! mkdir "$guard" 2> /dev/null; then
		[[ -d $guard ]] || return 2
		_warn "Another copy of this script is taking the lock $LOCK_FILE"
		return 1
	fi
	holder="$(cat "$LOCK_FILE" 2> /dev/null)"
	if [[ $holder == "$(_lock_own)" ]] || ! _lock_is_taken "$holder"; then
		if rm -f "$LOCK_FILE" 2> /dev/null && _lock_write; then
			rc=0
		else
			rc=2
		fi
	fi
	rmdir "$guard" 2> /dev/null
	return "$rc"
}

# Print why the lock was not taken when this run cannot read its own start time: that has nothing to
# do with the lock file or the folder it is in
_lock_no_start_time() {
	printf '%s\n' "Could not read when this process started from $SEERR_PROC_ROOT/$$/stat, which the lock has to record: without it this run could not be told from another copy of this script. Nothing was changed."
}

# Take the lock. Returns 1 when another running copy holds it, 2 when the lock file cannot be
# created, and 3 when this run cannot read when its own process started, which the lock has to hold.
_lock_acquire() {
	local holder="" own
	if ! { mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"; }; then
		_warn "Could not create $BACKUP_ROOT"
		return 2
	fi
	# Without it this run could not be told from a later process that is given its pid
	own="$(_lock_own)" || return 3
	if ! _lock_write; then
		if [[ -e $LOCK_FILE || -L $LOCK_FILE ]]; then
			holder="$(cat "$LOCK_FILE" 2> /dev/null)"
			# A lock that names this process is ours, whoever wrote it
			if [[ $holder != "$own" ]]; then
				! _lock_is_taken "$holder" || return 1
				_lock_take_over || return
			fi
		elif ! _lock_write; then
			# There is none to be held by anyone. Tried twice, as a holder may just have finished.
			return 2
		fi
	fi
	LOCK_HELD=1
}

# True while the lock file names this run. That this run took the lock does not prove it: another
# copy may have taken it over since, and what is under the lock is then that copy's.
_lock_names_this_run() {
	local own
	own="$(_lock_own)" && [[ "$(cat "$LOCK_FILE" 2> /dev/null)" == "$own" ]]
}

# Remove the lock, only when this run holds it
_lock_release() {
	[[ $LOCK_HELD -eq 1 ]] || return 0
	LOCK_HELD=0
	_lock_names_this_run || return 0
	if ! rm -f "$LOCK_FILE"; then
		_warn "Could not remove $LOCK_FILE"
		return 1
	fi
}

# Record the change in progress. Written under another name first, so that a marker is always
# whole. OMBI_OFF names what turns Ombi on again (enable, start or both) once the change is about to
# turn it off, and is empty otherwise: a run that is killed cannot say afterwards that it left Ombi
# off.  $1 = changing|started
_marker_write() {
	local phase="$1" tmp="$MARKER_FILE.tmp" ombi=""
	# A marker that names no backup would leave the next run nothing to restore
	if [[ -z $BACKUP_DIR ]]; then
		_warn "There is no backup to name in $MARKER_FILE"
		return 1
	fi
	if [[ ${TXN_OMBI_TURNING_OFF:-0} -eq 1 ]]; then
		[[ ${TXN_OMBI_WAS_ENABLED:-} != "1" ]] || ombi="enable"
		[[ ${TXN_OMBI_WAS_RUNNING:-} != "1" ]] || ombi+="${ombi:+ }start"
	fi
	if ! { mkdir -p "$BACKUP_ROOT" \
		&& printf 'BACKUP=%s\nPHASE=%s\nACTION=%s\nBUILD=%s\nOMBI_OFF=%s\n' \
			"${BACKUP_DIR##*/}" "$phase" "${TXN_ACTION:-}" "${TXN_BUILD:-0}" "$ombi" > "$tmp" \
		&& chmod 600 "$tmp" && mv -f "$tmp" "$MARKER_FILE"; }; then
		rm -f "$tmp"
		_warn "Could not write $MARKER_FILE"
		return 1
	fi
}

# Print the value of the first KEY= line of the marker. Returns 1 when there is none.  $1 = key
_marker_get() {
	local key="$1" line
	[[ -f $MARKER_FILE ]] || return 1
	while IFS= read -r line || [[ -n $line ]]; do
		if [[ $line == "$key="* ]]; then
			printf '%s\n' "${line#*=}"
			return 0
		fi
	done < "$MARKER_FILE"
	return 1
}

_marker_clear() {
	rm -f "$MARKER_FILE" "$MARKER_FILE.tmp"
}

# --- Safe changes ----------------------------------------------------------
# A change to an install runs between _txn_begin and _txn_commit. It is kept when no critical check
# got worse, and undone from the backup when one did, when a step fails and when the run is
# interrupted.

TXN_ACTIVE=0
TXN_ACTION=""
TXN_MODE=0
TXN_BUILD=0
TXN_BASELINE=""
TXN_BASELINE_OK=0
# Empty until a change begins: a backup taken without one records what _detect found
TXN_SEERR_WAS_ACTIVE=""
TXN_PROXY_WAS_ACTIVE=""
TXN_OMBI_WAS_ENABLED=""
TXN_OMBI_WAS_RUNNING=""
TXN_OMBI_STOPPED=0
# 1 from the moment a change is about to turn Ombi off: the marker then says how to turn it on again
TXN_OMBI_TURNING_OFF=0
# 0 when there was no app folder before a change that builds one: undoing it has none to put back
TXN_APP_BEFORE=1
# 1 while services are stopped for a change that has not started
TXN_STOPPED=0
TXN_LOG_SHOWN=0
ROLLBACK_RUNNING=0
# Where a recovery copied the files its restore would have lost
TXN_KEPT_DIR=""
# The units that ran when the last restore began, each between spaces
TXN_RUNNING_UNITS=""
# 1 after a backup was given up on: nothing later in this run removes ~/seerr.previous
TXN_KEEP_PREVIOUS=0
# The apps whose links the change in progress took out of the settings of a Seerr that is not set
# up, as "Radarr, Sonarr": "" for none. Its backup then holds them, and undoing it puts them back.
TXN_UNLINKED=""
# Left when something fails inside $( ), which ends only that subshell
FAILED_FILE="$BACKUP_ROOT/.failed"

# A subshell cannot end the run: what fails in one is written down, and the change of this run is
# then not kept
_note_failure() {
	[[ $BASHPID != "$$" && (${LOCK_HELD:-0} -eq 1 || ${TXN_ACTIVE:-0} -eq 1) ]] || return 0
	: 2> /dev/null > "$FAILED_FILE"
}

# True when there is a terminal to ask at
_can_ask() {
	[[ -t 0 ]]
}

# Ask a question whose default answer is yes: Enter alone, y or yes. Status 0 for yes, 1 for no and
# 2 when no answer could be read. One whole line is read, as by every question.  $1 = question
_ask_yes() {
	_style_text "$1" "" 2
	printf '  %s [Y/n] ' "$REPLY"
	GAP_OPEN=0
	_read_answer || return 2
	[[ -z $ANSWER || $ANSWER == [yY] || $ANSWER == [yY][eE][sS] ]]
}

# True while a user unit runs or is about to: one that is restarting after a crash counts
_txn_unit_running() {
	case "$(systemctl --user is-active "$1" 2> /dev/null)" in
		active | activating | reloading) return 0 ;;
		*) return 1 ;;
	esac
}

# Write down the units about to be stopped for a backup. Seerr alone is stopped for the backup of a
# change, as the proxy writes nothing that is backed up, and holds its port for as long as it runs.
# $1 = proxy when the proxy is stopped as well, as by an uninstall
_txn_record_stop() {
	local units=""
	[[ $TXN_SEERR_WAS_ACTIVE != "1" ]] || units+="seerr"$'\n'
	[[ ${1:-} != "proxy" || $TXN_PROXY_WAS_ACTIVE != "1" ]] || units+="seerr-proxy"$'\n'
	[[ -n $units ]] || return 0
	mkdir -p "$BACKUP_ROOT" && printf '%s' "$units" > "$STOPPED_FILE"
}

# Start again what was stopped for a change that did not start
_txn_restart_stopped() {
	[[ $TXN_STOPPED -eq 1 ]] || return 0
	TXN_STOPPED=0
	# systemd counts every start, and refuses one once there were too many in the unit's time
	systemctl --user reset-failed seerr.service seerr-proxy.service 2> /dev/null
	if [[ $TXN_SEERR_WAS_ACTIVE == "1" ]]; then
		systemctl --user start seerr 2> /dev/null \
			|| _warn "Could not start Seerr again: run 'systemctl --user start seerr'"
	fi
	# Only an uninstall stops the proxy as well. One that still runs is left as it is by this.
	if [[ $TXN_PROXY_WAS_ACTIVE == "1" ]]; then
		systemctl --user start seerr-proxy 2> /dev/null \
			|| _warn "Could not start the proxy again: run 'systemctl --user start seerr-proxy'"
	fi
	rm -f "$STOPPED_FILE"
}

# Print when a backup was taken  $1 = backup folder
_backup_time() {
	local stamp
	stamp="$(_manifest_get "$1" TIME)"
	if [[ $stamp =~ ^([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})[0-9]{2}$ ]]; then
		printf '%s-%s-%s %s:%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" \
			"${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}"
	else
		printf '%s\n' "${stamp:-an unknown time}"
	fi
}

# Wait for a Seerr that recovery started, so that what is checked next is not one still booting
_recover_wait() {
	_step "Waiting for Seerr to answer..."
	_wait_for_seerr || _warn "Seerr does not answer: see $LOG_DIR/seerr-runtime.log"
}

# A run killed while it had services stopped for its backup had changed nothing yet and left no
# marker. Start the ones it had stopped.
_recover_stopped_units() {
	local unit started=0
	local -a units=()
	[[ -f $STOPPED_FILE ]] || return 0
	while IFS= read -r unit || [[ -n $unit ]]; do
		[[ $unit != "seerr" && $unit != "seerr-proxy" ]] || units+=("$unit")
	done < "$STOPPED_FILE"
	if ((${#units[@]} > 0)); then
		_warn "An earlier run was killed while it had ${units[*]} stopped for a backup: starting again"
		systemctl --user reset-failed seerr.service seerr-proxy.service 2> /dev/null
		for unit in "${units[@]}"; do
			if ! systemctl --user start "$unit"; then
				_warn "Could not start $unit.service: run 'systemctl --user start $unit'"
			elif [[ $unit == "seerr" ]]; then
				started=1
			fi
		done
	fi
	# Only now: a run interrupted before this leaves the record, and the next one starts them. And
	# before the wait: a record left by an interrupt there would have a later run start a Seerr
	# that the user has stopped since.
	rm -f "$STOPPED_FILE"
	[[ $started -eq 0 ]] || _recover_wait
}

# Restore the backup of a change that a killed run left unfinished, and wait for the Seerr it starts.
# An interrupt waits until the restore is done. Exits, with the marker kept, when something could not
# be put back. A backup that cannot be restored at all is given up on.
_recover_restore() {
	local traps rc
	traps="$(trap -p INT TERM HUP)"
	trap '' INT TERM HUP
	_txn_note_running
	_txn_restore_backup keep
	rc=$?
	case "$rc" in
		0) _marker_clear || _warn "Could not remove $MARKER_FILE" ;;
		2) _txn_give_up ;;
		*)
			_txn_restore_failed "$rc"
			_lock_release
			exit 1
			;;
	esac
	trap - INT TERM HUP
	eval "$traps"
	if [[ $rc -eq 2 ]]; then
		BACKUP_DIR=""
		return 0
	fi
	_ok "The backup was restored"
	[[ -z $TXN_KEPT_DIR ]] \
		|| _warn "Files that differed from the backup are in $TXN_KEPT_DIR, as they were before the restore"
	[[ "$(_manifest_get "$BACKUP_DIR" SEERR_ACTIVE)" != "1" ]] || _recover_wait
	_detect
}

# Say that a killed run left Ombi off, with the commands that turn it on again. Nothing is said of
# what is on again by now, and nothing is run.  $1 = what that run recorded: enable, start, both or
# nothing  $2 = what else is said of that run (optional)
_recover_ombi_note() {
	local command
	local -a commands=()
	[[ -n $1 ]] || return 0
	_ombi_state
	for command in $1; do
		case "$command" in
			enable) [[ $OMBI_ENABLED == "1" ]] || commands+=(enable) ;;
			start) [[ $OMBI_ACTIVE == "1" ]] || commands+=(start) ;;
		esac
	done
	((${#commands[@]} > 0)) || return 0
	_warn "An earlier run turned Ombi off${2:+ $2}, and it is still off"
	_info "To turn it on again, use the Swizzin panel, or run:"
	for command in "${commands[@]}"; do
		_info "box $command ombi"
	done
}

# Write down what turns Ombi on again, before the first command that turns it off: what was on
# before this run, as _txn_prepare read it. Nothing is written for an Ombi that was not on. Status 1
# when it could not be written.
_ombi_off_record() {
	local words=""
	[[ ${TXN_OMBI_WAS_ENABLED:-} != "1" ]] || words="enable"
	[[ ${TXN_OMBI_WAS_RUNNING:-} != "1" ]] || words+="${words:+ }start"
	[[ -n $words ]] || return 0
	mkdir -p "$BACKUP_ROOT" 2> /dev/null && printf '%s\n' "$words" 2> /dev/null > "$OMBI_OFF_FILE"
}

# Say what the record of an earlier run holds: that run turned Ombi off and ended with nobody to
# tell. Said once, so the record goes. Needs the lock: without a run that is still going, the record
# is a leftover.  $1 = quiet when Seerr works behind the proxy, where Ombi is meant to be off:
# nothing is said then
_ombi_off_report() {
	local words
	[[ -f $OMBI_OFF_FILE ]] || return 0
	words="$(cat "$OMBI_OFF_FILE" 2> /dev/null)"
	[[ ${1:-} == "quiet" ]] || _recover_ombi_note "$words" "and ended before it could say so"
	rm -f "$OMBI_OFF_FILE" || _warn "Could not remove $OMBI_OFF_FILE"
}

# True when the unfinished change that the marker records is old and Seerr works all the same, with
# somebody there to ask: the marker was written more than an hour ago, this account's seerr service
# is running, and Seerr gives its status at the address in env.conf. Somebody may then have used
# Seerr since, and a restore would take from them what it saved. Everything else is false: a change
# of a moment ago, a Seerr that is down, starting or answers with anything but its status, an age
# or a port that cannot be read, and a run that cannot ask. The address is read as _wait_for_seerr
# reads it, and not by _detect, as the install may be half changed.
_recover_seerr_used_since() {
	local port host
	_can_ask || return 1
	[[ -n "$(find "$MARKER_FILE" -maxdepth 0 -mmin "+$RECOVER_ASK_MINUTES" 2> /dev/null)" ]] || return 1
	[[ "$(systemctl --user is-active seerr 2> /dev/null)" == "active" ]] || return 1
	port="$(_env_conf_get PORT)"
	host="$(_env_conf_get HOST)"
	[[ $port =~ ^[0-9]+$ ]] || return 1
	_chk_fetch --noproxy '*' --max-time 5 "$(_app_url http "${host:-127.0.0.1}" "$port" /api/v1/status)"
	[[ $HTTP_CODE == "200" ]] && _is_status_reply "$HTTP_BODY"
}

# Deal with a run that was killed outright, which leaves its marker. In phase "changing" the change
# or its undoing was not finished, so the backup is restored, before anything reads the half-changed
# install. Only where that change is old and Seerr works all the same is the user asked first
# (_recover_seerr_used_since), and a no leaves everything as it is, with the backup named. In phase
# "started" the user may have used the new state since: it is kept when the critical
# checks pass, and otherwise the user decides. Whenever the change is not kept, an Ombi that the
# killed run turned off is named with the commands that turn it on again. So it is where the user
# keeps a change that left Seerr not working, unless that leaves the install behind the proxy.
# Needs the lock.
# $1 = 1 when the user has set the unfinished change aside: its marker is then left as it is, for
# the change that follows to replace
_recover_killed_run() {
	local name phase action when question answer=2 unit ombi
	# What the proxy of an earlier run was started from is not known to this one
	PROXY_RUNS_FROM=""
	# They hold copies of settings and the database. Under the lock, whatever run made them is gone,
	# with or without a marker.
	_adopt_drop_staged
	_txn_drop_work_files
	if [[ ! -f $MARKER_FILE || ${1:-0} -eq 1 ]]; then
		_recover_interrupted_install
		_recover_stopped_units
		return
	fi
	# The marker says what to do, and its backup records what ran before
	rm -f "$STOPPED_FILE"
	name="$(_marker_get BACKUP)"
	phase="$(_marker_get PHASE)"
	action="$(_marker_get ACTION)"
	ombi="$(_marker_get OMBI_OFF)"
	# The marker says the same as the record of an Ombi that was turned off. What is done about the
	# marker below says it, where it is to be said: once.
	[[ -z $ombi ]] || rm -f "$OMBI_OFF_FILE"
	BACKUP_DIR="$BACKUP_ROOT/$name"
	if [[ -z $name ]] || ! _is_backup "$BACKUP_DIR"; then
		_warn "An earlier change was not finished and its backup is missing"
		# Nothing records what ran before that change, so an enabled unit that is down is named
		TXN_RUNNING_UNITS=""
		for unit in seerr seerr-proxy; do
			! systemctl --user is-enabled --quiet "$unit" 2> /dev/null || TXN_RUNNING_UNITS+=" $unit "
		done
		_txn_give_up
		BACKUP_DIR=""
		_recover_interrupted_install
		_recover_ombi_note "$ombi"
		return 0
	fi
	TXN_BUILD="$(_marker_get BUILD)"
	when="$(_backup_time "$BACKUP_DIR")"

	if [[ $phase != "started" ]]; then
		if _recover_seerr_used_since; then
			question="An earlier change ($action, $when) was interrupted and never finished, but Seerr runs and answers."
			question+=" A restore puts back what was there before that change, and copies aside what Seerr has saved since."
			question+=" Without it, Seerr stays as that change left it."
			_ask_yes "$question Restore the backup from before it?"
			case $? in
				0) ;;
				1)
					_marker_clear || _warn "Could not remove $MARKER_FILE"
					_info "Nothing was restored. The backup from before that change is in $BACKUP_DIR"
					# What that run turned off of Ombi is recorded nowhere else by now. The run goes
					# on and says it, unless Seerr works behind the proxy (_ombi_off_report).
					[[ -z $ombi ]] || { mkdir -p "$BACKUP_ROOT" && printf '%s\n' "$ombi" > "$OMBI_OFF_FILE"; } 2> /dev/null
					return 0
					;;
				*) _fail "An earlier change ($action, $when) was interrupted, and no answer could be read. Run this script again to decide about $BACKUP_DIR. Nothing was changed." ;;
			esac
		fi
		_warn "An earlier change ($action) was interrupted: restoring the backup from $when"
		_recover_restore
		# Given up on: a build that was killed is then still in the app folder
		[[ -n $BACKUP_DIR ]] || _recover_interrupted_install
		_recover_ombi_note "$ombi"
		return 0
	fi

	# A healthy Seerr that is still starting must not be taken for a broken one
	! _txn_unit_running seerr || _recover_wait
	_detect
	_run_checks "$DET_MODE" full
	if _checks_critical_ok; then
		_marker_clear || _warn "Could not remove $MARKER_FILE"
		_txn_remove_previous
		_info "An earlier change ($action, $when) was not finished. Seerr works, so it is kept as it is"
		return 0
	fi
	_txn_print_problems
	# No point in asking about a backup that cannot be restored
	if ! _txn_backup_usable; then
		_txn_give_up
		BACKUP_DIR=""
		_recover_interrupted_install
		_recover_ombi_note "$ombi"
		return 0
	fi
	question="The last change ($action, $when) was not finished and Seerr is not working."
	if _can_ask; then
		_ask_yes "$question Restore the backup from before it?"
		answer=$?
	fi
	# Without an answer nothing is decided, and the marker stays for the next run
	case "$answer" in
		0)
			_recover_restore
			_recover_ombi_note "$ombi"
			;;
		1)
			_marker_clear || _warn "Could not remove $MARKER_FILE"
			_info "Nothing was restored. The backup from before that change is in $BACKUP_DIR"
			# The install stays as that run left it, and so does the Ombi it turned off, which its
			# record says and which is recorded nowhere else by now. Behind the proxy Ombi is meant
			# to be off: nothing is said there.
			[[ $DET_MODE -eq 1 ]] || _recover_ombi_note "$ombi"
			;;
		*) _fail "$question Run this script in a terminal to decide about $BACKUP_DIR. Nothing was changed." ;;
	esac
}

# Everything before the first change: take the lock, deal with an earlier run that was not finished,
# and read and check the install. An install this script does not manage is refused.
# $1 = action  $2 = the mode the install is being moved to (0|1)  $3 = 1 when the user has set an
# unfinished earlier change aside, which is then not dealt with
_txn_prepare() {
	TXN_ACTION="$1" TXN_MODE="$2"
	TXN_ACTIVE=0 TXN_BUILD=0 TXN_STOPPED=0 TXN_OMBI_STOPPED=0 ROLLBACK_RUNNING=0
	TXN_SEERR_WAS_ACTIVE="" TXN_PROXY_WAS_ACTIVE=""
	_lock_acquire
	case $? in
		0) ;;
		2) _fail "The lock file $LOCK_FILE could not be created: check that $BACKUP_ROOT can be written to and is on a filesystem with hard links. Nothing was changed." ;;
		3) _fail "$(_lock_no_start_time)" ;;
		*) _fail "Another copy of seerr.sh is changing this install. Try again when it has finished." ;;
	esac
	rm -f "$FAILED_FILE"
	_recover_killed_run "${3:-0}"
	TXN_BUILD=0
	_detect
	# Whether or not anything counts as installed: data that cannot be read can look like none
	_refuse_other_data_dir
	_ombi_state
	TXN_OMBI_WAS_ENABLED="$OMBI_ENABLED" TXN_OMBI_WAS_RUNNING="$OMBI_ACTIVE"
	_run_checks "$DET_MODE" full
	TXN_BASELINE="$(_checks_snapshot)"
	TXN_BASELINE_OK=0
	! _checks_critical_ok || TXN_BASELINE_OK=1
	# An earlier run that turned Ombi off and could tell nobody. Behind a proxy that works, Ombi is
	# meant to be off.
	if [[ $DET_INSTALLED -eq 1 && $DET_MODE -eq 1 && $TXN_BASELINE_OK -eq 1 ]]; then
		_ombi_off_report quiet
	else
		_ombi_off_report
	fi
}

# A build moves the app to ~/seerr.previous, and undoing it puts that folder back. So a copy left
# there by an earlier run has to go first. One that holds data, or that this run has to keep, is
# kept under another name. TXN_PREVIOUS_MOVED_TO is where it is then, for what is said of it, and ""
# when it was removed or there was none: a folder kept earlier in the same second has the name
# already, and mv then puts this one inside it.
TXN_PREVIOUS_MOVED_TO=""
_txn_clear_previous() {
	local kept holds place
	TXN_PREVIOUS_MOVED_TO=""
	if [[ ! -e $SEERR_PREVIOUS_DIR && ! -L $SEERR_PREVIOUS_DIR ]]; then
		TXN_KEEP_PREVIOUS=0
		return 0
	fi
	_data_state "$SEERR_PREVIOUS_DIR/config" > /dev/null
	holds=$?
	if [[ $holds -ne 1 || $TXN_KEEP_PREVIOUS -eq 1 ]]; then
		kept="$SEERR_PREVIOUS_DIR.kept-$(date +%Y%m%d-%H%M%S)"
		place="$kept"
		[[ ! -d $kept ]] || place="$kept/${SEERR_PREVIOUS_DIR##*/}"
		if ! mv "$SEERR_PREVIOUS_DIR" "$kept"; then
			_warn "Could not move $SEERR_PREVIOUS_DIR to $kept"
			return 1
		fi
		TXN_PREVIOUS_MOVED_TO="$place"
		if [[ $holds -ne 1 ]]; then
			_warn "An older install with its own settings or database was moved to $place"
		else
			_warn "The app folder from before was moved to $place"
		fi
	elif ! rm -rf "$SEERR_PREVIOUS_DIR"; then
		_warn "Could not remove $SEERR_PREVIOUS_DIR"
		return 1
	fi
	# What the build puts there now is an old copy like any other
	TXN_KEEP_PREVIOUS=0
}

# True when ~/seerr is a build that was not finished: the file in which a build says so is still in
# it. Nothing else counts. An install made by the base script has no committag.json, and an older
# version of this script left ~/seerr.previous behind after every update: both are whole installs.
_app_unfinished() {
	[[ -e $BUILD_FLAG || -L $BUILD_FLAG ]]
}

# The line by which the proxy's unit of an earlier version of this script had systemd start Seerr
# whenever it starts the proxy
PROXY_WANTS_SEERR='^Wants=seerr\.service[[:space:]]*$'

# Take that line out of a proxy's unit that still has it, and have systemd read the unit again. The
# proxy now runs on while Seerr is stopped for a backup or a restore: with the line, a proxy that
# failed in that time and was started again by systemd would have Seerr started under the backup.
# The proxy is not started again for it: the line says nothing of how it runs. Status 0: the unit
# has no such line, or has none any more. 1: the unit could not be written, and is as it was.
# 2: the line is out, and systemd could not be made to read the unit again.
_proxy_unit_drop_wants() {
	local unit="$SYSTEMD_DIR/seerr-proxy.service" work
	[[ -f $unit && ! -L $unit ]] || return 0
	grep -qE "$PROXY_WANTS_SEERR" "$unit" 2> /dev/null || return 0
	work="$(mktemp "$unit.XXXXXX" 2> /dev/null)" || return 1
	if ! { sed -E "/$PROXY_WANTS_SEERR/d" "$unit" > "$work" && chmod --reference="$unit" "$work" \
		&& mv -f "$work" "$unit"; } 2> /dev/null; then
		rm -f "$work"
		return 1
	fi
	systemctl --user daemon-reload 2> /dev/null || return 2
	_info "seerr-proxy.service no longer has systemd start Seerr together with the proxy: the line Wants=seerr.service, which an earlier version of this script wrote, was taken out. The proxy was not started again for it."
}

# Stop what the change needs stopped, back up, and record the change as in progress. Needs _detect:
# what it found before the stop describes the install.  $1 = full|settings  $2 = 1 for a build
_txn_begin() {
	local kind="$1"
	TXN_BUILD="$2"
	TXN_UNLINKED=""
	# What is written into a build that was not finished goes with it when the app folder from
	# before is put back. A build replaces the app folder, so only a change without one is refused.
	if [[ $TXN_BUILD -ne 1 ]] && _app_unfinished; then
		_fail "$SEERR_DIR holds a build that was not finished. Run \"Reinstall / Update\" first, which builds the app again. Nothing was changed."
	fi
	# Before Seerr is stopped, and before the backup is made: the unit in the backup is then the one
	# without the line, so a change that is undone does not put the line back
	_proxy_unit_drop_wants
	case $? in
		0) ;;
		1) _fail "The line Wants=seerr.service could not be taken out of $SYSTEMD_DIR/seerr-proxy.service: with it, systemd can start Seerr while it is stopped for this change. Nothing was changed." ;;
		*) _fail "systemd could not be made to read seerr-proxy.service again (systemctl --user daemon-reload failed), so it can still start Seerr together with the proxy. The line Wants=seerr.service was taken out of $SYSTEMD_DIR/seerr-proxy.service, and nothing else was changed." ;;
	esac
	# Data in the app folder is carried over by any change, so the database has to be in the backup
	[[ $DET_LEGACY_HAS_DATA -ne 1 ]] || kind=full

	TXN_SEERR_WAS_ACTIVE=0 TXN_PROXY_WAS_ACTIVE=0
	! _txn_unit_running seerr || TXN_SEERR_WAS_ACTIVE=1
	! _txn_unit_running seerr-proxy || TXN_PROXY_WAS_ACTIVE=1
	# The proxy is not stopped for a change: it is started again where the change gives it other
	# files than the ones it runs from now (_proxy_up)
	_proxy_note_running

	if [[ $kind == "full" ]]; then
		# The flag first: an interrupt between the two must not leave a record of units that were
		# never stopped
		TXN_STOPPED=1
		if ! _txn_record_stop; then
			TXN_STOPPED=0
			_fail "Could not write $STOPPED_FILE. Nothing was changed."
		fi
		_step "Stopping Seerr to back up its data..."
		# The unit may not exist: what counts is whether Seerr is stopped afterwards. The proxy goes
		# on running: it writes nothing that is backed up, and while it is down its port is free for
		# another account of the host to listen on.
		systemctl --user stop seerr 2> /dev/null
		if ! _seerr_is_stopped; then
			_txn_restart_stopped
			_fail "Seerr could not be stopped. Nothing was changed."
		fi
	fi
	if ! _backup_create "$TXN_ACTION" "$kind"; then
		_txn_restart_stopped
		_fail "Could not make a backup. Nothing was changed."
	fi
	if [[ $TXN_BUILD -eq 1 ]] && ! _txn_clear_previous; then
		_txn_restart_stopped
		_fail "Could not clear the way for a new build. Nothing was changed."
	fi

	# Set first, so that nothing falls between the marker and the flag
	TXN_ACTIVE=1
	if ! _marker_write changing; then
		TXN_ACTIVE=0
		_txn_restart_stopped
		_fail "Could not record the change in $MARKER_FILE. Nothing was changed."
	fi
	TXN_STOPPED=0
	# The marker has taken over
	rm -f "$STOPPED_FILE"
}

# Remove the working copies of settings.json that a change left beside it: they hold API keys. Only
# files with the name this script gives its own (WORK_PREFIX) are removed. Whatever else is there,
# a copy the user made under any name for instance, is never touched. Needs the lock: a work file
# found then belongs to no run that is still going.
_txn_drop_work_files() {
	local file
	[[ -d $CONFIG_DIR ]] || return 0
	for file in "$CONFIG_DIR/$WORK_PREFIX"*; do
		[[ -f $file && ! -L $file ]] || continue
		rm -f "$file" || _warn "Could not remove $file, which can hold API keys"
	done
	# The copy of a backup's database (_sqlite_copy), the one folder that has such a name
	for file in "$CONFIG_DIR/${WORK_PREFIX}db."*; do
		[[ -d $file && ! -L $file ]] || continue
		rm -rf "$file" || _warn "Could not remove $file, which holds a copy of Seerr's database"
	done
}

# Print every check that is a problem, with its fix
_txn_print_problems() {
	local i
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		[[ ${CHK_STATE[i]} == "problem" ]] || continue
		_warn "${CHK_ID[i]}: ${CHK_DETAIL[i]}"
		_info "Fix: ${CHK_FIX[i]}"
	done
}

# Say which settings differ from the backup: names only, never a value  $1 = backup folder
_settings_changed_names() {
	local part old now="$CONFIG_DIR/settings.json" names
	part="$(_manifest_get "$1" DATA_IN_USE)"
	[[ $part == "app-config" ]] || part="config-home"
	old="$1/$part/settings.json"

	if cmp -s "$old" "$now" || [[ ! -e $old && ! -e $now ]]; then
		_info "settings.json was not changed"
		return 0
	fi
	if ! { _settings_valid "$now" && { [[ ! -e $old ]] || _settings_valid "$old"; }; }; then
		_warn "settings.json could not be compared with the backup"
		return 1
	fi
	# Both are read from a pipe: they hold API keys, so neither goes on a command line
	if ! names="$({ if [[ -e $old ]]; then cat "$old"; else printf '{}\n'; fi && cat "$now"; } | jq -rs "$JQ_PATH_NAME"'
        def changed($a; $b; $path):
            if $a == $b then empty
            elif ($a | type) == "object" and ($b | type) == "object" then
                ((($a | keys) + ($b | keys)) | unique)[] as $k
                | changed($a[$k]; $b[$k]; $path + [$k])
            elif ($a | type) == "array" and ($b | type) == "array" then
                range(0; [($a | length), ($b | length)] | max) as $i
                | if $a[$i] == $b[$i] then empty else $path + [$i] end
            else $path
            end;
        [changed(.[0]; .[1]; []) | path_name] | join(", ")' 2> /dev/null)"; then
		_warn "settings.json could not be compared with the backup"
		return 1
	fi
	if [[ -z $names ]]; then
		_info "settings.json was not changed"
	else
		_info "Changed in settings.json: $names"
	fi
}

# Remove the app folder that was moved aside, unless it holds settings or a database that is neither
# in the data folder nor in the backup of this change
_txn_remove_previous() {
	local data="$SEERR_PREVIOUS_DIR/config" rel
	[[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]] || return 0
	if [[ $TXN_KEEP_PREVIOUS -eq 1 ]]; then
		_warn "$SEERR_PREVIOUS_DIR was kept, as an earlier backup could not be restored"
		return 1
	fi
	for rel in "${ADOPT_FILES[@]}"; do
		[[ -f "$data/$rel" ]] || continue
		! cmp -s "$data/$rel" "$CONFIG_DIR/$rel" || continue
		[[ -z $BACKUP_DIR ]] || ! cmp -s "$data/$rel" "$BACKUP_DIR/app-config/$rel" || continue
		_warn "$SEERR_PREVIOUS_DIR was kept: $data/$rel has no other copy"
		return 1
	done
	if ! rm -rf "$SEERR_PREVIOUS_DIR"; then
		_warn "Could not remove $SEERR_PREVIOUS_DIR"
		return 1
	fi
}

# Keep the change: tidy up and say what is left to do
_txn_finish() {
	# Read before _adopt_finish, which clears both once it has said what became of the old data
	local adopting="$ADOPT_RENAME_TO" set_aside="$ADOPT_NOT_USED_BY_CHOICE" unlinked="$TXN_UNLINKED"
	# Decided: from here on an interrupt must not undo a change that passed its checks
	TXN_ACTIVE=0
	TXN_UNLINKED=""
	# A setup that was set aside because the user chose so is soon in this backup alone. The backup is
	# marked now that the change is kept, so a change that this run undoes leaves an ordinary backup.
	# It is marked before the record of the change is removed: a run that is killed in between leaves
	# that record, the next run keeps a Seerr that works, and the backup of its setup says so already.
	# And before anything is said of the backup or any backup is removed.
	if [[ $set_aside -eq 1 ]] && ! _backup_mark_set_aside "$BACKUP_DIR"; then
		_warn "Could not record in $BACKUP_DIR/manifest that this backup holds the setup that was set aside." \
			"It is removed like any other backup once three newer ones have been taken: copy the folder elsewhere to keep the setup."
	fi
	# The same for the backup of a change that took the links to the apps out of the settings: what
	# was chosen for the apps in Seerr is in this backup alone from now on. Marked at the same point
	# and for the same reasons, so a change that is undone, which puts the links back, leaves an
	# ordinary backup as well.
	if [[ -n $unlinked ]] && ! _backup_mark_links_taken_out "$BACKUP_DIR"; then
		_warn "Could not record in $BACKUP_DIR/manifest that this backup holds the links to the apps that were taken out." \
			"It is removed like any other backup once three newer ones have been taken: copy the folder elsewhere to keep what was chosen for the apps."
	fi
	_marker_clear || _warn "Could not remove $MARKER_FILE"
	# Where this change turned Ombi off, Ombi is meant to stay off
	rm -f "$OMBI_OFF_FILE"
	# Nothing that held a copy of the settings or the database is left lying about
	_adopt_drop_staged
	_txn_drop_work_files
	# A failure here says so itself and does not undo the change. After a build the old data
	# folder is in the app folder that was moved aside.
	if [[ $TXN_BUILD -eq 1 && -d "$SEERR_PREVIOUS_DIR/config" ]]; then
		_adopt_finish "$SEERR_PREVIOUS_DIR/config"
	else
		_adopt_finish
	fi
	_txn_remove_previous
	# The legacy folder has moved, so what the checks said about it is out of date
	if [[ -n $adopting ]]; then
		_detect
		_run_checks "$TXN_MODE" full
	fi
	! _checks_critical_ok || _backup_prune
	_txn_print_problems
	if [[ $set_aside -eq 1 ]]; then
		# The settings of the backup are those that were set aside: the new ones are no change of them
		_info "settings.json is new, as Seerr starts anew"
	else
		_settings_changed_names "$BACKUP_DIR"
	fi
	_lock_release
}

# Called once the change is made and the services are started: keep it, or undo it
_txn_commit() {
	local failed
	# A rollback or a failure inside $( ) ended only that subshell. The run has gone on since, so the
	# backup is restored, again when that subshell did it already.
	if [[ -e $FAILED_FILE ]]; then
		rm -f "$FAILED_FILE"
		_rollback "a step of the change failed"
	fi
	_marker_write started || _rollback "the change could not be recorded"
	_step "Waiting for Seerr to answer..."
	_wait_for_seerr
	_detect
	_run_checks "$TXN_MODE" full
	failed="$(_checks_failed_since "$TXN_BASELINE")"
	# After a build, no answer is a failure whatever the state was before
	if [[ $TXN_BUILD -eq 1 && "$(_chk_state answers)" != "pass" ]] && ! _has_line "$failed" answers; then
		failed+="${failed:+$'\n'}answers"
	fi
	[[ -z $failed ]] || _rollback "these checks failed after the change: ${failed//$'\n'/, }"
	_txn_finish
}

# Put the app folder of before a build back. A new build that holds data is kept under another name.
_txn_restore_app() {
	local aside
	[[ -d $SEERR_PREVIOUS_DIR ]] || return 0
	_step "Putting the previous Seerr build back..."
	if [[ -e $SEERR_DIR || -L $SEERR_DIR ]]; then
		_data_state "$SEERR_DIR/config" > /dev/null
		if [[ $? -eq 1 ]]; then
			rm -rf "$SEERR_DIR"
		else
			aside="$SEERR_DIR.failed-$(date +%Y%m%d-%H%M%S)"
			! mv "$SEERR_DIR" "$aside" \
				|| _warn "The new build holds settings or a database, so it was moved to $aside"
		fi
	fi
	# mv would put the folder inside one that is still there
	if [[ -e $SEERR_DIR || -L $SEERR_DIR ]] || ! mv "$SEERR_PREVIOUS_DIR" "$SEERR_DIR"; then
		_warn "Could not put the previous build back: it is still at $SEERR_PREVIOUS_DIR"
		return 1
	fi
}

# True when the backup in BACKUP_DIR can be restored: it names its parts and holds all of them
_txn_backup_usable() {
	local parts
	if ! { _is_backup "$BACKUP_DIR" && parts="$(_backup_parts "$BACKUP_DIR")"; }; then
		_warn "The manifest of $BACKUP_DIR is damaged or missing"
		return 1
	fi
	_backup_is_complete "$BACKUP_DIR" "$parts"
}

# Seerr may have run since the change was interrupted, so a data file that the restore would replace
# or remove, and that differs from the backup's copy, is first copied to a dated folder. A database,
# its -wal and its -shm are one set, as a journal is useless without its database: when one differs,
# all that exist are copied. The folder is not a backup, and nothing removes it; one that holds these
# very copies already is used again. Sets TXN_KEPT_DIR. Status 1 when a copy could not be made.
_txn_keep_current() {
	local parts absent part rel folder src dest stored dir stamp n=2 i differs database
	local -a sources=() names=() set_sources=() set_names=()
	parts="$(_backup_parts "$BACKUP_DIR")" || return 1
	absent="$(_manifest_absent "$BACKUP_DIR")"
	while read -r part _; do
		case "$part" in
			config-home) folder="$CONFIG_DIR" ;;
			app-config)
				folder="$LEGACY_CONFIG_DIR"
				# After a build the old data is in the app folder that was moved aside
				[[ $TXN_BUILD != "1" || ! -d $SEERR_PREVIOUS_DIR ]] || folder="$SEERR_PREVIOUS_DIR/config"
				;;
			*) continue ;;
		esac
		database=0 set_sources=() set_names=()
		for rel in "${ADOPT_FILES[@]}"; do
			src="$folder/$rel" stored="$BACKUP_DIR/$part/$rel" differs=0
			# What a killed restore had set aside is still the current file
			[[ -e $src || -L $src || ! -f "$src.restore-old" ]] || src="$src.restore-old"
			_path_state "$src"
			case $? in
				0)
					[[ -f $src ]] || continue
					# A file the backup neither holds nor lists as absent is left alone by the restore
					if [[ -f $stored ]]; then
						cmp -s "$src" "$stored" || differs=1
					elif _has_line "$absent" "$part/$rel"; then
						differs=1
					fi
					# What a killed carry-over put here is the app folder's file, which the backup holds
					[[ $part != "config-home" ]] || ! cmp -s "$src" "$BACKUP_DIR/app-config/$rel" || differs=0
					if [[ $rel == db/* ]]; then
						set_sources+=("$src") set_names+=("$part/$rel")
					elif [[ $differs -eq 1 ]]; then
						sources+=("$src") names+=("$part/$rel")
					fi
					;;
				1) [[ ! -f $stored ]] || differs=1 ;;
				*)
					_warn "Could not read $src"
					return 1
					;;
			esac
			[[ $rel != db/* || $differs -eq 0 ]] || database=1
		done
		if [[ $database -eq 1 ]]; then
			sources+=(${set_sources[@]+"${set_sources[@]}"})
			names+=(${set_names[@]+"${set_names[@]}"})
		fi
	done <<< "$parts"
	((${#sources[@]} > 0)) || return 0

	# A restore that fails is tried again by every run, which must not fill the disk with copies
	for dir in "$BACKUP_ROOT"/replaced-*; do
		[[ -d $dir && ! -L $dir ]] || continue
		for ((i = 0; i < ${#sources[@]}; i++)); do
			cmp -s "${sources[i]}" "$dir/${names[i]}" || continue 2
		done
		TXN_KEPT_DIR="$dir"
		return 0
	done

	stamp="$(date +%Y%m%d-%H%M%S)"
	dir="$BACKUP_ROOT/replaced-$stamp"
	while [[ -e $dir || -L $dir ]]; do
		dir="$BACKUP_ROOT/replaced-$stamp-$n"
		n=$((n + 1))
	done
	for ((i = 0; i < ${#sources[@]}; i++)); do
		src="${sources[i]}" dest="$dir/${names[i]}"
		if ! { (umask 077 && mkdir -p "${dest%/*}") && cp -p "$src" "$dest" && chmod 600 "$dest" \
			&& cmp -s "$src" "$dest"; }; then
			_warn "Could not copy $src to $dest"
			_remove_partial "$dir"
			return 1
		fi
	done
	TXN_KEPT_DIR="$dir"
}

# Return the install to what the backup in BACKUP_DIR recorded: the app folder after a build, every
# tracked file, then the services. $1 = keep, in a recovery: first copy aside the data files that the
# restore would lose. Status 0: all of it was restored. 1: not all of it, and nothing was started.
# 2: the backup cannot be restored, and nothing was touched. 3: a service did not stop, so nothing was
# restored. 4: nothing was restored, as a file could not be copied aside.
_txn_restore_backup() {
	local keep="${1:-}" pair unit key rc=0 proxy_stays=0
	TXN_KEPT_DIR=""
	_txn_backup_usable || return 2
	# A proxy that ran before the change goes on running through the restore, and is started again
	# below where the files that are put back are not the ones it runs from: stopped, it would leave
	# its port free for another account of the host. It writes nothing that is restored. One that
	# did not run before the change is stopped with Seerr.
	[[ "$(_manifest_get "$BACKUP_DIR" PROXY_ACTIVE)" != "1" ]] || proxy_stays=1
	# A proxy that runs on must not have systemd start Seerr under the restore: its unit can be one
	# that a backup of an earlier version put back
	if [[ $proxy_stays -eq 1 ]]; then
		_quietly _proxy_unit_drop_wants
		case $? in
			0) ;;
			1) _warn "The line Wants=seerr.service could not be taken out of $SYSTEMD_DIR/seerr-proxy.service: with it, systemd can start Seerr together with the proxy while Seerr is stopped for the restore." ;;
			*) _warn "systemd could not be made to read seerr-proxy.service again (systemctl --user daemon-reload failed), so it can still start Seerr together with the proxy while Seerr is stopped for the restore. The line Wants=seerr.service was taken out of $SYSTEMD_DIR/seerr-proxy.service." ;;
		esac
	fi
	[[ $proxy_stays -eq 1 ]] || systemctl --user stop seerr-proxy 2> /dev/null
	systemctl --user stop seerr 2> /dev/null
	# A running program could write the changed state back over the restored one
	_seerr_is_stopped || return 3
	[[ $proxy_stays -eq 1 ]] || _unit_is_stopped seerr-proxy || return 3
	if [[ $keep == "keep" ]]; then
		_txn_keep_current || return 4
	fi

	if [[ $TXN_BUILD == "1" ]] && ! _txn_restore_app; then
		# The new build is then still in place, and its data folder was not copied aside
		[[ $keep != "keep" ]] || return 1
		rc=1
	fi
	# Disabled while the unit file is there: restoring removes one that the change created
	for pair in seerr:SEERR seerr-proxy:PROXY; do
		unit="${pair%:*}" key="${pair#*:}"
		[[ -f "$SYSTEMD_DIR/$unit.service" && "$(_manifest_get "$BACKUP_DIR" "${key}_ENABLED")" != "1" ]] \
			|| continue
		systemctl --user disable "$unit" > /dev/null 2>&1 || _warn "Could not disable $unit.service"
	done
	_backup_restore_all "$BACKUP_DIR" || rc=1
	[[ $rc -eq 0 ]] || return 1

	systemctl --user daemon-reload || _warn "systemctl --user daemon-reload failed"
	# A unit that crashed over and over is refused a start until this. It fails for a unit that did not.
	systemctl --user reset-failed seerr.service seerr-proxy.service 2> /dev/null
	for pair in seerr:SEERR seerr-proxy:PROXY; do
		unit="${pair%:*}" key="${pair#*:}"
		[[ -f "$SYSTEMD_DIR/$unit.service" ]] || continue
		if [[ "$(_manifest_get "$BACKUP_DIR" "${key}_ENABLED")" == "1" ]]; then
			systemctl --user enable "$unit" > /dev/null 2>&1 || _warn "Could not enable $unit.service"
		fi
		[[ "$(_manifest_get "$BACKUP_DIR" "${key}_ACTIVE")" == "1" ]] || continue
		if [[ $unit == "seerr-proxy" ]]; then
			# Left running where it runs from these very files, and started again otherwise
			_proxy_up || _warn "Could not start $unit.service"
		else
			systemctl --user start "$unit" || _warn "Could not start $unit.service"
		fi
	done
}

# Remember which units run before a restore stops them
_txn_note_running() {
	local unit
	TXN_RUNNING_UNITS=""
	for unit in seerr seerr-proxy; do
		! _txn_unit_running "$unit" || TXN_RUNNING_UNITS+=" $unit "
	done
}

# Name each unit that is down now, and ran before the change or until the restore stopped it, with
# the command that starts it
_txn_name_stopped() {
	local pair unit key before
	for pair in seerr:SEERR seerr-proxy:PROXY; do
		unit="${pair%:*}" key="${pair#*:}"
		before="TXN_${key}_WAS_ACTIVE"
		[[ $TXN_RUNNING_UNITS == *" $unit "* || ${!before} == "1" ||
			"$(_manifest_get "$BACKUP_DIR" "${key}_ACTIVE")" == "1" ]] || continue
		_unit_is_stopped "$unit" || continue
		_info "$unit.service is stopped. To start it: systemctl --user start $unit"
	done
}

# A backup that cannot be restored would block every later change and stop Seerr each time, so the
# change is no longer recorded and the services are left as they are
_txn_give_up() {
	_warn "The backup in $BACKUP_DIR cannot be restored, so nothing was restored and the services were left as they are"
	_info 'The install may be half changed: run "Reinstall / Update" if Seerr does not work.'
	_txn_name_stopped
	if [[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]]; then
		TXN_KEEP_PREVIOUS=1
		_info "An app folder from before is in $SEERR_PREVIOUS_DIR: it may be the last one that worked"
	fi
	if _marker_clear; then
		_info "The record of the unfinished change, $MARKER_FILE, was removed"
	else
		_warn "Could not remove $MARKER_FILE"
	fi
}

# What to say when a backup was not put back  $1 = the status of _txn_restore_backup
_txn_restore_failed() {
	case "$1" in
		3) _warn "Seerr or the proxy could not be stopped, so nothing was restored" ;;
		4) _warn "The current files could not be copied aside, so nothing was restored" ;;
		*)
			# A proxy that ran before the change was not stopped for the restore
			if _unit_is_stopped seerr-proxy; then
				_warn "Not everything could be put back, so Seerr and the proxy were not started. The cause is named above"
			else
				_warn "Not everything could be put back, so Seerr was not started. The proxy still runs, and the files it runs from may be those of the change. The cause is named above"
			fi
			;;
	esac
	_txn_name_stopped
	_info "The backup from before the change is in $BACKUP_DIR"
	[[ -z $TXN_KEPT_DIR ]] || _info "The files as they were before the restore are in $TXN_KEPT_DIR"
	_info "The change is still recorded in $MARKER_FILE"
	_info 'Fix what is named above, then run this script again or use "Restore Backup".'
}

# A rollback that fails leaves Ombi off, so say so when this run turned it off
_txn_ombi_left_off() {
	[[ $TXN_OMBI_STOPPED -eq 1 ]] || return 0
	_warn "This action turned Ombi off, and it is still off"
	_info "To turn it on again, use the Swizzin panel, or run:"
	_info "box enable ombi"
	_info "box start ombi"
}

# Offer to turn Ombi on again when this change turned it off and it was on before. A state that
# could not be read before is left alone. Once the question was answered at a terminal, either way,
# the user knows that Ombi is off, and the record of it goes. It stays when nothing was asked or no
# answer could be read: the commands are then printed where nobody may be reading, and the next run
# says them again.
_txn_offer_ombi() {
	local command answer=2
	local -a commands=()
	[[ $TXN_OMBI_STOPPED -eq 1 ]] || return 0
	[[ "$(_manifest_get "$BACKUP_DIR" OMBI_ENABLED)" != "1" ]] || commands+=(enable)
	[[ "$(_manifest_get "$BACKUP_DIR" OMBI_RUNNING)" != "1" ]] || commands+=(start)
	((${#commands[@]} > 0)) || return 0

	if [[ ${ROLLBACK_INTERACTIVE:-1} -eq 1 ]] && _can_ask; then
		_ask_yes "Ombi was on before this action. Turn it on again?"
		answer=$?
		[[ $answer -eq 2 ]] || rm -f "$OMBI_OFF_FILE"
	fi
	if [[ $answer -eq 0 ]]; then
		for command in "${commands[@]}"; do
			_host_box "$command" ombi || _warn "'box $command ombi' failed"
		done
		return
	fi
	_info "Ombi was on before this action. To turn it on again:"
	for command in "${commands[@]}"; do
		_info "box $command ombi"
	done
}

# After a build has been undone where there was no app folder before it: there was none to put back,
# so the build that failed is still in ~/seerr, where the next run would take it for the installed
# version. It is moved aside, never removed, and never from under a Seerr that runs from it.
_txn_failed_build_aside() {
	local stamp aside n=2
	[[ $TXN_BUILD == "1" && ${TXN_APP_BEFORE:-1} == "0" ]] || return 0
	[[ -d $SEERR_DIR && ! -L $SEERR_DIR ]] || return 0
	if ! _seerr_is_stopped; then
		_warn "The build that failed is still in $SEERR_DIR, as Seerr is running from it"
		return 1
	fi
	stamp="$(date +%Y%m%d-%H%M%S)"
	aside="$SEERR_DIR.failed-$stamp"
	while [[ -e $aside || -L $aside ]]; do
		aside="$SEERR_DIR.failed-$stamp-$n"
		n=$((n + 1))
	done
	if ! mv "$SEERR_DIR" "$aside"; then
		_warn "Could not move the build that failed out of $SEERR_DIR"
		return 1
	fi
	_warn "There was no app folder before this change, so the build that failed was moved to $aside"
}

# Print the apps whose links are in Seerr's settings once more, as "Radarr, Sonarr", now that a
# change which had taken them out is undone: read from the settings that were put back, so that
# nothing is said that is not so. Nothing where this change took no link out, and where the
# settings in use hold none, say that Seerr is set up or cannot be read. Needs _detect.
_txn_links_put_back() {
	local file
	[[ -n $TXN_UNLINKED ]] || return 0
	case "$DET_DATA_KIND" in
		home | legacy) ;;
		*) return 0 ;;
	esac
	file="$DET_DATA_DIR/settings.json"
	_settings_not_set_up "$file" || return 0
	_settings_linked_apps "$file" 2> /dev/null || true
}

# Undo the change in progress and exit with an error. Links to the apps that the change had taken
# out of a Seerr that is not set up are back with the rest, which is said: whoever signs in to that
# Seerr first holds their keys.  $1 = why
_rollback() {
	local reason="$1" mode depth=full rc links=""
	ROLLBACK_RUNNING=1
	_note_failure
	# A second interrupt must not stop this half way
	trap '' INT TERM HUP PIPE
	_warn "Undoing the change: $reason"

	# The change counts as unfinished again from here: a run killed during the restore is completed by
	# the next one, not judged by whether Seerr happens to answer then
	_marker_write changing
	_adopt_drop_staged
	_txn_drop_work_files
	_txn_note_running
	_txn_restore_backup
	rc=$?
	if [[ $rc -ne 0 ]]; then
		TXN_ACTIVE=0
		if [[ $rc -eq 2 ]]; then
			_txn_give_up
		else
			# The marker stays, so that the next run sees the unfinished work
			_txn_restore_failed "$rc"
		fi
		_txn_ombi_left_off
		_lock_release
		exit 1
	fi
	# Before the marker goes: a run killed here does the restore again, and nothing is lost by that
	_txn_failed_build_aside
	# Cleared before the question: a prompt left open over a reboot must not have the next run restore
	# over what Seerr has written since
	_marker_clear || _warn "Could not remove $MARKER_FILE"
	TXN_ACTIVE=0
	_txn_offer_ombi
	_action_route_note
	_lock_release
	# Nothing is left that an interrupt could damage, and the wait below can take minutes. These are
	# the traps the script sets at its start.
	trap 'exit 130' INT
	trap 'exit 143' TERM
	trap - HUP PIPE

	mode="$(_manifest_get "$BACKUP_DIR" MODE)"
	_detect
	if [[ ${ROLLBACK_INTERACTIVE:-1} -ne 1 ]]; then
		depth=quick # an interrupted run is left quickly
	elif [[ "$(_manifest_get "$BACKUP_DIR" SEERR_ACTIVE)" == "1" ]]; then
		_step "Waiting for Seerr to answer..."
		_wait_for_seerr 60 180
	fi
	_run_checks "${mode:-$DET_MODE}" "$depth"
	_txn_print_problems
	links="$(_txn_links_put_back)"
	if [[ -n $links ]]; then
		_warn "The change was undone: $reason" \
			"The links to $links are in Seerr's settings again, and Seerr is not set up: whoever signs in first becomes its administrator."
	else
		_warn "The change was undone: $reason"
	fi
	_info "The backup from before it is in $BACKUP_DIR"
	if [[ $TXN_LOG_SHOWN -ne 1 && $LOG_STARTED -eq 1 && -s $log ]]; then
		_log_tail
	fi
	exit 1
}

# Print the tag of the latest release of a GitHub repository  $1 = owner/name
# The GitHub API allows 60 anonymous requests an hour per IP address, which the users of a shared
# host can use up between them, so when the API gives no answer the tag is read from where the
# releases/latest page redirects to, which has no such limit. Status 1 without a tag.
_github_latest_tag() {
	local repo="$1" tag="" url=""
	tag="$(curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 20 \
		"https://api.github.com/repos/${repo}/releases/latest" 2> /dev/null \
		| jq -r '.tag_name // empty' 2> /dev/null)"
	if [[ -z $tag ]]; then
		url="$(curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-time 20 -o /dev/null -w '%{url_effective}' \
			"https://github.com/${repo}/releases/latest" 2> /dev/null)"
		if [[ $url == */releases/tag/* ]]; then
			tag="${url##*/releases/tag/}"
		fi
	fi
	if [[ ! $tag =~ ^[A-Za-z0-9._+-]+$ ]]; then
		return 1
	fi
	printf '%s\n' "$tag"
}

# Find the tag of the latest Seerr release and keep it in LATEST_RELEASE_TAG (looked up once per
# run)
_resolve_latest_tag() {
	if [[ -n $LATEST_RELEASE_TAG ]]; then
		return 0
	fi
	local tag=""
	tag="$(_github_latest_tag "$SEERR_REPO")" || return 1
	LATEST_RELEASE_TAG="$tag"
}

# True when the proxy of a first install that was not finished is there: a build is unfinished, no
# unit of Seerr was ever written, and the proxy has a unit or runs. The run of that install can
# still be going. Not seen: the proxy of an install over an app folder that was there and is no
# install, killed in the moment between the start of its proxy and the start of its build. Only a
# folder that _proxy_before_build makes is said to be unfinished before the proxy starts; in one
# that was there the build says so, and what is in that folder is not this script's to call
# unfinished before then.
_first_install_left_its_proxy() {
	_app_unfinished || return 1
	[[ ! -f "$SYSTEMD_DIR/seerr.service" ]] || return 1
	[[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]] || systemctl --user is-active --quiet seerr-proxy 2> /dev/null
}

# True when that proxy was left by a run that has ended: one that was killed outright, as every
# other end of a first install takes its proxy away. Until the next action that changes the install
# removes it (_recover_interrupted_install), it holds Ombi's port and says that Seerr is being
# installed. Looking does not remove it: Status / Help and the menu only say that it is there.
_first_install_was_left() {
	_first_install_left_its_proxy || return 1
	! _lock_holder_runs "$(cat "$LOCK_FILE" 2> /dev/null)"
}

# A build that was killed outright (kill -9, out of memory, reboot) cannot clean up after itself:
# the unfinished build stays in $SEERR_DIR and the last working install in $SEERR_PREVIOUS_DIR.
# A build says in BUILD_FLAG that it has not finished. Only with that file in $SEERR_DIR is the
# previous install put back, its services started and Seerr waited for, before anything else is
# done. Without it nothing is changed, whatever else is missing: what looks unfinished can be a
# whole install that the base script made, beside an old copy that an earlier update left. Nothing
# is removed while an app folder holds settings or a database, which may be the only copy there is,
# and nothing is changed while Seerr runs. What is found is then said, and left as it is.
_recover_interrupted_install() {
	local started=0 folder state line tag="" what="a build" proxy_left=0
	_app_unfinished || return 0
	while IFS= read -r line || [[ -n $line ]]; do
		[[ $line != TAG=* ]] || tag="${line#TAG=}"
	done 2> /dev/null < "$BUILD_FLAG"
	[[ ! $tag =~ ^[A-Za-z0-9._+-]+$ ]] || what="a build of Seerr $tag"

	# A first install behind the proxy starts the proxy for its build, and takes it away again when
	# the build fails. One that was killed could not. With no Seerr service there is nothing
	# installed for that proxy to serve, and Ombi cannot be turned on again while it holds Ombi's port.
	if _first_install_left_its_proxy; then
		if _quietly _disable_proxy_service; then
			_info "The subpath proxy that the unfinished install had started was stopped and removed"
		else
			_warn "The subpath proxy that the unfinished install had started could not be removed. To stop it: systemctl --user disable --now seerr-proxy"
			proxy_left=1
		fi
	fi

	if [[ ! -d $SEERR_PREVIOUS_DIR ]]; then
		# A folder that was made for that proxy alone is no build: it goes, and nothing is said of
		# it. It stays, with the script in it, for a proxy that could not be removed: that unit is
		# still enabled, and would fail at every start without its script.
		if _app_holds_only_the_proxy; then
			[[ $proxy_left -eq 0 ]] || return 0
			! _app_drop_if_only_the_proxy || return 0
		fi
		_warn "$SEERR_DIR holds $what that was not finished, and there is no app folder from before it to put back"
		_info 'It was left as it is. "Reinstall / Update" builds the app again.'
		return 0
	fi
	if [[ -e "$SEERR_PREVIOUS_DIR/${BUILD_FLAG##*/}" || -L "$SEERR_PREVIOUS_DIR/${BUILD_FLAG##*/}" ]]; then
		_warn "$SEERR_DIR holds $what that was not finished, and the one before it in $SEERR_PREVIOUS_DIR was not finished either"
		_info 'Both app folders were left as they are. "Reinstall / Update" builds the app again.'
		return 0
	fi
	for folder in "$LEGACY_CONFIG_DIR" "$SEERR_PREVIOUS_DIR/config"; do
		_data_state "$folder"
		state=$?
		[[ $state -ne 1 ]] || continue
		if [[ $state -eq 0 ]]; then
			_warn "$SEERR_DIR holds $what that was not finished. Both app folders were left as they are, as there are settings or a database in $folder"
		else
			_warn "$SEERR_DIR holds $what that was not finished. Both app folders were left as they are, as $folder could not be read"
		fi
		_info '"Reinstall / Update" builds the app again and keeps that data.'
		return 0
	done
	if ! _seerr_is_stopped; then
		_warn "$SEERR_DIR holds $what that was not finished, and Seerr is running. Both app folders were left as they are"
		_info "The app folder from before it is $SEERR_PREVIOUS_DIR. \"Reinstall / Update\" builds the app again."
		return 0
	fi

	# Checked above: neither folder holds data, and nothing runs from them. Both are under HOME.
	[[ -n $HOME && $HOME != "/" ]] || _fail "HOME does not name a home folder, so nothing was put back."
	_warn "$SEERR_DIR holds $what that was not finished: putting the previous Seerr install back first"
	rm -rf "$SEERR_DIR"
	# mv would put the folder inside one that is still there
	if [[ -e $SEERR_DIR || -L $SEERR_DIR ]] || ! mv "$SEERR_PREVIOUS_DIR" "$SEERR_DIR"; then
		_fail "Could not restore the previous install from $SEERR_PREVIOUS_DIR"
	fi
	systemctl --user reset-failed seerr.service seerr-proxy.service 2> /dev/null
	if systemctl --user is-enabled --quiet seerr 2> /dev/null; then
		systemctl --user start seerr 2> /dev/null || true
		started=1
	fi
	if systemctl --user is-enabled --quiet seerr-proxy 2> /dev/null; then
		systemctl --user start seerr-proxy 2> /dev/null || true
	fi
	_ok "Previous Seerr install restored"
	[[ $started -eq 0 ]] || _recover_wait
}

# True when the app folder holds no more than the proxy's script and the word that its build is not
# finished: the folder that _proxy_before_build makes where there is none, for the proxy to run from
# through a first build. It is no install. A folder whose names cannot be listed is not known to
# hold no more, and find prints nothing of it: so it has to be one that can be listed, and find has
# to end well.
_app_holds_only_the_proxy() {
	local more
	_app_unfinished || return 1
	[[ -d $SEERR_DIR && ! -L $SEERR_DIR && -r $SEERR_DIR && -x $SEERR_DIR ]] || return 1
	more="$(find "$SEERR_DIR" -mindepth 1 -maxdepth 1 ! -name proxy.mjs ! -name "${BUILD_FLAG##*/}" -print -quit 2> /dev/null)" \
		|| return 1
	[[ -z $more ]]
}

# Remove the app folder where it holds no more than that: it was made for the proxy of a first
# install that did not come to build anything, and left there it would read as a build that was not
# finished. A folder that holds anything else is left as it is. Status 1 when it is still there.
_app_drop_if_only_the_proxy() {
	_app_holds_only_the_proxy || return 0
	rm -f "$SEERR_DIR/proxy.mjs" "$BUILD_FLAG" 2> /dev/null
	rmdir "$SEERR_DIR" 2> /dev/null
}

# The first step of a build: the install is moved to $SEERR_PREVIOUS_DIR, and a new app folder says
# that its build is not finished. The proxy runs through the build, so its script goes into the new
# folder with it: systemd starts a proxy that stops from that file. A folder that was made for the
# proxy alone is built in as it is.
_build_make_way() {
	local began script="$SEERR_PREVIOUS_DIR/proxy.mjs"
	# From here Seerr itself is changed: what ends the run no longer says that nothing of it was
	BUILD_TOOLS_ADDED=""
	if [[ -d $SEERR_DIR ]] && ! _app_holds_only_the_proxy; then
		# A plain mv into a folder that is still there would put the install inside it
		rm -rf "$SEERR_PREVIOUS_DIR" >> "$log" 2>&1
		if [[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]]; then
			_fail "Could not remove $SEERR_PREVIOUS_DIR, an older copy of Seerr. Nothing was moved: remove it, then try again."
		fi
		mv -T "$SEERR_DIR" "$SEERR_PREVIOUS_DIR" >> "$log" 2>&1 || _fail "Could not move the existing install aside"
	else
		script=""
	fi

	mkdir -p "$SEERR_DIR" || _fail "Could not create $SEERR_DIR"
	# Before anything else is put into the new folder: a build that is killed cannot say afterwards
	# that it did not finish, so it says so now and takes the word back at its end
	{ began="$(date +%Y%m%d-%H%M%S)" && printf 'TAG=%s\nTIME=%s\n' "$REL_TAG" "$began" > "$BUILD_FLAG"; } 2>> "$log" \
		|| _fail "Could not record in $BUILD_FLAG that this build is not finished, so nothing was built."
	# Without it the proxy runs on all the same, and what follows the build writes the script anew.
	# Its name is safe through "next build": Next.js takes a file named "proxy" for its own only
	# beside the pages folder, which is src/pages in Seerr and not the app folder, and only with
	# one of its page extensions, which .mjs is not.
	[[ -z $script || ! -f $script || -L $script ]] || cp -p "$script" "$SEERR_DIR/proxy.mjs" 2>> "$log" || true
}

# Put the release _release_fetch downloaded in place of the install and build it. The caller has
# stopped Seerr. The old install stays in $SEERR_PREVIOUS_DIR.
_seerr_build() {
	local tag="$REL_TAG"

	_build_make_way
	tar --no-same-owner --strip-components=1 -C "$SEERR_DIR" -xzf "$TMP_TARBALL" >> "$log" 2>&1 || _fail "Extraction failed"
	rm -f "$TMP_TARBALL"
	TMP_TARBALL=""
	_ok "Extracted Seerr ${tag}"

	_step "Installing dependencies via pnpm (this may take a minute)..."
	CYPRESS_INSTALL_BINARY=0 pnpm --dir "$SEERR_DIR" install --frozen-lockfile < /dev/null >> "$log" 2>&1 \
		|| _fail "Failed to install dependencies"
	_ok "Dependencies installed"

	_sqlite_ensure || _fail "sqlite3 could not be loaded or rebuilt"

	_step "Building Seerr ${tag} (Next.js + server, please wait)..."
	local next_config="$SEERR_DIR/next.config.mjs"
	# Lines that are only a comment do not count
	local code any_cpus="cpus[\"']?[[:space:]]*:" limit="cpus: ${SEERR_BUILD_CPUS}[[:space:]]*([,}]|\$)"
	code="$(grep -v '^[[:space:]]*//' "$next_config" 2>> "$log")"
	if ! grep -Eq "$any_cpus" <<< "$code"; then
		sed -i "s|experimental:[[:space:]]*{|experimental: {\n    cpus: ${SEERR_BUILD_CPUS},|" "$next_config" >> "$log" 2>&1
	else
		sed -i "s|cpus:[[:space:]]*[0-9][0-9]*|cpus: ${SEERR_BUILD_CPUS}|g" "$next_config" >> "$log" 2>&1
	fi
	# An unlimited build would take more of a shared host than the account is allowed, so every
	# setting of it has to be exactly the limit
	code="$(grep -v '^[[:space:]]*//' "$next_config" 2>> "$log")"
	local found exact
	found="$(grep -Eo "$any_cpus" <<< "$code" | wc -l)"
	exact="$(grep -Eo "$limit" <<< "$code" | wc -l)"
	((found > 0 && found == exact)) \
		|| _fail "This release's build configuration is not one this script can limit to ${SEERR_BUILD_CPUS} CPUs, so it was not built."

	COMMIT_TAG="$tag" pnpm --dir "$SEERR_DIR" build < /dev/null >> "$log" 2>&1 || _fail "Failed to build Seerr"

	# committag.json names the version that was built, so it only ever appears whole
	local committag="$SEERR_DIR/committag.json"
	{ jq -n --arg tag "$tag" '{commitTag: $tag}' > "$committag.tmp" \
		&& [[ -s "$committag.tmp" ]] && jq -e . "$committag.tmp" > /dev/null \
		&& mv -f "$committag.tmp" "$committag"; } 2>> "$log" \
		|| _fail "Could not record the built version in $committag"

	# Only now is the build finished
	rm -f "$BUILD_FLAG" 2>> "$log"
	if [[ -e $BUILD_FLAG || -L $BUILD_FLAG ]]; then
		_fail "Could not remove $BUILD_FLAG, which says that this build is not finished"
	fi

	_ok "Built Seerr ${tag} successfully"
}

# Print a port of the range that nothing listens on, picked at random among them, and never the one
# to leave out. Status 1 when there is none. A list of listeners that cannot be read names no port
# as taken, so a port of the range is given all the same.
# $1 = first port  $2 = last port  $3 = a port that is never given (optional)
_port() {
	local low_bound="$1"
	local upper_bound="$2"
	local exclude_port="${3:-}"
	local candidate=""

	# The port to leave out is taken away before one is picked: picking again until another comes
	# would never end where it is the only one that is free
	candidate="$(
		LC_ALL=C comm -23 \
			<(seq "$low_bound" "$upper_bound" | awk -v skip="$exclude_port" '$0 != skip' | LC_ALL=C sort) \
			<(ss -Htan | awk '{print $4}' | awk -F':' '{print $NF}' | LC_ALL=C sort -u) \
			| shuf -n 1
	)"
	# Called inside $(...), where exit would only end the subshell: report failure to the caller
	if [[ -z $candidate ]]; then
		return 1
	fi
	printf '%s\n' "$candidate"
}

# --- Adopting data from the app folder ------------------------------------
# The base script's installs keep their data in ~/seerr/config, which the next build deletes. It is
# carried to ~/.config/seerr, or set aside when Seerr was not using it. _adopt_legacy changes nothing
# in ~/seerr/config; _adopt_finish renames it once the caller knows that the install works.

ADOPT_RESULT=none
ADOPT_RENAME_TO=""
ADOPT_LISTEN_ALL=0
# 1 when settings or a database that lay in ~/.config/seerr made way for the data that was carried
# over, or for a Seerr that starts empty there, still to be reported
ADOPT_REPLACED_HOME=0
# 1 when the data that is set aside was in use, and is not carried over because the user chose so
ADOPT_NOT_USED_BY_CHOICE=0

# The settings and database files that are carried over
readonly ADOPT_FILES=(settings.json settings.old.json db/db.sqlite3 db/db.sqlite3-wal db/db.sqlite3-shm)

# True when the file in a data folder is still what the backup recorded: the same as its copy there,
# or absent in both places  $1 = data folder  $2 = the backup's folder for it  $3 = relative path
_adopt_matches() {
	local file="$1/$3" copy="$2/$3"
	_path_state "$file"
	case $? in
		0) [[ -f $file ]] && cmp -s "$file" "$copy" ;;
		1)
			_path_state "$copy"
			[[ $? -eq 1 ]]
			;;
		*) return 1 ;;
	esac
}

# Check, before anything is changed, that the backup holds the legacy data as it is now
_adopt_check_legacy() {
	local rel
	for rel in "${ADOPT_FILES[@]}"; do
		# One file under both names would be removed from both, or lost by the rename
		if [[ "$LEGACY_CONFIG_DIR/$rel" -ef "$CONFIG_DIR/$rel" ]]; then
			_warn "$LEGACY_CONFIG_DIR/$rel and $CONFIG_DIR/$rel are one file through a link"
			return 1
		fi
		if ! _adopt_matches "$LEGACY_CONFIG_DIR" "$BACKUP_DIR/app-config" "$rel"; then
			_warn "$LEGACY_CONFIG_DIR/$rel is not what the backup holds"
			return 1
		fi
	done
}

# Remove the data files of ~/.config/seerr, each of which the backup holds. All are compared before
# the first one is removed.
_adopt_clear_home() {
	local rel
	for rel in "${ADOPT_FILES[@]}"; do
		if ! _adopt_matches "$CONFIG_DIR" "$BACKUP_DIR/config-home" "$rel"; then
			_warn "$CONFIG_DIR/$rel is not what the backup holds"
			return 1
		fi
	done
	for rel in "${ADOPT_FILES[@]}"; do
		if ! rm -f "$CONFIG_DIR/$rel"; then
			_warn "Could not remove $CONFIG_DIR/$rel"
			return 1
		fi
	done
}

# Remove the temporary copies in ~/.config/seerr, also those a killed run left there
_adopt_drop_staged() {
	local rel rc=0
	for rel in "${ADOPT_FILES[@]}"; do
		if ! rm -f "$CONFIG_DIR/$rel.adopt-tmp"; then
			_warn "Could not remove $CONFIG_DIR/$rel.adopt-tmp"
			rc=1
		fi
	done
	return "$rc"
}

# Copy the data files of the legacy folder into ~/.config/seerr under temporary names and compare
# each. Nothing that is there is replaced yet, so a full disk or a bad copy costs nothing.
_adopt_stage_data() {
	local rel src tmp
	if ! { (umask 077 && mkdir -p "$CONFIG_DIR/db") && chmod 700 "$CONFIG_DIR"; }; then
		_warn "Could not prepare $CONFIG_DIR"
		return 1
	fi
	_adopt_drop_staged || return 1
	for rel in "${ADOPT_FILES[@]}"; do
		src="$LEGACY_CONFIG_DIR/$rel" tmp="$CONFIG_DIR/$rel.adopt-tmp"
		[[ -f $src ]] || continue
		if ! { cp -p "$src" "$tmp" && cmp -s "$src" "$tmp"; }; then
			_warn "Could not copy $src to $tmp"
			_adopt_drop_staged
			return 1
		fi
	done
}

# Give the staged copies their real names
_adopt_place_data() {
	local rel tmp
	for rel in "${ADOPT_FILES[@]}"; do
		tmp="$CONFIG_DIR/$rel.adopt-tmp"
		[[ -f $tmp ]] || continue
		if ! mv -f "$tmp" "$CONFIG_DIR/$rel"; then
			_warn "Could not move $tmp to $CONFIG_DIR/$rel"
			_adopt_drop_staged
			return 1
		fi
	done
}

# Old logs are worth having but not worth stopping for. Files already there are kept.
_adopt_copy_logs() {
	[[ -d "$LEGACY_CONFIG_DIR/logs" ]] || return 0
	# cp -n reports a skipped file as a failure in some versions, so this is only a note
	{ mkdir -p "$CONFIG_DIR/logs" && cp -pnR "$LEGACY_CONFIG_DIR/logs/." "$CONFIG_DIR/logs/" 2> /dev/null; } \
		|| _info "Some of the old log files were not copied to $CONFIG_DIR/logs"
}

# Deal with data in the legacy folder: carry it over when Seerr was using it, otherwise mark it to be
# set aside. Data that Seerr was using is set aside as well where the user chose that
# (MEDIA_USE_EXISTING is 0): nothing is copied then, the settings and the database that lie in
# ~/.config/seerr are removed once the backup holds each, and Seerr is pointed at that folder, where
# it starts empty and listens as a first install does. Needs _detect, Seerr stopped and a full backup
# in BACKUP_DIR. Sets ADOPT_RESULT (carried, set-aside or none), ADOPT_RENAME_TO, ADOPT_LISTEN_ALL,
# ADOPT_REPLACED_HOME and ADOPT_NOT_USED_BY_CHOICE. On status 1 the caller has to restore the backup,
# as ~/.config/seerr may be part changed.
# $1 = use_proxy  $2 = node
_adopt_legacy() {
	local use_proxy="$1" node_bin="$2" host="@keep" listen_all=0 replaced=0 carry=1 stamp
	ADOPT_RESULT=none ADOPT_RENAME_TO="" ADOPT_LISTEN_ALL=0 ADOPT_REPLACED_HOME=0 ADOPT_NOT_USED_BY_CHOICE=0

	[[ $DET_LEGACY_HAS_DATA -eq 1 && -z $DET_UNREADABLE ]] || return 0
	[[ $DET_DATA_KIND == "home" || $DET_DATA_KIND == "legacy" ]] || return 0

	if ! { [[ -n $BACKUP_DIR ]] && _is_backup "$BACKUP_DIR" \
		&& [[ "$(_manifest_get "$BACKUP_DIR" KIND)" == "full" ]]; }; then
		_warn "There is no full backup, so the data in $LEGACY_CONFIG_DIR was left as it is"
		return 1
	fi
	if ! _seerr_is_stopped; then
		_warn "Seerr is not stopped, so the data in $LEGACY_CONFIG_DIR was left as it is"
		return 1
	fi
	stamp="$(date +%Y%m%d-%H%M%S)" || return 1
	_adopt_check_legacy || return 1

	if [[ $DET_DATA_KIND == "home" ]]; then
		ADOPT_RESULT=set-aside
		ADOPT_RENAME_TO="$SEERR_DIR/config.unused-$stamp"
		return 0
	fi

	if [[ -z $node_bin ]]; then
		_warn "Node.js was not found, so the data in $LEGACY_CONFIG_DIR was left as it is"
		return 1
	fi
	[[ $MEDIA_USE_EXISTING != "0" ]] || carry=0
	if [[ $use_proxy == "1" ]]; then
		host=127.0.0.1
	elif [[ $carry -eq 1 && -z "$(_env_conf_get HOST)" ]]; then
		# The base script's installs listen on every interface, and keep doing so. A Seerr that
		# starts empty is anybody's to sign in to first, and does not.
		listen_all=1
	fi
	# An env.conf that cannot be edited is refused before any data is replaced
	_env_conf_editable || return 1
	# Everything is copied and compared before anything in ~/.config/seerr is removed. Where nothing
	# is copied, a copy that a killed run left there is removed all the same.
	if [[ $carry -eq 1 ]]; then
		_adopt_stage_data || return 1
	else
		_adopt_drop_staged || return 1
	fi
	! _holds_data "$CONFIG_DIR" || replaced=1
	if ! _adopt_clear_home; then
		_adopt_drop_staged
		return 1
	fi
	if [[ $carry -eq 1 ]]; then
		_adopt_place_data || return 1
		_adopt_copy_logs
	fi
	if ! _env_conf_set "$DET_PORT" "$host"; then
		_warn "Could not update $SEERR_DIR/env.conf"
		return 1
	fi
	if ! _write_seerr_unit "$node_bin"; then
		_warn "Could not write $SYSTEMD_DIR/seerr.service"
		return 1
	fi
	ADOPT_REPLACED_HOME="$replaced"
	if [[ $carry -eq 0 ]]; then
		ADOPT_RESULT=set-aside
		ADOPT_NOT_USED_BY_CHOICE=1
		ADOPT_RENAME_TO="$SEERR_DIR/config.unused-$stamp"
		return 0
	fi
	ADOPT_RESULT=carried
	# shellcheck disable=SC2034 # read by the actions
	ADOPT_LISTEN_ALL="$listen_all"
	ADOPT_RENAME_TO="$SEERR_DIR/config.adopted-$stamp"
}

# Rename the folder that holds the old data, so that it is not found again, and put back the empty
# folders a release ships. Then say what was not in use, or what was in use and set aside because
# the user chose so: that it is in the backup, and where the folder is now. Call it only after the
# action's checks have passed.  $1 = that folder, when a build has moved it (default
# ~/seerr/config). A folder given that is gone or holds no data is left alone, and only the backup
# is named. Status 1 when the folder cannot be renamed, or when ~/seerr/config holds data
# afterwards, renamed or not.
_adopt_finish() {
	local source="${1:-$LEGACY_CONFIG_DIR}" target="$ADOPT_RENAME_TO" n=2 state=0 rc=0 found
	[[ -n $target ]] || return 0

	# What was replaced is gone from its place whatever happens to the rename, so this comes first
	if [[ $ADOPT_REPLACED_HOME -eq 1 ]]; then
		ADOPT_REPLACED_HOME=0
		_warn "Found settings or a database in $CONFIG_DIR that was not in use"
		if [[ $ADOPT_NOT_USED_BY_CHOICE -eq 1 ]]; then
			_info "It was removed, as Seerr starts anew there. It is in the backup $BACKUP_DIR"
		else
			_info "The data Seerr was using has replaced it. It is in the backup $BACKUP_DIR"
		fi
		_info "Restore Backup can bring it back."
	fi

	if [[ -n ${1:-} ]]; then
		_data_state "$source"
		state=$?
		[[ $state -ne 2 ]] || return 1
	fi
	if [[ $state -eq 1 ]]; then
		target=""
	else
		while [[ -e $target || -L $target ]]; do
			target="$ADOPT_RENAME_TO-$n"
			n=$((n + 1))
		done
		if ! mv "$source" "$target"; then
			_warn "Could not rename $source to $target; it is still there"
			return 1
		fi
		mkdir -p "$LEGACY_CONFIG_DIR/db" "$LEGACY_CONFIG_DIR/logs" \
			|| _warn "Could not recreate the empty folders in $LEGACY_CONFIG_DIR"
	fi
	# A build or a running program can have put files there since the rename, and a caller that named
	# a folder that is not there may have had the data here all along. Nothing is removed.
	_data_state "$LEGACY_CONFIG_DIR"
	case $? in
		0)
			_warn "There are settings or a database in $LEGACY_CONFIG_DIR; they were left there"
			rc=1
			;;
		2) rc=1 ;;
	esac
	ADOPT_RENAME_TO=""

	if [[ $ADOPT_NOT_USED_BY_CHOICE -eq 1 ]]; then
		ADOPT_NOT_USED_BY_CHOICE=0
		found="$LEGACY_CONFIG_DIR"
		[[ -n $target ]] || found="the app folder"
		_notice "The existing setup in $found was not used, as chosen under \"Media Server\": Seerr starts anew in $CONFIG_DIR." \
			"The existing setup is in the backup $BACKUP_DIR, and Restore Backup can bring it back.${target:+ The folder is now $target until the next build.}"
	elif [[ $ADOPT_RESULT == "set-aside" ]]; then
		found="$LEGACY_CONFIG_DIR"
		[[ -n $target ]] || found="the app folder"
		_warn "Found older settings or a database in $found that was not in use"
		_info "Seerr keeps using $CONFIG_DIR. The older data is in the backup $BACKUP_DIR"
		_info "Restore Backup can bring it back."
		[[ -z $target ]] || _info "The folder is now $target until the next build."
	fi
	return "$rc"
}

# Print the port that the host's route for Ombi names in .ombi.lock, and nothing when there is no
# route or it names none. The first OMBIPORT line that names a number counts. Every reader of that
# file goes through this, so that the proxy, the checks and the questions agree on the port.
_ombi_route_port() {
	[[ ! -f "$INSTALL_DIR/.ombi.lock" ]] \
		|| grep -m1 -oP '^OMBIPORT=\K[0-9]+' "$INSTALL_DIR/.ombi.lock" 2> /dev/null || true
}

# What only the host can do about a route for Ombi whose port cannot be used
OMBI_ROUTE_REMAKE="remove Ombi and install it again in your host's panel, or ask your host's support"

# Print what is wrong with a route for Ombi that names a port no ordinary user can listen on. The
# host's web server sends the route to that port alone, so no other port would be reached.
# $1 = the port it names
_ombi_route_unusable() {
	printf "The host's route for Ombi (%s) names port %s, which is not a port an ordinary user can listen on (1024-65535). The route has to be made again: %s." \
		"$INSTALL_DIR/.ombi.lock" "$1" "$OMBI_ROUTE_REMAKE"
}

# Print Ombi's port: the one its route names, else what was recorded or can be seen of it
_detect_ombi_port() {
	local port=""
	port="$(_ombi_route_port)"
	if [[ -z $port && -f $LEDGER_FILE ]]; then
		port="$(grep -E '^PROXY_PORT=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	fi
	if [[ -z $port && -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
		port="$(grep -E '^Environment=PROXY_PORT=' "$SYSTEMD_DIR/seerr-proxy.service" | head -n1 | cut -d'=' -f3 | tr -d '[:space:]')"
	fi
	if [[ -z $port ]]; then
		port="$(pgrep -u "$(whoami)" -fa 'Ombi' 2> /dev/null | grep -oE 'http://[^: ]+:[0-9]+' | head -n1 | awk -F':' '{print $NF}')"
	fi
	printf '%s\n' "$port"
}

# $1 = the port Ombi holds, "" when it holds none that is known: no port is then named as its
_stop_and_disable_ombi() {
	local ombi_port="${1:-}"
	_step "Stopping and disabling Ombi${ombi_port:+ to free port $ombi_port}..."
	# From here a rollback offers to turn Ombi on again, and one that fails says that this run turned
	# it off. Only when it was on: an Ombi that was off already is not turned off by this run.
	_ombi_state
	if [[ $OMBI_ENABLED == "1" || $OMBI_ACTIVE == "1" ]]; then
		# Written down before Ombi is touched: a run that ends with nobody to tell, its terminal
		# gone or the run killed, cannot say afterwards that it left Ombi off. The next run says it.
		_ombi_off_record || _fail "Could not write $OMBI_OFF_FILE, so Ombi was not turned off"
		TXN_OMBI_STOPPED=1
	fi
	_host_box stop ombi 2> /dev/null || true
	_host_box disable ombi || _fail "'box disable ombi' failed"

	local waited=0
	while pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' > /dev/null 2>&1 && ((waited < 10)); do
		sleep 1
		((waited++))
	done

	if pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' > /dev/null 2>&1; then
		pkill -TERM -u "$(whoami)" -f 'Apps/Ombi/Ombi' 2> /dev/null || true
		sleep 2
	fi

	if pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' > /dev/null 2>&1; then
		_fail "Ombi is still running${ombi_port:+ on port $ombi_port}. Stop Ombi in your Swizzin panel and re-run."
	fi
	_ok "Ombi stopped and disabled${ombi_port:+ (port $ombi_port is free)}"
}

# Make sure the host has a route for Ombi, and turn Ombi off. Where there is no route, the host
# makes one by installing Ombi: from then on this run has had Ombi installed (ACTION_ROUTE_MAKING),
# which no undoing takes away again and which is said where the run does not end in place
# (_action_route_note).
_ensure_ombi_route() {
	if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
		_step "Provisioning ${OMBI_BASE_PATH} Nginx route via 'box install ombi'..."
		ACTION_ROUTE_MAKING=1
		_host_box install ombi || _fail "'box install ombi' failed"
	fi

	if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
		_fail "$INSTALL_DIR/.ombi.lock not found after 'box install ombi'"
	fi

	local ombi_port
	ombi_port="$(_detect_ombi_port)"
	if [[ -z $ombi_port || ! $ombi_port =~ ^[0-9]+$ ]]; then
		_fail "Could not read numeric OMBIPORT from $INSTALL_DIR/.ombi.lock"
	fi
	_ok "Detected Ombi port ${ombi_port}"
	ACTION_OMBI_PORT_READ="$ombi_port"

	_stop_and_disable_ombi "$ombi_port"
}

# Say that the host's route for Ombi now leads to a port on which nothing of this account listens.
# Once the proxy is gone, by an uninstall that keeps Ombi or by a change from the proxy to
# standalone, the host's web server still sends the address of that route to the proxy's port.
# Whatever another account of the host has listen there then answers at that address, where Seerr
# was. Only the host can take the route away, so what this account can do is named: have Ombi hold
# its port again, or have the host remove Ombi. Nothing is said where the route is gone, or while
# Ombi runs and holds the port itself. Ombi was turned off for Seerr to be served at its route, and
# neither of the two turns it on again: how it was left is said, as it was read (disabled, enabled
# without running, or not known), with the commands that are still needed.
# $1 = the port the route led to, "" when nothing named one  $2 = how Ombi is removed from here, as
# the end of a sentence that begins "Or have the host remove Ombi: "
_route_left_note() {
	local port="$1" remove="$2" where="the port of its route for Ombi"
	local left="Ombi is still disabled: this script does not turn it on again when Seerr leaves its route."
	local -a turn_on=("To close it, turn Ombi on again in the Swizzin panel, or run: box enable ombi" "and then: box start ombi")
	[[ -f "$INSTALL_DIR/.ombi.lock" ]] || return 0
	_ombi_state
	[[ $OMBI_ACTIVE != "1" ]] || return 0
	[[ ! $port =~ ^[0-9]+$ ]] || where="port $port"
	if [[ $OMBI_ENABLED == "1" ]]; then
		left="Ombi is enabled, and is not running."
		turn_on=("To close it, start Ombi in the Swizzin panel, or run: box start ombi")
	elif [[ $OMBI_ENABLED != "0" ]]; then
		left="Ombi is not running, and whether it is enabled could not be read."
	fi
	_warn "The host still sends ${OMBI_BASE_PATH} to ${where}, where nothing of yours listens now" \
		"$left" \
		"While that port is free, another account of this host can listen on it and answer at that address." \
		"${turn_on[@]}" \
		"Or have the host remove Ombi: ${remove}"
}

# True when the text is one IPv4 address, and not the one that stands for every interface. The proxy
# takes no other kind of address from its unit (oneAddress in proxy.mjs).
_is_one_ipv4() {
	[[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && ! $1 =~ ^0+\.0+\.0+\.0+$ ]]
}

# Print an address the proxy's unit names for it, and nothing when it names none or something the
# proxy does not take as one  $1 = TARGET_HOST or LISTEN_HOST
_proxy_unit_host() {
	local host=""
	host="$(_env_conf_get "Environment=$1" "$SYSTEMD_DIR/seerr-proxy.service")" || host=""
	! _is_one_ipv4 "$host" || printf '%s\n' "$host"
}

# Print the address at which the proxy connects to Seerr, which is the one Seerr has to listen on:
# the one the proxy's unit names, else 127.0.0.1, as for a unit that an earlier version wrote
_proxy_target_host() {
	local host
	host="$(_proxy_unit_host TARGET_HOST)"
	printf '%s\n' "${host:-127.0.0.1}"
}

# Print the second address the proxy listens on, beside 127.0.0.1, where it always listens: the one
# its unit names for that, and nothing when it names none or one the proxy does not take
_proxy_second_host() {
	local also
	also="$(_proxy_unit_host LISTEN_HOST)"
	[[ -z $also || $also == "127.0.0.1" ]] || printf '%s\n' "$also"
}

_write_proxy_script() {
	cat > "$SEERR_DIR/proxy.mjs" << 'EOF'
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import { performance } from 'node:perf_hooks';

const LISTEN_PORT = Number(process.env.PROXY_PORT || 5054);
const TARGET_PORT = Number(process.env.TARGET_PORT || 5055);
const BASE_PATH = (process.env.BASE_PATH || `/${os.userInfo().username}/ombi`).replace(/\/+$/, '');
const ESC_BASE = BASE_PATH.replaceAll('/', '\\/');

// The proxy always listens on 127.0.0.1. Its environment can name the address at which Seerr
// listens (TARGET_HOST), where 127.0.0.1 is used when it names none, and one more address to listen
// on itself (LISTEN_HOST). Only one IPv4 address counts: anything else, the address that stands for
// every interface among it, is taken as not set.
const LOOPBACK = '127.0.0.1';
const oneAddress = (value = '') =>
  /^(\d{1,3}\.){3}\d{1,3}$/.test(value) && value.split('.').some((part) => Number(part) > 0) ? value : '';
const TARGET_HOST = oneAddress(process.env.TARGET_HOST) || LOOPBACK;
const LISTEN_HOST = oneAddress(process.env.LISTEN_HOST);

// A web server in front can take every address that holds the segment /jellyfin/ or /emby/ for the
// media server's own, wherever in the path it stands, and never hand it to this proxy: Seerr's page
// for Jellyfin and Emby then gets 502 for its library list, its scan and its users. So the pages a
// browser is sent name those two segments of Seerr's API with a "~" behind the name
// (/api/v1/settings/jellyfin~/library), and seerrPath() takes it away again before Seerr. Only an
// address of the API is changed: one that begins with /api/v1/ within the same text, before any
// quote or space.
const MEDIA_SEGMENT = [/\/(jellyfin|emby)\/(?<=\/api\/v1\/[^"'`\s]*)/g, '/$1~/'];

function seerrPath(url) {
  const query = url.indexOf('?');
  const path = query === -1 ? url : url.slice(0, query);
  if (!path.startsWith('/api/v1/')) return url;
  return path.replace(/\/(jellyfin|emby)~(?=\/)/g, '/$1') + (query === -1 ? '' : url.slice(query));
}

// Negative lookbehind (?<![\\/\w.-]) ensures we ONLY rewrite true root-relative paths
// (e.g. "/_next", '/api/v1') and NEVER corrupt:
//   - escaped JS regex literals (\/_next)
//   - external URLs (https://plex.tv/images/..., //cdn/images/...)
//   - already-prefixed paths (/<user>/ombi/_next)
const REGEX_REPLACEMENTS = [
  MEDIA_SEGMENT,
  [/(?<![/\w.-])\\\/_next/g, `${ESC_BASE}\\/_next`],
  [/(?<![\\/\w.-])\/_next/g, `${BASE_PATH}/_next`],
  [/href="\/"/g, `href="${BASE_PATH}"`],
  [/href="\/login"/g, `href="${BASE_PATH}/login"`],
  [/href:"\/"/g, `href:"${BASE_PATH}"`],
  [/(?<![\\/\w.-])\/api\/v1/g, `${BASE_PATH}/api/v1`],
  [/(?<![\\/\w.-])\/login\/plex\/loading/g, `${BASE_PATH}/login/plex/loading`],
  [/(?<![\\/\w.-])\/images\//g, `${BASE_PATH}/images/`],
  [/(?<![\\/\w.-])\/imageproxy\//g, `${BASE_PATH}/imageproxy/`],
  [/(?<![\\/\w.-])\/avatarproxy\//g, `${BASE_PATH}/avatarproxy/`],
  [/(?<![\\/\w.-])\/android-/g, `${BASE_PATH}/android-`],
  [/(?<![\\/\w.-])\/apple-/g, `${BASE_PATH}/apple-`],
  [/(?<![\\/\w.-])\/favicon/g, `${BASE_PATH}/favicon`],
  [/(?<![\\/\w.-])\/logo_/g, `${BASE_PATH}/logo_`],
  [/(?<![\\/\w.-])\/sw\.js/g, `${BASE_PATH}/sw.js`],
  [/(?<![\\/\w.-])\/offline\.html/g, `${BASE_PATH}/offline.html`], // cached by sw.js when it installs
  [/(?<![\\/\w.-])\/site\.webmanifest/g, `${BASE_PATH}/site.webmanifest`],
];

// API responses (/api/...) carry user data. Prefix a JSON string only when the whole value starts
// with one of the root-relative paths above (e.g. "avatar":"/avatarproxy/..."), so text that merely
// mentions a path, such as a description or comment, is passed through unchanged.
const API_REPLACEMENTS = [
  [/(?<!\\)"(\/(?:_next|api\/v1|login\/plex\/loading|images\/|imageproxy\/|avatarproxy\/|android-|apple-|favicon|logo_|sw\.js|site\.webmanifest))/g, `"${BASE_PATH}$1`],
];

const HISTORY_SHIM = `<script>(function(){const B=${JSON.stringify(BASE_PATH)};const fix=u=>{if(u==null)return u;const s=typeof u==="string"?u:(u instanceof URL&&u.origin===location.origin?u.pathname+u.search+u.hash:null);if(s&&s.startsWith("/")&&!s.startsWith("//")&&s!==B&&!s.startsWith(B+"/"))return s==="/"?B:B+s;return u;};const ps=history.pushState.bind(history);history.pushState=(s,t,u)=>ps(s,t,fix(u));const rs=history.replaceState.bind(history);history.replaceState=(s,t,u)=>rs(s,t,fix(u));})();</script>`;

function isText(ct = '') {
  return /text\/|javascript|json|xml|svg/i.test(ct);
}

function stripBase(rawUrl = '/') {
  if (rawUrl === BASE_PATH || rawUrl.startsWith(BASE_PATH + '/')) {
    return rawUrl.slice(BASE_PATH.length) || '/';
  }
  if (rawUrl.startsWith(BASE_PATH + '?')) {
    return '/' + rawUrl.slice(BASE_PATH.length); // "/<user>/ombi?x=1" -> "/?x=1"
  }
  return rawUrl;
}

// While Seerr is down, as during a build, another account of the host can listen on its port, and
// would be sent every request with the session cookie in it. So nothing is written on a connection
// to Seerr before the kernel's list of sockets (/proc/net/tcp and tcp6) has said whose program is at
// its other end. The list is read for every new connection, after it is made: a look at the list
// before it says nothing of the program that then takes the connection, as a listener can appear in
// between. Two rows count:
//   - the row of the connection's own other end, which has Seerr's address and port as its local
//     end and this connection's address and port as its remote end. Once the connection is
//     accepted, its owner is the account that accepted it. Before that, Linux 6.18, on which this
//     was tried, names the account of the listener there, for a listener of this account and for
//     one of another. A kernel that names 0 there, as older ones are read to do, says nothing by it;
//   - the row of the listener that a connection to TARGET_HOST reaches: the one on that address
//     itself, and only without one a listener on every address. So the nearest listener decides,
//     and another account cannot stop the proxy by listening beside a Seerr that runs. A listener
//     on every IPv6 address takes IPv4 connections unless it was told not to, which the list does
//     not say: so one of another account decides only for a connection that was made, and not in
//     the look before one, where the browser would be told of a program that may not answer there.
// A connection is closed with nothing sent on it when either row names another account. Otherwise
// it is used when its other end is this account's. Where the other end says nothing, the listener
// decides: the connection is used when the listener is this account's, and closed when no listener
// is listed there at all, as a connection that was made though nothing listens there was not made
// to Seerr. The kernel lists listeners before connections, and a listener that closes takes the
// connections with it that it has not accepted. So where the port passes from another account to
// Seerr while the list is read, a connection which that account accepted still shows as its own.
//
// A list that cannot be read never means "forward": another account can make a read fail, and
// would then be sent what the check is there to keep from it. Requests are forwarded without the
// check only on a host that gives no list at all, and that is decided once, as the proxy starts and
// before it listens: a list that cannot be opened or read then because it is not there or may not
// be read (NO_LIST) is one the host does not give. From then on, a list that was read at the start
// and cannot be read, in whatever way, has every new connection closed with nothing sent on it:
//   - each list is opened once, at the start, and read through that handle from its beginning, so
//     a read needs no descriptor that another account could have used up by then;
//   - the rows are taken one at a time as they are read, and only what the judgement needs is
//     kept of them: for each address that a connection to Seerr reaches, whether a listener is
//     there and whose, and the rows of the connections that are being judged. So a list of any
//     length, as with a listener of another account at each of 100,000 other addresses, costs time
//     and nothing else;
//   - a listener that the list names no account for is a list that was not read.
// What is left open: the account of root is not told from "says nothing".
// Each address is written the way the kernel prints it, an IPv4 address as one number in this
// machine's byte order.
const SOCKET_TABLE = process.env.SOCKET_TABLE || '/proc/net/tcp';
const SOCKET_TABLE6 = process.env.SOCKET_TABLE6 || '/proc/net/tcp6';
const OWN_UID = process.getuid();
const asKernel = (bytes) =>
  (os.endianness() === 'LE' ? [...bytes].reverse() : bytes)
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('')
    .toUpperCase();
const portHex = (port) => port.toString(16).toUpperCase().padStart(4, '0');
const THROUGH_IPV6 = '0'.repeat(16) + asKernel([0, 0, 255, 255]); // before an IPv4 address that is used through IPv6
const TARGET_HEX = asKernel(TARGET_HOST.split('.').map(Number));
const PORT_HEX = portHex(TARGET_PORT);
const EVERY_IPV6 = '0'.repeat(32); // every address through IPv6, which takes IPv4 connections unless told not to
const NEAREST_FIRST = [TARGET_HEX, THROUGH_IPV6 + TARGET_HEX, '0'.repeat(8), EVERY_IPV6];
const SEERRS_END = [TARGET_HEX, THROUGH_IPV6 + TARGET_HEX];
// A row that has Seerr's port in it has this in it, in capitals or not. Nearly no row of a long list has.
const PORT_IN_A_ROW = [...new Set([`:${PORT_HEX} `, `:${PORT_HEX.toLowerCase()} `])];

// The two lists. `handle` is the open list, `none` says why the host gives no such list, which is
// decided as the proxy starts and never after (`started`).
const NO_LIST = ['ENOENT', 'EACCES', 'EPERM'];
const lists = [SOCKET_TABLE, SOCKET_TABLE6].map((file) => ({ file, handle: null, none: '', code: '' }));
let started = false;

// Read a list from its beginning through its handle, and give each of its rows to `take`. The
// kernel gives whole rows at a time, and a row that a read ends in is put together all the same.
const LIST_CHUNK = 65536;
const LONGEST_ROW = 4096;
const rowsOf = (handle, take) =>
  new Promise((done, fail) => {
    const buffer = Buffer.allocUnsafe(LIST_CHUNK);
    let position = 0;
    let rest = '';
    const more = () => {
      fs.read(handle, buffer, 0, buffer.length, position, (err, length) => {
        try {
          if (err) throw err;
          if (length === 0) {
            if (rest) take(rest);
            done();
            return;
          }
          position += length;
          const text = rest + buffer.toString('latin1', 0, length);
          const last = text.lastIndexOf('\n');
          rest = text.slice(last + 1);
          if (rest.length > LONGEST_ROW) throw new Error('a row of the list is longer than any the kernel writes');
          for (let from = 0; from <= last; ) {
            const to = text.indexOf('\n', from);
            take(text.slice(from, to));
            from = to + 1;
          }
          more();
        } catch (failure) {
          fail(failure);
        }
      });
    };
    try {
      more();
    } catch (failure) {
      fail(failure);
    }
  });

// Take from a row what the judgement needs, and nothing of any other row: a listener on Seerr's
// port at an address that a connection to Seerr reaches, and the other end of a connection that is
// being judged (`wanted` holds this end of each, as thisEnd gives it).
function takeRow(row, read) {
  if (!PORT_IN_A_ROW.some((port) => row.includes(port))) return;
  const fields = row.trim().split(/\s+/);
  if (fields.length < 8) return;
  const [at, port = ''] = fields[1].toUpperCase().split(':');
  if (port !== PORT_HEX) return;
  const uid = fields[7];
  if (fields[3] === '0A') {
    if (!NEAREST_FIRST.includes(at)) return;
    const seen = read.listeners.get(at) || { named: true, other: undefined };
    if (!/^\d+$/.test(uid)) seen.named = false;
    else if (Number(uid) !== OWN_UID && seen.other === undefined) seen.other = uid;
    read.listeners.set(at, seen);
  } else if (SEERRS_END.includes(at)) {
    let from = fields[2].toUpperCase();
    if (from.startsWith(THROUGH_IPV6) && from.length > THROUGH_IPV6.length + 8) from = from.slice(THROUGH_IPV6.length);
    if (read.wanted.has(from) && !read.ends.has(from)) read.ends.set(from, uid);
  }
}

// Read both lists. Never fails: `failed` says that a list which the host gives could not be read,
// and `why` that the host gives no such list. A host without IPv6 has no second list, and nothing
// is said of that.
async function readSockets(wanted) {
  const read = { wanted, listeners: new Map(), ends: new Map(), why: null, failed: null };
  for (const list of lists) {
    if (!list.none) {
      try {
        if (list.handle === null) list.handle = fs.openSync(list.file, 'r');
        await rowsOf(list.handle, (row) => takeRow(row, read));
      } catch (err) {
        if (!started && NO_LIST.includes(err.code)) {
          list.none = err.message;
          list.code = err.code;
        } else {
          read.failed = read.failed || String(err.message || err);
        }
      }
    }
    if (list.none && (list.file !== SOCKET_TABLE6 || list.code !== 'ENOENT')) read.why = read.why || list.none;
  }
  return read;
}

// Whose the listener is that a connection to Seerr reaches: own, foreign, none (nothing is listed
// there, as while Seerr is down), unknown (none was found, and the host does not give one of the
// lists) or unread (a list that the host gives could not be read, or names no account for the
// listener). On a host that gives one of the two lists, a listener found in it decides: none that
// the other list could hold is reached before it, as two listeners of two accounts that both take
// a connection to this address cannot be on one port. `takesIpv4` is false for a listener of
// another account of which the list does not say that it takes a connection to this address.
function listenerOwner(read) {
  if (read.failed) return { owner: 'unread', why: read.failed };
  for (const address of NEAREST_FIRST) {
    const seen = read.listeners.get(address);
    if (!seen) continue;
    if (!seen.named) return { owner: 'unread', why: 'the list names no account for the listener' };
    return seen.other === undefined ? { owner: 'own' } : { owner: 'foreign', uid: seen.other, takesIpv4: address !== EVERY_IPV6 };
  }
  return read.why ? { owner: 'unknown', why: read.why } : { owner: 'none' };
}

// The pages the proxy answers with itself. Anybody on the web can be shown them, so none names an
// address, a port, a file or another account: that is in the log, or in what Status / Help says.
// Status / Help knows these pages by their first words (_proxy_own_answer).
const WHAT_NEXT = '\nIf this does not clear and Seerr is yours, run seerr.sh and choose "Status / Help": it says what is wrong.';
const NOT_SEERR = 'Seerr is not running, so nothing was sent.' + WHAT_NEXT;
const NOT_CHECKED =
  'Seerr was not reached: the proxy could not make sure that it is Seerr that answers, so nothing was sent.' + WHAT_NEXT;
// Seerr listens only once it has finished starting, so a refused connection usually means "not yet"
const NOT_YET = 'Seerr is not answering yet. A start takes up to a minute: reload this page shortly.' + WHAT_NEXT;
const NOT_USABLE = "Seerr's answer could not be used." + WHAT_NEXT;
const BUSY = 'Seerr is busy: too many requests wait for it. Reload this page shortly.';
const TOO_LARGE = 'This request is larger than any that Seerr takes.';
const refusal = (page) => Object.assign(new Error('the connection was not made to Seerr'), { code: 'NOT_SEERR', page });
// A connection that was taken though no listener is listed: a Seerr that stops at that moment
// leaves one, so it is no more than a Seerr that does not answer. Nothing is sent on it either.
const notListening = () => Object.assign(new Error('nothing listens there any more'), { code: 'NOT_LISTENING' });

// A read of the lists takes time on a host with many connections: it is made beside the requests
// that are under way, there is never more than one, and nothing asks for one but a new connection
// to Seerr and, once a second at the most, the look before a connection. A request on a connection
// that is kept needs none, nor does a connection that failed or a client that left. Whoever asks is
// given a read that began after it asked, as only such a read holds all that was so by then: those
// who ask while a read is under way share the one after it. A connection that asks says which one
// it is, so that the read which is made for it keeps its row.
const READ_AGAIN_MS = 1000;
let reading = null;
let readingNext = null;
let wantedNext = new Set();
let judged = null; // when the lists were last read, and the page for the browser where they say to keep away
function beginRead() {
  const wanted = wantedNext;
  wantedNext = new Set();
  reading = readSockets(wanted).then((read) => {
    reading = null;
    read.listener = listenerOwner(read);
    const { owner, takesIpv4 } = read.listener;
    judged = {
      at: performance.now(),
      page: owner === 'unread' ? NOT_CHECKED : owner === 'foreign' && takesIpv4 ? NOT_SEERR : null,
    };
    return read;
  });
  return reading;
}
function socketsNow(mine) {
  if (mine) wantedNext.add(mine);
  if (!reading) return beginRead();
  readingNext =
    readingNext ||
    reading.then(() => {
      readingNext = null;
      return reading || beginRead();
    });
  return readingNext;
}

// This end of a connection as the list names it, or nothing where the socket has no such end
function thisEnd(socket) {
  if (!net.isIPv4(socket.localAddress || '') || !socket.localPort) return '';
  return `${asKernel(socket.localAddress.split('.').map(Number))}:${portHex(socket.localPort)}`;
}

// The account that the list names for the other end of a connection this proxy made, or null where
// it names none: no such row, or one without a number.  mine = what thisEnd gave for the connection
function otherEndUid(read, mine) {
  const uid = mine ? read.ends.get(mine) : undefined;
  return uid !== undefined && /^\d+$/.test(uid) ? Number(uid) : null;
}

// What is wrong is logged when it is found, and again only after a listener or a connection of this
// account was seen in between.
let logged = null;
const report = (say) => {
  if (say === logged) return;
  if (say) console.error(say);
  logged = say;
};
const reportOwner = ({ owner, uid, why }) => {
  if (owner === 'own') {
    report(null);
  } else if (owner === 'foreign') {
    report(
      `Port ${TARGET_PORT} on ${TARGET_HOST} is held by a program of another account (uid ${uid}), not by Seerr. ` +
        'Nothing is forwarded to it. Check: systemctl --user status seerr'
    );
  } else if (owner === 'unknown') {
    report(
      `Could not read who listens on ${TARGET_HOST}:${TARGET_PORT}: this host gives no list of its sockets (${why}), ` +
        'so requests are forwarded without that check.'
    );
  } else if (owner === 'unread') {
    report(
      `Could not read who listens on ${TARGET_HOST}:${TARGET_PORT} (${why}): nothing is forwarded to Seerr ` +
        "until the host's list of sockets can be read again."
    );
  }
};

// Judge a connection that was just made, before anything is written on it: nothing when it may be
// used, else the error to end it with, which holds the page for the browser where it is one of its own
async function notSeerr(socket) {
  const mine = thisEnd(socket);
  const read = await socketsNow(mine);
  const { listener } = read;
  if (listener.owner === 'unread') {
    reportOwner(listener);
    return refusal(NOT_CHECKED);
  }
  const end = otherEndUid(read, mine);
  if (end !== null && end !== 0 && end !== OWN_UID) {
    reportOwner({ owner: 'foreign', uid: end });
    return refusal(NOT_SEERR);
  }
  if (listener.owner === 'none' && end !== OWN_UID) return notListening();
  reportOwner(listener);
  return listener.owner === 'foreign' ? refusal(NOT_SEERR) : null;
}

// A look at the listeners before a connection is made, so that a program of another account that
// is listed there is not even connected to, and nothing is while the lists cannot be read. Gives
// the page for the browser where no connection is to be made, else nothing. It decides nothing
// else: it goes by the last read where that is less than a second old, and whatever it says, each
// new connection is judged when it is made. A listener of another account that may take no
// connection here is left to that: where it takes none, nothing answers, and that is what the
// browser is told. The second is counted on a clock that only runs forward: the clock of the day
// can be set back, and what was read would then be kept for longer.
async function keepAway() {
  if (!judged || performance.now() - judged.at >= READ_AGAIN_MS) {
    const { listener } = await socketsNow();
    if (listener.owner !== 'foreign' || listener.takesIpv4) reportOwner(listener);
  }
  return judged.page;
}

// While the script changes the install, as through an update, Seerr is stopped and the proxy stays
// up, so that its port is never free for another account to take. The unit names the files that
// say a change is in progress, from the moment Seerr is stopped for it. While one of them is there,
// a Seerr that does not answer is being changed, and the browser is told that, and when to try
// again.
const CHANGE_FILES = (process.env.CHANGE_FILES || '').split(':').filter(Boolean);
const changing = () => CHANGE_FILES.some((file) => fs.existsSync(file));
const BEING_CHANGED =
  'Seerr is being installed or updated. It is back when that is done, which takes a few minutes: reload this page then.\n' +
  'If this does not clear, the change was cut off: run seerr.sh again and choose "Reinstall / Update", which finishes or undoes it.';
const TRY_AGAIN_SECONDS = 30;

// Every new connection to Seerr is judged as soon as it is made, and is handed to the agent, and so
// to a request, only once it was judged: until then nothing can be written on it. A connection that
// was judged stays with the program it was judged for, so one that is kept open and used again
// needs no second look. One that was refused is destroyed and never reaches the agent's pool.
//
// `timeout` is for how long a connection may be idle before the agent lets go of it. Seerr is a
// Node server, which closes an idle one 5 seconds after its last answer or a little later, and a
// request that is sent on it at that moment is lost. Without a limit here the agent keeps one until
// Seerr closes it, as it goes by the time that Seerr announces only where that is shorter than its
// own limit. It ends no request that is under way, however long the answer takes.
const IDLE_MS = 4000;
const agent = new http.Agent({ keepAlive: true, timeout: IDLE_MS });
const plainConnection = agent.createConnection.bind(agent);
agent.createConnection = (options, hand) => {
  const socket = plainConnection(options);
  let handed = false;
  const give = (err) => {
    if (handed) return;
    handed = true;
    socket.off('error', give);
    if (err) {
      socket.destroy();
      hand(err);
    } else {
      hand(null, socket);
    }
  };
  socket.once('error', give); // as while nothing listens there
  socket.once('connect', () => {
    notSeerr(socket).then((not) => {
      // One that ended while it was judged is not handed on either
      const ended = socket.destroyed && Object.assign(new Error('the connection to Seerr was closed'), { code: 'ECONNRESET' });
      give(not || ended || null);
    });
  });
};

// Answer a client with a page of the proxy's own. Where the answer of Seerr has begun already, it
// can only be broken off: a page written behind it would be taken for a part of it.
const answer = (res, status, page, headers = {}) => {
  if (res.headersSent) {
    res.destroy();
    return;
  }
  res.writeHead(status, { 'content-type': 'text/plain; charset=utf-8', ...headers });
  res.end(page);
};

// An answer of Seerr's that is none, or that the proxy cannot pass on. The page says no more than
// that, and the log says why, once for as long as it is the same.
let lastFault = null;
const notUsable = (res, why) => {
  if (why !== lastFault) console.error(`Seerr's answer could not be used: ${why}`);
  lastFault = why;
  answer(res, 502, NOT_USABLE);
};

// How many requests are under way at Seerr at once, at the most, and so how many connections to it.
// The others wait here, in the order they came. The agent's own limit would not do: it does not
// count the connections that are being judged. A request has its turn until it is closed, however
// it ended. Any account of the host can send requests here, so nothing that only the client decides
// may hold a turn:
//   - a request is given one only once its body has arrived whole (wholeBody). One that never does
//     holds its own connection, until REQUEST_MS are over. Seerr itself takes no body of more than
//     100 KB, and one of more than BODY_AT_MOST is refused here;
//   - an answer of which the client takes nothing for STALLED_MS is broken off, at the latest when
//     that time has passed twice, as Node looks only then.
// A request that Seerr itself is slow to answer does hold its turn.
// Nor does the row of those that wait grow without end: beyond WAITING_AT_MOST a client is told to
// come again.
const AT_ONCE = 64;
const WAITING_AT_MOST = 512;
const BODY_AT_MOST = 1024 * 1024;
const REQUEST_MS = 60000;
const STALLED_MS = 15000;
const waiting = [];
let underWay = 0;
const takeTurns = () => {
  while (underWay < AT_ONCE && waiting.length > 0) {
    const proxyReq = waiting.shift()();
    if (!proxyReq) continue; // the client left while it waited
    underWay += 1;
    proxyReq.once('close', () => {
      underWay -= 1;
      // Not at once: the agent has the connection back only when this event is through, and the
      // next request is to use it
      process.nextTick(takeTurns);
    });
  }
};

// The body of a request once it has arrived whole, or null as soon as it is too large. Of a client
// that leaves before that, nothing comes.
const wholeBody = (req) =>
  new Promise((done) => {
    let parts = [];
    let size = 0;
    req.on('data', (part) => {
      if (!parts) return;
      size += part.length;
      if (size <= BODY_AT_MOST) {
        parts.push(part);
        return;
      }
      parts = null;
      done(null);
    });
    req.on('end', () => done(parts && Buffer.concat(parts)));
  });

const onRequest = (req, res) => {
  let proxyReq = null;
  req.on('error', () => proxyReq?.destroy());
  res.on('close', () => {
    if (!res.writableEnded) proxyReq?.destroy();
  });
  wholeBody(req).then((body) => {
    if (res.destroyed) return; // the client left meanwhile
    if (!body) {
      answer(res, 413, TOO_LARGE, { connection: 'close' });
      return;
    }
    keepAway().then((page) => {
      if (res.destroyed) return;
      if (page) {
        answer(res, 502, page);
        return;
      }
      if (waiting.length >= WAITING_AT_MOST) {
        answer(res, 503, BUSY, { 'retry-after': '5' });
        return;
      }
      waiting.push(() => {
        if (!res.destroyed) proxyReq = forward(req, res, body);
        return proxyReq;
      });
      takeTurns();
    });
  });
};
// What a client says of its connection is said to the proxy, and what Seerr says of its connection
// likewise: neither is passed on. The host's web server says "Connection: close" with every
// request. Passed on, that had Seerr close the proxy's connection after each answer, so that every
// request needed a new connection, and with it a read of the lists of sockets. And what Seerr says
// of its connection would decide whether the client's is kept. So the proxy keeps its connections
// to Seerr whatever a client says, and closes or keeps a client's as that client asked.
// "Trailer" announces headers after a body, which the proxy does not pass on. It must not be passed on
// either: Node throws where a message that is not sent in chunks has it, and that ended the proxy.
// "Upgrade" is a wish for another protocol, as for a WebSocket. Seerr has none, and a server may
// answer such a request as if nothing was wished for, which is what happens here: nothing listens
// for the "upgrade" event of the servers below, and Node then treats it as any other request. So
// there is no connection to Seerr that is not judged, counted and ended as all are.
const OF_ONE_CONNECTION = ['connection', 'keep-alive', 'trailer', 'upgrade'];

// The addresses that a request says it came by: each server on the way writes the address that it
// saw behind those that are there. The host's web server is the last, and what stands before its
// word is what the client wrote itself. Seerr takes the first for the client's own, writes it to its
// log and tells it to Jellyfin or Emby at a sign-in, so only the last is passed on.
const lastSeen = (headers) => {
  const last = String(headers['x-forwarded-for'] ?? '').split(',').pop().trim();
  if (last) headers['x-forwarded-for'] = last;
  else delete headers['x-forwarded-for'];
};

// How a text that the proxy has changed may be kept. Kept and used without asking, it would be wrong
// as soon as the proxy changes it in another way, so a browser asks each time. What Seerr says must
// not be stored at all, or only by the browser itself, stays so. The files under /_next/static/ have
// their content in their name, and are kept for a day, to avoid tripping the rate limits of the
// host's web server: only those that are there, as one that is missing during an update is there
// after it.
const keeping = (url, status, said = '') => {
  if (status === 200 && url.startsWith('/_next/static/')) return 'public, max-age=86400';
  if (/\bno-store\b/i.test(said)) return said;
  return /\bprivate\b/i.test(said) ? 'private, no-cache' : 'no-cache';
};

// A text is held whole to be changed. Nothing of Seerr's comes near this size.
const TEXT_AT_MOST = 32 * 1024 * 1024;

// Send a request on to Seerr and its answer back. Gives the request to Seerr.
// body = the whole body of the request
const forward = (req, res, body) => {
  const url = seerrPath(stripBase(req.url || '/'));
  const headers = { ...req.headers };
  delete headers['accept-encoding']; // prevent upstream compression so text paths can be rewritten
  for (const name of OF_ONE_CONNECTION) delete headers[name];
  lastSeen(headers);

  const proxyReq = http.request(
    { hostname: TARGET_HOST, port: TARGET_PORT, path: url, method: req.method, headers, agent },
    (proxyRes) => {
      proxyRes.on('error', (err) => {
        if (!res.writableEnded && !res.destroyed) notUsable(res, err.message);
      });
      // Node reads a status below 100 and refuses to write one, and that ended the proxy
      const status = proxyRes.statusCode;
      if (!(status >= 200)) {
        notUsable(res, `its status is ${status}`);
        proxyRes.destroy();
        return;
      }
      const outHeaders = { ...proxyRes.headers };
      for (const name of OF_ONE_CONNECTION) delete outHeaders[name];

      // Rewrite Location redirects (/setup -> <BASE_PATH>/setup, etc.)
      if (
        typeof outHeaders.location === 'string' &&
        outHeaders.location.startsWith('/') &&
        !outHeaders.location.startsWith('//') &&
        outHeaders.location !== BASE_PATH &&
        !outHeaders.location.startsWith(BASE_PATH + '/')
      ) {
        outHeaders.location = outHeaders.location === '/' ? `${BASE_PATH}/` : `${BASE_PATH}${outHeaders.location}`;
      }

      // Scope cookies to this app (Path=/ -> Path=<BASE_PATH>): on a hostname shared by many accounts,
      // a cookie set for "/" is sent to every other account's apps as well
      const setCookie = outHeaders['set-cookie'];
      if (setCookie !== undefined && BASE_PATH) {
        const scope = (cookie) =>
          String(cookie).replace(/(;\s*path\s*=\s*)\/(?=\s*(?:;|$))/gi, (match, attr) => `${attr}${BASE_PATH}`);
        outHeaders['set-cookie'] = Array.isArray(setCookie) ? setCookie.map(scope) : scope(setCookie);
      }

      if (!isText(outHeaders['content-type'])) {
        res.setTimeout(STALLED_MS, () => res.destroy());
        res.writeHead(status, outHeaders);
        proxyRes.pipe(res);
        return;
      }

      const chunks = [];
      let size = 0;
      proxyRes.on('data', (c) => {
        size += c.length;
        if (size <= TEXT_AT_MOST) {
          chunks.push(c);
          return;
        }
        notUsable(res, `it is a text larger than ${TEXT_AT_MOST} bytes`);
        proxyRes.destroy();
      });
      proxyRes.on('end', () => {
        let text = Buffer.concat(chunks).toString('utf8');
        const replacements = url.startsWith('/api/') ? API_REPLACEMENTS : REGEX_REPLACEMENTS;
        for (const [pattern, replacement] of replacements) {
          text = text.replace(pattern, replacement);
        }
        if (/text\/html/i.test(outHeaders['content-type'] || '')) {
          text = text.replace(/<head([^>]*)>/i, `<head$1>${HISTORY_SHIM}`);
        }
        const buf = Buffer.from(text, 'utf8');
        delete outHeaders['transfer-encoding'];
        delete outHeaders['content-encoding'];
        delete outHeaders['etag'];
        delete outHeaders['last-modified'];
        // An answer to HEAD has no body, so the size a GET would have after the changes is not known
        if (req.method === 'HEAD') delete outHeaders['content-length'];
        else outHeaders['content-length'] = String(buf.length);
        outHeaders['cache-control'] = keeping(url, status, outHeaders['cache-control']);
        res.writeHead(status, outHeaders);
        res.end(buf);
      });
    }
  );

  // Seerr was asked for no other protocol, so an answer that changes to one is none
  proxyReq.on('upgrade', (proxyRes, socket) => {
    socket.destroy();
    notUsable(res, `its status is ${proxyRes.statusCode}`);
  });

  proxyReq.on('error', (err) => {
    if (res.destroyed || res.writableEnded) return; // the client left, or has its answer
    if (err.code === 'NOT_SEERR') answer(res, 502, err.page);
    else if (!res.headersSent && changing()) answer(res, 503, BEING_CHANGED, { 'retry-after': String(TRY_AGAIN_SECONDS) });
    else if (err.code === 'ECONNREFUSED' || err.code === 'NOT_LISTENING') answer(res, 502, NOT_YET);
    else notUsable(res, err.message);
  });

  proxyReq.end(body);
  return proxyReq;
};
// One server for each address that is listened on
const servers = [];
const newServer = () => {
  const server = http.createServer({ requestTimeout: REQUEST_MS }, onRequest);
  servers.push(server);
  return server;
};

// True once the proxy was told to end: no address is tried again after that
let stopping = false;

// Listen on one address. While another program holds the port there, the proxy stays up and tries
// again each second, so that it takes the port as soon as it is free. A proxy that ended over it
// would be started again by systemd a few times only (the unit's start limit), and the port, where
// the host sends what is meant for Seerr, would then stay free for any account of the host until
// somebody ran the script. It says so once, not at each try. Any other error is the caller's.
// host = the address  held = what to say once while the port is held there
// listening = called when it listens  failed = called with any other error
const PORT_RETRY_MS = 1000;
const listenAt = (host, held, listening, failed) => {
  const server = newServer();
  let said = false;
  server.on('listening', () => {
    said = false;
    listening();
  });
  server.on('error', (err) => {
    if (err.code !== 'EADDRINUSE' || server.listening) {
      failed(err);
      return;
    }
    if (!said) {
      said = true;
      console.error(held(err));
    }
    setTimeout(() => {
      if (stopping) return;
      // As Node's manual has it for this error: closed first, then asked to listen again
      server.close();
      server.listen(LISTEN_PORT, host);
    }, PORT_RETRY_MS);
  });
  server.listen(LISTEN_PORT, host);
};

for (const sig of ['SIGTERM', 'SIGINT']) {
  process.on(sig, () => {
    stopping = true;
    let open = servers.length;
    if (open === 0) process.exit(0); // told to end before it listened
    // A server that never listened is closed already, and says so to the same function
    for (const server of servers) {
      server.close(() => {
        open -= 1;
        if (open === 0) process.exit(0);
      });
    }
  });
}

// Before the proxy listens, and so before any other account can ask anything of it: the lists of
// sockets are opened and read once. Whether this host gives them is decided by this read, and by
// no later one (NO_LIST). What it found of the listener is not kept.
const atStart = (await beginRead()).listener;
started = true;
judged = null; // the first look is one of its own
// Said at once: that this host gives no list at all, so that nothing is checked, and a list that
// fails. Whose the listener is, where there is one by now, is said when a request needs it.
if (atStart.owner === 'unread' || lists.every((list) => list.none)) reportOwner(atStart);

// The address the proxy is for. Any error but a port that is held ends the proxy with that error,
// as before, and systemd starts it again.
listenAt(
  LOOPBACK,
  (err) =>
    `Could not listen on ${LOOPBACK}:${LISTEN_PORT}: another program holds the port (${err.message}). ` +
    'The proxy stays up and tries again each second.',
  () => {
    const target = TARGET_HOST === LOOPBACK ? '' : TARGET_HOST;
    console.log(`Seerr subpath proxy listening on http://${LOOPBACK}:${LISTEN_PORT} -> ${target}:${TARGET_PORT} (base: ${BASE_PATH})`);
  },
  (err) => {
    throw err;
  }
);

// The second address is an extra: when it cannot be listened on, that is said and 127.0.0.1 goes on
// serving. A port that is held there is tried again each second as well. After any other error,
// as for an address this machine does not have, a restart of the proxy is what tries it again.
if (LISTEN_HOST && LISTEN_HOST !== LOOPBACK) {
  listenAt(
    LISTEN_HOST,
    (err) =>
      `Could not listen on ${LISTEN_HOST}:${LISTEN_PORT}: another program holds the port (${err.message}). ` +
      `The proxy goes on serving on ${LOOPBACK}:${LISTEN_PORT} alone, and tries that address again each second.`,
    () => {
      console.log(`Seerr subpath proxy also listening on http://${LISTEN_HOST}:${LISTEN_PORT}`);
    },
    (err) => {
      console.error(
        `Could not listen on ${LISTEN_HOST}:${LISTEN_PORT} (${err.message}). ` +
          `The proxy goes on serving on ${LOOPBACK}:${LISTEN_PORT} alone. ` +
          'To try that address again, restart it: systemctl --user restart seerr-proxy'
      );
    }
  );
}
EOF
}

# Status 1, with a message, when env.conf cannot be edited safely: it is not a readable file, or a
# line ends in a backslash, which systemd joins with the next one. A missing file can be written.
# Called before anything is stopped or changed.
_env_conf_editable() {
	local file="$SEERR_DIR/env.conf" i
	local -a lines=()
	_path_state "$file"
	case $? in
		0)
			if ! { [[ -f $file ]] && mapfile -t lines 2> /dev/null < "$file"; }; then
				_warn "$file is not a file that can be read"
				return 1
			fi
			;;
		1) return 0 ;;
		*)
			_warn "$file cannot be read"
			return 1
			;;
	esac
	for ((i = 0; i < ${#lines[@]}; i++)); do
		if [[ ${lines[i]%$'\r'} == *\\ ]]; then
			_warn "Line $((i + 1)) of $file ends in a backslash, which joins it to the next line. Remove the backslash and run this again."
			return 1
		fi
	done
}

# Set PORT, CONFIG_DIRECTORY and HOST in env.conf and keep every other line where it is. Each of the
# three ends up on one line, where its first one was: later ones are removed, as they would win over
# it. The file is replaced only once the new one is written, so a failure (status 1) leaves it alone.
# A file _env_conf_editable refuses is left alone.
# $1 = port, "" to leave PORT as it is  $2 = HOST address, "" to remove the line, @keep to leave it
_env_conf_set() {
	local port="$1" host="$2" file="$SEERR_DIR/env.conf" tmp key line i
	local -a keys=(PORT CONFIG_DIRECTORY HOST) lines=() kept=()
	local -A new=() last=() done_key=()

	# A line written after a line ending in a backslash would become part of its value, and removing
	# or replacing one would change what the line after it means
	_env_conf_editable || return 1
	_path_state "$file"
	case $? in
		0) { [[ -f $file ]] && mapfile -t lines < "$file"; } || return 1 ;;
		1) lines=("# Specify on which port to listen") ;;
		*) return 1 ;;
	esac
	# The line in effect for each key, which is what "leave it as it is" means
	for line in ${lines[@]+"${lines[@]}"}; do
		for key in "${keys[@]}"; do
			[[ ! $line =~ ^[[:space:]]*${key}[[:space:]]*= ]] || last[$key]="$line"
		done
	done
	new[PORT]="${last[PORT]:-}"
	[[ -z $port ]] || new[PORT]="PORT=$port"
	new[CONFIG_DIRECTORY]="CONFIG_DIRECTORY=$CONFIG_DIR"
	case "$host" in
		@keep) new[HOST]="${last[HOST]:-}" ;;
		"") new[HOST]="" ;;
		*) new[HOST]="HOST=$host" ;;
	esac

	for ((i = 0; i < ${#lines[@]}; i++)); do
		line="${lines[i]}"
		for key in "${keys[@]}"; do
			[[ $line =~ ^[[:space:]]*${key}[[:space:]]*= ]] || continue
			line=""
			[[ -n ${done_key[$key]:-} || -z ${new[$key]} ]] || line="${new[$key]}"
			done_key[$key]=1
			# An empty result drops the line
			[[ -n $line ]] || continue 2
			break
		done
		kept+=("$line")
	done
	for key in "${keys[@]}"; do
		[[ -n ${done_key[$key]:-} || -z ${new[$key]} ]] || kept+=("${new[$key]}")
	done

	# mktemp makes the file with mode 600
	tmp="$(mktemp "$file.XXXXXX")" || return 1
	if ! { printf '%s\n' "${kept[@]}" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$file"; }; then
		rm -f "$tmp"
		return 1
	fi
}

# Wait until Seerr answers HTTP on the address in env.conf. systemd reports the service as active
# the moment its process starts, but Seerr only listens once its database and Next.js are up,
# which takes from a few seconds to over a minute on a busy host; until then the subpath proxy
# can only answer "connect ECONNREFUSED". Returns 1 when the service has stopped, keeps crashing
# and being restarted, or does not answer in time. After the timeout it goes on up to the maximum,
# for a slow host or a long database migration, only while the service stays active and has not
# restarted.  $1 = timeout in seconds  $2 = maximum in seconds
_wait_for_seerr() {
	local timeout="${1:-180}" max="${2:-600}"
	local port="" host="" state="" restarts="" first_restarts="" waited=0 rc=0

	((max >= timeout)) || max="$timeout"
	port="$(_env_conf_get PORT)"
	host="$(_env_conf_get HOST)"
	if [[ ! $port =~ ^[0-9]+$ ]]; then
		return 1
	fi
	host="${host:-127.0.0.1}"

	while ((waited < max)); do
		# Any HTTP answer counts, whatever its status: it proves Seerr is listening
		rc=0
		curl -s -o /dev/null --noproxy '*' --max-time 3 "$(_app_url http "$host" "$port" /api/v1/status)" 2> /dev/null \
			|| rc=$?
		[[ $rc -ne 0 ]] || return 0
		# A port that accepts the connection and says nothing takes curl's own 3 seconds
		((rc != 28)) || waited=$((waited + 3))
		state="$(systemctl --user is-active seerr 2> /dev/null || true)"
		if [[ $state == "failed" || $state == "inactive" ]]; then
			return 1
		fi
		# Restart=on-failure hides a crash loop behind an "active" state: count the restarts
		restarts="$(systemctl --user show seerr --property=NRestarts 2> /dev/null | cut -d'=' -f2 | tr -d '[:space:]')"
		if [[ $restarts =~ ^[0-9]+$ ]]; then
			first_restarts="${first_restarts:-$restarts}"
			if ((restarts - first_restarts >= 3)); then
				return 1
			fi
		fi
		if ((waited >= timeout)) \
			&& [[ $state != "active" || ! $restarts =~ ^[0-9]+$ || $restarts != "$first_restarts" ]]; then
			return 1
		fi
		sleep 1
		waited=$((waited + 1))
	done
	return 1
}

_disable_proxy_service() {
	if [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]] || systemctl --user is-active --quiet seerr-proxy 2> /dev/null; then
		_step "Disabling subpath proxy service..."
		systemctl --user disable --now seerr-proxy 2> /dev/null || true
		if ! _unit_is_stopped seerr-proxy; then
			_warn "seerr-proxy.service could not be stopped"
			return 1
		fi
		if ! rm -f "$SYSTEMD_DIR/seerr-proxy.service" "$SEERR_DIR/proxy.mjs"; then
			_warn "Could not remove $SYSTEMD_DIR/seerr-proxy.service and $SEERR_DIR/proxy.mjs"
			return 1
		fi
		if ! systemctl --user daemon-reload; then
			_warn "systemctl --user daemon-reload failed: is the systemd user session available?"
			return 1
		fi
	fi
}

_find_first_file() {
	local f
	for f in "$@"; do
		if [[ -f $f ]]; then
			printf '%s\n' "$f"
			return 0
		fi
	done
	return 1
}

_xml_tag() {
	local tag="$1" file="$2"
	sed -n "s|.*<${tag}>\(.*\)</${tag}>.*|\1|p" "$file" 2> /dev/null | head -n 1 | tr -d '\r'
}

_ini_val() {
	local key="$1" file="$2"
	grep -m1 -E "^[[:space:]]*${key}[[:space:]]*=" "$file" 2> /dev/null \
		| cut -d'=' -f2- | sed -E 's/^[[:space:]"'\'']+|[[:space:]"'\''\r]+$//g'
}

# Print the address Seerr's settings get for an app, from the address the app binds to. An app that
# names an address of its own keeps it. One that answers on every address is reached at this user's
# subnet address when _resolve_subnet_ip found one, and at 127.0.0.1 when it found none.
_normalize_bind_host() {
	local raw="${1:-}"
	case "$raw" in
		"" | "*" | "0.0.0.0" | "::" | "[::]") printf '%s\n' "${SUBNET_IP:-127.0.0.1}" ;;
		*) printf '%s\n' "$raw" ;;
	esac
}

_normalize_url_base() {
	local raw="${1:-}"
	raw="${raw#"${raw%%[![:space:]]*}"}"
	raw="${raw%"${raw##*[![:space:]]}"}"
	raw="${raw%/}"
	if [[ -z $raw || $raw == "/" ]]; then
		printf '\n'
	elif [[ $raw == /* ]]; then
		printf '%s\n' "$raw"
	else
		printf '/%s\n' "$raw"
	fi
}

_find_radarr_xml() {
	local u
	u="$(whoami)"
	_find_first_file \
		"$HOME/.config/radarr/config.xml" \
		"$HOME/.config/Radarr/config.xml" \
		"/opt/appdata/${u}/radarr/config.xml"
}

_find_sonarr_xml() {
	local u
	u="$(whoami)"
	_find_first_file \
		"$HOME/.config/sonarr/config.xml" \
		"$HOME/.config/Sonarr/config.xml" \
		"$HOME/.config/NzbDrone/config.xml" \
		"/opt/appdata/${u}/sonarr/config.xml"
}

_find_tautulli_ini() {
	local u
	u="$(whoami)"
	_find_first_file \
		"$HOME/.config/tautulli/config.ini" \
		"$HOME/.config/Tautulli/config.ini" \
		"$HOME/Apps/Tautulli/config.ini" \
		"/opt/appdata/${u}/tautulli/config.ini"
}

# Print every IPv4 address assigned to this machine, one per line, read from the kernel's address
# table. `ip addr` is not used because it is permission-denied on the shared hosts. In the table
# each local address is a line ending in the IP, followed by a "/32 host LOCAL" line.
# Returns 1 when the table cannot be read.  $1 = table (defaults to /proc/net/fib_trie)
_local_ipv4_addresses() {
	local table="${1:-/proc/net/fib_trie}"
	if [[ ! -r $table ]]; then
		return 1
	fi
	awk '/32 host LOCAL/ && prev ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print prev } { prev = $NF }' "$table" 2> /dev/null \
		| sort -u
}

# True when the IPv4 address can be bound for standalone use: a specific, non-loopback address
# that is assigned to this machine. If the address table cannot be read there is nothing to check
# against, so the address is accepted rather than rejected.
_is_usable_bind_ipv4() {
	local addr="$1"
	if [[ ! $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || $addr == "0.0.0.0" || $addr == 127.* ]]; then
		return 1
	fi
	local locals
	locals="$(_local_ipv4_addresses)" || return 0
	if [[ -z $locals ]]; then
		return 0
	fi
	grep -qxF "$addr" <<< "$locals"
}

# Find this user's subnet IP when subnet.lock is gone. On the shared hosts each user owns the
# address 10.<uid / 10>.<uid % 10>.<n>, so pick the local address that starts with that prefix.
# Local addresses come from the kernel table and, as a second source, `hostname -I`.
_subnet_ip_from_uid() {
	local uid prefix
	uid="$(id -u)"
	prefix="10.$((uid / 10)).$((uid % 10))."
	{
		_local_ipv4_addresses
		hostname -I 2> /dev/null | tr ' ' '\n'
	} | awk -v prefix="$prefix" 'index($0, prefix) == 1 && $0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/' \
		| sort -t. -k4,4n -u | head -n 1
}

# Print the IPv4 addresses this user's listening TCP sockets are bound to, most used first, read
# from /proc/net/tcp (state 0A = listening, column 8 = owning uid). The local address is 8 hex
# digits in the machine's byte order, little-endian on x86, so the bytes are read back to front.
# Only finds an address while one of the user's apps is running and bound to it.
# Returns 1 when the table cannot be read.  $1 = table (defaults to /proc/net/tcp)
_listening_ipv4_addresses() {
	local table="${1:-/proc/net/tcp}"
	if [[ ! -r $table ]]; then
		return 1
	fi
	awk -v uid="$(id -u)" '
        function hex(h,    i, n) {
            n = 0
            h = toupper(h)
            for (i = 1; i <= length(h); i++) {
                n = n * 16 + index("0123456789ABCDEF", substr(h, i, 1)) - 1
            }
            return n
        }
        NR > 1 && $4 == "0A" && $8 == uid && length($2) == 13 {
            print hex(substr($2, 7, 2)) "." hex(substr($2, 5, 2)) "." hex(substr($2, 3, 2)) "." hex(substr($2, 1, 2))
        }
    ' "$table" 2> /dev/null | sort | uniq -c | sort -k1,1nr -k2,2 | awk '{ print $2 }'
}

# The 10.x address most of this user's listening sockets are bound to, if any
_subnet_ip_from_sockets() {
	_listening_ipv4_addresses | awk '/^10\./ { print; exit }'
}

# Work out this user's subnet IP: the address Radarr/Sonarr bind to, and the one Seerr binds to
# in standalone mode. Every source that can know it is read and compared:
#   1. ~/.install/subnet.lock (sometimes deleted and never regenerated)
#   2. the user id lookup in the kernel's address table
#   3. the address the user's running apps are listening on
#   4. the BindAddress in the Radarr config, then the Sonarr config
#   5. the address saved in the ledger by an earlier run
# The first source in that order whose address is really assigned to this machine wins; sources
# that agree are named, and any that disagree are warned about. Sets SUBNET_IP (empty when no
# source gives a usable address); _save_ledger then records it so it survives a lost subnet.lock.
_resolve_subnet_ip() {
	SUBNET_IP=""
	local lock="$INSTALL_DIR/subnet.lock"
	local names=() values=()
	local addr="" xml="" i chosen=-1

	if [[ -f $lock ]]; then
		addr="$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$lock" 2> /dev/null | head -n 1)"
		if [[ -n $addr ]]; then
			names+=("subnet.lock")
			values+=("$addr")
		fi
	fi

	addr="$(_subnet_ip_from_uid)"
	if [[ -n $addr ]]; then
		names+=("the user id lookup")
		values+=("$addr")
	fi

	addr="$(_subnet_ip_from_sockets)"
	if [[ -n $addr ]]; then
		names+=("your apps' listening sockets")
		values+=("$addr")
	fi

	if xml="$(_find_radarr_xml)"; then
		addr="$(_xml_tag BindAddress "$xml")"
		if [[ $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
			names+=("the Radarr config")
			values+=("$addr")
		fi
	fi
	if xml="$(_find_sonarr_xml)"; then
		addr="$(_xml_tag BindAddress "$xml")"
		if [[ $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
			names+=("the Sonarr config")
			values+=("$addr")
		fi
	fi

	_load_ledger
	if [[ -n $LEDGER_SUBNET_IP ]]; then
		names+=("the ledger")
		values+=("$LEDGER_SUBNET_IP")
	fi

	if ((${#values[@]} > 0)); then
		for i in "${!values[@]}"; do
			if _is_usable_bind_ipv4 "${values[$i]}"; then
				chosen=$i
				break
			fi
		done
	fi

	# What is said of the search is one box
	local -a said=()
	[[ -f $lock ]] || said+=("$lock not found — checking the other sources")
	if ((chosen < 0)); then
		_warn ${said[@]+"${said[@]}"} "Could not determine your subnet IP (subnet.lock, user id lookup, listening sockets, Radarr/Sonarr config, ledger)"
		return 0
	fi
	((${#said[@]} == 0)) || _warn "${said[@]}"

	SUBNET_IP="${values[$chosen]}"
	local agree="" differ=()
	for i in "${!values[@]}"; do
		if ((i == chosen)); then
			continue
		fi
		if [[ ${values[$i]} == "$SUBNET_IP" ]]; then
			agree+="${agree:+, }${names[$i]}"
		else
			differ+=("${names[$i]} has ${values[$i]}")
		fi
	done

	_ok "Subnet IP ${SUBNET_IP} (from ${names[$chosen]}${agree:+; confirmed by ${agree}})"
	if ((${#differ[@]} > 0)); then
		# Every source that names another address, in one box
		said=()
		for addr in "${differ[@]}"; do
			said+=("${addr} instead — using ${SUBNET_IP}, check which is right")
		done
		_warn "${said[@]}"
	fi
}

_is_radarr_installed() {
	local xml
	xml="$(_find_radarr_xml)" || return 1
	[[ -n "$(_xml_tag Port "$xml")" && -n "$(_xml_tag ApiKey "$xml")" ]]
}

_is_sonarr_installed() {
	local xml
	xml="$(_find_sonarr_xml)" || return 1
	[[ -n "$(_xml_tag Port "$xml")" && -n "$(_xml_tag ApiKey "$xml")" ]]
}

_is_tautulli_installed() {
	local ini
	ini="$(_find_tautulli_ini)" || return 1
	[[ -n "$(_ini_val http_port "$ini")" && -n "$(_ini_val api_key "$ini")" ]]
}

_detect_installed_apps_label() {
	local found=()
	if _is_radarr_installed; then
		found+=("Radarr")
	fi
	if _is_sonarr_installed; then
		found+=("Sonarr")
	fi
	if _is_tautulli_installed; then
		found+=("Tautulli")
	fi

	if ((${#found[@]} > 0)); then
		local joined=""
		printf -v joined '%s, ' "${found[@]}"
		printf '%s' "${joined%, }"
	fi
}

# GET a Radarr/Sonarr API endpoint. The key goes to curl on stdin (-H @-), never on its command
# line, so other users on the host cannot read it from the process list. A redirect is not followed:
# curl would repeat the key to whatever host it names. What comes back from one is no answer of the
# app, and the callers take nothing but the JSON they asked for.
_arr_api_get() {
	local host="$1" url="$2" key="$3"
	# Never through a proxy named in the environment: it would be sent the key
	local opts=(-fsS --noproxy '*' --max-time 5)
	# A loopback instance normally has a self-signed certificate; verify any other host
	case "$host" in
		127.0.0.1 | localhost | ::1 | "[::1]") opts+=(-k) ;;
	esac
	printf 'X-Api-Key: %s\n' "$key" | curl "${opts[@]}" -H @- "$url" 2> /dev/null
}

# Which mode the current install runs in: 1 = behind the Ombi subpath proxy, 0 = standalone
_installed_proxy_mode() {
	_load_ledger
	if [[ -n $LEDGER_USE_OMBI_PROXY ]]; then
		printf '%s\n' "$LEDGER_USE_OMBI_PROXY"
	elif [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
		printf '1\n'
	else
		printf '0\n'
	fi
}

# Print settings.json with the proxy settings for the given mode applied.
#   proxy mode: trustProxy on; applicationUrl set unless the user chose their own
#   standalone: undo only what this script set earlier (its own .../ombi applicationUrl + trustProxy)
# An applicationUrl counts as the script's own when it is on this host and ends in /ombi, which
# also covers one written for a different subpath, so it is brought in line with OMBI_BASE_PATH.
#   login defaults (sign-in with the media server only) are written only when asked for: to a
#   brand-new file, and to that of a Seerr which this run's own sign-in has just set up
_base_settings_filter() {
	local use_proxy="$1" login_defaults="$2" settings_file="$3"
	local origin host proxy="false" login="false"
	host="$(hostname -f 2> /dev/null)" || host=""
	origin="https://${host}"
	if [[ $use_proxy -eq 1 ]]; then
		# Without the name the address would be written as https:///<user>/ombi
		if [[ -z $host ]]; then
			_warn "Could not read this host's name (hostname -f), which the address of Seerr behind the proxy is made of" >&2
			return 1
		fi
		proxy="true"
	fi
	if [[ $login_defaults -eq 1 ]]; then
		login="true"
	fi

	jq \
		--arg origin "$origin" \
		--arg base "$OMBI_BASE_PATH" \
		--argjson proxy "$proxy" \
		--argjson login "$login" \
		'
        ((.main.applicationUrl // "") | (startswith($origin + "/") and endswith("/ombi"))) as $ours |
        if $proxy then
          .network.trustProxy = true |
          if (.main.applicationUrl // "") == "" or $ours then .main.applicationUrl = ($origin + $base) else . end
        elif $ours then
          .network.trustProxy = false |
          .main.applicationUrl = ""
        else . end |
        if $login then
          .main.localLogin = false |
          .main.mediaServerLogin = true |
          .main.newPlexLogin = false
        else . end
        ' "$settings_file"
}

# Make the settings.json that Seerr does not have yet, with the proxy settings for the given mode.
# With login_defaults=1 it also gets the Plex-only login defaults. An existing file is only ever
# changed by _settings_apply, and keeps whatever login options were chosen in Seerr.
_apply_base_settings() {
	local use_proxy="${1:-0}"
	local login_defaults="${2:-0}"
	local settings_file="$CONFIG_DIR/settings.json"

	if [[ -e $settings_file ]]; then
		_settings_apply "$use_proxy" 0
		return
	fi
	# Standalone with no settings yet: nothing to set or undo, Seerr creates the file on first start
	if [[ $use_proxy -ne 1 && $login_defaults -ne 1 ]]; then
		return 0
	fi

	mkdir -p "$CONFIG_DIR" || return 1
	chmod 700 "$CONFIG_DIR" 2> /dev/null || true

	_step "Initializing baseline Seerr settings.json..."
	local node_bin
	node_bin="$(_installed_node_bin)" || return 1
	(
		cd "$SEERR_DIR" \
			&& CONFIG_DIRECTORY="$CONFIG_DIR" NODE_ENV=production \
				"$node_bin" -e "const s = require('./dist/lib/settings'); s.getSettings().load().then(() => process.exit(0)).catch((e) => { console.error(e); process.exit(1); });"
	) >> "$log" 2>&1 || return 1
	_settings_valid "$settings_file" || return 1

	local tmp_json
	tmp_json="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}settings.XXXXXX")" || return 1
	if ! { _base_settings_filter "$use_proxy" "$login_defaults" "$settings_file" > "$tmp_json" \
		&& _settings_write "$tmp_json"; }; then
		rm -f "$tmp_json"
		return 1
	fi
	rm -f "$tmp_json"

	if [[ $use_proxy -eq 1 ]]; then
		_ok "Applied proxy settings (trustProxy=true, applicationUrl set for ${OMBI_BASE_PATH})"
	else
		_ok "Applied standalone settings (no subpath proxy settings left behind)"
	fi
	if [[ $login_defaults -eq 1 ]]; then
		_ok "Applied login defaults to the new settings.json (Plex-only login, newPlexLogin=false)"
	fi
}

# Set by _settings_apply: 1 when it wrote settings.json
SETTINGS_CHANGED=0
# 1 makes the next _settings_apply read settings.old.json in place of a broken settings.json
SETTINGS_USE_OLD=0
# 1 while the settings that are worked out get the login defaults as well. Only for a Seerr that this
# run's own sign-in has just set up, and only until the app links are written: a Seerr that its user
# set up keeps the login options that were chosen in it.
SETTINGS_LOGIN_DEFAULTS=0
# 1 while the settings that are worked out lose their links to Radarr, Sonarr and Tautulli, and get
# none. For a Seerr that is known not to be set up: whoever signs in to one first becomes its
# administrator, and would hold the API keys of the apps. An earlier version of this script linked
# the apps as it installed Seerr, whether or not anybody had signed in. That Seerr is not set up
# was read some time before the settings are written, before a download and a build for an update:
# so the links are taken out only of settings that still say so when they are worked out. Settings
# that say "set up" by then are those of a Seerr that has an administrator, and keep their links.
SETTINGS_UNLINK_APPS=0
# 1 while the settings that are worked out are made those of a Seerr that is not set up: without the
# links as above, and without a media server. For settings that are restored over a database which
# has no user, whatever they say of the setup themselves.
SETTINGS_AS_NEW=0
# One line for each app about what was done with its link
AUTO_NOTES=()
# The apps whose links the last _auto_config_compute took out, as "Radarr, Sonarr": "" for none
AUTO_UNLINKED=""
# The notification agents whose secrets it took out, as "Discord, Email": "" for none, and always
# "" unless the settings were made those of a Seerr that is not set up
AUTO_SECRET_AGENTS=""
# 1 when it took the name and the password out of the proxy of the network settings as well, and 0
# unless the settings were made those of a Seerr that is not set up
AUTO_SECRET_PROXY=0
# The same for the last _settings_apply, and only when it wrote the file without them
SETTINGS_UNLINKED=""

# Print a settings file without its links to Radarr, Sonarr and Tautulli: each is as Seerr writes it
# for a new install (server/lib/settings/index.ts), and nothing else is touched. The file is only
# read. Status 1, and nothing printed, when it is not a settings file.  $1 = file
_settings_without_apps() {
	_settings_valid "$1" || return 1
	jq '.radarr = [] | .sonarr = [] | .tautulli = {}' "$1"
}

# Print the names of the apps that a settings file holds a link to, as "Radarr, Sonarr, Tautulli",
# and nothing when it holds none. Radarr and Sonarr are linked by an entry in their list, Tautulli
# by an address or a key. Whatever else stands there, in a shape Seerr does not write, counts as a
# link too: a key can be in it. Status 1 when it is not a settings file.  $1 = file
_settings_linked_apps() {
	_settings_valid "$1" || return 1
	jq -r '
        def filled: if type == "array" or type == "object" then length > 0 else . != null and . != "" and . != false end;
        def one: if type == "object" then ((.hostname // "") != "" or (.apiKey // "") != "") else filled end;
        [(if (.radarr | filled) then "Radarr" else empty end),
         (if (.sonarr | filled) then "Sonarr" else empty end),
         (if (.tautulli | one) then "Tautulli" else empty end)] | join(", ")' "$1"
}

# Say that the links to the apps were taken out of a Seerr that is not set up, why, and where the
# settings from before are.  $1 = the apps, as "Radarr, Sonarr"  $2 = the backup of the change
_settings_unlinked_note() {
	_notice "Seerr is not set up, so its links to these apps were taken out of its settings: $1." \
		"Whoever signs in first to a Seerr that is not set up becomes its administrator, and would hold the API keys of the apps. Once Seerr is set up, \"Auto-Configure Apps\" links them again." \
		"The settings as they were are in the backup $2"
}

# Print what Seerr makes a new API key of: the time in milliseconds followed by a random UUID, which
# it then writes in base64 (v3.5.2, server/lib/settings/index.ts, generateApiKey). The UUID is the
# kernel's, a new one at every reading. Status 1, and nothing printed, when the system gives no such
# time or no UUID.
_seerr_api_key_seed() {
	local ms="" uuid=""
	ms="$(date +%s%3N 2> /dev/null)" || return 1
	{ read -r uuid < /proc/sys/kernel/random/uuid; } 2> /dev/null || return 1
	[[ $ms =~ ^[0-9]{13}$ && $uuid =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || return 1
	printf '%s%s\n' "$ms" "$uuid"
}

# Print the notification agents of a settings file that hold a password, a token or an address to
# send to, as "Discord, Email", and nothing when none does: the ones that _settings_as_new switches
# off and takes those out of. Agents that it removes whole, as Seerr v3.5.2 does not have them, are
# named last and together. Status 1 when it is not a settings file.  $1 = file
_settings_secret_agents() {
	_settings_valid "$1" || return 1
	jq -r "$JQ_SECRETS"' secrets_named' "$1"
}

# True when the proxy among the network settings of a settings file holds a name or a password, or
# is not in the shape Seerr writes: the one that _settings_as_new takes them out of and switches
# off.  $1 = file
_settings_secret_proxy() {
	_settings_valid "$1" || return 1
	jq -e "$JQ_SECRETS"' proxy_fate != "keep"' "$1" > /dev/null 2>&1
}

# Print a settings file as that of a Seerr that is not set up: without the links to the apps, marked
# not set up, and with no media server, each as Seerr writes it for a new install (v3.5.2,
# server/lib/settings/index.ts: mediaServerType 4 is "not configured"). With a media server type left
# in settings that are not set up, Seerr's setup opens at its third step and cannot be completed.
# The other secrets go as well, as whoever signs in first to that Seerr is its administrator and
# reads them in its settings: what the notification agents sign in and send with (JQ_SECRETS has the
# list), the Web Push keys and the secret that signs the sessions, both of which Seerr makes anew.
# So do the name and the password of the proxy among the network settings, which is switched off
# with them and keeps its address: Seerr cannot make those anew, so its user types them in again.
# Seerr's own API key, which lets a program do everything without signing in, is replaced by a new
# one. That one goes to jq in its environment, never as an argument. Where none can be made the
# field is left empty, and Seerr makes a key itself when it starts with none. Everything else is
# kept. The file is only read. Status 1, and nothing printed, when it is not a settings file.
# $1 = file
_settings_as_new() {
	local seed=""
	_settings_valid "$1" || return 1
	seed="$(_seerr_api_key_seed)" || seed=""
	JQ_KEY="$seed" jq "$JQ_SECRETS"'
        .radarr = [] | .sonarr = [] | .tautulli = {}
        | .public.initialized = false
        | .main.mediaServerType = 4
        | .plex = {name: "", ip: "", port: 32400, useSsl: false, libraries: []}
        | .jellyfin = {name: "", ip: "", port: 8096, useSsl: false, urlBase: "", externalHostname: "",
            jellyfinForgotPasswordUrl: "", libraries: [], serverId: "", apiKey: ""}
        | without_secrets' "$1"
}

# True when the text is exactly one JSON object
_json_object() {
	jq -e -s 'length == 1 and (.[0] | type) == "object"' <<< "$1" > /dev/null 2>&1
}

# Print the URL of an app. An IPv6 address needs brackets.  $1 = scheme  $2 = host  $3 = port  $4 = base
_app_url() {
	local host="$2"
	[[ $host != *:* || $host == \[* ]] || host="[$host]"
	printf '%s://%s:%s%s' "$1" "$host" "$3" "$4"
}

# True when Radarr or Sonarr answers at the URL with the key  $1 = host  $2 = URL  $3 = key
_arr_answers() {
	local reply
	reply="$(_arr_api_get "$1" "$2/api/v3/system/status" "$3")" && _json_object "$reply"
}

# True when Tautulli answers at the URL with the key. The key goes to curl on stdin, never on its
# command line, so other users on the host cannot read it from the process list. A redirect is not
# followed, as it would be sent the key: a Tautulli that answers with one does not answer here.
# $1 = host  $2 = URL  $3 = key
_tautulli_answers() {
	local opts=(-fsS --noproxy '*' --max-time 5 -G) reply
	case "$1" in
		127.0.0.1 | localhost | ::1 | "[::1]") opts+=(-k) ;;
	esac
	reply="$(curl "${opts[@]}" --data @- "$2/api/v2" 2> /dev/null <<< "apikey=$3&cmd=status")" || return 1
	jq -e -s 'length == 1 and .[0].response.result == "success"' <<< "$reply" > /dev/null 2>&1
}

# Link Tautulli in a working copy of settings.json, from its config.ini, by the same rules as
# _configure_arr_app. Status 1 when the copy could not be edited.  $1 = config.ini  $2 = the working copy
_configure_tautulli() {
	local ini="$1" settings_file="$2"
	local host port key base ssl_raw ssl="false" scheme="http" bind
	bind="$(_ini_val http_host "$ini")"
	host="$(_normalize_bind_host "$bind")"
	port="$(_ini_val http_port "$ini")"
	key="$(_ini_val api_key "$ini")"
	base="$(_normalize_url_base "$(_ini_val http_root "$ini")")"
	ssl_raw="$(_ini_val enable_https "$ini")"
	if [[ $ssl_raw == "1" || ${ssl_raw,,} == "true" ]]; then
		ssl="true"
		scheme="https"
		# Its certificate is checked at every address but a loopback one (_tautulli_answers), and one
		# it made itself passes no check: a Tautulli that answers on every address stays at 127.0.0.1
		host="$(SUBNET_IP="" _normalize_bind_host "$bind")"
	fi

	if [[ -z $key || ! $port =~ ^[0-9]+$ ]]; then
		return 0
	fi

	if ! jq -e '.tautulli | . == null or type == "object"' "$settings_file" > /dev/null 2>&1; then
		AUTO_NOTES+=("Tautulli: settings have an unknown shape, left unchanged")
		return 0
	fi

	# ours: this API key, or this port at a local address. free: no server is set up.
	local entry
	entry="$(JQ_KEY="$key" jq -r --arg host "$host" --argjson port "$port" '
        def at_local_host: . == $host or . == "127.0.0.1" or . == "localhost" or . == "::1";
        (.tautulli // {}) as $t |
        if $t.apiKey == env.JQ_KEY or ($t.port == $port and (($t.hostname // "") | at_local_host)) then "ours"
        elif ($t.hostname // "") == "" or ($t.apiKey // "") == "" then "free"
        else "other" end
        ' "$settings_file")" || return 1

	local stored=() done_note="added (${host}:${port}${base})"
	case "$entry" in
		other)
			AUTO_NOTES+=("Tautulli: Seerr is linked to a different Tautulli server, left unchanged")
			return 0
			;;
		ours)
			mapfile -t stored < <(jq -r '.tautulli |
                (if .useSsl == true then "https" else "http" end),
                (.hostname // ""), (.port // ""), (.urlBase // ""), (.apiKey // "")' "$settings_file")
			if _tautulli_answers "${stored[1]:-}" \
				"$(_app_url "${stored[0]:-}" "${stored[1]:-}" "${stored[2]:-}" "${stored[3]:-}")" "${stored[4]:-}"; then
				AUTO_NOTES+=("Tautulli: already linked, left unchanged")
				return 0
			fi
			done_note="connection repaired"
			;;
	esac

	if ! _tautulli_answers "$host" "$(_app_url "$scheme" "$host" "$port" "$base")" "$key"; then
		AUTO_NOTES+=('Tautulli: not answering, left unchanged. Start it and run "Auto-Configure Apps" again')
		return 0
	fi

	local out
	out="$(JQ_KEY="$key" jq --arg host "$host" --argjson port "$port" --argjson ssl "$ssl" --arg base "$base" '
        .tautulli = ((.tautulli // {}) * {hostname: $host, port: $port, useSsl: $ssl, urlBase: $base, apiKey: env.JQ_KEY})
        ' "$settings_file")" || return 1
	printf '%s\n' "$out" > "$settings_file" || return 1
	AUTO_NOTES+=("Tautulli: ${done_note}")
}

# Give settings that name Jellyfin or Emby as Seerr's media server the address of that server for a
# browser, where they hold none (_media_external_url): Seerr's links to a film or a show then open
# there. An address that is set is the user's own, or this script's from before, and is kept. Plex
# needs none. Settings without a server's address or Id are those of a Seerr that is signed in to
# none, and nothing is asked for them. Without an address that answers as this server the file is
# left as it is, and that is no failure. Adds a line to AUTO_NOTES for an address it writes. Status
# 1 only when the file cannot be written.  $1 = the settings file to read and to write
_configure_media_external() {
	local settings_file="$1" app="" url out
	local -a facts=()
	mapfile -t facts < <(jq -r '
        (.main.mediaServerType | if type == "number" then tostring else "" end),
        (.jellyfin.serverId | if type == "string" then . else "" end),
        (if ((.jellyfin.ip // "") | type == "string" and . != "") and (.jellyfin.externalHostname // "") == ""
         then "1" else "0" end)' "$settings_file" 2> /dev/null)
	[[ ${facts[2]:-0} == "1" ]] || return 0
	app="$(_media_server_of_type "${facts[0]:-}")"
	[[ $app == "jellyfin" || $app == "emby" ]] || return 0
	url="$(_media_external_url "$app" "${facts[1]:-}")" || return 0
	out="$(jq --arg url "$url" '.jellyfin.externalHostname = $url' "$settings_file")" || return 1
	printf '%s\n' "$out" > "$settings_file" || return 1
	AUTO_NOTES+=("$(_media_name "$app"): links in Seerr open at $url")
}

# Work out the new settings.json on a copy; the file read is not touched. Fills AUTO_NOTES. Settings
# that name Jellyfin or Emby get the address of that server for a browser where they hold none.
# Status 1 when the file read, or the result, is not a settings file. The login defaults are among
# the new settings only while SETTINGS_LOGIN_DEFAULTS says so. While SETTINGS_UNLINK_APPS or
# SETTINGS_AS_NEW says so, the links to the apps are taken out, AUTO_UNLINKED names the apps that
# had one, and no app is linked, whatever was asked for. For SETTINGS_UNLINK_APPS the links are
# taken out only where the file read still says that Seerr is not set up: where it says "set up"
# by now they stay, AUTO_UNLINKED names none, and no app is linked either. For SETTINGS_AS_NEW the
# other secrets go too, AUTO_SECRET_AGENTS names the notification agents that held one, and
# AUTO_SECRET_PROXY says whether the proxy of the network settings did.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1)  $3 = file to read  $4 = file to write
_auto_config_compute() {
	local use_proxy="$1" auto_apps="$2" in_file="$3" out_file="$4" app_config="" without=""
	AUTO_NOTES=()
	AUTO_UNLINKED=""
	AUTO_SECRET_AGENTS=""
	AUTO_SECRET_PROXY=0
	_settings_valid "$in_file" || return 1
	_base_settings_filter "$use_proxy" "$SETTINGS_LOGIN_DEFAULTS" "$in_file" > "$out_file" || return 1
	if [[ $SETTINGS_UNLINK_APPS -eq 1 || $SETTINGS_AS_NEW -eq 1 ]]; then
		auto_apps=0
		# Worked out in full before the copy is written again: it is never left half written
		if [[ $SETTINGS_AS_NEW -eq 1 ]]; then
			AUTO_UNLINKED="$(_settings_linked_apps "$out_file")" || return 1
			AUTO_SECRET_AGENTS="$(_settings_secret_agents "$out_file")" || return 1
			! _settings_secret_proxy "$out_file" || AUTO_SECRET_PROXY=1
			without="$(_settings_as_new "$out_file")" || return 1
		elif _settings_not_set_up "$out_file"; then
			AUTO_UNLINKED="$(_settings_linked_apps "$out_file")" || return 1
			[[ -z $AUTO_UNLINKED ]] || without="$(_settings_without_apps "$out_file")" || return 1
		fi
		[[ -z $without ]] || printf '%s\n' "$without" > "$out_file" || return 1
	fi
	# Not a link to an app, and no secret: whatever was asked for
	_configure_media_external "$out_file" || return 1
	if [[ $auto_apps -eq 1 ]]; then
		if app_config="$(_find_radarr_xml)"; then
			_configure_arr_app radarr "$app_config" "$out_file" || return 1
		fi
		if app_config="$(_find_sonarr_xml)"; then
			_configure_arr_app sonarr "$app_config" "$out_file" || return 1
		fi
		if app_config="$(_find_tautulli_ini)"; then
			_configure_tautulli "$app_config" "$out_file" || return 1
		fi
	fi
	_settings_valid "$out_file"
}

# True when both files hold the same JSON, however it is laid out
_json_same() {
	local first second
	first="$(jq -cS . "$1" 2> /dev/null)" || return 1
	second="$(jq -cS . "$2" 2> /dev/null)" || return 1
	[[ -n $first && $first == "$second" ]]
}

# Print one line for each value that differs, secrets masked: a key by all but its last four
# characters, and every text among the notification settings whole, as a password there can be
# short and an address can hold a token in any place. So is everything under the proxy among the
# network settings, of whatever kind, but the fields that are known to be plain: where that proxy is,
# what goes past it and whether it is used (hostname, port, bypassFilter, enabled, useSsl,
# bypassLocalAddresses, each directly under network.proxy). The name is as much a secret as the
# password, a proxy that is not the object Seerr writes (one address, a list) can hold both in any
# place, and so can a field this script does not know. A text in a plain field that holds an "@" is
# masked as well: an address can carry a name and a password in front of it.
# $1 = old file  $2 = new file
_settings_diff_report() {
	local report
	report="$(jq -r -s "$JQ_PATH_NAME"'
        def leaf: if type == "object" or type == "array" then length == 0 else true end;
        def filled: if type == "object" or type == "array" then length > 0 else false end;
        def leaves: . as $doc | [paths | select(. as $p | $doc | getpath($p) | leaf)];
        def secret: [.[] | strings |
            test("apikey|token|password|secret|authpass|webhookurl|botapi|authheader|private"; "i")] | any;
        def proxy_plain: length == 3 and (.[2] as $field |
            ["hostname", "port", "bypassFilter", "enabled", "useSsl", "bypassLocalAddresses"] | any(. == $field));
        def shown($p; $hidden; $whole):
            if . == "" then "\"\""
            elif $p[0:2] == ["network", "proxy"]
                and ((($p | proxy_plain) | not) or (type == "string" and test("@"))) then
                # Nothing is in a null, nor in the empty list or object that a leaf can be
                (if . == null or type == "object" or type == "array" then tojson else "****" end)
            elif $whole and type == "string" then "****"
            elif $hidden then (tostring | if length > 8 then "****" + .[-4:] else "****" end)
            elif type == "string" then (tojson | .[1:-1])
            else tojson end;
        .[0] as $old | .[1] as $new |
        ($old | leaves) as $a | ($new | leaves) as $b |
        (reduce $a[] as $p ({}; .[$p | tojson] = true)) as $in_old |
        (reduce $b[] as $p ({}; .[$p | tojson] = true)) as $in_new |
        ($b + ($a - $b))[] as $p |
        ($p | tojson) as $id |
        ($p | secret) as $hidden |
        ($p[0] == "notifications") as $whole |
        (try ($old | getpath($p)) catch null) as $was |
        (try ($new | getpath($p)) catch null) as $is |
        # A container that gained or lost its content is reported by what is inside it
        select((($was | filled) or ($is | filled)) | not) |
        select($in_old[$id] != $in_new[$id] or $was != $is) |
        "\($p | path_name): \(if $in_old[$id] then ($was | shown($p; $hidden; $whole)) else "(not set)" end) \u2192 \(if $in_new[$id] then ($is | shown($p; $hidden; $whole)) else "(not set)" end)"
        ' "$1" "$2")" || return 1
	printf '%s\n' "${report:-nothing to change}"
}

# Replace settings.json with the given file. The new file is written beside it first, under a name
# of this script's own, so that settings.json is never left half written. Status 1 leaves it
# untouched.
_settings_write() {
	local file="$CONFIG_DIR/settings.json" tmp
	[[ ! -d $file ]] || return 1
	tmp="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}settings.XXXXXX")" || return 1
	if ! { cat "$1" > "$tmp" && _settings_valid "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$file"; }; then
		rm -f "$tmp"
		return 1
	fi
}

_settings_notes() {
	local note
	for note in ${AUTO_NOTES[@]+"${AUTO_NOTES[@]}"}; do
		case "$note" in
			*"not answering"* | *"not added"* | *"unknown shape"* | *different*) _warn "$note" ;;
			*) _ok "$note" ;;
		esac
	done
}

# Bring settings.json up to date and print what changed. Nothing is written, and Seerr is not
# stopped, when nothing would change. A running Seerr is stopped for the write, because it writes
# this file itself, and started again. When systemd gives no answer, or Seerr does not stop, nothing
# is written. A settings.json that Seerr has not made yet is made first when the proxy or the app
# links have something to put in it. Sets SETTINGS_CHANGED, and SETTINGS_UNLINKED to the apps whose
# links the file was written without. Status 1 leaves an existing file untouched.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1)  $3 = 1 to say nothing where there is no file and
# nothing to put in one, as for a Seerr that is about to make its own (default 0)
_settings_apply() {
	local use_proxy="${1:-0}" auto_apps="${2:-0}" new_is_expected="${3:-0}"
	local file="$CONFIG_DIR/settings.json" input="$CONFIG_DIR/settings.json"
	local use_old="${SETTINGS_USE_OLD:-0}" work="" report="" line="" stopped=0 compute=0 create=0 rc=0
	SETTINGS_CHANGED=0
	SETTINGS_UNLINKED=""

	if [[ $use_old -eq 1 ]]; then
		input="$CONFIG_DIR/settings.old.json"
		compute=1
	elif [[ ! -e $file ]]; then
		if [[ $use_proxy -ne 1 && $auto_apps -ne 1 ]]; then
			[[ $new_is_expected -eq 1 ]] || _info "nothing to change"
			return 0
		fi
		mkdir -p "$CONFIG_DIR" || return 1
		create=1
		compute=1
	fi

	if ! work="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}settings.XXXXXX")"; then
		_warn "Could not make a working copy of settings.json, so it was left unchanged"
		return 1
	fi

	# Worked out on a copy first: no change means no write and no restart
	if [[ $use_old -ne 1 && $create -ne 1 ]]; then
		if ! _auto_config_compute "$use_proxy" "$auto_apps" "$input" "$work"; then
			rm -f "$work"
			_warn "Could not work out the new settings from $input, so settings.json was left unchanged"
			return 1
		fi
		if _json_same "$input" "$work"; then
			rm -f "$work"
			_settings_notes
			_info "nothing to change"
			return 0
		fi
	fi

	# Only an answer that says Seerr is down lets the file be written without stopping it
	case "$(systemctl --user is-active seerr 2> /dev/null)" in
		inactive | failed | unknown) ;;
		"")
			rm -f "$work"
			_warn "Could not tell whether Seerr is running (systemctl --user gave no answer), so settings.json was left unchanged"
			return 1
			;;
		*)
			_step "Stopping Seerr briefly to update settings.json safely..."
			if ! systemctl --user stop seerr; then
				rm -f "$work"
				_warn "Could not stop Seerr, so settings.json was left unchanged"
				# The stop may have taken effect all the same. systemd counts every start: the count
				# is put back first, as before every start by this script.
				systemctl --user reset-failed seerr.service 2> /dev/null
				systemctl --user start seerr || _warn "Could not start Seerr again. Check $LOG_DIR/seerr-runtime.log"
				return 1
			fi
			stopped=1
			compute=1 # Seerr may have written the file while it stopped
			case "$(systemctl --user is-active seerr 2> /dev/null)" in
				inactive | failed | unknown) ;;
				*)
					_warn "Could not confirm that Seerr stopped, so settings.json was left unchanged"
					rc=1
					;;
			esac
			;;
	esac

	# A new file gets the login defaults only along with the app links
	if [[ $rc -eq 0 && $create -eq 1 ]]; then
		if _apply_base_settings "$use_proxy" "$auto_apps"; then
			SETTINGS_CHANGED=1
		else
			_warn "Could not create settings.json"
			rc=1
		fi
	fi

	if [[ $rc -ne 0 ]]; then
		:
	elif [[ $compute -eq 1 ]] && ! _auto_config_compute "$use_proxy" "$auto_apps" "$input" "$work"; then
		_warn "Could not work out the new settings from $input, so settings.json was left unchanged"
		rc=1
	elif [[ $use_old -ne 1 ]] && _json_same "$input" "$work"; then
		_settings_notes
		[[ $create -eq 1 ]] || _info "nothing to change"
	elif report="$(_settings_diff_report "$input" "$work")" && _settings_write "$work"; then
		SETTINGS_CHANGED=1
		SETTINGS_UNLINKED="$AUTO_UNLINKED"
		# The change in progress has taken them out of a Seerr that is not set up. Not for settings
		# that are restored as new: theirs were never in the settings that this change replaces.
		[[ $SETTINGS_UNLINK_APPS -ne 1 || -z $AUTO_UNLINKED ]] || TXN_UNLINKED="$AUTO_UNLINKED"
		SETTINGS_USE_OLD=0 # done: a later call must not put the old file back again
		_settings_notes
		[[ $use_old -ne 1 ]] || _ok "settings.json was replaced by settings.old.json, with these changes to it:"
		while IFS= read -r line; do
			_info "$line"
		done <<< "$report"
	else
		_warn "Could not write settings.json, so it was left unchanged"
		rc=1
	fi
	rm -f "$work"

	if [[ $stopped -eq 1 ]]; then
		_step "Starting Seerr again..."
		systemctl --user reset-failed seerr.service 2> /dev/null
		systemctl --user start seerr || _warn "Could not start Seerr again. Check $LOG_DIR/seerr-runtime.log"
	fi
	return "$rc"
}

# Link Radarr or Sonarr in a working copy of settings.json, from its config.xml. An entry for this
# app (same API key, else its port at a local address) keeps the user's values: its connection is
# replaced only when the stored one does not answer and the local one does. Either way the options it
# lacks are filled in the same write, except the active* keys. A new entry is added
# only when the app answers, and only then are a profile and a folder chosen. Status 1 when the copy
# could not be edited.
# $1 = radarr|sonarr  $2 = config.xml  $3 = the working copy
_configure_arr_app() {
	local app="$1" xml="$2" settings_file="$3"
	local label="Radarr" media_dir="$HOME/media/Movies"
	if [[ $app == "sonarr" ]]; then
		label="Sonarr"
		media_dir="$HOME/media/TV Shows"
	fi

	local host port key base
	host="$(_normalize_bind_host "$(_xml_tag BindAddress "$xml")")"
	port="$(_xml_tag Port "$xml")"
	key="$(_xml_tag ApiKey "$xml")"
	base="$(_normalize_url_base "$(_xml_tag UrlBase "$xml")")"

	if [[ -z $key || ! $port =~ ^[0-9]+$ ]]; then
		return 0
	fi

	if ! jq -e --arg app "$app" '.[$app] | . == null or type == "array"' "$settings_file" > /dev/null 2>&1; then
		AUTO_NOTES+=("${label}: settings have an unknown shape, left unchanged")
		return 0
	fi

	# The entry that belongs to this app: the one holding its API key, else one on its port at a
	# local address. Any other entry is a server that was added by hand and is left alone.
	local idx
	idx="$(JQ_KEY="$key" jq -r --arg app "$app" --arg host "$host" --argjson port "$port" '
        def at_local_host: . == $host or . == "127.0.0.1" or . == "localhost" or . == "::1";
        (.[$app] // []) as $list |
        [ ($list | keys[] as $i | select($list[$i] | objects | .apiKey == env.JQ_KEY) | $i),
          ($list | keys[] as $i
            | select($list[$i] | objects | .port == $port and ((.hostname // "") | at_local_host)) | $i) ] |
        if length == 0 then "none" else .[0] end
        ' "$settings_file")" || return 1

	# Radarr and Sonarr serve plain HTTP on Port; EnableSsl only adds a listener on SslPort
	local url mode="add" stored=() stored_url
	url="$(_app_url http "$host" "$port" "$base")"
	if [[ $idx != "none" ]]; then
		mapfile -t stored < <(jq -r --arg app "$app" --argjson i "$idx" '.[$app][$i] |
            (if .useSsl == true then "https" else "http" end),
            (.hostname // ""), (.port // ""), (.baseUrl // ""), (.apiKey // "")' "$settings_file")
		stored_url="$(_app_url "${stored[0]:-}" "${stored[1]:-}" "${stored[2]:-}" "${stored[3]:-}")"
		if _arr_answers "${stored[1]:-}" "$stored_url" "${stored[4]:-}"; then
			mode="fill"
		elif _arr_answers "$host" "$url" "$key"; then
			mode="repair"
		else
			AUTO_NOTES+=("${label}: not answering, left unchanged. Start it and run \"Auto-Configure Apps\" again")
			return 0
		fi
	fi

	# Profile, folder and anime values (the active* keys) are chosen for a new link only. Seerr
	# leaves an anime key out when none is picked, so one missing from an entry is the user's choice.
	local pid="null" pname="" dir="" others=0
	if [[ $mode == "add" ]]; then
		# Only what the app itself reports goes into the file
		local profiles dirs listed=0
		profiles="$(_arr_api_get "$host" "$url/api/v3/qualityprofile" "$key")" || profiles=""
		dirs="$(_arr_api_get "$host" "$url/api/v3/rootfolder" "$key")" || dirs=""
		if jq -e -s 'length == 1 and (.[0] | type == "array" and length > 0
            and ([.[] | type == "object" and (.id | type) == "number"] | all))' <<< "$profiles" > /dev/null 2>&1; then
			local chosen='(map(select(.name == "HD-1080p"))[0] // map(select(.name | tostring | test("1080p"; "i")))[0] // .[0])'
			pid="$(jq -r "$chosen | .id" <<< "$profiles")"
			pname="$(jq -r "$chosen | .name // \"\"" <<< "$profiles")"
		fi
		if jq -e -s 'length == 1 and (.[0] | type) == "array"' <<< "$dirs" > /dev/null 2>&1; then
			listed=1
			dir="$(jq -r '[.[] | objects | .path | strings][0] // ""' <<< "$dirs")"
			if [[ -z $dir && -d $media_dir ]]; then
				dir="$media_dir"
			fi
		fi

		if [[ $pid == "null" || $listed -ne 1 ]]; then
			AUTO_NOTES+=("${label}: not answering, left unchanged. Start it and run \"Auto-Configure Apps\" again")
			return 0
		fi
		if [[ -z $dir ]]; then
			AUTO_NOTES+=("${label}: no root folder yet, not added")
			return 0
		fi
		others="$(jq -r --arg app "$app" '.[$app] // [] | length' "$settings_file")" || return 1
	fi

	local out
	out="$(JQ_KEY="$key" jq \
		--arg app "$app" \
		--arg app_label "$label" \
		--arg mode "$mode" \
		--argjson i "${idx/none/0}" \
		--arg host "$host" \
		--argjson port "$port" \
		--arg base "$base" \
		--argjson pid "$pid" \
		--arg pname "$pname" \
		--arg dir "$dir" \
		'
        # Variable names must not be jq keywords ($label, $and, $if ...): jq before 1.7 rejects them
        def next_id: ([.[] | objects | .id | numbers] | max // -1) + 1;
        def no_default: [.[] | objects | select((.is4k // false) | not) | select(.isDefault // false)] | length == 0;
        ({hostname: $host, port: $port, apiKey: env.JQ_KEY, useSsl: false}
          + (if $base != "" then {baseUrl: $base} else {} end)) as $conn |
        ({
          name: $app_label,
          is4k: false,
          tags: [],
          syncEnabled: false,
          preventSearch: false,
          tagRequests: false
        } + (if $app == "sonarr" then {
          seriesType: "standard",
          animeSeriesType: "anime",
          animeTags: [],
          enableSeasonFolders: true,
          monitorNewItems: "all"
        } else {
          minimumAvailability: "released"
        } end)
        + (if $pid == null then {}
           elif $app == "sonarr" then {activeProfileId: $pid, activeProfileName: $pname,
             activeAnimeProfileId: $pid, activeAnimeProfileName: $pname}
           else {activeProfileId: $pid, activeProfileName: $pname} end)
        + (if $dir == "" then {}
           elif $app == "sonarr" then {activeDirectory: $dir, activeAnimeDirectory: $dir}
           else {activeDirectory: $dir} end)) as $defaults |
        (.[$app] // []) as $list |
        # What the entry lacks; what it has wins. $defaults holds no active* key for an existing entry
        def filled: [$list | keys[] as $k | select($k != $i) | $list[$k]] as $rest |
          ($defaults + {id: ($rest | next_id), isDefault: ($rest | no_default)}) * .;
        if $mode == "add" then
          .[$app] = $list + [{id: ($list | next_id)} + $conn + $defaults + {isDefault: ($list | no_default)}]
        elif $mode == "repair" then
          # The connection goes on top. An empty URL base has to remove the old one, not keep it
          .[$app][$i] |= ((filled * $conn) | if $base == "" then del(.baseUrl) else . end)
        else
          # The link works, so nothing about its connection is added either
          .[$app][$i] |= filled
        end
        ' "$settings_file")" || return 1

	local filled=0
	if [[ $mode == "fill" && "$(jq -cS . "$settings_file")" != "$(jq -cS . <<< "$out")" ]]; then
		filled=1
	fi
	printf '%s\n' "$out" > "$settings_file" || return 1

	case "$mode" in
		add)
			local note_others=""
			[[ $others -eq 0 ]] || note_others="; the server(s) already in Seerr were left unchanged"
			AUTO_NOTES+=("${label}: added (${host}:${port}${base}, profile: ${pname}, folder: ${dir})${note_others}")
			;;
		repair) AUTO_NOTES+=("${label}: connection repaired") ;;
		fill)
			if [[ $filled -eq 1 ]]; then
				AUTO_NOTES+=("${label}: already linked, missing options filled in")
			else
				AUTO_NOTES+=("${label}: already linked, left unchanged")
			fi
			;;
	esac
}

# --- Checks ----------------------------------------------------------------
# What Status / Help shows, and what a changing action compares before and after its change. A check
# only reads. Each one adds one result: pass, problem, na (not applicable) or unknown.

CHK_MODE=0
CHK_ID=() CHK_GROUP=() CHK_STATE=() CHK_CRITICAL=() CHK_DETAIL=() CHK_WHY=() CHK_FIX=()

_chk_reset() {
	CHK_ID=() CHK_GROUP=() CHK_STATE=() CHK_CRITICAL=() CHK_DETAIL=() CHK_WHY=() CHK_FIX=()
}

# $1 = id  $2 = seerr|proxy  $3 = state  $4 = critical (0|1)  $5 = detail  $6 = why  $7 = fix
_chk_add() {
	CHK_ID+=("$1")
	CHK_GROUP+=("$2")
	CHK_STATE+=("$3")
	CHK_CRITICAL+=("$4")
	CHK_DETAIL+=("$5")
	CHK_WHY+=("${6:-}")
	CHK_FIX+=("${7:-}")
}

# Print the state of a check, na when it was not run  $1 = id
_chk_state() {
	local i state=na
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		[[ ${CHK_ID[i]} != "$1" ]] || state="${CHK_STATE[i]}"
	done
	printf '%s\n' "$state"
}

# Print the program seerr.service starts, else the node on PATH. Status 1 when there is neither.
_installed_node_bin() {
	local line words program=""
	if line="$(_env_conf_get ExecStart "$SYSTEMD_DIR/seerr.service")" && words="$(_unit_words "$line")"; then
		program="${words%%$'\n'*}"
		program="${program#"${program%%[!-@:+!]*}"}" # the prefixes systemd allows
		program=${program//\%h/"$HOME"}
	fi
	if [[ -f $program && -x $program ]]; then
		printf '%s\n' "$program"
		return 0
	fi
	# In a subshell, so that loading nvm changes nothing here
	(
		_load_nvm > /dev/null 2>&1
		command -v node
	)
}

# True when the file holds a JSON object  $1 = file
_settings_valid() {
	{ [[ -s $1 ]] && jq -e 'type == "object"' "$1" > /dev/null 2>&1; } || return 1
}

# Print the address Seerr itself listens on
_seerr_url() {
	printf '%s\n' "$(_app_url http "${DET_HOST:-127.0.0.1}" "$DET_PORT" "")"
}

# True when the data folder is one that every action of this script refuses: it cannot be read, is
# reached through a link, or is kept where this script does not manage it. Needs _detect.
_chk_data_unmanaged() {
	[[ -n $DET_UNREADABLE || $DET_DATA_KIND == "linked" || $DET_DATA_KIND == "other" ]]
}

# Print what has to be put right before an action that a fix names, where that action would end at
# once and change nothing: a data folder that no action takes (_refuse_other_data_dir), and an
# env.conf that cannot be edited (_env_conf_editable). It ends in "Then ", for the fix to follow, and
# is nothing where the action takes the install as it is. Needs _detect.  $1 = the action's name
_chk_fix_first() {
	if _chk_data_unmanaged; then
		printf 'see the fix for "%s" first, as "%s" refuses this data folder the way it is. Then ' \
			"$(_status_label data_home)" "$1"
	elif ! _env_conf_editable > /dev/null 2>&1; then
		printf 'first make %s a file that can be edited (readable, and with no line that ends in a backslash), as "%s" refuses it otherwise. Then ' \
			"$SEERR_DIR/env.conf" "$1"
	fi
}

# Print the fix that is the update, after what that action needs first (_chk_fix_first).
# Needs _detect.  $1 = what the action does about the fault, as the words that follow its name
# (optional)
_chk_fix_update() {
	printf '%srun "Reinstall / Update"%s\n' "$(_chk_fix_first "Reinstall / Update")" "${1:-}"
}

_chk_app() {
	local detail="${DET_VERSION:-unknown}"
	if [[ ! -e "$SEERR_DIR/dist" ]]; then
		_chk_add app seerr problem 1 "not built" "There is no Seerr build to run." 'run "Install Seerr"'
		return
	fi
	# A build that was cut off can have made its "dist" already
	if _app_unfinished; then
		_chk_add app seerr problem 1 "a build that was not finished" "Parts of the app can be missing." "$(_chk_fix_update)"
		return
	fi
	if [[ -n $LATEST_RELEASE_TAG && $DET_VERSION == "$LATEST_RELEASE_TAG" ]]; then
		detail+=" (latest)"
	elif [[ -n $LATEST_RELEASE_TAG ]]; then
		detail+=" (latest is $LATEST_RELEASE_TAG)"
	fi
	_chk_add app seerr pass 1 "$detail" "" 'run "Install Seerr"'
}

_chk_data_home() {
	local state=problem detail why fix=""
	if [[ -n $DET_UNREADABLE ]]; then
		detail="$DET_UNREADABLE cannot be read"
		why="Nothing can be changed safely while the data cannot be read."
		fix="make $DET_UNREADABLE readable, then run this script again"
	elif [[ $DET_DATA_KIND == "linked" ]]; then
		detail="$CONFIG_DIR and $LEGACY_CONFIG_DIR are one folder through a link"
		why="An update replaces ~/seerr, so this script will not change data reached through a link."
		fix="stop Seerr, remove the link and move the real folder to ~/.config/seerr, then run this script again before starting Seerr"
	elif [[ $DET_DATA_KIND == "other" ]]; then
		detail="Seerr keeps its data in ${DET_DATA_DIR:-a folder that cannot be read from seerr.service}"
		why="This script does not back up or change data kept anywhere else."
		# The folder is named by CONFIG_DIRECTORY, which env.conf or the unit can set
		fix="this script does not manage that folder, and works only with data in $CONFIG_DIR. CONFIG_DIRECTORY names the folder: see $SEERR_DIR/env.conf and the Environment= lines of $SYSTEMD_DIR/seerr.service"
	elif [[ $DET_DATA_KIND == "legacy" || $DET_LEGACY_HAS_DATA -ne 0 ]]; then
		detail="data waits in $LEGACY_CONFIG_DIR"
		why="An update replaces ~/seerr, and data kept inside it can be lost."
	else
		state=pass detail="$CONFIG_DIR" why=""
	fi
	_chk_add data_home seerr "$state" 0 "$detail" "$why" "${fix:-$(_chk_fix_update)}"
}

# The folder Seerr uses, as detected. Before a carry-over that can be the one inside the app folder.
# Status 1 when seerr.service names a folder that cannot be read: no other folder stands in for it.
_chk_data_dir() {
	[[ $DET_DATA_KIND != "other" || -n $DET_DATA_DIR ]] || return 1
	printf '%s\n' "${DET_DATA_DIR:-$CONFIG_DIR}"
}

# True when a backup can be restored and holds what is missing: settings that are valid, or a
# database, in a part of it that Restore Backup offers  $1 = backup folder  $2 = settings|database
_chk_fix_backup_holds() {
	local backup="$1" what="$2" used part
	_restore_usable "$backup" || return 1
	used="$(_manifest_get "$backup" DATA_IN_USE)"
	for part in config-home app-config; do
		# Data that was not in use is offered only when the backup says that it holds some
		if [[ $used == "config-home" || $used == "app-config" ]] && [[ $part != "$used" ]] \
			&& [[ "$(_manifest_get "$backup" HAS_UNUSED_DATA)" != "1" ]]; then
			continue
		fi
		if [[ $what == "database" ]]; then
			[[ ! -f "$backup/$part/db/db.sqlite3" || ! -s "$backup/$part/db/db.sqlite3" ]] || return 0
		else
			! _settings_valid "$backup/$part/settings.json" || return 0
		fi
	done
	return 1
}

# Print the action that offers a valid settings.old.json in place of a settings.json that is not
# valid. Every action that changes Seerr does: named is the cheapest that the menu lists and that
# takes this install. "Auto-Configure Apps Now" needs no build, but is listed only with an app to
# link, and refuses data in the app folder under a record that says "behind the proxy". The update
# is always listed. Either ends, after its offer, over an env.conf that it has to edit and cannot:
# the update always edits it, the other action only to carry data over from the app folder. So that
# file is named first there. Needs _detect.
_chk_fix_old_settings() {
	local offers="offers to use settings.old.json in place of settings.json" first=""
	if _menu_opens_with_auto_config && [[ $DET_DATA_KIND != "legacy" || $DET_MODE -ne 1 ]]; then
		[[ $DET_DATA_KIND != "legacy" ]] || first="$(_chk_fix_first "Auto-Configure Apps Now")"
		printf '%srun "Auto-Configure Apps Now", which needs no build and %s\n' "$first" "$offers"
	else
		_chk_fix_update ", which $offers"
	fi
}

# Print the fix for settings or a database that is damaged or gone. "Restore Backup" is named only
# where it would help: where it accepts this install, which it does not while Seerr keeps its data in
# the app folder or in a folder this script does not manage, and where a backup that can be restored
# holds what is missing. Otherwise the reason is given, and what works without a backup. Needs
# _detect.  $1 = what works without a backup  $2 = settings|database, what is missing
_chk_fix_restore() {
	local without="$1" what="${2:-settings}" dir any=0 helps=0
	if [[ -z $without ]]; then
		printf 'run "Restore Backup"\n'
		return 0
	fi
	if [[ $DET_DATA_KIND == "legacy" ]]; then
		printf 'a backup cannot be restored while Seerr keeps its data in %s: %s\n' "$LEGACY_CONFIG_DIR" "$without"
		return 0
	fi
	if _chk_data_unmanaged; then
		# Every action refuses such a folder until it is put right, which is the other check's fix
		printf 'see the fix for "%s" first, as no action of this script changes this data folder the way it is; otherwise %s\n' \
			"$(_status_label data_home)" "$without"
		return 0
	fi
	while IFS= read -r dir; do
		[[ -n $dir ]] || continue
		any=1
		_chk_fix_backup_holds "$dir" "$what" || continue
		helps=1
		break
	done < <(_backup_list)
	if [[ $helps -eq 1 ]]; then
		printf 'run "Restore Backup"\n'
	elif [[ $any -eq 0 ]]; then
		printf 'there is no backup to restore: %s\n' "$without"
	elif [[ $what == "database" ]]; then
		printf 'no backup that can be restored holds a database: %s\n' "$without"
	else
		printf 'no backup that can be restored holds valid settings: %s\n' "$without"
	fi
}

_chk_settings() {
	local dir file state=problem detail why="Seerr keeps its whole setup in this file." without=""
	if ! dir="$(_chk_data_dir)"; then
		_chk_add settings seerr unknown 1 "the data folder could not be read" "$why" \
			'check how seerr.service sets CONFIG_DIRECTORY'
		return
	fi
	file="$dir/settings.json"
	_path_state "$file"
	case $? in
		0)
			if _settings_valid "$file"; then
				state=pass detail="valid" why=""
			else
				detail="empty, unreadable or not a JSON object"
				# The cheapest thing that works: an action that offers a valid settings.old.json in
				# its place, where there is one and the actions take this data folder
				if _settings_valid "$dir/settings.old.json" && ! _chk_data_unmanaged; then
					without="$(_chk_fix_old_settings)"
				else
					without="repair $file by hand"
				fi
			fi
			;;
		1)
			# With PostgreSQL there is no database file to show that Seerr was ever set up
			_path_state "$dir/db/db.sqlite3"
			if [[ $? -eq 1 && "$(_env_conf_get DB_TYPE)" != "postgres" ]]; then
				state=na detail="not set up yet" why=""
			else
				detail="missing"
				without="restart Seerr (systemctl --user restart seerr), which writes a new settings.json, then set Seerr up again in the browser"
			fi
			;;
		*)
			detail="cannot be read"
			without="make $file readable, then open Status / Help again"
			;;
	esac
	_chk_add settings seerr "$state" 1 "$detail" "$why" "$(_chk_fix_restore "$without" settings)"
}

_chk_database() {
	local dir="" file state=problem detail why="Users and requests are kept in the database." without=""
	local fresh="restart Seerr (systemctl --user restart seerr), which makes a new, empty database"
	if [[ "$(_env_conf_get DB_TYPE)" == "postgres" ]]; then
		state=na detail="Seerr uses PostgreSQL" why=""
	elif ! dir="$(_chk_data_dir)"; then
		_chk_add database seerr unknown 1 "the data folder could not be read" "$why" \
			'check how seerr.service sets CONFIG_DIRECTORY'
		return
	else
		file="$dir/db/db.sqlite3"
		_path_state "$file"
		case $? in
			0)
				if [[ -f $file && -s $file ]]; then
					state=pass detail="present" why=""
				else
					detail="empty or not a file"
					without="move $file out of the way, then $fresh"
				fi
				;;
			1)
				detail="missing"
				without="$fresh"
				;;
			*)
				detail="cannot be read"
				without="make $file readable, then open Status / Help again"
				;;
		esac
	fi
	_chk_add database seerr "$state" 1 "$detail" "$why" "$(_chk_fix_restore "$without" database)"
}

_chk_env_conf() {
	local port dir host target detail=""
	port="$(_env_conf_get PORT)"
	dir="$(_env_conf_get CONFIG_DIRECTORY)"
	host="$(_env_conf_get HOST)"
	# Behind the proxy Seerr has to listen on the one address the proxy connects to, which is never
	# every interface
	target="$(_proxy_target_host)"
	if [[ ! -f "$SEERR_DIR/env.conf" ]]; then
		detail="env.conf is missing"
	elif [[ ! $port =~ ^[0-9]+$ ]]; then
		detail="PORT is not a number"
	elif [[ -z $dir ]] || ! _same_dir "$dir" "$CONFIG_DIR"; then
		detail="CONFIG_DIRECTORY is not $CONFIG_DIR"
	elif [[ $CHK_MODE -eq 1 && $host != "$target" ]]; then
		detail="HOST is not $target, which the subpath proxy needs"
	fi
	if [[ -n $detail ]]; then
		_chk_add env_conf seerr problem 0 "$detail" "It tells Seerr where to listen and where its data is." \
			"$(_chk_fix_update)"
		return
	fi
	detail="port $port${host:+ on $host}"
	[[ -n $host ]] || detail+=", listening on every interface"
	_chk_add env_conf seerr pass 0 "$detail" ""
}

# Print how many seconds seerr.service has been running since it last became active, which a restart
# by systemd counts as too. Status 1 when systemd does not say, or names a time that is still to come.
_service_running_seconds() {
	local stamp since now
	# systemd prints the time in the caller's time zone. UTC has no hour that comes twice in a year.
	stamp="$(TZ=UTC systemctl --user show seerr.service --property=ActiveEnterTimestamp --value 2> /dev/null)"
	[[ $stamp =~ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2} ]] || return 1
	since="$(date -u -d "${BASH_REMATCH[0]}" +%s 2> /dev/null)" || return 1
	now="$(date +%s 2> /dev/null)" || return 1
	[[ $since =~ ^[0-9]+$ && $now =~ ^[0-9]+$ ]] || return 1
	((now >= since)) || return 1
	printf '%s\n' "$((now - since))"
}

# The fix is the first thing that helps, and the update comes last: a Seerr that is merely stopped
# or not enabled is started or enabled, which takes a second, and only one that does not stay up is
# looked at in its log and then built again. Only a unit that is not there has to be written, which
# the update does.
_chk_service() {
	local detail="" restarts running="" often=0 fix=""
	# shellcheck disable=SC2088 # text for the user, not a path to expand
	local log='~/.logs/seerr-runtime.log'
	restarts="$(systemctl --user show seerr.service --property=NRestarts --value 2> /dev/null)"
	if [[ ! -f "$SYSTEMD_DIR/seerr.service" ]]; then
		detail="seerr.service does not exist"
		fix="$(_chk_fix_update ", which writes seerr.service and starts Seerr")"
	elif [[ "$(systemctl --user is-enabled seerr.service 2> /dev/null)" != "enabled" ]]; then
		detail="seerr.service is not enabled"
		fix="enable and start Seerr: systemctl --user enable --now seerr. If Seerr does not stay up, read $log. If that does not explain it, $(_chk_fix_update)"
	elif [[ "$(systemctl --user is-active seerr.service 2> /dev/null)" == "failed" ]]; then
		# It failed at each of its last starts (the unit's StartLimitBurst), so starting it is likely
		# to end the same way: the log comes first
		detail="seerr.service has failed, and systemd no longer starts it again"
		fix="read $log, which says why Seerr stops. To start it again: $START_FAILED_SEERR. If that does not explain it, $(_chk_fix_update)"
	elif [[ "$(systemctl --user is-active seerr.service 2> /dev/null)" != "active" ]]; then
		detail="seerr.service is not running"
		fix="start Seerr: systemctl --user start seerr. If Seerr does not stay up, read $log. If that does not explain it, $(_chk_fix_update)"
	elif [[ $restarts =~ ^[0-9]+$ ]] && ((10#$restarts >= 3)); then
		# systemd counts for as long as the unit stays loaded, so the count alone says nothing about
		# now. Seerr keeps restarting only while it has not stayed up for five minutes.
		often=1
		if running="$(_service_running_seconds)" && ((running < 300)); then
			detail="seerr.service keeps restarting ($restarts restarts)"
			fix="read $log, which says why Seerr stops. If that does not explain it, $(_chk_fix_update)"
		fi
	fi
	local state=pass why=""
	if [[ -n $detail ]]; then
		state=problem why="Without this service Seerr does not run, or does not start again."
	elif [[ $often -eq 1 ]]; then
		detail="enabled and running, restarted $restarts times since it was started"
		[[ -n $running ]] || detail+=" (how long it has been running could not be read)"
	elif [[ $restarts =~ ^[0-9]+$ ]]; then
		detail="enabled and running"
	else
		detail="enabled and running (restart count not readable)"
	fi
	_chk_add service seerr "$state" 1 "$detail" "$why" "$fix"
}

# Say whose the listener on a port is, by the account that the kernel's lists of sockets name for it
# (/proc/net/tcp and tcp6: state 0A listens, column 8 is the owner). Every account of a host reads
# the owner of every listener there, so this does not rest on what ss names: ss names the process of
# a listener only to the account that owns it, and whether it names one for each of them on every
# host is not known. The rows and the rule are those of the proxy this script writes. A connection
# to an IPv4 address is taken by the listener on that address, then by one on it through IPv6, and
# only without those by one on every IPv4 address or on every address: the nearest one that is
# listed decides. A listener on every IPv6 address takes IPv4 connections too unless it was told
# not to, which the lists do not say: it is left out where ss shows it as one for IPv6 alone
# (_listens_for_ipv6_alone). Without an address every listener on the port counts, and one of this
# account before the rest, as a listener of another account beside it takes nothing from it.
# Sets LISTENER_OWNER: own, foreign (another account's, only where a row names another account,
# root included), none (the lists hold no such listener) or unknown (they do not say:
# no port, a list that cannot be read and no listener in what could be read, or a row that names no
# account). Sets LISTENER_ELSEWHERE to 1 where a listener of another account is on the port and is
# not the one that decided: it listens there at another address, which takes nothing from the
# address asked about. A host without IPv6 has no second list. An IPv4 address is one number in
# the machine's byte order there: back to front, as on x86, which is what
# _listening_ipv4_addresses reads too.
# $1 = port  $2 = the IPv4 address a connection is made to, "" for every listener on the port
_listener_owner() {
	local port="$1" address="$2" file out rows="" unreadable=0 hex="" key="" a b c d
	local class at uid hit=0 own other odd me others=0 every6="00000000000000000000000000000000"
	local -a nearest=("")
	LISTENER_OWNER=unknown LISTENER_ELSEWHERE=0
	[[ $port =~ ^[0-9]{1,5}$ ]] || return 0
	me="$(id -u 2> /dev/null)"
	[[ $me =~ ^[0-9]+$ ]] || return 0
	printf -v hex '%04X' "$((10#$port))"
	for file in "$SEERR_PROC_ROOT/net/tcp" "$SEERR_PROC_ROOT/net/tcp6"; do
		if [[ -r $file ]] && out="$(awk -v port=":$hex" '
			$4 == "0A" && toupper(substr($2, length($2) - 4)) == port {
				print toupper(substr($2, 1, length($2) - 5)), $8
			}' "$file" 2> /dev/null)"; then
			rows+="${out:+$out$'\n'}"
		elif [[ $file != */tcp6 || -e $file ]]; then
			unreadable=1
		fi
	done
	if [[ -n $address ]]; then
		IFS=. read -r a b c d <<< "$address"
		printf -v key '%02X%02X%02X%02X' "$((10#$d))" "$((10#$c))" "$((10#$b))" "$((10#$a))"
		nearest=("$key" "0000000000000000FFFF0000$key" "00000000" "$every6")
	fi
	while read -r at uid; do
		[[ ! $uid =~ ^[0-9]+$ || $((10#$uid)) -eq $me ]] || others=1
	done <<< "$rows"
	for class in "${nearest[@]}"; do
		[[ $class != "$every6" ]] || ! _listens_for_ipv6_alone "$port" || continue
		hit=0 own=0 other=0 odd=0
		while read -r at uid; do
			[[ -n $at ]] || continue
			[[ -z $class || $at == "$class" ]] || continue
			hit=1
			if [[ ! $uid =~ ^[0-9]+$ ]]; then
				odd=1
			elif [[ $((10#$uid)) -eq $me ]]; then
				own=1
			else
				other=1
			fi
		done <<< "$rows"
		[[ $hit -eq 1 ]] || continue
		if [[ -z $class && $own -eq 1 ]]; then
			LISTENER_OWNER=own
		elif [[ $other -eq 1 ]]; then
			LISTENER_OWNER=foreign
		elif [[ $odd -eq 0 ]]; then
			LISTENER_OWNER=own
		fi
		break
	done
	[[ $hit -eq 1 || $unreadable -eq 1 ]] || LISTENER_OWNER=none
	[[ $LISTENER_OWNER == "foreign" ]] || LISTENER_ELSEWHERE="$others"
}

# True where ss shows the listener on every IPv6 address of a port as one for IPv6 alone, which
# takes no IPv4 connection: ss writes that one as [::], and one that takes both as *. False where
# ss cannot be read or shows neither, so that such a listener then counts as one that takes both.
# $1 = port
_listens_for_ipv6_alone() {
	local out local_address alone=1
	out="$(ss -Hltn 2> /dev/null)" || return 1
	while read -r _ _ _ local_address _; do
		case "$local_address" in
			"*:$1") return 1 ;;
			"[::]:$1") alone=0 ;;
		esac
	done <<< "$out"
	return "$alone"
}

# Print the IPv4 address at which Seerr is asked (_seerr_url), written the way ss writes one, and
# nothing where it is asked at a name, an IPv6 address or an address that stands for every address:
# every listener on its port then counts. Needs _detect.
_seerr_asked_ipv4() {
	local asked="${DET_HOST:-127.0.0.1}"
	local ipv4='^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$'
	[[ $asked =~ $ipv4 && $asked != "0.0.0.0" ]] || return 0
	printf '%s\n' "$asked"
}

# True when a program of another account holds Seerr's port where a request to Seerr arrives: so
# what answers on that port is not Seerr. While Seerr is down, as during a build, another account of
# the host can listen on its port. Whose the listener is, the kernel's lists of sockets say
# (_listener_owner), and only a row that names another account makes this true: where they do not
# say, it is false, and Seerr is asked as it was before this was looked at. A listener of another
# account that a request to Seerr does not reach takes nothing from Seerr and does not count: one
# at another address, one for IPv6 alone, one beside a listener of this account. It is left in
# LISTENER_ELSEWHERE for the row to name. Prints nothing. Needs _detect.
_seerr_port_is_anothers() {
	_listener_owner "$DET_PORT" "$(_seerr_asked_ipv4)"
	[[ $LISTENER_OWNER == "foreign" ]]
}

# Any HTTP answer counts: it proves that Seerr is listening. Not that of another account's program
# on Seerr's port (_seerr_port_is_anothers): it is asked nothing, and the row says whose the port is
# and which action moves Seerr off it. That is said of a program which takes the connections to the
# address Seerr is asked at, so that Seerr cannot listen there. Where Seerr is asked at no one IPv4
# address, which listener a request reaches is not known, and the row says only that. A listener of
# another account at another address is a note behind what the row says, and no problem.
_chk_answers() {
	local url state=problem detail why="Seerr is not reachable, so nobody can use it." note=""
	# shellcheck disable=SC2088 # text for the user, not a path to expand
	local fix='wait a minute, then read ~/.logs/seerr-runtime.log'
	url="$(_seerr_url)/api/v1/status"
	if [[ ! $DET_PORT =~ ^[0-9]+$ ]]; then
		detail="no port is configured"
	elif _seerr_port_is_anothers; then
		detail="port $DET_PORT is held by a program of another account"
		why="Another account's program answers where Seerr is expected, so Seerr cannot listen there and nobody reaches it."
		if [[ -z "$(_seerr_asked_ipv4)" ]]; then
			detail="a program of another account listens on port $DET_PORT, and none of this account"
			why="What answers on Seerr's port is not known to be Seerr, so it was asked nothing."
		fi
		fix="$(_chk_fix_update ", which moves Seerr to a port that is free")"
	else
		[[ $LISTENER_ELSEWHERE -ne 1 ]] \
			|| note=" (a program of another account listens on port $DET_PORT at another address)"
		if curl -s -o /dev/null --noproxy '*' --max-time 5 "$url" 2> /dev/null; then
			state=pass detail="$url$note" why=""
		else
			detail="no answer at $url$note"
		fi
	fi
	_chk_add answers seerr "$state" 1 "$detail" "$why" "$fix"
}

# Never a problem by itself: an install that was never set up is fine. _checks_failed_since notices
# one that was set up and no longer is. Only Seerr's own yes or no counts; anything else is asked
# once more and then left unknown, as an error reply says nothing about the setup. Only this user's
# Seerr is asked: while Seerr is down another account of the host can listen on its port, and what
# answers there would be shown as Seerr's word, or undo a change that lost nothing. So the listener
# is looked at before each request (_media_seerr_listens), and where it is not known to be this
# account's seerr service nothing is asked and the result is unknown: "could not tell", with the
# reason. Where nothing listens there at all, the reason is what the service does, in the words the
# first sign-in has for it (_media_seerr_absent): a Seerr that is simply stopped is named as that,
# and is not waited for, and one that is starting, or keeps stopping as it starts, is named as that
# and pointed to its log.
_chk_initialized() {
	local state=unknown detail why="" fix='run "Restore Backup"' url attempt asked=0
	local start='start Seerr if it is not running (systemctl --user start seerr), then open Status / Help again'
	HTTP_CODE=000 HTTP_BODY=""
	if [[ $DET_PORT =~ ^[0-9]+$ ]]; then
		url="$(_seerr_url)/api/v1/settings/public"
		for attempt in 1 2; do
			[[ $attempt -eq 1 ]] || sleep 2
			if ! _media_seerr_listens; then
				# Waiting helps only while Seerr is starting, as in _media_seerr_state
				[[ $attempt -ge 2 ]] || _txn_unit_running seerr || break
				continue
			fi
			asked=1
			_chk_fetch --noproxy '*' --max-time 5 "$url"
			[[ $HTTP_CODE == "200" ]] || continue
			if jq -e '.initialized == true' <<< "$HTTP_BODY" > /dev/null 2>&1; then
				state=pass detail="set up"
				break
			elif jq -e '.initialized == false' <<< "$HTTP_BODY" > /dev/null 2>&1; then
				state=na detail="not set up yet"
				break
			fi
		done
	fi
	[[ $state == "pass" ]] || why="An install that was set up before and no longer is has lost its settings."
	if [[ $state != "unknown" ]]; then
		:
	elif [[ $asked -eq 1 || ! $DET_PORT =~ ^[0-9]+$ ]]; then
		# Nothing was read, so nothing says that settings were lost
		detail="no usable answer (HTTP $HTTP_CODE)"
		why="Seerr gave no usable answer, so its setup state could not be read."
		fix="$start"
	elif _media_seerr_absent; then
		# Nothing listens on its port, so no program is spoken of: what its service does is said
		if [[ $MEDIA_SEERR_ABSENT == "starting" ]]; then
			detail="could not tell: Seerr is starting, or keeps stopping as it starts"
			why="Seerr does not answer yet, so it was not asked whether it is set up."
			fix="wait a minute, then open Status / Help again. If Seerr does not come up, check $LOG_DIR/seerr-runtime.log"
		else
			detail="could not tell: Seerr is not running"
			why="Seerr is not running, so it was not asked whether it is set up."
			fix="$start"
			[[ $MEDIA_SEERR_ABSENT != "failed" ]] \
				|| fix="start Seerr ($START_FAILED_SEERR), then open Status / Help again"
		fi
	else
		detail="could not tell: the program on port $DET_PORT is not known to be this account's seerr service"
		why="Only this account's own seerr service is asked whether Seerr is set up: any other program on that port could answer anything."
		fix='check that Seerr was started by seerr.service (systemctl --user status seerr), which "Reinstall / Update" writes and starts, then open Status / Help again'
	fi
	_chk_add initialized seerr "$state" 1 "$detail" "$why" "$fix"
}

_chk_linger() {
	local user state=pass detail="on" why=""
	user="$(id -un)"
	if ! command -v loginctl > /dev/null 2>&1; then
		detail="loginctl is not available"
	else
		# No answer is not "off"
		case "$(loginctl show-user "$user" --property=Linger 2> /dev/null)" in
			Linger=yes) ;;
			Linger=no) state=problem detail="off" why="Seerr stops when you log out and does not start at boot." ;;
			*) state=unknown detail="loginctl gave no answer" ;;
		esac
	fi
	_chk_add linger seerr "$state" 0 "$detail" "$why" "loginctl enable-linger $user"
}

_chk_node() {
	local state=na detail="the Node version is not checked" why="" node range version=""
	if declare -F _semver_satisfies > /dev/null; then
		if ! { node="$(_installed_node_bin)" && version="$("$node" -v 2> /dev/null)" && [[ -n $version ]]; }; then
			state=unknown detail="the installed Node cannot be run"
		else
			range="$(jq -r '.engines.node // empty' "$SEERR_DIR/package.json" 2> /dev/null)"
			if [[ -z $range ]]; then
				detail="the Node version the release asks for cannot be read"
			else
				_semver_satisfies "$version" "$range"
				case $? in
					0) state=pass detail="$version fits $range" ;;
					1) state=problem detail="$version does not fit $range" why="This release is not made for that Node." ;;
					*) state=unknown detail="cannot compare $version with $range" ;;
				esac
			fi
		fi
	fi
	_chk_add node seerr "$state" 0 "$detail" "$why" "$(_chk_fix_update)"
}

_chk_sqlite() {
	local state=problem detail why="Seerr cannot open its database without the sqlite3 module." node
	if [[ "$(_env_conf_get DB_TYPE)" == "postgres" ]]; then
		state=na detail="Seerr uses PostgreSQL" why=""
	elif ! node="$(_installed_node_bin)"; then
		detail="no Node was found"
	elif (cd "$SEERR_DIR" 2> /dev/null && "$node" -e "require('sqlite3')") > /dev/null 2>&1; then
		state=pass detail="loads" why=""
	else
		detail="the sqlite3 module does not load"
	fi
	_chk_add sqlite seerr "$state" 0 "$detail" "$why" "$(_chk_fix_update)"
}

# Say who listens on a port. PORT_HOLDER_STATE is free, ours (this script's proxy), other, hidden
# (a program of another account), elsewhere, unnamed or unknown (the listening ports could not be
# read). With listeners on several addresses other comes before ours, and ours before the rest.
# PORT_HOLDER_NAME is the name ss printed, empty when none. The proxy is known by its process id:
# ss prints the main thread's name, which differs between Node versions. A listener that ss names
# no process for is another account's only where the kernel's lists of sockets name another account
# for it (_listener_owner, whose LISTENER_OWNER is left for the caller). It holds the port (hidden)
# where a connection to 127.0.0.1 reaches it, which is where the proxy is expected: the host's route
# for Ombi leads there. One of another account that such a connection does not reach is elsewhere:
# the port is not free, and nothing is taken from the proxy. Any other is unnamed: a listener is
# there, so the port is not free, and it is this account's without a name, or nothing says whose it
# is. PORT_HOLDER_ELSEWHERE is 1 where, whatever the state, a listener of another account is on the
# port at an address that a connection to 127.0.0.1 does not reach. PORT_HOLDER_OURS is 1 where,
# whatever the state, this script's proxy is among the listeners.  $1 = port
_port_holder() {
	local out line local_address rest name pid main="" active="" ours="" other="" hidden=0 listed
	local entry='\("([^"]*)",pid=([0-9]+)(.*)$'
	PORT_HOLDER_STATE=unknown PORT_HOLDER_NAME="" PORT_HOLDER_ELSEWHERE=0 PORT_HOLDER_OURS=0
	[[ $1 =~ ^[0-9]+$ ]] || return 0
	out="$(ss -Hltnp 2> /dev/null)" || return 0

	main="$(systemctl --user show --property=MainPID --value seerr-proxy.service 2> /dev/null)"
	if [[ ! $main =~ ^[1-9][0-9]*$ ]]; then
		main=""
		active="$(systemctl --user is-active seerr-proxy.service 2> /dev/null)"
	fi

	while read -r _ _ _ local_address _ rest; do
		[[ $local_address == *":$1" ]] || continue
		listed=0
		while [[ $rest =~ $entry ]]; do
			name="${BASH_REMATCH[1]}" pid="${BASH_REMATCH[2]}" rest="${BASH_REMATCH[3]}" listed=1
			if [[ -n $main && $pid == "$main" ]] \
				|| [[ -z $main && $active == "active" && $name =~ ^(node|MainThread|node-MainThread)$ ]]; then
				ours="$name"
			else
				other="${other:-$name}"
			fi
		done
		[[ $listed -eq 1 ]] || hidden=1
	done <<< "$out"

	[[ $hidden -eq 0 ]] || _listener_owner "$1" 127.0.0.1
	[[ $hidden -eq 0 ]] || PORT_HOLDER_ELSEWHERE="$LISTENER_ELSEWHERE"
	[[ -z $ours ]] || PORT_HOLDER_OURS=1
	if [[ -n $other ]]; then
		PORT_HOLDER_STATE=other PORT_HOLDER_NAME="$other"
	elif [[ -n $ours ]]; then
		PORT_HOLDER_STATE=ours PORT_HOLDER_NAME="$ours"
	elif [[ $hidden -eq 0 ]]; then
		PORT_HOLDER_STATE=free
	elif [[ $LISTENER_OWNER == "foreign" ]]; then
		PORT_HOLDER_STATE=hidden
	elif [[ $LISTENER_OWNER == "none" && $LISTENER_ELSEWHERE -eq 1 ]]; then
		PORT_HOLDER_STATE=elsewhere
	else
		PORT_HOLDER_STATE=unnamed
	fi
}

# True when nothing listens on the port. A listener that cannot be named counts as one, and so does
# a list of ports that cannot be read.  $1 = port
_port_free() {
	_port_holder "$1"
	[[ $PORT_HOLDER_STATE == "free" ]]
}

_ombi_running() {
	pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' > /dev/null 2>&1
}

# Set OMBI_ENABLED and OMBI_ACTIVE (1, 0 or unknown) and OMBI_STATE_SOURCE. Ombi is a system service
# that a user may query: systemctl is asked first, then box, then the process list.
_ombi_state() {
	local unit status line
	unit="ombi@$(whoami)"
	OMBI_ENABLED=unknown OMBI_ACTIVE=unknown OMBI_STATE_SOURCE=process

	case "$(systemctl is-enabled "$unit" 2> /dev/null)" in
		enabled) OMBI_ENABLED=1 OMBI_STATE_SOURCE=unit ;;
		disabled) OMBI_ENABLED=0 OMBI_STATE_SOURCE=unit ;;
	esac
	if [[ $OMBI_STATE_SOURCE == "unit" ]]; then
		case "$(systemctl is-active "$unit" 2> /dev/null)" in
			active | activating) OMBI_ACTIVE=1 ;;
			inactive | failed) OMBI_ACTIVE=0 ;;
		esac
	else
		# box exits 3 for a stopped service and prints other noise, so only these two lines count
		status="$(sudo -n box status ombi 2> /dev/null)"
		while IFS= read -r line; do
			if [[ $line =~ ^[[:space:]]*Loaded:.*\;[[:space:]]*(enabled|disabled)\; ]]; then
				OMBI_ENABLED=0 OMBI_STATE_SOURCE=box
				[[ ${BASH_REMATCH[1]} != "enabled" ]] || OMBI_ENABLED=1
			elif [[ $line =~ ^[[:space:]]*Active:[[:space:]]*([a-z]+) ]]; then
				OMBI_ACTIVE=0 OMBI_STATE_SOURCE=box
				[[ ${BASH_REMATCH[1]} != "active" && ${BASH_REMATCH[1]} != "activating" ]] || OMBI_ACTIVE=1
			fi
		done <<< "$status"
	fi

	if _ombi_running; then
		OMBI_ACTIVE=1
	elif [[ $OMBI_ACTIVE == "unknown" ]]; then
		OMBI_ACTIVE=0
	fi
}

# True when Ombi is enabled, running or holding its port again
_ombi_is_back() {
	_ombi_state
	[[ $OMBI_ENABLED != "1" && $OMBI_ACTIVE != "1" ]] || return 0
	_port_holder "$(_detect_ombi_port)"
	[[ $PORT_HOLDER_STATE == "other" ]]
}

# Set HTTP_CODE (000 without an answer), HTTP_BODY and HTTP_EXIT, curl's exit status
# $@ = curl arguments, ending with the URL
_chk_fetch() {
	local reply
	reply="$(curl -s -w '\n%{http_code}' "$@" 2> /dev/null)"
	HTTP_EXIT=$?
	HTTP_CODE="${reply##*$'\n'}"
	HTTP_BODY="${reply%$'\n'*}"
}

# True when the text is Seerr's status reply
_is_status_reply() {
	jq -e 'type == "object" and (.version | type == "string")' <<< "$1" > /dev/null 2>&1
}

# Print the fix for a fault of the proxy: the action that writes the proxy anew without a build.
# While the existing setup is to be set aside that action is not on the menu, and the update, which
# sets the setup aside, writes the proxy too. Where that action would end at once and change
# nothing, what it needs is named first: a data folder it takes, an env.conf it can edit
# (_chk_fix_first), a Seerr that is built, and a route for Ombi with a port the proxy can listen
# on. Over a build that was not finished it ends as well, and the update is the fix. Worked out from
# the install as it is now, so that it holds for the checks of a change as well. Needs _detect.
_chk_fix_proxy() {
	local action="Configure Subpath Proxy" first="" route
	if _media_replaces_existing_now; then
		_chk_fix_update
		return 0
	fi
	first="$(_chk_fix_first "$action")"
	route="$(_ombi_route_port)"
	if [[ -n $first ]]; then
		:
	elif _app_unfinished; then
		_chk_fix_update ", which builds the app again and writes the proxy anew"
		return 0
	elif [[ ! -d "$SEERR_DIR/dist" ]]; then
		first="see the fix for \"$(_status_label app)\" first, as \"$action\" needs a Seerr that is built. Then "
	elif [[ -n $route ]] && ! _action_port_valid "$route"; then
		first="see the fix for \"$(_status_label ombi_route)\" first, as \"$action\" refuses a route with such a port. Then "
	fi
	printf '%srun "%s"\n' "$first" "$action"
}

_chk_ombi_route() {
	local port file="$INSTALL_DIR/.ombi.lock"
	port="$(_ombi_route_port)"
	if [[ -n $port ]] && ! _action_port_valid "$port"; then
		# "Configure Subpath Proxy" refuses such a route: the proxy could not listen there
		_chk_add ombi_route proxy problem 0 "$file names port $port, which an ordinary user cannot listen on" \
			"The host's web server sends $OMBI_BASE_PATH to the port named there, and to no other." \
			"have the host's route for Ombi made again: $OMBI_ROUTE_REMAKE"
	elif [[ -n $port ]]; then
		_chk_add ombi_route proxy pass 0 "port $port" "" "$(_chk_fix_proxy)"
	else
		_chk_add ombi_route proxy problem 0 "$file has no OMBIPORT" \
			"The host's web server sends $OMBI_BASE_PATH to the port named there." "$(_chk_fix_proxy)"
	fi
}

_chk_ombi_stopped() {
	local port detail
	if ! _ombi_is_back; then
		detail="not enabled and not running"
		[[ $OMBI_ENABLED != "unknown" ]] || detail="not running (whether it is enabled could not be read)"
		_chk_add ombi_stopped proxy pass 0 "$detail" "" "$(_chk_fix_proxy)"
		return
	fi
	port="$(_detect_ombi_port)"
	_port_holder "$port"
	detail="enabled again (not running)"
	if [[ $OMBI_ACTIVE == "1" || $PORT_HOLDER_STATE == "other" ]]; then
		detail="running again and holding port ${port:-unknown}"
	fi
	_chk_add ombi_stopped proxy problem 0 "$detail" \
		"Ombi was started again, for example from the Swizzin panel. It competes with Seerr for $OMBI_BASE_PATH." \
		"$(_chk_fix_proxy)"
}

_chk_proxy_service() {
	local detail="" restarts port why="Without the proxy, $OMBI_BASE_PATH does not reach Seerr."
	if [[ ! -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
		detail="seerr-proxy.service does not exist"
	elif [[ "$(systemctl --user is-enabled seerr-proxy.service 2> /dev/null)" != "enabled" ]]; then
		detail="seerr-proxy.service is not enabled"
	elif [[ "$(systemctl --user is-active seerr-proxy.service 2> /dev/null)" == "failed" ]]; then
		# It failed at each of its last starts (the unit's StartLimitBurst). The action that is the
		# fix starts it again.
		detail="seerr-proxy.service has failed, and systemd no longer starts it again"
		# shellcheck disable=SC2088 # text for the user, not a path to expand
		why+=' ~/.logs/seerr-proxy.log says why the proxy stops.'
	elif [[ "$(systemctl --user is-active seerr-proxy.service 2> /dev/null)" != "active" ]]; then
		detail="seerr-proxy.service is not running"
	else
		# The service runs. A proxy whose port another program holds stays up and waits for it, so
		# that it does not listen: who holds the port is said by the check of the port.
		port="$(_env_conf_get Environment=PROXY_PORT "$SYSTEMD_DIR/seerr-proxy.service")"
		_proxy_listens "$port"
		if [[ $? -eq 1 ]]; then
			detail="seerr-proxy.service runs, but the proxy does not listen: another program holds port $port"
			why+=" The proxy tries the port again each second, and takes it as soon as it is free."
		fi
	fi
	if [[ -n $detail ]]; then
		_chk_add proxy_service proxy problem 1 "$detail" "$why" \
			"$(_chk_fix_proxy)"
	else
		detail="enabled and running"
		restarts="$(systemctl --user show seerr-proxy.service --property=NRestarts --value 2> /dev/null)"
		[[ $restarts =~ ^[0-9]+$ ]] || detail+=" (restart count not readable)"
		_chk_add proxy_service proxy pass 1 "$detail" "" "$(_chk_fix_proxy)"
	fi
}

_chk_proxy_config() {
	local unit="$SYSTEMD_DIR/seerr-proxy.service" port listen target base detail=""
	port="$(_detect_ombi_port)"
	listen="$(_env_conf_get Environment=PROXY_PORT "$unit")"
	target="$(_env_conf_get Environment=TARGET_PORT "$unit")"
	base="$(_env_conf_get Environment=BASE_PATH "$unit")"
	if [[ ! -f $unit ]]; then
		detail="seerr-proxy.service does not exist"
	elif [[ -z $port || $listen != "$port" ]]; then
		detail="it listens on port ${listen:-none}, Ombi's port is ${port:-unknown}"
	elif [[ -z $DET_PORT || $target != "$DET_PORT" ]]; then
		detail="it forwards to port ${target:-none}, Seerr's port is ${DET_PORT:-unknown}"
	elif [[ $base != "$OMBI_BASE_PATH" ]]; then
		detail="it serves ${base:-no path}, not $OMBI_BASE_PATH"
	fi
	if [[ -n $detail ]]; then
		_chk_add proxy_config proxy problem 0 "$detail" "Requests do not get from the web server to Seerr." \
			"$(_chk_fix_proxy)"
	else
		# The ports, the addresses and the path are stated above the checks of the proxy, once
		_chk_add proxy_config proxy pass 0 "match the configuration above" "" "$(_chk_fix_proxy)"
	fi
}

# Whether the proxy's own process listens on a port, at whatever address. Status 0: it does. 1: it
# is not seen there, and another program is known to hold the port, so the proxy waits for it
# (proxy.mjs stays up and tries the port again each second). 2: neither is known. No listener is
# seen, as where the proxy has only just been started; or one that ss names no process for and that
# nothing says is another account's, which on a host where ss names none is the proxy itself; or the
# ports could not be read. Only what is known counts as 1: this is asked of a proxy that may be well.
# Sets what _port_holder sets.  $1 = port
_proxy_listens() {
	_port_holder "$1"
	[[ $PORT_HOLDER_OURS -ne 1 ]] || return 0
	case "$PORT_HOLDER_STATE" in
		other | hidden) return 1 ;;
	esac
	return 2
}

_chk_port_owner() {
	local port state=pass detail why="" fix note=""
	fix="$(_chk_fix_proxy)"
	port="$(_detect_ombi_port)"
	_port_holder "$port"
	[[ $PORT_HOLDER_ELSEWHERE -ne 1 ]] \
		|| note=" (a program of another account listens on that port at another address)"
	case "$PORT_HOLDER_STATE" in
		ours) detail="port $port is held by this script's proxy$note" ;;
		free) detail="nothing is listening on port $port" ;;
		elsewhere) detail="nothing is listening on port $port at 127.0.0.1$note" ;;
		other)
			state=problem detail="port $port is held by $PORT_HOLDER_NAME"
			why="The proxy cannot listen while another program holds the port."
			;;
		hidden)
			# No proxy of this account is on that port, or it would count before this
			# (_port_holder): the web server's requests for Seerr that arrive at 127.0.0.1 go
			# to that program
			state=problem detail="port $port is held by a program of another account"
			why="Another account's program takes the connections to 127.0.0.1:$port, where the proxy is expected: what the web server sends to $OMBI_BASE_PATH there goes to that program, not to Seerr."
			fix+=" once that port is free. If it stays held: $OMBI_ROUTE_REMAKE"
			;;
		unnamed)
			# Not known to be another account's, so nothing is said of where the requests go
			state=unknown detail="a program listens on port $port, and whose it is could not be read"
			[[ $LISTENER_OWNER != "own" ]] \
				|| detail="a program of this account listens on port $port, and which one could not be read"
			;;
		*)
			state=unknown detail="could not read the listening ports"
			[[ -n $port ]] || detail="Ombi's port is not known"
			;;
	esac
	_chk_add port_owner proxy "$state" 0 "$detail" "$why" "$fix"
}

_chk_trust_proxy() {
	local dir
	if ! dir="$(_chk_data_dir)"; then
		_chk_add trust_proxy proxy unknown 0 "the data folder could not be read" "" "$(_chk_fix_proxy)"
	elif jq -e '.network.trustProxy == true' "$dir/settings.json" > /dev/null 2>&1; then
		_chk_add trust_proxy proxy pass 0 "on" "" "$(_chk_fix_proxy)"
	else
		_chk_add trust_proxy proxy problem 0 "network.trustProxy is not on" \
			"Behind a proxy, Seerr needs it to see who is connecting." "$(_chk_fix_proxy)"
	fi
}

_chk_proxy_answers() {
	local port url
	port="$(_detect_ombi_port)"
	url="http://127.0.0.1:${port}${OMBI_BASE_PATH}/api/v1/status"
	HTTP_CODE=000 HTTP_BODY=""
	[[ -z $port ]] || _chk_fetch --noproxy '*' --max-time 5 "$url"
	if [[ $HTTP_CODE == "200" ]] && _is_status_reply "$HTTP_BODY"; then
		_chk_add proxy_answers proxy pass 1 "$url" "" "$(_chk_fix_proxy)"
	else
		_chk_add proxy_answers proxy problem 1 "Seerr does not answer through the proxy (port ${port:-unknown})" \
			"Without this, $OMBI_BASE_PATH does not reach Seerr." "$(_chk_fix_proxy)"
	fi
}

# Ask the proxy at the second address its unit has it listen on, the subnet address. The proxy goes
# on without that address while it cannot listen on it, so that the unit names the address does not
# say that the proxy is there. Not critical: the proxy serves 127.0.0.1 all the
# same, which is where most hosts' route for Ombi leads. No row when the unit names no such address.
_chk_proxy_subnet() {
	local port also url fix="run 'systemctl --user restart seerr-proxy', then read $LOG_DIR/seerr-proxy.log"
	also="$(_proxy_unit_host LISTEN_HOST)"
	[[ -n $also && $also != "127.0.0.1" ]] || return 0
	port="$(_detect_ombi_port)"
	url="http://${also}:${port}${OMBI_BASE_PATH}/api/v1/status"
	HTTP_CODE=000 HTTP_BODY=""
	[[ -z $port ]] || _chk_fetch --noproxy '*' --max-time 5 "$url"
	if [[ $HTTP_CODE == "200" ]] && _is_status_reply "$HTTP_BODY"; then
		_chk_add proxy_subnet proxy pass 0 "$url" "" "$fix"
	else
		_chk_add proxy_subnet proxy problem 0 "the proxy does not answer on ${also}:${port:-unknown}" \
			"The proxy is not reached at ${also}. A host whose route for Ombi leads to that address does not reach Seerr." "$fix"
	fi
}

# Print which of the proxy's own answers a text is, and nothing for any other text: changing (a
# change of Seerr is in progress), foreign (another account's program is on Seerr's port) or down
# (Seerr gave the proxy no answer, also where a program that is not listed took the connection, or
# the proxy could not read the host's list of sockets, or no answer that the proxy could use).
# The words are those proxy.mjs sends with its 502 and 503 (BEING_CHANGED, NOT_SEERR, NOT_CHECKED,
# NOT_YET, NOT_USABLE, BUSY), and those of the proxy of an earlier version, which runs until it is
# set up again.  $1 = the text
_proxy_own_answer() {
	case "$1" in
		"Seerr is being installed or updated."*) printf 'changing\n' ;;
		"Seerr is not running, so "* | "Seerr is not running: the program that answers on "*) printf 'foreign\n' ;;
		"Seerr was not reached: "* | "Seerr is not answering "* | "Seerr's answer could not be used."* | "Seerr is busy: "*) printf 'down\n' ;;
		"Proxy error: "* | "Upstream response error: "*) printf 'down\n' ;;
	esac
}

# A login page or a refusal in front of Seerr says nothing about the route, so it is never a problem.
# A problem is worded for what answered, as each has a cause and a fix of its own: a name that was
# not found, which says nothing of the route (curl ends with 6); no answer at all; the host's web
# server with nothing of Seerr at the path (404); this script's proxy, which the route then reaches,
# saying in its own words that Seerr is down or being changed (_proxy_own_answer); and a 502 or 503
# in other words, which is the host's web server with a route that leads to nothing.
# CHK_PUBLIC_FAULT says which of them a problem is, for what Status / Help says below its checks:
# route, proxy (the proxy's own answer), name or silent, and nothing without a problem.
CHK_PUBLIC_FAULT=""
_chk_public_url() {
	local host url state=unknown detail why="" fix
	CHK_PUBLIC_FAULT=""
	local route_works="The address leads to this script's proxy, so the host's route works. The proxy answered itself, as"
	fix="contact your host's support: the web server route does not reach Seerr"
	if ! host="$(hostname -f 2> /dev/null)" || [[ -z $host ]]; then
		_chk_add public_url proxy unknown 0 "could not read this host's name" "" "$fix"
		return
	fi
	url="https://${host}${OMBI_BASE_PATH}/api/v1/status"
	_chk_fetch --max-time 10 "$url"
	if [[ $HTTP_EXIT -eq 60 ]]; then
		detail="$url: the certificate is not trusted"
		why="The address could not be checked. Open it to see what the browser says about the certificate."
	elif [[ $HTTP_CODE == "200" ]] && _is_status_reply "$HTTP_BODY"; then
		state=pass detail="$url"
	else
		case "$HTTP_CODE" in
			404)
				CHK_PUBLIC_FAULT=route
				state=problem detail="$url answers 404"
				why="A web server answers at that name and has nothing of Seerr at $OMBI_BASE_PATH: the host has no route for that path, or its route leads to a program that is not this script's proxy."
				fix="see the other checks of the proxy first. If they pass, the fault is the host's route: $OMBI_ROUTE_REMAKE"
				;;
			502 | 503)
				state=problem detail="$url answers $HTTP_CODE"
				CHK_PUBLIC_FAULT=proxy
				case "$(_proxy_own_answer "$HTTP_BODY")" in
					changing)
						detail+=": Seerr is being installed or updated"
						why="$route_works a change of Seerr is in progress, or was cut off."
						fix="wait until the change is done, then open Status / Help again. If no change is running, $(_chk_fix_update ", which finishes or undoes it")"
						;;
					foreign)
						detail+=": a program of another account holds Seerr's port"
						why="$route_works it sends nothing to a program of another account on Seerr's port."
						fix="see the fix for \"$(_status_label answers)\""
						;;
					down)
						detail+=": Seerr does not answer the proxy"
						why="$route_works it got no answer from Seerr."
						fix="see the fix for \"$(_status_label service)\" and for \"$(_status_label answers)\": once Seerr answers, this address does too"
						;;
					*)
						CHK_PUBLIC_FAULT=route
						why="The answer is not one of this script's proxy: the host's web server has a route for $OMBI_BASE_PATH, and got no answer where that route leads."
						fix="see the other checks of the proxy first. If they pass, the host's route leads somewhere else than to the proxy: $OMBI_ROUTE_REMAKE"
						;;
				esac
				;;
			000)
				state=problem
				CHK_PUBLIC_FAULT=silent
				if [[ $HTTP_EXIT -eq 6 ]]; then
					CHK_PUBLIC_FAULT=name
					detail="the name $host was not found"
					why="This host could not look up its own name, as 'hostname -f' gives it, so the public address was not asked. That is about the name, and says nothing of the route to Seerr."
					fix="open Seerr in a browser at the address your host gave you. If it works there, the route is fine and this host only does not know its public name. If it does not, contact your host's support"
				else
					detail="no answer at $url"
					why="No web server answered at that name from this host, so it was not seen whether the address leads to Seerr."
					fix="open the address in a browser. If it answers there, the route is fine and this host only does not reach its own public name. If it does not, contact your host's support: the host's web server does not answer"
				fi
				;;
			200 | 301 | 302 | 401 | 403)
				detail="$url"
				why="The answer did not come from Seerr, possibly a login page. Open the address to check."
				;;
			*)
				detail="$url answered HTTP $HTTP_CODE"
				why="This does not show whether the address leads to Seerr. Open it to check."
				;;
		esac
	fi
	_chk_add public_url proxy "$state" 0 "$detail" "$why" "$fix"
}

_chk_no_proxy_leftover() {
	local detail="" dir="" file present=1
	if dir="$(_chk_data_dir)"; then
		file="$dir/settings.json"
		_path_state "$file"
		present=$?
	fi
	if [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
		detail="seerr-proxy.service is still there"
	elif [[ -z $dir ]]; then
		_chk_add no_proxy_leftover proxy unknown 0 "the data folder could not be read" \
			"Whether it still has the proxy settings cannot be told." "$(_chk_fix_update)"
		return
	elif [[ $present -eq 2 ]] || { [[ $present -eq 0 ]] && ! _settings_valid "$file"; }; then
		_chk_add no_proxy_leftover proxy unknown 0 "settings.json could not be read" \
			"Whether it still has the proxy settings cannot be told." "$(_chk_fix_update)"
		return
	elif jq -e '.network.trustProxy == true and ((.main.applicationUrl // "") | endswith("/ombi"))' \
		"$file" > /dev/null 2>&1; then
		detail="settings.json still has the proxy settings"
	fi
	if [[ -n $detail ]]; then
		_chk_add no_proxy_leftover proxy problem 0 "$detail" "Seerr runs standalone, but the proxy setup was left behind." \
			"$(_chk_fix_update)"
	else
		_chk_add no_proxy_leftover proxy pass 0 "none" ""
	fi
}

# Run the checks for one mode. quick leaves out those that make a request or start node.
# Needs _detect first.  $1 = mode (0|1)  $2 = quick|full
_run_checks() {
	local depth="${2:-full}"
	_chk_reset
	CHK_MODE="$1"
	_chk_app
	_chk_data_home
	_chk_settings
	_chk_database
	_chk_env_conf
	_chk_service
	if [[ $depth != "quick" ]]; then
		_chk_answers
		_chk_initialized
	fi
	_chk_linger
	if [[ $depth != "quick" ]]; then
		_chk_node
		_chk_sqlite
	fi
	if [[ $CHK_MODE -ne 1 ]]; then
		_chk_no_proxy_leftover
		return
	fi
	_chk_ombi_route
	_chk_ombi_stopped
	_chk_proxy_service
	_chk_proxy_config
	_chk_port_owner
	_chk_trust_proxy
	if [[ $depth != "quick" ]]; then
		_chk_proxy_answers
		_chk_proxy_subnet
		_chk_public_url
	fi
}

# True when no critical check is a problem
_checks_critical_ok() {
	local i
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		[[ ${CHK_CRITICAL[i]} != "1" || ${CHK_STATE[i]} != "problem" ]] || return 1
	done
}

# Print "id=state" for every check that ran
_checks_snapshot() {
	local i
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		printf '%s=%s\n' "${CHK_ID[i]}" "${CHK_STATE[i]}"
	done
}

# Print a snapshot in which one check has another state, where it had the state given
# $1 = snapshot  $2 = id  $3 = the state it had  $4 = the state it gets
_checks_snapshot_with() {
	local line
	while IFS= read -r line; do
		[[ $line != "$2=$3" ]] || line="$2=$4"
		printf '%s\n' "$line"
	done <<< "$1"
}

# Print the ids that count as failed since a snapshot: a critical check that is a problem now and
# was not failing or unknown then, and an install that was set up and, though it answers, no longer
# is. Only Seerr's own "not set up" counts for that: a setup that could not be read proves nothing.
# Status 0 when nothing is printed.  $1 = snapshot
_checks_failed_since() {
	local before="$1" i id rc=0
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		id="${CHK_ID[i]}"
		[[ ${CHK_CRITICAL[i]} == "1" && ${CHK_STATE[i]} == "problem" ]] || continue
		if _has_line "$before" "$id=problem" || _has_line "$before" "$id=unknown"; then
			continue
		fi
		printf '%s\n' "$id"
		rc=1
	done
	if _has_line "$before" "initialized=pass" && [[ "$(_chk_state initialized)" == "na" ]] \
		&& [[ "$(_chk_state answers)" == "pass" ]]; then
		printf 'initialized\n'
		rc=1
	fi
	return "$rc"
}

# Warn when systemd lingering is off: user services then stop at logout and do not start at boot
_check_linger() {
	if ! command -v loginctl > /dev/null 2>&1; then
		return 0
	fi
	local linger
	linger="$(loginctl show-user "$(id -un)" --property=Linger 2> /dev/null || true)"
	if [[ $linger == "Linger=no" ]]; then
		_warn "systemd lingering is off for $(id -un): Seerr will stop when you log out and not start at boot"
		_info "Enable it with: loginctl enable-linger $(id -un)   (may need your host's admin)"
	fi
}

# The command that starts a Seerr whose unit is "failed": systemd has given up on it after it failed
# at each of its last starts, and refuses it a start by hand as well until its count of starts is
# put back
START_FAILED_SEERR="systemctl --user reset-failed seerr && systemctl --user start seerr"

# Write seerr.service in this script's form  $1 = the node to run it with
# UMask: Seerr writes settings.json, which holds API keys, anew with the mode its umask leaves, so
# the 600 this script gives the file would not last under the umask systemd gives a service.
# RestartSec: without it systemd starts a service that failed again after a tenth of a second, and a
# Seerr that dies a few seconds into each start is started over and over without a pause. With the
# pause such a service is "activating" between two starts, which _wait_for_seerr, the first sign-in
# and Status / Help each read as not running yet.
# StartLimitIntervalSec and StartLimitBurst: with that pause, systemd's own limit of five starts in
# ten seconds is never met, and a Seerr that fails at every start would be started for ever. Five
# starts in a minute are met by one that dies within seven seconds of each start: the sixth start
# is refused, and the unit is "failed", which each of those three reads as not running. One that
# dies later in each start is started again and again as before, and is seen by its restarts.
# systemd counts every start, one by hand or by this script as well, and refuses any until the
# minute is over or the count is put back: so this script runs "reset-failed" before each start of
# its own, and names that command where it tells the user to start a unit that has failed
# (START_FAILED_SEERR). The minute is no longer than that, so that Seerr started again by hand a
# few times in a row does not meet the limit.
_write_seerr_unit() {
	local node_bin="$1"
	mkdir -p "$SYSTEMD_DIR" || return 1
	cat > "$SYSTEMD_DIR/seerr.service" << EOF
[Unit]
Description=Seerr Service
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
EnvironmentFile=${SEERR_DIR}/env.conf
Environment=NODE_ENV=production
Type=exec
Restart=on-failure
RestartSec=5
UMask=0077
WorkingDirectory=${SEERR_DIR}
ExecStart=${node_bin} dist/index.js
StandardOutput=append:${LOG_DIR}/seerr-runtime.log
StandardError=append:${LOG_DIR}/seerr-runtime.log

[Install]
WantedBy=default.target
EOF
}

# Bring seerr.service to the form this script writes today, for an action that builds nothing: what
# a later version of the script adds to the unit reaches an install by it. Status 0 when the unit
# was in that form already, 1 when it was written anew, which Seerr is given by its next start, and
# 2 when it could not be written.  $1 = the node to run it with
_seerr_unit_refresh() {
	local file="$SYSTEMD_DIR/seerr.service" before=""
	[[ ! -f $file ]] || before="$(cksum < "$file")"
	_write_seerr_unit "$1" || return 2
	[[ "$(cksum < "$file")" != "$before" ]] || return 0
	return 1
}

# Write seerr.service and env.conf, then enable and restart Seerr. It does not wait for Seerr to
# answer: the caller does, and decides what a Seerr that stays silent means. Status 1, with a
# message, when a step fails.
# $1 = port, picked when empty  $2 = HOST address, "" for every interface  $3 = a port not to pick
_service() {
	local port="${1:-}" host="${2:-}" exclude_port="${3:-}" node_bin

	if ! mkdir -p "$SYSTEMD_DIR" "$INSTALL_DIR" "$CONFIG_DIR"; then
		_warn "Could not create the service and config folders"
		return 1
	fi
	chmod 700 "$CONFIG_DIR" 2> /dev/null || true

	node_bin="${SEERR_NODE_BIN:-$(_installed_node_bin)}"
	if [[ -z $node_bin ]]; then
		_warn "Node.js was not found"
		return 1
	fi
	if ! _write_seerr_unit "$node_bin"; then
		_warn "Could not write $SYSTEMD_DIR/seerr.service"
		return 1
	fi
	if [[ -z $port ]] && ! port="$(_port 10000 18000 "$exclude_port")"; then
		_warn "Could not find an available port in 10000-18000"
		return 1
	fi
	if ! _env_conf_set "$port" "$host"; then
		_warn "Could not update $SEERR_DIR/env.conf"
		return 1
	fi

	_step "Starting Seerr systemd service..."
	# Before the start: systemd would run the unit it read earlier
	if ! systemctl --user daemon-reload; then
		_warn "systemctl --user daemon-reload failed: is the systemd user session available?"
		return 1
	fi
	systemctl --user enable seerr > /dev/null 2>&1 || _warn "Could not enable seerr.service to start automatically"
	# A unit that crashed over and over is refused a start until this. It fails for a unit that did not.
	systemctl --user reset-failed seerr.service 2> /dev/null
	if ! systemctl --user restart seerr; then
		_warn "seerr.service could not be started"
		return 1
	fi
	if ! touch "$INSTALL_DIR/.seerr.lock"; then
		_warn "Could not write $INSTALL_DIR/.seerr.lock"
		return 1
	fi
}

# Print the address a browser opens Seerr at. Without the proxy that is where Seerr listens, by the
# host's name when that is every interface.  $1 = proxy mode (0|1)
_open_address() {
	local host
	if [[ $1 -eq 1 ]]; then
		printf 'https://%s%s\n' "$(hostname -f 2> /dev/null)" "$OMBI_BASE_PATH"
	else
		host="$(_env_conf_get HOST)"
		printf '%s\n' "$(_app_url http "${host:-$(hostname -f 2> /dev/null)}" "$(_env_conf_get PORT)" "")"
	fi
}

# Print the command that makes a Seerr on one address reachable from another computer, where it is
# then at http://localhost with the same port  $1 = the address  $2 = the port
_tunnel_command() {
	printf 'ssh -L %s:%s:%s %s@%s\n' "$2" "$1" "$2" "$(whoami)" "$(hostname -f 2> /dev/null)"
}

# Print where Seerr is reached. A standalone address is plain HTTP, and that is said under it: what
# is typed there, the password of the first sign-in among it, is not encrypted on its way. Not of an
# address of this machine alone, which no network is crossed to reach. A Seerr on every interface is
# open to the web, which is a warning of its own, and a danger while nobody has signed in to it, as
# _media_finish has last read it. One on a single address is not reached from the web: how it is
# reached from elsewhere is said.  $1 = proxy mode (0|1)
_print_ready() {
	local use_proxy="${1:-0}" address host="" plain=0 port
	local cookie='If signing in fails there, see "Status / Help" in the menu: an old cookie in your browser can be the cause.'
	local close='To close it, turn on "Subnet Everywhere" in the menu and run "Reinstall / Update". Behind the subpath proxy ("Use Ombi Subpath Proxy") Seerr is reached over HTTPS instead.'
	address="$(_open_address "$use_proxy")"
	if [[ $use_proxy -ne 1 ]]; then
		host="$(_env_conf_get HOST)"
		case "$host" in
			127.* | localhost | ::1 | "[::1]") ;;
			*) plain=1 ;;
		esac
	fi
	_gap
	_step_head ok "Ready:" " ${C_URL}${address}${C_RESET}"
	_gap
	[[ $plain -eq 1 ]] || return 0
	if [[ -z $host && $MEDIA_SEERR_SET_UP == "0" ]]; then
		_danger "Seerr is open to the web and nobody has signed in to it yet: the first who does becomes its administrator." \
			"Sign in now at $address" \
			"That address is plain HTTP, which is not encrypted: a password typed there crosses the network in the clear." \
			"$cookie" "$close"
	elif [[ -z $host ]]; then
		_warn "Seerr is open to the web: anyone can reach $address" \
			"It is plain HTTP, which is not encrypted: a password typed there crosses the network in the clear, as does everything else." \
			"$cookie" "$close"
	else
		port="$(_env_conf_get PORT)"
		_notice "$address is plain HTTP, which is not encrypted: a password typed there crosses the network in the clear, as does everything else. Behind the subpath proxy (\"Use Ombi Subpath Proxy\" in the menu) Seerr is reached over HTTPS instead." \
			"It cannot be opened from the web, only from the host's own network. To open it from your computer, run this there and leave it running: $(_tunnel_command "$host" "$port")" \
			"Then open http://localhost:${port}"
	fi
}

# Write proxy.mjs and seerr-proxy.service and have systemd read them. Nothing is asked and nothing
# is started. Status 1, with a message, when a step fails.
# $1 = the port the proxy listens on (Ombi's)  $2 = Seerr's port  $3 = the node to run it with
# $4 = the address Seerr listens on, 127.0.0.1 when left out. The proxy always listens on 127.0.0.1
# and connects to Seerr there. Only for another address does the unit name one: the proxy then
# connects to Seerr at it and listens on it as well. It has to be one address: anything else, the
# address that stands for every interface among it, is refused before a file is written.
# The proxy is started again one second after it failed, not five as Seerr is: while it is down its
# port is free for another account of the host, and no slow start of its own speaks for a longer
# pause. One that fails at every start is given up on after five starts in half a minute and is
# "failed": otherwise each start would write its error to the log, for ever. A port that another
# program holds, as an Ombi that was turned on again does, is no such failure: the proxy stays up
# and takes the port as soon as it is free (listenAt in proxy.mjs), where one that was given up on
# would leave the port free for any account until somebody ran this script.
# The unit names the files that say a change is in progress (CHANGE_FILES): the marker of a change,
# the flag of a build that is not finished, and the record of what was stopped for the backup, which
# is there from before Seerr is stopped until the marker is written. No run that ends leaves that
# record. One that was killed does, until the next action starts Seerr again and removes it: the
# proxy's page says for that time what to run.
_proxy_write() {
	local proxy_port="$1" target_port="$2" node_bin="$3" host="${4:-127.0.0.1}" addresses=""
	if [[ ! $proxy_port =~ ^[0-9]+$ || ! $target_port =~ ^[0-9]+$ || -z $node_bin ]]; then
		_warn "The proxy needs its port, Seerr's port and Node.js: one of them is not known"
		return 1
	fi
	if ! _is_one_ipv4 "$host"; then
		_warn "The proxy connects to Seerr at one address, and \"$host\" is not one address"
		return 1
	fi
	[[ $host == "127.0.0.1" ]] \
		|| addresses="Environment=TARGET_HOST=${host}"$'\n'"Environment=LISTEN_HOST=${host}"$'\n'
	if ! { _write_proxy_script && [[ -s "$SEERR_DIR/proxy.mjs" ]]; }; then
		_warn "Could not write $SEERR_DIR/proxy.mjs"
		return 1
	fi
	if ! { mkdir -p "$SYSTEMD_DIR" && cat > "$SYSTEMD_DIR/seerr-proxy.service"; } << EOF
[Unit]
Description=Seerr Subpath Proxy
After=seerr.service
StartLimitIntervalSec=30
StartLimitBurst=5

[Service]
Environment=PROXY_PORT=${proxy_port}
Environment=TARGET_PORT=${target_port}
Environment=BASE_PATH=${OMBI_BASE_PATH}
${addresses}Type=exec
Restart=on-failure
RestartSec=1
UMask=0077
Environment=CHANGE_FILES=${MARKER_FILE}:${BUILD_FLAG}:${STOPPED_FILE}
ExecStart=${node_bin} ${SEERR_DIR}/proxy.mjs
StandardOutput=append:${LOG_DIR}/seerr-proxy.log
StandardError=append:${LOG_DIR}/seerr-proxy.log

[Install]
WantedBy=default.target
EOF
	then
		_warn "Could not write $SYSTEMD_DIR/seerr-proxy.service"
		return 1
	fi
	if ! systemctl --user daemon-reload; then
		_warn "systemctl --user daemon-reload failed: is the systemd user session available?"
		return 1
	fi
}

# The proxy holds the port to which the host's web server sends Seerr's address. While it is down,
# that port is free for another account of the host to listen on, and to be sent what is meant for
# Seerr. So the proxy is never stopped for a change: it runs on while Seerr is stopped, and is started
# again, which takes a moment, only where its script or its unit is no longer what it was started from.

# What the proxy that runs was started from, as far as this run knows: the check sums of its script
# and of its unit, and the process that systemd names for it. "" when this run does not know, which
# counts as other files.
PROXY_RUNS_FROM=""

# Print what a proxy that runs now runs from, if it was started from its two files as they are: their
# check sums and its process. A proxy that was started again since has another process, so what was
# noted of the one before never stands for it. Status 1 when a file cannot be read or the proxy
# does not run: one that is being started over and over does not count as running.
_proxy_runs_from() {
	local script unit pid
	[[ "$(systemctl --user is-active seerr-proxy 2> /dev/null)" == "active" ]] || return 1
	pid="$(systemctl --user show --property=MainPID --value seerr-proxy.service 2> /dev/null)" || return 1
	[[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
	[[ -f "$SEERR_DIR/proxy.mjs" && -f "$SYSTEMD_DIR/seerr-proxy.service" ]] || return 1
	script="$({ cksum < "$SEERR_DIR/proxy.mjs"; } 2> /dev/null)" || return 1
	unit="$({ cksum < "$SYSTEMD_DIR/seerr-proxy.service"; } 2> /dev/null)" || return 1
	printf '%s %s %s\n' "$script" "$unit" "$pid"
}

# Note what the proxy runs from, before a change touches its files. Of a proxy that does not run
# nothing is noted.
_proxy_note_running() {
	PROXY_RUNS_FROM="$(_proxy_runs_from)" || PROXY_RUNS_FROM=""
}

# True when the proxy runs, as the process that was noted, from its files as they are now
_proxy_runs_as_noted() {
	local now
	now="$(_proxy_runs_from)" || return 1
	[[ -n $now && $now == "$PROXY_RUNS_FROM" ]]
}

# Have the proxy run from its files as they are now: it is started where it does not run, started
# again where it runs from other files or this run does not know from which, and left alone where
# it is the process that was noted, with the files that were noted. systemd has read the unit by
# now (_proxy_write). Status 1 when it could not be started.
_proxy_up() {
	! _proxy_runs_as_noted || return 0
	# A unit that crashed over and over is refused a start until this. It fails for a unit that did not.
	systemctl --user reset-failed seerr-proxy.service 2> /dev/null
	systemctl --user restart seerr-proxy || return 1
	_proxy_note_running
}

# Before a build behind the proxy: write the proxy's files and have it run from them, so that it
# holds its port through the build and tells a browser that Seerr is being installed or updated.
# What follows the build writes the same files again, and starts the proxy again only where Seerr
# was given another port by then. Where there is no app folder for the script to be in, as before
# a first install, one is made that says what a build says first: that it is not finished. The
# build is then made in it (_build_make_way). Ends the action when a step fails.
# $1 = the proxy's port  $2 = the port Seerr is to have  $3 = the address Seerr is to listen on
_proxy_before_build() {
	local proxy_port="$1" port="$2" host="$3"
	_is_one_ipv4 "$host" || host="127.0.0.1"
	if [[ ! -e $SEERR_DIR && ! -L $SEERR_DIR ]]; then
		{ mkdir -p "$SEERR_DIR" && printf 'TAG=%s\nTIME=%s\n' "${REL_TAG:-}" "$(date +%Y%m%d-%H%M%S)" > "$BUILD_FLAG"; } 2>> "$log" \
			|| _fail "Could not create $SEERR_DIR for the subpath proxy"
	fi
	_proxy_write "$proxy_port" "$port" "$SEERR_NODE_BIN" "$host" || _fail "The subpath proxy could not be set up"
	systemctl --user enable seerr-proxy > /dev/null 2>&1 \
		|| _warn "Could not enable seerr-proxy.service to start automatically"
	if _proxy_runs_as_noted; then
		_proxy_port_held_note "$proxy_port" \
			|| _step "The subpath proxy keeps running: it holds its port through the build."
		return 0
	fi
	_step "Starting the subpath proxy, which holds its port through the build..."
	_proxy_up || _fail "seerr-proxy.service could not be started"
	_proxy_port_held_note "$proxy_port" || true
}

# Say that the proxy runs without its port, where another program is seen to hold it: the proxy
# stays up and waits for the port. Status 1, and nothing said, where that is not seen.
# $1 = the proxy's port
_proxy_port_held_note() {
	_proxy_listens "$1"
	[[ $? -eq 1 ]] || return 1
	_warn "The subpath proxy runs, but another program${PORT_HOLDER_NAME:+ ($PORT_HOLDER_NAME)} holds port $1: the proxy takes the port as soon as it is free."
}

# $1 = 1 when the host has no route for Ombi yet, so that Ombi is installed first
_confirm_ombi_disable() {
	local question="Accept that Ombi will be disabled and proceed?"
	if [[ ${1:-0} -eq 1 ]]; then
		question="Accept that Ombi will be installed and then disabled, and proceed?"
		_admonition warning -t "OMBI PROXY CONFIRMATION" -- \
			"${C_TEXT}This host has no route for ${OMBI_BASE_PATH} yet. To serve Seerr${C_RESET}" \
			"${C_TEXT}there, this installer will first install Ombi, which makes${C_RESET}" \
			"${C_TEXT}the route (box install ombi), and then automatically${C_RESET}" \
			"${C_TEXT}stop and disable Ombi (it will show as disabled in your${C_RESET}" \
			"${C_TEXT}Swizzin panel while Seerr uses it).${C_RESET}"
	else
		_admonition warning -t "OMBI PROXY CONFIRMATION" -- \
			"${C_TEXT}To serve Seerr at ${OMBI_BASE_PATH}, this installer will${C_RESET}" \
			"${C_TEXT}automatically stop and disable Ombi (it will show as${C_RESET}" \
			"${C_TEXT}disabled in your Swizzin panel while Seerr uses it).${C_RESET}"
	fi
	# One whole line, and never without a terminal
	if ! _confirm "$question"; then
		_warn "Aborted. Ombi was not modified."
		exit 1
	fi
	_gap
}

# What an uninstall removes besides Seerr, each 1 once it is chosen on the screen of its options: every
# backup, with no new one taken; what earlier runs left beside the app, with the installer's logs;
# and Ombi
UNINSTALL_BACKUPS=0
UNINSTALL_LEFTOVERS=0
UNINSTALL_OMBI=0
# What the card of an uninstall named of the folders that earlier runs left, as nothing that it did
# not name is removed: the folders _leftovers_find gave, and 1 when ~/seerr.previous was there
UNINSTALL_NAMED_DIRS=()
UNINSTALL_NAMED_PREVIOUS=0
# 1 from when the host has removed Ombi for an uninstall until that uninstall goes on to Seerr: a run
# that ends in between was interrupted with Ombi gone and all of Seerr in place, and says so
UNINSTALL_OMBI_GONE=0
# 1 while the host's removal of Ombi runs: a run that ends then cannot tell whether Ombi is gone
UNINSTALL_OMBI_STARTED=0

# Say exactly what this uninstall removes and what it keeps, as its three options have it, and ask
# for a yes. With Leftover files every folder is named, and with Backups every backup and every
# folder a recovery set aside. Sets UNINSTALL_NAMED_DIRS and UNINSTALL_NAMED_PREVIOUS.
_confirm_uninstall() {
	local dir title="UNINSTALL SEERR" question="Uninstall Seerr and delete its settings"
	local -a lines=() found=() also=()
	UNINSTALL_NAMED_DIRS=()
	UNINSTALL_NAMED_PREVIOUS=0

	lines+=(
		"${C_TEXT}This removes Seerr together with its settings and database:${C_RESET}"
		"${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs${C_RESET}"
	)
	if [[ $UNINSTALL_OMBI -eq 1 ]]; then
		title+=" AND OMBI"
		lines+=("${C_MUTED}${G_BULLET} box remove ombi + ~/Apps/Ombi + ~/.config/ombi${C_RESET}")
	fi
	if [[ $UNINSTALL_LEFTOVERS -eq 1 ]]; then
		# Each folder can hold a database and API keys
		if [[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]]; then
			UNINSTALL_NAMED_PREVIOUS=1
			lines+=("${C_MUTED}${G_BULLET} ~/seerr.previous (an older app folder)${C_RESET}")
		fi
		_leftovers_find
		for dir in ${LEFTOVER_DIRS[@]+"${LEFTOVER_DIRS[@]}"}; do
			UNINSTALL_NAMED_DIRS+=("$dir")
			lines+=("${C_MUTED}${G_BULLET} $(_leftover_describe "$dir")${C_RESET}")
		done
		lines+=("${C_MUTED}${G_BULLET} ~/.logs/seerr.log + ~/.logs/seerr.log.1 (the installer's logs)${C_RESET}")
	fi
	if [[ $UNINSTALL_BACKUPS -eq 1 ]]; then
		while IFS= read -r dir; do
			[[ -z $dir ]] || found+=("${C_MUTED}${G_BULLET} $(_backup_describe "$dir")${C_RESET}")
		done < <(_backup_list)
		while IFS= read -r dir; do
			[[ -z $dir ]] || found+=("${C_MUTED}${G_BULLET} files set aside by a recovery: ${dir##*/}${C_RESET}")
		done < <(_replaced_dirs)
		((${#found[@]} == 0)) || lines+=("${C_TEXT}These backups are removed as well:${C_RESET}" "${found[@]}")
		lines+=("${C_TEXT}No backup is taken, and ~/.config/seerr-backups is removed.${C_RESET}")
	else
		lines+=("${C_TEXT}A backup is kept in ~/.config/seerr-backups${C_RESET}")
	fi
	if [[ $UNINSTALL_LEFTOVERS -ne 1 ]]; then
		lines+=(
			"${C_TEXT}An older app folder that holds settings or a database, and the${C_RESET}"
			"${C_TEXT}folders that earlier runs left, are kept and named afterwards.${C_RESET}"
		)
	fi

	# The question names what goes besides Seerr
	[[ $UNINSTALL_BACKUPS -ne 1 ]] || also+=("every backup")
	[[ $UNINSTALL_LEFTOVERS -ne 1 ]] || also+=("the leftover files")
	[[ $UNINSTALL_OMBI -ne 1 ]] || also+=("Ombi")
	case "${#also[@]}" in
		0) ;;
		1) question+=", together with ${also[0]}" ;;
		2) question+=", together with ${also[0]} and ${also[1]}" ;;
		*) question+=", together with ${also[0]}, ${also[1]} and ${also[2]}" ;;
	esac

	_admonition danger -t "$title" -- "${lines[@]}"
	_confirm "${question}?"
}

# --- Install and Reinstall / Update -----------------------------------------
# An existing install is changed between _txn_begin and _txn_commit: its data is backed up, data kept
# in the app folder is carried to ~/.config/seerr before the build replaces that folder, and a new
# version that does not start is undone together with its database. A first install has nothing to
# go back to, so it only takes the lock.

# Set by _action_pick_port
ACTION_PORT=""

# Before anything is changed: a settings.json that is not valid would only be found by the new
# version, after the build. The error is shown, and a valid settings.old.json beside it is offered in
# its place: _settings_apply then starts from that file, once the broken one is in the backup. With
# no file to use the action ends here, and names only the ways out that work: Restore Backup is
# refused while Seerr keeps its data in the app folder. Needs _detect. Sets SETTINGS_USE_OLD.
_settings_precheck() {
	local dir="$DET_DATA_DIR" file error="" way_out=""
	SETTINGS_USE_OLD=0
	[[ -n $dir ]] || return 0
	file="$dir/settings.json"
	# Seerr makes a missing one itself
	[[ -e $file || -L $file ]] || return 0
	! _settings_valid "$file" || return 0

	if [[ ! -s $file ]]; then
		error="the file is empty or cannot be read"
	else
		# jq names the place of an error, never a value
		error="$(jq . "$file" 2>&1 > /dev/null)"
		error="${error%%$'\n'*}"
		error="${error:-it does not hold a JSON object}"
	fi
	_warn "$file is not valid, so Seerr cannot read its settings: $error"
	if _settings_valid "$dir/settings.old.json"; then
		_info "$dir/settings.old.json is valid. It can be older than the settings you had."
		if _confirm "Use settings.old.json instead?"; then
			SETTINGS_USE_OLD=1
			_info "The broken settings.json is kept in the backup this action takes."
			return 0
		fi
		way_out=", or run this again at a terminal and accept $dir/settings.old.json in its place"
	fi
	if [[ $DET_DATA_KIND != "legacy" && -n "$(_backup_list)" ]]; then
		way_out+=', or use "Restore Backup" to bring back an earlier one'
	fi
	_fail "settings.json is not valid. Repair ${file} by hand${way_out}, then run this again. Nothing was changed."
}

# What the user accepted about Ombi in this action. Every action that can change Ombi sets both to 0
# at its start, and _action_confirm_ombi sets them when the question is answered with a yes.
# 1 when stopping and disabling Ombi was accepted
ACTION_OMBI_ACCEPTED=0
# 1 when the question also said that Ombi is installed first, as its route was missing
ACTION_OMBI_INSTALL_ACCEPTED=0

# Serving Seerr at the Ombi route turns Ombi off, which needs a yes. Where the host has no route for
# Ombi yet, Ombi is installed first to have it made, and the question says so. Without a terminal
# there is nobody to give the yes, so nothing is asked and the action ends.
_action_confirm_ombi() {
	local install=0 does="stops and disables Ombi"
	ACTION_OMBI_ACCEPTED=0 ACTION_OMBI_INSTALL_ACCEPTED=0
	if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
		install=1 does="installs Ombi, which makes the host's route for it, and then stops and disables it"
	fi
	_can_ask \
		|| _fail "Serving Seerr at ${OMBI_BASE_PATH} ${does}, which has to be accepted at a terminal. Run this script directly in one (./seerr.sh) to accept it. Nothing was changed."
	_confirm_ombi_disable "$install"
	# What the yes covered, for _action_ombi_as_accepted
	ACTION_OMBI_ACCEPTED=1 ACTION_OMBI_INSTALL_ACCEPTED="$install"
}

# True when the host's route for Ombi is there and Ombi is known to be disabled, not running and not
# on the route's port: serving Seerr at the route then changes nothing about Ombi.
# $1 = whether Ombi is enabled  $2 = whether it runs, each 1, 0 or unknown, as _ombi_state sets them
_action_ombi_known_off() {
	[[ -f "$INSTALL_DIR/.ombi.lock" ]] || return 1
	# On, or not readable
	[[ $1 == "0" && $2 == "0" ]] || return 1
	_port_holder "$(_detect_ombi_port)"
	[[ $PORT_HOLDER_STATE != "other" ]]
}

# True when Reinstall / Update has to ask before it serves Seerr at the Ombi route: it then makes the
# route when there is none, which installs Ombi, and stops and disables Ombi. Nothing is asked only
# of an install recorded as behind the proxy whose route is there and whose Ombi is known to be
# disabled, not running and not on the route's port. Needs _txn_prepare, which read Ombi's state.
_action_update_asks_about_ombi() {
	[[ $DET_MODE -eq 1 ]] || return 0
	! _action_ombi_known_off "$TXN_OMBI_WAS_ENABLED" "$TXN_OMBI_WAS_RUNNING"
}

# Called just before the first command that changes Ombi. Between the question about Ombi and that
# command lie a prompt, a download, a backup: time in which Ombi can be turned on again or removed
# in the host's panel. So Ombi's state and its route are read again here, and the action ends when it
# would now do more to Ombi than was accepted: install it, where the yes was to stopping and
# disabling it alone, or change it at all, where nothing was asked because it was off. Doing less
# than was accepted is no reason to end. Ombi is not touched, a change in progress is undone, and
# nothing is asked again in the middle of one: the next run asks, with what it then finds.
# Only a port that is held is given time. The proxy can have been started again or stopped a moment
# ago, and a process of it that has not let go of its socket yet looks like another program on the
# port of the route. So everything is then read again a second later, 5 times at the most: the action goes on
# once the port is no longer held by another program and all else is as it was, and ends when the
# port is still held after that. Whatever else has changed ends the action on the read that finds
# it, without a wait.
# $1 = what this run has done already that is not undone, as the start of a sentence: it is said
# when the action ends here, together with nothing else having been changed. "" when there is
# nothing of the kind.
_action_ombi_as_accepted() {
	local now="" reads already="${1:-}"
	for ((reads = 0; reads <= 5; reads++)); do
		[[ $reads -eq 0 ]] || sleep 1
		now=""
		if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
			[[ $ACTION_OMBI_INSTALL_ACCEPTED -eq 1 ]] \
				|| now="the host's route for it ($INSTALL_DIR/.ombi.lock) is no longer there, so Ombi would have to be installed"
		elif [[ $ACTION_OMBI_ACCEPTED -ne 1 ]]; then
			_ombi_state
			if [[ $OMBI_ENABLED == "1" || $OMBI_ACTIVE == "1" ]]; then
				now="it was off and disabled, and is now enabled or running"
			elif [[ $OMBI_ENABLED != "0" ]]; then
				now="it was off and disabled, and whether it is enabled can no longer be read"
			elif ! _action_ombi_known_off "$OMBI_ENABLED" "$OMBI_ACTIVE"; then
				now="it was off and disabled, and now ${PORT_HOLDER_NAME:-another program} listens on the port of its route"
				# The one thing that can pass: read again
				continue
			fi
		fi
		break
	done
	[[ -z $now ]] \
		|| _fail "Ombi's state changed while this action ran: ${now}. That was not accepted, so Ombi was not touched.${already:+ $(_unchanged_now "${already}, and nothing else was changed.")} Run this again: it then asks about Ombi as it is."
}

# Set ACTION_PORT to the port Seerr will listen on: the one it has, unless that is not a port, is the
# proxy's own or is taken. Seerr is stopped by now, so a port it held itself is free. When the
# listening ports cannot be read, nothing says that the port is taken: it is kept, and that is said.
# Status 1 when no port can be found.  $1 = the proxy's port, "" without the proxy  $2 = the port
# that was chosen before the build, for which the proxy was started: it is kept while it is free,
# without a word (optional)
_action_pick_port() {
	local avoid="$1" chosen="${2:-}" port="$DET_PORT"
	ACTION_PORT=""
	if [[ $chosen =~ ^[0-9]+$ && $chosen != "$avoid" ]] && _port_free "$chosen"; then
		ACTION_PORT="$chosen"
		return 0
	fi
	if [[ $port =~ ^[0-9]+$ && $port != "$avoid" ]]; then
		if _port_free "$port"; then
			ACTION_PORT="$port"
			return 0
		fi
		if [[ $PORT_HOLDER_STATE == "unknown" ]]; then
			ACTION_PORT="$port"
			_warn "Whether port $port is free could not be checked, as the listening ports could not be read. Seerr keeps port $port"
			return 0
		fi
	fi
	ACTION_PORT="$(_port 10000 18000 "$avoid")" || return 1
	if [[ $port =~ ^[0-9]+$ && $port == "$avoid" ]]; then
		_warn "Port $port is the one the proxy listens on, so Seerr moves to port $ACTION_PORT"
	elif [[ $port =~ ^[0-9]+$ ]]; then
		_warn "Port $port is not free${PORT_HOLDER_NAME:+: $PORT_HOLDER_NAME holds it}, so Seerr moves to port $ACTION_PORT"
	fi
}

# A release ships no env.conf, so the one in the app folder that the build moved aside is copied into
# the new one: the lines the user added stay. Status 1 when it cannot be copied.
_action_carry_env_conf() {
	local old="$SEERR_PREVIOUS_DIR/env.conf" new="$SEERR_DIR/env.conf"
	[[ -f $old && ! -e $new && ! -L $new ]] || return 0
	cp -p "$old" "$new" && cmp -s "$old" "$new"
}

# What follows a build: settings.json, the service, the proxy and the ledger. A step that fails ends
# the action, which undoes the change when one is in progress. The ledger records the user's tick
# for the apps, which the menu shows again, whether or not the links are written here: a Seerr that
# is not set up yet is started without them.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1), the user's tick  $3 = Seerr's port  $4 = HOST
# address, "" for every interface  $5 = the proxy's port  $6 = 1 when that is every interface
# $7 = write the app links now (0|1), which is $2 when left out
_action_configure() {
	local use_proxy="$1" auto_apps="$2" port="$3" host="$4" proxy_port="$5" listen_all="$6" base_path=""
	local links="${7:-$2}" links_decided="${7:+1}"

	# Behind the proxy Seerr listens on one address, where the proxy connects to it: never on every
	# interface, whatever was handed on
	[[ $use_proxy -ne 1 ]] || _is_one_ipv4 "$host" || host="127.0.0.1"

	# The unit first: a settings.json that has to be made is made by the Node the unit names, which
	# has to be the one this release needs
	_write_seerr_unit "$SEERR_NODE_BIN" || _fail "Could not write $SYSTEMD_DIR/seerr.service"
	# A caller that decides about the links itself can start a Seerr that has no settings yet without
	# them on purpose: that is not "nothing to change", and is not said to be
	_settings_apply "$use_proxy" "$links" "${links_decided:-0}" || _fail "settings.json could not be brought up to date"
	_service "$port" "$host" || _fail "The Seerr service could not be set up and started"

	if [[ $use_proxy -eq 1 ]]; then
		base_path="$OMBI_BASE_PATH"
		_step "Writing proxy.mjs and seerr-proxy.service..."
		_proxy_write "$proxy_port" "$port" "$SEERR_NODE_BIN" "$host" || _fail "The subpath proxy could not be set up"
		systemctl --user enable seerr-proxy > /dev/null 2>&1 \
			|| _warn "Could not enable seerr-proxy.service to start automatically"
		# One that runs from these very files, as after a build before which it was started, is left alone
		_proxy_up || _fail "seerr-proxy.service could not be started"
	else
		proxy_port=""
		_disable_proxy_service || _fail "The subpath proxy could not be turned off"
	fi
	_save_ledger "$use_proxy" "$port" "$host" "$proxy_port" "$base_path" "$auto_apps" "$listen_all" \
		"${USE_SUBNET_ALL:-0}" || _fail "Could not write $LEDGER_FILE"
}

# Set by _action_proxy_host
ACTION_PROXY_HOST="127.0.0.1"

# Set ACTION_PROXY_HOST to the address Seerr listens on behind the proxy, where the proxy connects
# to it: 127.0.0.1, and with the option "Subnet Everywhere" this user's subnet address, which is
# looked up here. Never every interface: where no subnet address is found the option is not
# applied, which is said, and 127.0.0.1 it stays. Called before anything is changed.
_action_proxy_host() {
	ACTION_PROXY_HOST="127.0.0.1"
	[[ ${USE_SUBNET_ALL:-0} == "1" ]] || return 0
	_resolve_subnet_ip
	if _is_one_ipv4 "$SUBNET_IP"; then
		ACTION_PROXY_HOST="$SUBNET_IP"
	else
		_warn 'The option "Subnet Everywhere" could not be applied, as no subnet address was found for this account: Seerr and the subpath proxy stay on 127.0.0.1'
	fi
}

# Set by _action_standalone_host
ACTION_STANDALONE_HOST=""

# Set ACTION_STANDALONE_HOST to the address Seerr listens on without the proxy: "" for every
# interface, where the host's own name reaches it from the web, and with the option "Subnet
# Everywhere" this user's subnet address. Where none is found the option is not applied, which is
# said, and Seerr is on 127.0.0.1: the option asks that Seerr is not open to everybody, so it is not
# opened for want of an address. Called before anything is changed.
_action_standalone_host() {
	ACTION_STANDALONE_HOST=""
	if [[ ${USE_SUBNET_ALL:-0} != "1" ]]; then
		# Looked up all the same, for the ledger and for the links to the apps
		_quietly _resolve_subnet_ip
		_info 'Seerr will listen on every interface, open to the web ("Subnet Everywhere" is off)'
		return 0
	fi
	_resolve_subnet_ip
	if _is_one_ipv4 "$SUBNET_IP"; then
		ACTION_STANDALONE_HOST="$SUBNET_IP"
	else
		ACTION_STANDALONE_HOST="127.0.0.1"
		_warn 'The option "Subnet Everywhere" could not be applied, as no subnet address was found for this account: Seerr listens on 127.0.0.1 alone'
	fi
}

# The EXIT trap as it was before _install_watch_ombi added to it
INSTALL_EXIT_TRAP=""
# 1 from the moment a first install starts the proxy for its build until the install is in place
INSTALL_PROXY_EARLY=0

# A first install that ends before it is in place takes the proxy it had started for its build away
# again: nothing is installed for that proxy to serve, and Ombi could not be turned on again while
# it holds Ombi's port. The port is then free, as it was after an install that failed before this
# script started the proxy early.
_install_proxy_drop() {
	[[ $INSTALL_PROXY_EARLY -eq 1 ]] || return 0
	INSTALL_PROXY_EARLY=0
	if ! _quietly _disable_proxy_service; then
		_warn "The subpath proxy that this install had started could not be removed. Before Ombi is turned on again, stop it: systemctl --user disable --now seerr-proxy"
		# That unit is still enabled, and would fail at every start without its script: the script
		# stays, and the folder it is in
		return 0
	fi
	# The folder that was made for it, where the build has put nothing into it yet. Not where the
	# build has moved a folder aside that was there before, which is no install then, as one with
	# an env.conf alone: the new folder says that a build was not finished, and only by that word
	# does the next run put the folder from before back (_recover_interrupted_install). Without it
	# the install after that would clear the folder from before away, with what the user kept in it.
	[[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]] || _app_drop_if_only_the_proxy || true
}

# A first install has no rollback to say that Ombi was left off. So from here until
# _install_unwatch_ombi, whatever ends the run (a step that fails, an interrupt) first says so, with
# the commands that turn Ombi on again, when this run has turned it off by then.
_install_watch_ombi() {
	local -a words=()
	INSTALL_EXIT_TRAP="$(trap -p EXIT)"
	# trap -p prints: trap -- '<commands>' EXIT, quoted for the shell to read back
	[[ -z $INSTALL_EXIT_TRAP ]] || eval "words=(${INSTALL_EXIT_TRAP#trap -- })"
	# shellcheck disable=SC2064 # the commands as they are now are wanted: they are run after the note
	trap "_install_exit_note; ${words[0]:-}" EXIT
}

# What a first install says as it ends with Ombi off. After a step that failed and said so, this is
# said at the terminal as well, and the record of the Ombi that was turned off goes. Anything else
# that ends the run here is an interrupt, which can come from a terminal that is gone: the record
# stays, and the next run says it again. The status the run ends with does not tell the two apart:
# after a hangup it is that of whatever command came last.
_install_exit_note() {
	# First: the commands that turn Ombi on again are of no use while a proxy holds Ombi's port
	_install_proxy_drop
	_txn_ombi_left_off
	# An Ombi that this run had installed for its route is still there
	_action_route_note
	[[ $FAIL_SAID -ne 1 ]] || rm -f "$OMBI_OFF_FILE"
}

# The EXIT trap is as it was again, and the record of the Ombi that was turned off goes: the install
# is in place behind the proxy that Ombi made way for, or the user has just been told that it is off
_install_unwatch_ombi() {
	if [[ -n $INSTALL_EXIT_TRAP ]]; then
		eval "$INSTALL_EXIT_TRAP"
	else
		trap - EXIT
	fi
	INSTALL_EXIT_TRAP=""
	rm -f "$OMBI_OFF_FILE"
}

# A first install that ends because Seerr does not answer has turned Ombi off all the same. Said
# here, with the commands, and not again as the run ends.  $1 = proxy mode (0|1)
_install_ends_with_ombi_off() {
	[[ $1 -eq 1 ]] || return 0
	_txn_ombi_left_off
	_install_unwatch_ombi
}

# What became of ~/seerr.previous when this run cleared it for the build, as the start of a
# sentence. "" when this run neither removed nor renamed it. Set by _install_clear_previous.
INSTALL_PREVIOUS_CLEARED=""

# Clear ~/seerr.previous for the build, as _txn_clear_previous does it, and note what became of the
# folder: it is removed, or, where it holds data, kept under another name. That name is the one that
# was not there before. Where no name is new and the folder was moved all the same, it went into a
# folder kept earlier in the same second (TXN_PREVIOUS_MOVED_TO). Status 1 when the folder could not
# be cleared.
_install_clear_previous() {
	local name before="" moved_to=""
	INSTALL_PREVIOUS_CLEARED=""
	if [[ ! -e $SEERR_PREVIOUS_DIR && ! -L $SEERR_PREVIOUS_DIR ]]; then
		_txn_clear_previous
		return
	fi
	# Without a folder kept earlier the pattern stays as it is written, which is no name of one
	for name in "$SEERR_PREVIOUS_DIR".kept-*; do
		before+="$name"$'\n'
	done
	_txn_clear_previous || return 1
	# Said only of a folder that is gone from its place
	[[ ! -e $SEERR_PREVIOUS_DIR && ! -L $SEERR_PREVIOUS_DIR ]] || return 0
	for name in "$SEERR_PREVIOUS_DIR".kept-*; do
		[[ -e $name || -L $name ]] || continue
		[[ $'\n'"$before" == *$'\n'"$name"$'\n'* ]] || moved_to="$name"
	done
	if [[ -n $moved_to ]]; then
		INSTALL_PREVIOUS_CLEARED="The older app folder $SEERR_PREVIOUS_DIR was already renamed to $moved_to"
	elif [[ -n $TXN_PREVIOUS_MOVED_TO ]]; then
		INSTALL_PREVIOUS_CLEARED="The older app folder $SEERR_PREVIOUS_DIR was already moved into a folder kept in the same second, to $TXN_PREVIOUS_MOVED_TO"
	else
		INSTALL_PREVIOUS_CLEARED="The older app folder $SEERR_PREVIOUS_DIR was already removed"
	fi
}

# Install where nothing is installed. There is nothing to back up and nothing to go back to, so a
# step that fails ends the run. Seerr is started without the app links: whoever signs in to it first
# becomes its administrator, and it holds the API keys of the apps only once it has one. So the
# sign-in and the links come last, by _media_finish. Needs _txn_prepare, which takes the lock.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1)
_install_first() {
	local use_proxy="$1" auto_apps="$2" host="" proxy_port="" early_port="" listen_all=0
	INSTALL_PROXY_EARLY=0
	ACTION_ROUTE_MAKING=0
	ACTION_OMBI_ACCEPTED=0 ACTION_OMBI_INSTALL_ACCEPTED=0
	ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=""

	# Ask and check before anything is touched
	_env_conf_editable || _fail "$SEERR_DIR/env.conf cannot be edited. Nothing was changed."
	if [[ $use_proxy -eq 1 ]]; then
		# Before Ombi is asked about: a yes would be of no use
		_action_refuse_unusable_route
		_action_refuse_unusable_known_port
		_action_confirm_ombi
	else
		_gap
		_step "Installing Seerr standalone (direct URL:port, no Ombi/proxy steps)..."
	fi

	# Prepare: a failure here has changed nothing
	_release_fetch
	_deps
	if [[ $use_proxy -eq 1 ]]; then
		# Without the option "Subnet Everywhere" it is not used behind the proxy, only recorded in
		# the ledger. With the option it is looked up by _action_proxy_host, which says what it finds.
		[[ ${USE_SUBNET_ALL:-0} == "1" ]] || _quietly _resolve_subnet_ip
		_action_proxy_host
		host="$ACTION_PROXY_HOST"
	else
		_action_standalone_host
		host="$ACTION_STANDALONE_HOST"
		[[ -n $host ]] || listen_all=1
	fi

	# Only now, with everything downloaded, is Ombi turned off: when it is still as it was accepted.
	# That is read before anything is removed, so that an install that ends here has changed nothing.
	[[ $use_proxy -ne 1 ]] || _action_ombi_as_accepted
	# The build removes ~/seerr.previous: one that holds data is kept under another name
	_install_clear_previous || _fail "Could not clear the way for a new build. Nothing was changed."
	if [[ $use_proxy -eq 1 ]]; then
		# Clearing that folder can take a while, in which Ombi can change once more. So it is read
		# again here, right before the first command that changes it. An install that ends here has
		# changed that folder and nothing else, and says so.
		_action_ombi_as_accepted "$INSTALL_PREVIOUS_CLEARED"
		_install_watch_ombi
		_ensure_ombi_route
		# The port known before Ombi was stopped is kept: its process no longer shows one
		_action_settle_proxy_port
		proxy_port="$ACTION_KNOWN_PORT"
	fi
	# Nothing is installed, but a unit left behind may still run
	systemctl --user stop seerr.service 2> /dev/null
	if [[ $use_proxy -eq 1 ]]; then
		# Ombi has made way, so the port its route leads to is free: the proxy takes it now, before
		# the build, for the port Seerr is given after it. A run that ends before the install is in
		# place takes this proxy away again (_install_exit_note).
		_action_pick_port "$proxy_port" || _fail "Could not find an available port in 10000-18000"
		early_port="$ACTION_PORT"
		INSTALL_PROXY_EARLY=1
		_proxy_before_build "$proxy_port" "$early_port" "$host"
	else
		systemctl --user stop seerr-proxy.service 2> /dev/null
	fi
	_seerr_build
	_action_carry_env_conf || _fail "Could not copy env.conf into the new build"
	_action_pick_port "$proxy_port" "$early_port" || _fail "Could not find an available port in 10000-18000"
	# The tick is recorded, and the links are left out until Seerr is set up
	_action_configure "$use_proxy" "$auto_apps" "$ACTION_PORT" "$host" "$proxy_port" "$listen_all" 0
	# The install is in place, and its proxy with it
	INSTALL_PROXY_EARLY=0
	_txn_remove_previous

	_step "Waiting for Seerr to answer on ${host:-127.0.0.1}:${ACTION_PORT} (a start can take a minute)..."
	if ! _wait_for_seerr; then
		_warn "Seerr did not start answering on ${host:-127.0.0.1}:${ACTION_PORT}. Last runtime log lines:"
		_log_lines 20 "$LOG_DIR/seerr-runtime.log"
		_install_ends_with_ombi_off "$use_proxy"
		_lock_release
		return 1
	fi
	if [[ $use_proxy -eq 1 ]]; then
		# The same check as after an update: an answer through the proxy. A proxy unit that runs is
		# not yet an address that leads to Seerr.
		_chk_reset
		_chk_proxy_answers
		if [[ "$(_chk_state proxy_answers)" != "pass" ]]; then
			_warn "Seerr does not answer at ${OMBI_BASE_PATH} through the proxy, so that address is not ready. Last proxy log lines:"
			_log_lines 10 "$LOG_DIR/seerr-proxy.log"
			_install_ends_with_ombi_off "$use_proxy"
			_lock_release
			return 1
		fi
		# Only now: until Seerr answers through the proxy, whatever ends the run says that Ombi is off
		_install_unwatch_ombi
	fi
	_ok "Seerr is running"
	# The install is in place. What follows takes the lock itself. This Seerr is new: nobody but this
	# run can have set it up rightly.
	_lock_release
	_media_finish "$auto_apps" 1
	_print_ready "$use_proxy"
	_check_linger
}

# Install Seerr. An install that is already there keeps its settings and database: it is updated.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1)
_action_install() {
	local use_proxy="${1:-0}" auto_apps="${2:-0}"
	_detect
	if [[ $DET_INSTALLED -eq 0 ]]; then
		# The lock, what a killed run left behind, and data kept where this script does not manage it
		_txn_prepare install "$use_proxy"
	fi
	# Also when the recovery of a killed run has just brought an install back
	if [[ $DET_INSTALLED -eq 1 ]]; then
		_media_existing_detect
		if _media_replaces_existing; then
			_info "An existing Seerr install was found. Its setup will be set aside, as chosen under \"Media Server\"."
		else
			_info "An existing Seerr install was found. Its settings and database are kept."
		fi
		_action_update "$use_proxy" "$auto_apps" 1
		return
	fi
	_install_first "$use_proxy" "$auto_apps"
}

# Build the latest release in place of the installed one, as a change that is undone when the new
# version does not start. Data in the app folder is carried to ~/.config/seerr first, as the build
# replaces that folder: or set aside, where the user chose not to use that setup, and Seerr then
# starts empty. The port is kept unless it is taken. The app links are written inside the change
# only for a Seerr that was set up before it and stays in use, which is updated as it always was.
# Any other Seerr is started without them: whoever signs in to it first becomes its administrator,
# so the sign-in and the links come last, by _media_finish, once the change is kept. Links that a
# Seerr which says it is not set up holds already are taken out inside the change, for the same
# reason, and that is said once the change is kept: unless its settings say "set up" by the time
# they are written, as after a setup that was completed while the release was downloaded. Where the
# update is not made after all, as the release is the one installed, they are taken out all the
# same, as a change of their own. An update that is undone has put them back, which is said with
# the undoing. Seerr is down
# while it is built, so one that was not set up before and says "set up" afterwards, without this
# run's sign-in, was set up by somebody else as it started: it gets no links. A Seerr whose setup
# could not be read before the change gets none either when it says "set up" afterwards, as nothing
# says who set it up: but that is what the user is told, not that somebody else did.
# $1 = proxy mode to end in (0|1)  $2 = link the apps (0|1)  $3 = 1 to build without asking when the
# latest release is the one installed
_action_update() {
	local use_proxy="${1:-0}" auto_apps="${2:-0}" force="${3:-0}" host="" proxy_port="" listen_all=0
	local replaces=0 links=0 kept_set_up=0 before=1 unlink=0 unlinked="" early_port=""
	local leaves_proxy=0 route_port=""

	_txn_prepare update "$use_proxy"
	TXN_OMBI_TURNING_OFF=0
	ACTION_ROUTE_MAKING=0
	ACTION_OMBI_ACCEPTED=0 ACTION_OMBI_INSTALL_ACCEPTED=0
	ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=""
	if [[ $DET_INSTALLED -eq 0 ]]; then
		_info "No Seerr install was found, so this is a first install."
		_install_first "$use_proxy" "$auto_apps"
		return
	fi

	# Ask and check, before anything is touched. A route for Ombi that the proxy could not be reached
	# through comes first, and with it a port for the proxy that is known now and could not be
	# listened on: no answer to what is asked below would be of any use. A port that is known now is
	# kept for the proxy, as stopping Ombi can leave nothing that shows it.
	if [[ $use_proxy -eq 1 ]]; then
		_action_refuse_unusable_route
		_action_refuse_unusable_known_port
	elif [[ $DET_MODE -eq 1 ]]; then
		# From behind the proxy to standalone: the proxy goes, and the route for Ombi stays. Where it
		# led is read now, while the proxy's unit and the ledger still name the port.
		leaves_proxy=1
		route_port="$(_detect_ombi_port)"
	fi
	# Data waiting in the app folder and a change of mode are reasons to go on whatever the version.
	if [[ $force -ne 1 && $DET_MODE == "$use_proxy" && $DET_LEGACY_HAS_DATA -ne 1 ]]; then
		# No answer means no question: the download step says so when the release cannot be found
		_resolve_latest_tag
		if [[ -n $DET_VERSION && -n $LATEST_RELEASE_TAG ]]; then
			_info "Installed: ${DET_VERSION}  |  Latest release: ${LATEST_RELEASE_TAG}"
			if [[ $DET_VERSION == "$LATEST_RELEASE_TAG" ]] \
				&& ! _confirm "Already on latest release (${LATEST_RELEASE_TAG}). Reinstall anyway?"; then
				_info "Skipping reinstall."
				# The option on the menu is applied by a rebuild and, behind the proxy, by Configure
				# Subpath Proxy. The menu comes back with what is in use, so that it was not applied is
				# said here.
				if [[ ${USE_SUBNET_ALL:-0} != "$(_subnet_option_in_use "$use_proxy")" ]]; then
					if [[ $use_proxy -eq 1 ]]; then
						_tip "Subnet Everywhere was not changed, as nothing was reinstalled. Configure Subpath Proxy applies it without a rebuild."
					else
						_tip "Subnet Everywhere was not changed, as nothing was reinstalled. Run \"Reinstall / Update\" again and answer yes to apply it."
					fi
				fi
				# Nothing is built, so no change of this action takes the links out of a Seerr that
				# is not set up. They are taken out here, as a change of their own, where Seerr or
				# its settings say so. Seerr is asked only where its settings hold a link. One that
				# was not running is left stopped: nothing here tells anybody to sign in to it.
				# No existing setup that is to be set aside is met here, which that change would set
				# aside without a build: data in the app folder is built over unasked (the
				# condition above), so the question was not put.
				if [[ -n "$(_auto_config_links_held)" ]]; then
					_media_existing_detect
					_media_seerr_state 2
					[[ $MEDIA_SEERR_SET_UP != "0" ]] || _auto_config_unlink_alone 1
				fi
				_lock_release
				return 0
			fi
		fi
	fi
	# What the Seerr in use says of its setup, and whether its data is to be set aside. Only a Seerr
	# that says it is set up, and stays in use, is one that is set up when the change is done: the
	# links are written inside the change for no other.
	_media_existing_detect
	_media_seerr_state 2
	! _media_replaces_existing || replaces=1
	[[ $MEDIA_SEERR_SET_UP != "1" || $replaces -eq 1 ]] || kept_set_up=1
	[[ $auto_apps -ne 1 || $kept_set_up -ne 1 ]] || links=1
	# A Seerr that says it is not set up, and stays in use, may hold links from an install of an
	# earlier version of this script: they are taken out inside the change, before it starts again.
	# Nothing is taken out of one whose setup could not be read.
	[[ $MEDIA_SEERR_SET_UP != "0" || $replaces -eq 1 ]] || unlink=1
	# What _media_finish is told of the Seerr that the change starts: it was set up before and stays
	# in use (0), it was not set up or starts empty (1), or it stays in use and nothing said whether it
	# was set up (2)
	if [[ $kept_set_up -eq 1 ]]; then
		before=0
	elif [[ $MEDIA_SEERR_SET_UP == "unknown" && $replaces -ne 1 ]]; then
		before=2
	fi
	# Serving Seerr at the Ombi route turns Ombi off, and installs it first where the route is
	# missing. That is asked when the install moves behind the proxy, and whenever the route is
	# missing or Ombi is not known to be off, whatever mode is recorded: an install.conf that an
	# earlier install left can say "behind the proxy" of an install that is not.
	if [[ $use_proxy -eq 1 ]] && _action_update_asks_about_ombi; then
		_action_confirm_ombi
	fi
	if [[ $replaces -eq 1 ]]; then
		# The settings that are set aside are not read again, so a broken file among them stops nothing
		SETTINGS_USE_OLD=0
	else
		_settings_precheck
	fi
	_env_conf_editable || _fail "$SEERR_DIR/env.conf cannot be edited. Nothing was changed."

	# Prepare: a failure here leaves Seerr running
	_release_fetch
	_deps
	if [[ $use_proxy -eq 1 ]]; then
		# Without the option "Subnet Everywhere" it is not used behind the proxy, only recorded in
		# the ledger. With the option it is looked up by _action_proxy_host, which says what it finds.
		[[ ${USE_SUBNET_ALL:-0} == "1" ]] || _quietly _resolve_subnet_ip
		_action_proxy_host
	else
		_action_standalone_host
	fi

	# Stop and back up. From here a failure or an interrupt undoes everything. Undoing a build has to
	# know whether there was an app folder to put back: afterwards there is one either way.
	TXN_APP_BEFORE=0
	[[ ! -e $SEERR_DIR && ! -L $SEERR_DIR ]] || TXN_APP_BEFORE=1
	# A change is undone when a Seerr that was set up before it no longer is. Where the setup is set
	# aside for an empty Seerr that is what was asked for, so it does not count as set up before.
	[[ $replaces -ne 1 ]] || TXN_BASELINE="$(_checks_snapshot_with "$TXN_BASELINE" initialized pass na)"
	_txn_begin full 1
	if [[ $use_proxy -eq 1 ]]; then
		# The question was answered, or left out, before the download and the backup: Ombi is
		# touched only when it is still as it was then. Before the record below, which says that
		# Ombi is being turned off.
		_action_ombi_as_accepted
		# Recorded before Ombi is touched: a run that is killed cannot say afterwards that it turned
		# Ombi off, and the next run then says how to turn it on again
		TXN_OMBI_TURNING_OFF=1
		_marker_write changing || _fail "Could not record the change in $MARKER_FILE"
		_ensure_ombi_route
		# The port known before Ombi was stopped is kept: its process no longer shows one
		_action_settle_proxy_port
		proxy_port="$ACTION_KNOWN_PORT"
	fi

	# Before the build, which moves ~/seerr, and the data in it, aside
	if ! _adopt_legacy "$use_proxy" "$SEERR_NODE_BIN"; then
		[[ $replaces -ne 1 ]] || _fail "The setup in $LEGACY_CONFIG_DIR could not be set aside for a new one in $CONFIG_DIR"
		_fail "The data in $LEGACY_CONFIG_DIR could not be carried over to $CONFIG_DIR"
	fi
	if [[ $use_proxy -eq 1 ]]; then
		# Also for an install that listened on every interface: the proxy connects to this address
		host="$ACTION_PROXY_HOST"
	else
		# As the option has it, whatever it listened on before: the menu opens with the option as the
		# install in use has it (_subnet_option_in_use), so an update nobody changed it for keeps it
		host="$ACTION_STANDALONE_HOST"
		[[ -n $host ]] || listen_all=1
	fi

	if [[ $use_proxy -eq 1 ]]; then
		# The proxy runs through the build, on the port Seerr keeps or, where that one is taken now,
		# moves to. One that runs from the same files is left as it is; one that does not run, as
		# where Ombi has only just made way, takes its port before the build and not after it.
		_action_pick_port "$proxy_port" || _fail "Could not find an available port in 10000-18000"
		early_port="$ACTION_PORT"
		_proxy_before_build "$proxy_port" "$early_port" "$host"
	fi
	_seerr_build
	_action_carry_env_conf || _fail "Could not copy env.conf into the new build"
	_action_pick_port "$proxy_port" "$early_port" || _fail "Could not find an available port in 10000-18000"
	# The tick is recorded either way
	SETTINGS_UNLINK_APPS="$unlink"
	_action_configure "$use_proxy" "$auto_apps" "$ACTION_PORT" "$host" "$proxy_port" "$listen_all" "$links"
	SETTINGS_UNLINK_APPS=0
	unlinked="$SETTINGS_UNLINKED"

	# Keeps the change, or undoes it and ends the run
	_txn_commit
	_ok "Seerr is running"
	# Said once the change is kept: one that is undone has put the links back
	[[ -z $unlinked ]] || _settings_unlinked_note "$unlinked" "$BACKUP_DIR"
	# The same holds for the proxy that this change took away
	[[ $leaves_proxy -ne 1 ]] || _route_left_note "$route_port" "box remove ombi"
	# A proxy that did not answer before the update either is no reason to undo it, and no reason to
	# call an address ready that leads nowhere. The update is kept, and Seerr runs at its own port: one
	# that is not set up is signed in to, or the user is told to sign in now. The links are left for
	# a run that ends well.
	if [[ $use_proxy -eq 1 && "$(_chk_state proxy_answers)" != "pass" ]]; then
		_media_finish 0 "$before"
		_warn "Seerr does not answer at ${OMBI_BASE_PATH} through the proxy. What is wrong, and its fix, is listed above."
		return 1
	fi
	# The change is kept and the lock let go of. Links that were written inside the change are not
	# written again. Only a Seerr that was set up before the change and stays in use may say "set up"
	# when it is first asked: for any other, nobody but this run can have completed the setup rightly.
	[[ $links -ne 1 ]] || auto_apps=0
	_media_finish "$auto_apps" "$before"
	_print_ready "$use_proxy"
}

# --- Configure Subpath Proxy and Auto-Configure Apps -------------------------
# Both change an install without building it, each as one change between _txn_begin and _txn_commit:
# what they rewrite is backed up first, data kept in the app folder is carried to ~/.config/seerr, and
# a change that leaves Seerr worse is undone.

# Set by _action_ask_proxy_port
ACTION_PROXY_PORT=""

# True when the text is a port an ordinary user may listen on
_action_port_valid() {
	[[ $1 =~ ^[1-9][0-9]{3,4}$ ]] && ((10#$1 >= 1024 && 10#$1 <= 65535))
}

# End the action when the host's route for Ombi names a port that the proxy could not listen on. No
# other port would be reached, and only the host can make the route anew: so that is said first,
# before anything is asked or changed.
_action_refuse_unusable_route() {
	local route
	route="$(_ombi_route_port)"
	[[ -z $route ]] || _action_port_valid "$route" \
		|| _fail "$(_ombi_route_unusable "$route") Nothing was changed."
}

# The port for the proxy that was known before Ombi was touched, where its route names none, and
# where that port was read: route, ledger (install.conf), unit (the proxy's unit) or process (the
# running Ombi process). Stopping Ombi takes away the process, and with it the one thing that showed
# the port when nothing else names it: so the port is read once, before, and kept. Every action
# that uses it empties both at its start, so that none sees what another one read.
ACTION_KNOWN_PORT=""
ACTION_KNOWN_PORT_SOURCE=""
# The port _ensure_ombi_route read right before it stopped Ombi, "" when it has not come that far.
# For a route that was made only just now and names no port, nothing was kept before, and this is
# the one read that still saw Ombi's process. Emptied together with the two above.
ACTION_OMBI_PORT_READ=""

# Set ACTION_KNOWN_PORT to the port _detect_ombi_port prints, and ACTION_KNOWN_PORT_SOURCE to where
# that port was read. The places are tried in the order _detect_ombi_port reads them, and each is
# read the way it reads it: the first that names anything is the one the port is from.
_action_read_known_port() {
	local seen=""
	ACTION_KNOWN_PORT="$(_detect_ombi_port)"
	ACTION_KNOWN_PORT_SOURCE=""
	[[ -n $ACTION_KNOWN_PORT ]] || return 0
	if [[ -n "$(_ombi_route_port)" ]]; then
		ACTION_KNOWN_PORT_SOURCE=route
		return 0
	fi
	[[ ! -f $LEDGER_FILE ]] \
		|| seen="$(grep -E '^PROXY_PORT=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
	if [[ -n $seen ]]; then
		ACTION_KNOWN_PORT_SOURCE=ledger
		return 0
	fi
	[[ ! -f "$SYSTEMD_DIR/seerr-proxy.service" ]] \
		|| seen="$(grep -E '^Environment=PROXY_PORT=' "$SYSTEMD_DIR/seerr-proxy.service" | head -n1 | cut -d'=' -f3 | tr -d '[:space:]')"
	if [[ -n $seen ]]; then
		ACTION_KNOWN_PORT_SOURCE=unit
		return 0
	fi
	ACTION_KNOWN_PORT_SOURCE=process
}

# End the action when the port the proxy is to listen on is none, or one that it could not listen
# on, and say where that port was read. Called from two places. From
# _action_refuse_unusable_known_port, before anything is asked or changed, for a port that is known
# by then: there it is said that nothing was changed. And from _action_settle_proxy_port, once Ombi
# has made way, when the host's route can be one that was made only just now: a change is then in
# progress and is undone, so nothing is said of nothing having changed.
# What is to be done about the port goes with where it was read. A port the route names can only be
# changed by the host, which has to make the route again. A port that was recorded, or that Ombi's
# process showed, is replaced by "Configure Subpath Proxy": for a route that names no port it asks
# for the port at a terminal, and records what it is given.
# $1 = the port  $2 = where it was read, as ACTION_KNOWN_PORT_SOURCE says it  $3 = 1 when nothing
# has been changed yet
_action_proxy_port_usable() {
	local port="$1" from="" wrong="" unchanged="" records="writes the record anew" way_on=""
	! _action_port_valid "$port" || return 0
	[[ ${3:-0} -ne 1 ]] || unchanged=" Nothing was changed."
	[[ -n $port ]] || _fail "Could not read Ombi's port from $INSTALL_DIR/.ombi.lock${unchanged}"
	case "${2:-}" in
		route) _fail "$(_ombi_route_unusable "$port")${unchanged}" ;;
		ledger) from="The port recorded for the proxy in $LEDGER_FILE" ;;
		unit) from="The port recorded for the proxy in $SYSTEMD_DIR/seerr-proxy.service" ;;
		process) from="The port that the running Ombi process shows" records="records it" ;;
		*) from="The port that was found for the proxy" records="records it" ;;
	esac
	wrong="$port, which is not a port an ordinary user can listen on (1024-65535)"
	[[ $port =~ ^[0-9]+$ ]] || wrong="\"$port\", which is not a number"
	way_on="$(_action_way_to_give_port)"
	_fail "$from is $wrong, and the host's route for Ombi ($INSTALL_DIR/.ombi.lock) names none. ${way_on^}: it asks for the port and $records.${unchanged}"
}

# Print how a port is given to the proxy where the host's route names none: by "Configure Subpath
# Proxy", and what has to come before it where that action cannot be run yet. As the middle of a
# sentence, in lower case.
_action_way_to_give_port() {
	local way='run "Configure Subpath Proxy" at a terminal'
	# "Configure Subpath Proxy" is not on the menu while the existing setup is to be set aside: a
	# build without the proxy sets it aside first
	! _media_replaces_existing_now \
		|| way='run this again with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal'
	# "Configure Subpath Proxy" changes an install that is built, and there is none yet
	[[ -d "$SEERR_DIR/dist" ]] \
		|| way='install Seerr with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal'
	printf '%s\n' "$way"
}

# Where the host's route for Ombi is there and names no port, read the port the proxy would be
# given in its place, and keep it: the port recorded in install.conf or in the proxy's unit, else
# the one Ombi's process shows. End the action when that port is one the proxy could not listen on.
# Turning Ombi off would not make it any better, so this is checked like a route that names such a
# port, before anything is asked or changed. The same when no port is known at all: with nothing
# recorded and no Ombi process to show one, stopping Ombi leaves none to be read either. What is
# said names where the port is found and the way on, which is to give the port to "Configure
# Subpath Proxy": turning Ombi on is enough only where its process then shows the port, and the
# process of an Ombi does not always show one. With no route yet, or a route that names its port,
# nothing is kept and
# there is nothing to check here: that is left to _action_settle_proxy_port, once Ombi has made way.
_action_refuse_unusable_known_port() {
	local way_on=""
	ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=""
	[[ -f "$INSTALL_DIR/.ombi.lock" && -z "$(_ombi_route_port)" ]] || return 0
	_action_read_known_port
	if [[ -z $ACTION_KNOWN_PORT ]]; then
		way_on="$(_action_way_to_give_port)"
		_fail "The host's route for Ombi ($INSTALL_DIR/.ombi.lock) names no port, and no port is known for the proxy: none is recorded in $LEDGER_FILE or in $SYSTEMD_DIR/seerr-proxy.service, and no running Ombi process shows one. The port is the one the host sends $OMBI_BASE_PATH to. The host writes it into $INSTALL_DIR/.ombi.lock as a line OMBIPORT=<port>, which is missing there: your host's panel may show Ombi's port, and your host's support knows it. Then $way_on: it asks for the port and records it. Turning Ombi on and running this again ('box enable ombi', then 'box start ombi') is enough only where Ombi's process then shows the port on its command line: where it shows none, only \"Configure Subpath Proxy\" helps. Nothing was changed."
	fi
	_action_proxy_port_usable "$ACTION_KNOWN_PORT" "$ACTION_KNOWN_PORT_SOURCE" 1
}

# Called once Ombi has made way. Set ACTION_KNOWN_PORT to the port the proxy is to listen on, and
# end the action when there is none or it is one the proxy could not listen on. A route that names
# a port now wins: that is the host's own statement, and all there is to go by for a route that was
# made only just now. Else the port that was known before Ombi was touched is used. Else, as
# nothing was kept of a route that was not there or named its port then, the port that
# _ensure_ombi_route read right before it stopped Ombi: for a route that was made only just now and
# names no port, Ombi's process was all that showed it. Else what can still be read.
# What can still be read is read in either case, as it says where a port is recorded: a port that
# is still recorded is named as recorded, and any other was shown by Ombi's process alone.
_action_settle_proxy_port() {
	local route
	route="$(_ombi_route_port)"
	if [[ -n $route ]]; then
		ACTION_KNOWN_PORT="$route" ACTION_KNOWN_PORT_SOURCE=route
	elif [[ -z $ACTION_KNOWN_PORT ]]; then
		_action_read_known_port
		if [[ -n $ACTION_OMBI_PORT_READ && $ACTION_KNOWN_PORT != "$ACTION_OMBI_PORT_READ" ]]; then
			ACTION_KNOWN_PORT="$ACTION_OMBI_PORT_READ" ACTION_KNOWN_PORT_SOURCE=process
		fi
	fi
	_action_proxy_port_usable "$ACTION_KNOWN_PORT" "$ACTION_KNOWN_PORT_SOURCE"
}

# Give the proxy time to listen: it has only just been started, and the checks ask it once. Waits
# until something answers on its port, whatever the answer, and ends 15 seconds after it began at
# the latest: the time that has passed is counted, not the tries, as a port that accepts the
# connection and says nothing costs a try all the time curl is given. So each try is given no more
# than what is left, and no pause runs past the end. The tries are counted all the same, and 30 are
# the most: a clock that is set back while this waits would otherwise leave the wait without an end.
# A proxy that is not running is not waited for. An answer from the port while another program is
# seen to hold it is not the proxy's, which then waits for the port and takes it once it is free: the
# wait goes on, as for a port that does not answer. Decides nothing: the checks that follow do.
# $1 = the proxy's port
_action_wait_for_proxy() {
	local port="$1" began="$SECONDS" tries left rc state
	[[ $port =~ ^[0-9]+$ ]] || return 0
	for ((tries = 0; tries < 30; tries++)); do
		# SECONDS counts whole seconds, so up to one more has passed than it shows: the wait ends
		# when it shows 14, which is 15 at the latest
		left=$((14 - (SECONDS - began)))
		((left > 0)) || break
		rc=0
		curl -s -o /dev/null --noproxy '*' --max-time "$((left < 3 ? left : 3))" \
			"http://127.0.0.1:${port}${OMBI_BASE_PATH}/api/v1/status" 2> /dev/null || rc=$?
		if [[ $rc -eq 0 ]]; then
			_proxy_listens "$port"
			[[ $? -eq 1 ]] || return 0
		fi
		state="$(systemctl --user is-active seerr-proxy 2> /dev/null || true)"
		[[ $state != "failed" && $state != "inactive" ]] || return 0
		((SECONDS - began < 14)) || break
		sleep 1
	done
	return 0
}

# Print the port the running Ombi listens on, as its command line shows it. Nothing when it is not
# running or shows none.
_action_ombi_process_port() {
	pgrep -u "$(whoami)" -fa 'Apps/Ombi/Ombi' 2> /dev/null | grep -oE 'http://[^: ]+:[0-9]+' | head -n1 \
		| awk -F':' '{print $NF}'
}

# Set ACTION_PROXY_PORT to the port the proxy listens on. The host's web server sends the route to
# the port named in .ombi.lock, so that is the only port the proxy can use: it is used and named, and
# nothing is asked. Only a route that names no port leaves it to be asked for, at a terminal, where
# Enter keeps what is known otherwise; without a terminal nothing is asked. With no usable port the
# action ends. Called before anything is changed.
_action_ask_proxy_port() {
	local route detected
	ACTION_PROXY_PORT=""
	_gap
	_step_head step "Subpath Reverse Proxy Setup"
	_info "Subpath: ${OMBI_BASE_PATH}"
	route="$(_ombi_route_port)"
	if [[ -n $route ]]; then
		# Another port would not be reached, so none is asked for in its place
		_action_refuse_unusable_route
		ACTION_PROXY_PORT="$route"
		_info "Proxy port: $route, the one the host's route for Ombi names"
		return 0
	fi

	detected="$(_detect_ombi_port)"
	_action_port_valid "$detected" || detected=""
	if _can_ask; then
		_info "The host's route for Ombi ($INSTALL_DIR/.ombi.lock) names no port."
		if [[ -n $detected ]]; then
			printf '     Ombi proxy port [%s]: ' "$detected"
		else
			printf '     Ombi proxy port (e.g. 5054): '
		fi
		_read_answer || _fail "No proxy port was given. Nothing was changed."
		ACTION_PROXY_PORT="${ANSWER:-$detected}"
	elif [[ -n $detected ]]; then
		ACTION_PROXY_PORT="$detected"
		_info "Proxy port: $detected"
	else
		_fail "Ombi's port could not be read from $INSTALL_DIR/.ombi.lock. Run this at a terminal to enter it. Nothing was changed."
	fi
	_action_port_valid "$ACTION_PROXY_PORT" \
		|| _fail "Valid unprivileged numeric proxy port (1024-65535) is required. Nothing was changed."
}

# 1 from the moment this run has the host make the route for Ombi
ACTION_ROUTE_MAKING=0

# Turn Ombi off, as the proxy takes its port, making the host's route for it first when there is
# none. Then make sure that it is off: box can report success for a service that stays on. A failure
# ends the action, which undoes the change. What is said about stopping Ombi names the port Ombi
# holds: the route's, else the one its process shows. When neither is known, no port is named: the
# proxy's own port, typed in for a route that names none, is not one that Ombi held.
_action_ombi_off() {
	local held
	if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
		ACTION_ROUTE_MAKING=1
		_ensure_ombi_route
	else
		held="$(_ombi_route_port)"
		[[ -n $held ]] || held="$(_action_ombi_process_port)"
		_stop_and_disable_ombi "$held"
	fi
	_ombi_state
	if [[ $OMBI_ENABLED == "1" || $OMBI_ACTIVE == "1" ]]; then
		_fail "Ombi is still enabled or running after it was turned off. Disable it in your Swizzin panel, then run this again."
	fi
}

# Undoing a change does not undo what the host did for it: the route for Ombi that this run had it
# make stays, and so does the Ombi that was installed for it. Said after a rollback, of "Configure
# Subpath Proxy" and of an update alike, and as a first install ends that is not in place
# (_install_exit_note): that Ombi was installed, in what state it is left, and how it is removed.
_action_route_note() {
	local state="installed (whether it is enabled could not be read)"
	[[ ${ACTION_ROUTE_MAKING:-0} -eq 1 && -f "$INSTALL_DIR/.ombi.lock" ]] || return 0
	_ombi_state
	if [[ $OMBI_ENABLED == "1" || $OMBI_ACTIVE == "1" ]]; then
		state="installed, and enabled or running"
	elif [[ $OMBI_ENABLED == "0" ]]; then
		state="installed and disabled"
	fi
	_info "This action had the host install Ombi, which made the route ${OMBI_BASE_PATH} ($INSTALL_DIR/.ombi.lock). Both were left in place: Ombi is $state."
	_info "To remove Ombi, use your host's panel, or run: box remove ombi"
}

# Serve Seerr at the Ombi route: env.conf, settings.json, the proxy and its unit, as one change that
# is undone when it leaves Seerr worse. Seerr's own unit is brought to the form this script writes
# today as well. An install made by the original script is taken over without a build: its data is
# carried to ~/.config/seerr first. Ombi is turned off only after a yes at a terminal, and only once
# nothing that is asked or checked can still end the action. Seerr is restarted only when what it
# reads at its start, or its unit, has changed. Status 1 when Seerr does not answer through the
# proxy afterwards.
_action_proxy() {
	local node_bin="" proxy_port="" target_port="" has_route=1 ombi_off=0 env_before="" restart=0
	local host="127.0.0.1" why_stopped="Stopping Seerr, which is started again with its service unit brought up to date..."

	_txn_prepare proxy 1
	TXN_OMBI_TURNING_OFF=0
	ACTION_ROUTE_MAKING=0
	ACTION_OMBI_ACCEPTED=0 ACTION_OMBI_INSTALL_ACCEPTED=0
	[[ -d "$SEERR_DIR/dist" ]] || _fail "Seerr is not built ($SEERR_DIR/dist is missing). Install Seerr first."
	node_bin="$(_installed_node_bin)"
	[[ -n $node_bin ]] \
		|| _fail 'Node.js was not found. Run "Reinstall / Update", which installs it. Nothing was changed.'

	# Ask and check, before anything is touched. This action takes the Seerr in use behind the proxy,
	# so it ends where that Seerr's setup is to be set aside.
	_media_refuse_replacing
	_env_conf_editable || _fail "$SEERR_DIR/env.conf cannot be edited. Nothing was changed."
	[[ -f "$INSTALL_DIR/.ombi.lock" ]] || has_route=0
	# Before Ombi is asked about: a yes would be of no use
	_action_refuse_unusable_route
	# Whatever mode is recorded: Ombi can have been turned on again since
	if [[ $has_route -eq 0 ]] || _ombi_is_back; then
		ombi_off=1
		_action_confirm_ombi
	fi
	# Without a route there is no port yet: making the route names it
	if [[ $has_route -eq 1 ]]; then
		_action_ask_proxy_port
		proxy_port="$ACTION_PROXY_PORT"
	fi
	_settings_precheck
	# The address Seerr listens on, where the proxy connects to it: never every interface
	_action_proxy_host
	! _is_one_ipv4 "$ACTION_PROXY_HOST" || host="$ACTION_PROXY_HOST"
	[[ ! -f "$SEERR_DIR/env.conf" ]] || env_before="$(cksum < "$SEERR_DIR/env.conf")"

	# Back up. From here a failure or an interrupt undoes everything. Data in the app folder makes
	# the backup a full one, for which Seerr is stopped.
	_txn_begin settings 0
	if [[ $ombi_off -eq 1 ]]; then
		# The yes was given before the port was asked for and the backup made: Ombi is installed
		# only when the yes said so. Before the record below, which says that Ombi is being turned off.
		_action_ombi_as_accepted
		# Recorded before Ombi is touched: a run that is killed cannot say afterwards that it turned
		# Ombi off, and the next run then says how to turn it on again
		TXN_OMBI_TURNING_OFF=1
		_marker_write changing || _fail "Could not record the change in $MARKER_FILE"
		_action_ombi_off
		if [[ $has_route -eq 0 ]]; then
			# The port of the route that was just made, checked like one that was there before. One
			# that names no port is asked for it by the next run, which finds the route in place.
			proxy_port="$(_ombi_route_port)"
			[[ -n $proxy_port ]] \
				|| _fail "The route for Ombi that the host has just made ($INSTALL_DIR/.ombi.lock) names no port. Run \"Configure Subpath Proxy\" again at a terminal: it then asks for the port."
			_action_port_valid "$proxy_port" || _fail "$(_ombi_route_unusable "$proxy_port")"
			_info "Proxy port: $proxy_port, the one the host's route for Ombi names"
		fi
	fi

	_adopt_legacy 1 "$node_bin" \
		|| _fail "The data in $LEGACY_CONFIG_DIR could not be carried over to $CONFIG_DIR"
	# Seerr keeps its port, unless it has none or has the one the proxy listens on
	target_port="$(_env_conf_get PORT)"
	if [[ ! $target_port =~ ^[0-9]+$ || $target_port == "$proxy_port" ]]; then
		target_port="$(_port 10000 18000 "$proxy_port")" || _fail "Could not find an available port in 10000-18000"
	fi
	# The proxy connects to this address, also for an install that listened on every interface
	_env_conf_set "$target_port" "$host" || _fail "Could not update $SEERR_DIR/env.conf"
	if [[ ! -f "$SEERR_DIR/env.conf" || "$(cksum < "$SEERR_DIR/env.conf")" != "$env_before" ]]; then
		restart=1
		why_stopped="Stopping Seerr, which moves to ${host}:${target_port}..."
	fi
	# Seerr's own unit in today's form, as an update leaves it. systemd reads it with the proxy's
	# unit (_proxy_write), before Seerr is started below.
	_seerr_unit_refresh "$node_bin"
	case $? in
		0) ;;
		1)
			restart=1
			# Whatever was in the unit: this script cannot tell a line of an earlier version of
			# itself from one that the user added. The backup of this change has the unit as it was.
			[[ ! -f "$BACKUP_DIR/units/seerr.service" ]] \
				|| _info "seerr.service was written anew in the form this script gives it. Lines that were added to it by hand, if there were any, are no longer in it. The unit as it was is kept in $BACKUP_DIR/units/seerr.service"
			;;
		*) _fail "Could not write $SYSTEMD_DIR/seerr.service" ;;
	esac

	# Seerr reads env.conf only when it starts, and is given its unit then, so a new one of either
	# takes a restart. It is stopped here and started below, once: _settings_apply would stop and
	# start a running Seerr for its own write, only for it to be restarted again.
	if [[ $restart -eq 1 ]] && ! _seerr_is_stopped; then
		_step "$why_stopped"
		systemctl --user stop seerr 2> /dev/null
		_seerr_is_stopped || _fail "Seerr could not be stopped"
	fi
	# Before Seerr is started: it reads settings.json at its start and writes it itself
	_settings_apply 1 0 || _fail "settings.json could not be brought up to date"
	_step "Writing proxy.mjs and seerr-proxy.service..."
	_proxy_write "$proxy_port" "$target_port" "$node_bin" "$host" || _fail "The subpath proxy could not be set up"
	_save_ledger 1 "$target_port" "$host" "$proxy_port" "$OMBI_BASE_PATH" "" "" "${USE_SUBNET_ALL:-0}" \
		|| _fail "Could not write $LEDGER_FILE"
	# Read back as well: a write that reports success has to have left what was asked for
	_load_ledger
	[[ $LEDGER_USE_OMBI_PROXY == "1" && $LEDGER_SEERR_PORT == "$target_port" ]] \
		|| _fail "Could not record the proxy setup in $LEDGER_FILE"

	# Down when it was stopped above or for a full backup, or was not running before
	if ! systemctl --user is-active --quiet seerr; then
		_step "Starting Seerr..."
		# A unit that crashed over and over is refused a start until this. It fails for a unit that did not.
		systemctl --user reset-failed seerr.service 2> /dev/null
		systemctl --user restart seerr || _fail "seerr.service could not be started"
	fi
	systemctl --user enable seerr-proxy > /dev/null 2>&1 \
		|| _warn "Could not enable seerr-proxy.service to start automatically"
	systemctl --user reset-failed seerr-proxy.service 2> /dev/null
	systemctl --user restart seerr-proxy || _fail "seerr-proxy.service could not be started"
	# Seerr is waited for below, but is not always restarted: the proxy has to be given its own time
	_action_wait_for_proxy "$proxy_port"

	# Keeps the change, or undoes it and ends the run
	_txn_commit
	# The address in use is named alone. The proxy always listens on 127.0.0.1: beside another
	# address that is its fallback, said in a line of its own.
	_ok "Subpath proxy: ${host}:${proxy_port} -> ${host}:${target_port}"
	[[ $host == "127.0.0.1" ]] \
		|| _info "Fallback: 127.0.0.1:${proxy_port}, kept for a host whose route leads there"
	# A proxy that did not answer before either is no reason to undo the change, and no reason to call
	# an address ready that leads nowhere
	if [[ "$(_chk_state proxy_answers)" != "pass" ]]; then
		_warn "Seerr does not answer at ${OMBI_BASE_PATH} through the proxy. What is wrong, and its fix, is listed above."
		return 1
	fi
	_print_ready 1
}

# Work out on a copy whether _settings_apply would change settings.json, changing nothing. Fills
# AUTO_NOTES. Status 0 when it would not, 1 when it would and 2 when that could not be worked out.
# $1 = proxy mode (0|1)  $2 = link the apps (0|1)
_action_settings_same() {
	local file="$CONFIG_DIR/settings.json" work rc=1
	# Beside settings.json: the copy holds the same API keys, and is as private there. Under the name
	# of this script's working files, so that a run interrupted here removes it on its way out.
	work="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}settings.XXXXXX")" || return 2
	if ! _auto_config_compute "$1" "$2" "$file" "$work"; then
		rc=2
	elif _json_same "$file" "$work"; then
		rc=0
	fi
	rm -f "$work" || _warn "Could not remove $work, which can hold API keys"
	return "$rc"
}

# Link Radarr, Sonarr and Tautulli in settings.json by the rules of _settings_apply, as one change
# that is undone when it leaves Seerr worse. When nothing would change it says so, takes no backup
# and stops nothing. Data in the app folder that Seerr uses is carried to ~/.config/seerr first, as
# that is where the settings are written. The mode is the one the install is in, and is never
# changed: such data under a record that says "behind the proxy" is refused, before anything is done.
# The API keys of the apps are written only to a Seerr that is set up, whatever the menu showed:
# whoever signs in first to one that is not becomes its administrator, and would hold them. So Seerr
# is asked first. One that is not set up is signed in to when a sign-in is ready, and then gets the
# login defaults with the links. A sign-in that fails has said why, and ends this with nothing
# linked and the menu to come back to. Without a sign-in, and where nothing says whether Seerr is
# set up, the action ends. It ends as well where the setup in the app folder is to be set aside,
# which only a build does. Links that a Seerr which is not set up holds already, from an install of
# an earlier version of this script, are taken out before any of that, by _auto_config_unlink.
_action_auto_config() {
	local mode node_bin="" same=1
	local set_up="Seerr was set up, and nothing else was changed."

	# Once the sign-in of this run has set Seerr up, here or before this was called, as after an
	# install, an end without the links has still changed that: said in place of "nothing was
	# changed", until the change of the links begins
	FAIL_KEPT_CHANGE=""
	[[ $MEDIA_BOOTSTRAPPED -ne 1 ]] || FAIL_KEPT_CHANGE="$set_up"
	_detect
	_txn_prepare auto-config "$DET_MODE"
	# A recovery on the way can have changed the mode
	TXN_MODE="$DET_MODE"
	mode="$DET_MODE"
	[[ -d "$SEERR_DIR/dist" ]] || _fail "Seerr is not built ($SEERR_DIR/dist is missing). Install Seerr first."

	# Before anything is asked or changed. The apps are linked to the Seerr in use, so this ends
	# where that Seerr's setup is to be set aside.
	_media_refuse_replacing
	# Seerr is asked before the sign-in is, which asks it again
	_media_seerr_state 2
	case "$MEDIA_SEERR_SET_UP" in
		1) ;;
		0)
			# Whatever a sign-in did before, Seerr is not set up
			FAIL_KEPT_CHANGE=""
			# First of all, and whatever follows: it holds no key of an app while it is anybody's to
			# take. What was taken out is said in place of "nothing was changed" from here on.
			_auto_config_unlink "$mode"
			mode="$DET_MODE"
			_media_signin_ready \
				|| _fail "Seerr is not set up yet, so the apps were not linked. Complete its setup in your browser, or choose a media server under \"Media Server\" on the menu, then run this again. Nothing was changed."
			if ! _media_bootstrap; then
				FAIL_KEPT_CHANGE=""
				_lock_release
				return 0
			fi
			if [[ $MEDIA_BOOTSTRAPPED -ne 1 ]]; then
				_media_set_up_by_another 1
				FAIL_KEPT_CHANGE=""
				_lock_release
				return 0
			fi
			SETTINGS_LOGIN_DEFAULTS=1
			# Both, where links were taken out before the sign-in
			[[ -z $FAIL_KEPT_CHANGE ]] \
				|| set_up="${FAIL_KEPT_CHANGE%, and nothing else was changed.}, Seerr was set up, and nothing else was changed."
			FAIL_KEPT_CHANGE="$set_up"
			# Seerr has written its settings since it was looked at
			_detect
			;;
		*) _fail "Could not tell whether Seerr is set up, so the apps were not linked. Start Seerr (Status / Help says what is wrong with it), then run this again. Nothing was changed." ;;
	esac
	node_bin="$(_installed_node_bin)"
	# An app that answers on every address is linked at the subnet address: looked up before the
	# links are worked out, and without a word, as this action changes no address of Seerr's own
	_quietly _resolve_subnet_ip

	# Ask and check, before anything is touched
	_auto_config_refuse "$mode" "$node_bin"
	if [[ $DET_DATA_KIND != "legacy" && $SETTINGS_USE_OLD -ne 1 && -e "$CONFIG_DIR/settings.json" ]]; then
		_action_settings_same "$mode" 1
		same=$?
		if [[ $same -eq 2 ]]; then
			_fail "The new settings could not be worked out from $CONFIG_DIR/settings.json. Nothing was changed."
		elif [[ $same -eq 0 ]]; then
			SETTINGS_LOGIN_DEFAULTS=0
			FAIL_KEPT_CHANGE=""
			_settings_notes
			_info "nothing to change"
			_lock_release
			return 0
		fi
	fi
	_auto_config_change "$mode" "$node_bin" 1
}

# What Auto-Configure Apps asks and checks before it touches anything, and ends the run for. How
# Seerr is reached is never changed by it, and not guessed either. Data in the app folder is that of
# an install made by the original script, which listens on every interface at its own address. A
# record that an earlier install left can say "behind the proxy" of it: carried over that way it
# would listen on 127.0.0.1 alone, behind a proxy that may not be there. So the choice is left to
# the two actions that take it.  $1 = the mode of the install (0|1)  $2 = the installed Node, "" for
# none
_auto_config_refuse() {
	local mode="$1" node_bin="$2"
	if [[ $DET_DATA_KIND == "legacy" && $mode -eq 1 ]]; then
		_fail "This install is recorded as behind the subpath proxy, but the Seerr in use keeps its data in $LEGACY_CONFIG_DIR, as an install made by the original script does. Linking the apps would carry that data over, and how Seerr is reached then is yours to choose: run \"Configure Subpath Proxy\" to serve this Seerr at ${OMBI_BASE_PATH}, or turn the option \"Use Ombi Subpath Proxy\" off (press o in the menu) and run \"Reinstall / Update\" to keep it at its own address. Either carries the data over to $CONFIG_DIR. Then run this again. Nothing was changed."
	fi
	_settings_precheck
	if [[ $DET_DATA_KIND == "legacy" ]]; then
		# Seerr reads its settings from the app folder. Without any there, nothing can be linked, and
		# a file written to ~/.config/seerr would not be read.
		[[ $DET_LEGACY_HAS_DATA -eq 1 ]] \
			|| _fail "Seerr keeps its data in $LEGACY_CONFIG_DIR and has no settings there yet. Run \"Reinstall / Update\" first, which moves it to $CONFIG_DIR. Nothing was changed."
		# The data is carried over, which needs these two
		[[ -n $node_bin ]] \
			|| _fail 'Node.js was not found. Run "Reinstall / Update", which installs it. Nothing was changed.'
		_env_conf_editable || _fail "$SEERR_DIR/env.conf cannot be edited. Nothing was changed."
	fi
}

# The apps whose links _auto_config_unlink took out, as "Radarr, Sonarr": "" for none
AUTO_CONFIG_UNLINKED=""

# Print the apps that the settings of the Seerr in use hold a link to, as "Radarr, Sonarr". Nothing
# where they hold none, where they cannot be read, and for a data folder this script does not
# manage. Needs _detect.
_auto_config_links_held() {
	case "$DET_DATA_KIND" in
		home | legacy) ;;
		*) return 0 ;;
	esac
	_settings_linked_apps "$DET_DATA_DIR/settings.json" 2> /dev/null || true
}

# Take the links to the apps out of the settings of a Seerr that is not set up, as a change of its
# own: backed up, written, checked and undone like the one that links them, and kept whatever the
# sign-in after it does. Then says which links, and why. Nothing at all where the settings hold no
# link, or cannot be read. Returns with the lock held and the install read and checked anew, as
# _txn_prepare leaves them, and with what was done in FAIL_KEPT_CHANGE. Needs _detect and the lock.
# $1 = the mode of the install (0|1)  $2 = 1 to leave a Seerr stopped that was not running
# (default 0)
_auto_config_unlink() {
	local mode="$1" leave_stopped="${2:-0}" node_bin="" apps=""
	AUTO_CONFIG_UNLINKED=""
	apps="$(_auto_config_links_held)"
	[[ -n $apps ]] || return 0
	node_bin="$(_installed_node_bin)"
	_auto_config_refuse "$mode" "$node_bin"

	_step "Taking the links to the apps out of a Seerr that is not set up..."
	# Nothing but that: no login defaults for a Seerr this run has not set up
	SETTINGS_LOGIN_DEFAULTS=0
	SETTINGS_UNLINK_APPS=1
	_auto_config_change "$mode" "$node_bin" 0 "$leave_stopped"
	SETTINGS_UNLINK_APPS=0
	AUTO_CONFIG_UNLINKED="$SETTINGS_UNLINKED"
	[[ -z $AUTO_CONFIG_UNLINKED ]] || _settings_unlinked_note "$AUTO_CONFIG_UNLINKED" "$BACKUP_DIR"
	# What an end without the links says in place of "nothing was changed"
	if [[ $ADOPT_RESULT == "carried" && -n $AUTO_CONFIG_UNLINKED ]]; then
		FAIL_KEPT_CHANGE="Seerr's data was carried over to $CONFIG_DIR, the links to $AUTO_CONFIG_UNLINKED were taken out of the settings, and nothing else was changed."
	elif [[ $ADOPT_RESULT == "carried" ]]; then
		FAIL_KEPT_CHANGE="Seerr's data was carried over to $CONFIG_DIR, and nothing else was changed."
	elif [[ -n $AUTO_CONFIG_UNLINKED ]]; then
		FAIL_KEPT_CHANGE="The links to $AUTO_CONFIG_UNLINKED were taken out of Seerr's settings, and nothing else was changed."
	fi
	# That change is kept and has let go of the lock. What follows starts as the action did.
	_detect
	_txn_prepare auto-config "$DET_MODE"
	TXN_MODE="$DET_MODE"
}

# The same where another action finds a Seerr that is not set up with links in its settings, and
# makes no change of its own that takes them out: an update that is not made after all, and what
# follows a change once Seerr says that it is not set up. Run as "Auto-Configure Apps Now" runs it,
# as a change of that action with a backup of its own. Nothing at all, and nothing read or checked
# anew, where the settings hold no link. What ends this ends the run, as it ends that action: a
# refusal, which says that nothing was changed, and a change that is undone. Returns with the lock
# held. Needs _detect and the lock, and no change in progress.  $1 = 1 to leave a Seerr stopped that
# was not running: for an update that is not made, after which nobody is told to sign in (default 0)
_auto_config_unlink_alone() {
	[[ -n "$(_auto_config_links_held)" ]] || return 0
	_txn_prepare auto-config "$DET_MODE"
	# A recovery on the way can have changed the mode
	TXN_MODE="$DET_MODE"
	_auto_config_unlink "$DET_MODE" "${1:-0}"
	# Nothing follows here that would say "nothing was changed" of this
	FAIL_KEPT_CHANGE=""
}

# The change that Auto-Configure Apps makes to settings.json, from the backup to the checks that keep
# it or undo it. Data in the app folder is carried over by it. Needs _txn_prepare and all that is
# asked and checked before a change.  $1 = the mode of the install (0|1)  $2 = the installed Node,
# "" for none  $3 = link the apps (0|1): 0 while their links are only taken out  $4 = 1 to leave a
# Seerr stopped that was not running before the change (default 0)
_auto_config_change() {
	local mode="$1" node_bin="$2" links="$3" leave_stopped="${4:-0}" proxy_port="" base_path="" listen_all=""

	# Back up. From here a failure or an interrupt undoes everything. Data in the app folder makes
	# the backup a full one, for which Seerr is stopped. A proxy that runs is left running.
	_txn_begin settings 0
	# The change has begun: whatever ends it from here undoes it, and says so
	FAIL_KEPT_CHANGE=""
	_adopt_legacy "$mode" "$node_bin" \
		|| _fail "The data in $LEGACY_CONFIG_DIR could not be carried over to $CONFIG_DIR"
	# A running Seerr is stopped for the write and started again by this
	_settings_apply "$mode" "$links" || _fail "settings.json could not be brought up to date"
	# The links are written, and with them the login defaults of a Seerr this run set up
	SETTINGS_LOGIN_DEFAULTS=0
	if [[ $ADOPT_RESULT == "carried" ]]; then
		# An install of the original script listens on every interface: recorded, so that an update
		# keeps it so. Anything else about listening stays as it is recorded.
		[[ $ADOPT_LISTEN_ALL != "1" ]] || listen_all=1
		if [[ $mode -eq 1 ]]; then
			proxy_port="$(_detect_ombi_port)"
			base_path="$OMBI_BASE_PATH"
		fi
		_save_ledger "$mode" "$(_env_conf_get PORT)" "$(_env_conf_get HOST)" "$proxy_port" "$base_path" \
			"${AUTO_CONFIG_APPS:-0}" "$listen_all" || _fail "Could not write $LEDGER_FILE"
		# The carry-over wrote seerr.service anew
		systemctl --user daemon-reload \
			|| _fail "systemctl --user daemon-reload failed: is the systemd user session available?"
	fi

	# Started when a full backup stopped it or its own start after the write failed, and when it was
	# down before and what it reads at its start has changed. A Seerr that was down and has nothing
	# new to read is left as it was. So is one that was down where the caller asks for that, which is
	# said: the checks that follow do not count a Seerr against the change that was down before it.
	if ! systemctl --user is-active --quiet seerr \
		&& [[ $TXN_SEERR_WAS_ACTIVE == "1" || $SETTINGS_CHANGED -eq 1 || $ADOPT_RESULT == "carried" ]]; then
		if [[ $leave_stopped -eq 1 && $TXN_SEERR_WAS_ACTIVE != "1" ]]; then
			_info "Seerr was not running, so it was left stopped."
		else
			_step "Starting Seerr..."
			# A unit that crashed over and over is refused a start until this. It fails for a unit that did not.
			systemctl --user reset-failed seerr.service 2> /dev/null
			systemctl --user start seerr || _fail "seerr.service could not be started"
		fi
	fi
	if [[ $TXN_PROXY_WAS_ACTIVE == "1" ]] && ! systemctl --user is-active --quiet seerr-proxy; then
		systemctl --user reset-failed seerr-proxy.service 2> /dev/null
		systemctl --user start seerr-proxy || _fail "seerr-proxy.service could not be started"
	fi

	# Keeps the change, or undoes it and ends the run
	_txn_commit
	[[ "$(_chk_state service)" != "pass" ]] || _ok "Seerr is running"
}

# What each step of an uninstall removes. The step takes its paths from here, and so does the check
# that refuses an uninstall over data inside one of them, so that the two cannot differ. A path that
# is meant to be a file counts as well: where it is a folder, all that is in it goes with it. Each
# sets UNINSTALL_PATHS.
UNINSTALL_PATHS=()

# The paths that every uninstall removes
_remove_paths() {
	UNINSTALL_PATHS=(
		"$SEERR_DIR"
		"$SEERR_PREVIOUS_DIR"
		"$CONFIG_DIR"
		"$SYSTEMD_DIR/seerr.service"
		"$SYSTEMD_DIR/seerr-proxy.service"
		"$INSTALL_DIR/.seerr.lock"
		"$LOG_DIR/seerr-runtime.log"
		"$LOG_DIR/seerr-proxy.log"
	)
}

# The paths of Ombi, removed with Ombi
_uninstall_ombi_paths() {
	UNINSTALL_PATHS=("$HOME/Apps/Ombi" "$HOME/.config/ombi" "$INSTALL_DIR/.ombi.lock")
}

# The installer's logs, removed with Leftover files besides the folders the card named
_uninstall_log_paths() {
	UNINSTALL_PATHS=("$LOG_DIR/seerr.log" "$LOG_DIR/seerr.log.1")
}

_remove() {
	# Every path removed here is under HOME
	[[ -n $HOME && $HOME != "/" ]] || _fail "HOME does not name a home folder, so nothing was removed."
	_step "Stopping and disabling Seerr services..."
	systemctl --user disable --now seerr-proxy 2> /dev/null || true
	systemctl --user disable --now seerr 2> /dev/null || true
	sleep 2

	local p
	# What could not be removed, and what that means, is one box
	local -a stuck=()
	_remove_paths
	for p in "${UNINSTALL_PATHS[@]}"; do
		if [[ -e $p || -L $p ]]; then
			rm -rf "$p" 2> /dev/null || true
		fi
		if [[ -e $p || -L $p ]]; then
			stuck+=("Could not remove $p (check permissions)")
		fi
	done

	systemctl --user daemon-reload
	systemctl --user reset-failed seerr seerr-proxy 2> /dev/null || true
	if ((${#stuck[@]} > 0)); then
		_warn "${stuck[@]}" "Seerr was not removed completely: see above for what is left"
		return 1
	fi
	_ok "Seerr uninstalled"
}

# Remove Ombi for an uninstall that was asked to: the host's own removal, the process when it still
# runs, and the files that are left of it. What an earlier run could not say about turning Ombi off
# no longer holds once the host has removed Ombi, so its record goes without a word. When the host's
# removal failed, nothing is left for a next run, which may never come after an uninstall: with
# Ombi's files gone the record goes, and the closing warning says that nothing is left to turn on
# again; with one of them still there it is said at once, with the commands that turn Ombi on. Needs
# the lock. Status 1 when one of the files could not be removed.
_uninstall_ombi() {
	local p left=0 by_host=1 earlier=""
	_step "Running 'box remove ombi'..."
	UNINSTALL_OMBI_STARTED=1
	if _host_box remove ombi; then
		UNINSTALL_OMBI_GONE=1
		UNINSTALL_OMBI_STARTED=0
		_ombi_off_report quiet
	else
		UNINSTALL_OMBI_STARTED=0
		by_host=0
		_info "'box remove ombi' returned an error (or Ombi was not installed) — continuing cleanup"
	fi

	pkill -TERM -u "$(whoami)" -f 'Apps/Ombi/Ombi' 2> /dev/null || true
	sleep 1

	_uninstall_ombi_paths
	for p in "${UNINSTALL_PATHS[@]}"; do
		if [[ -e $p || -L $p ]]; then
			_step "Removing leftover Ombi path: $p"
			rm -rf "$p" 2> /dev/null || true
		fi
		if [[ -e $p || -L $p ]]; then
			_warn "Could not remove $p (check permissions)"
			left=1
		fi
	done
	if [[ $left -ne 0 ]]; then
		# Ombi can still be there, so what an earlier run could not say still holds. After the
		# host's own removal its record is gone already.
		_ombi_off_report
		return 1
	fi
	if [[ $by_host -eq 1 ]]; then
		_ok "Ombi removed"
	else
		if [[ -f $OMBI_OFF_FILE ]]; then
			_ombi_off_report quiet
			earlier=". An earlier run of this script had turned Ombi off: nothing is left of it to turn on again"
		fi
		_warn "'box remove ombi' returned an error: Ombi's files were removed all the same${earlier}"
	fi
}

# Remove what earlier runs left beside the app, for an uninstall that was asked to: the folders its
# card named and no others, and the installer's two logs. Status 1 when something is still there.
_uninstall_leftovers() {
	local path left=0
	# The logs that could not be removed are one box
	local -a logs=()
	for path in ${UNINSTALL_NAMED_DIRS[@]+"${UNINSTALL_NAMED_DIRS[@]}"}; do
		_leftover_remove "$path"
		[[ ! -e $path && ! -L $path ]] || left=1
	done
	_uninstall_log_paths
	for path in "${UNINSTALL_PATHS[@]}"; do
		rm -f "$path" 2> /dev/null || true
		if [[ -e $path || -L $path ]]; then
			logs+=("Could not remove $path (check permissions)")
			left=1
		fi
	done
	((${#logs[@]} == 0)) || _warn "${logs[@]}"
	[[ $left -eq 0 ]] || return 1
	_ok "Leftover files removed"
}

# Remove the backup folder with all it holds, for an uninstall that was asked to: only ever the one
# in the home folder. The lock goes with it. Status 1 when the folder is still there.
_uninstall_backups() {
	if [[ $BACKUP_ROOT == "$HOME/.config/seerr-backups" ]]; then
		rm -rf "$BACKUP_ROOT" 2> /dev/null || true
	fi
	if [[ -e $BACKUP_ROOT || -L $BACKUP_ROOT ]]; then
		_warn "Could not remove $BACKUP_ROOT, which can hold API keys"
		return 1
	fi
	_ok "Backups removed: $BACKUP_ROOT"
}

_status_summary() {
	local ver=""
	if [[ -f "$SEERR_DIR/committag.json" ]]; then
		ver="$(jq -r '.commitTag // empty' "$SEERR_DIR/committag.json" 2> /dev/null || true)"
	fi

	if systemctl --user is-active --quiet seerr 2> /dev/null; then
		STATUS_SEERR="${C_GREEN}${G_DOT} Running${C_RESET}${C_MUTED}${ver:+ ($ver)}${C_RESET}"
	elif [[ -d $SEERR_DIR ]]; then
		STATUS_SEERR="${C_AMBER}${G_RING} Stopped${C_RESET}${C_MUTED}${ver:+ ($ver)}${C_RESET}"
	else
		STATUS_SEERR="${C_MUTED}${G_RING} Not installed${C_RESET}"
	fi

	if systemctl --user is-active --quiet seerr-proxy 2> /dev/null; then
		STATUS_PROXY="${C_CYAN}${G_DOT} ${OMBI_BASE_PATH}${C_RESET}"
	else
		STATUS_PROXY="${C_MUTED}${G_RING} Inactive${C_RESET}"
	fi
}

# --- Status / Help ---------------------------------------------------------
# Only reads: it takes no lock, leaves an unfinished change alone and starts or stops nothing.

# Print the folders of files that a recovery set aside, oldest first. They are not backups.
_replaced_dirs() {
	local dir
	for dir in "$BACKUP_ROOT"/replaced-*; do
		[[ ! -d $dir || -L $dir ]] || printf '%s\n' "$dir"
	done | sort -V
}

# Print what Status / Help calls a check  $1 = id  $2 = 1 when the proxy listens on a second
# address, which is then where its answer is asked for, 127.0.0.1 being its fallback (optional, 0)
_status_label() {
	case "$1" in
		app) printf 'App' ;;
		data_home) printf 'Data folder' ;;
		settings) printf 'Settings' ;;
		database) printf 'Database' ;;
		env_conf) printf 'env.conf' ;;
		service) printf 'Service' ;;
		answers) printf 'Answering' ;;
		initialized) printf 'Setup' ;;
		linger) printf 'Lingering' ;;
		node) printf 'Node.js' ;;
		sqlite) printf 'sqlite3' ;;
		ombi_route) printf 'Ombi route' ;;
		ombi_stopped) printf 'Ombi' ;;
		proxy_service) printf 'Proxy service' ;;
		proxy_config) printf 'Proxy settings' ;;
		port_owner) printf 'Proxy port' ;;
		trust_proxy) printf 'Trust proxy' ;;
		proxy_answers)
			if [[ ${2:-0} -eq 1 ]]; then
				printf 'Proxy on 127.0.0.1'
			else
				printf 'Proxy answers'
			fi
			;;
		proxy_subnet) printf 'Proxy answers' ;;
		public_url) printf 'Public address' ;;
		no_proxy_leftover) printf 'Proxy leftovers' ;;
		*) printf '%s' "$1" ;;
	esac
}

# The line of one check. A problem and an unknown also get their reason and fix.
# $1 = the number of the check  $2 = 1 when the proxy listens on a second address (see _status_label)
_status_print_row() {
	local i="$1" color mark detail
	case "${CHK_STATE[i]}" in
		pass) color="$C_GREEN" mark="$G_CHECK" ;;
		problem) color="$C_RED" mark="$G_CROSS" ;;
		unknown) color="$C_AMBER" mark="?" ;;
		*) color="$C_MUTED" mark="-" ;;
	esac
	# The detail starts in column 26, and the reason and the fix in column 13
	_style_text "${CHK_DETAIL[i]}" "" 26
	detail="$REPLY"
	printf '  %b%s%b  %-20s %s\n' "$color" "$mark" "$C_RESET" "$(_status_label "${CHK_ID[i]}" "$2")" "$detail"
	GAP_OPEN=0
	[[ ${CHK_STATE[i]} == "problem" || ${CHK_STATE[i]} == "unknown" ]] || return 0
	if [[ -n ${CHK_WHY[i]} ]]; then
		_style_text "${CHK_WHY[i]}" "" 13
		printf '       Why:  %s\n' "$REPLY"
	fi
	if [[ -n ${CHK_FIX[i]} ]]; then
		_style_text "${CHK_FIX[i]}" "" 13
		printf '       Fix:  %s\n' "$REPLY"
	fi
}

# A name and its value above the checks of the proxy, the value in the column of their details
# $1 = name  $2 = value
_status_set() {
	_style_text "$2" "" 26
	printf '  %b%-23s%b %s\n' "$C_TEXT" "$1" "$C_RESET" "$REPLY"
	GAP_OPEN=0
}

# What is configured behind the proxy, above its checks: read from the proxy's unit and from
# env.conf, where the checks read it. What cannot be read there is said to be not set, never guessed.
# With a second address for the proxy that address is the one named: 127.0.0.1, where the proxy
# listens as well, is its fallback and has a group of its own under the checks.
_status_print_proxy_config() {
	local unit="$SYSTEMD_DIR/seerr-proxy.service" mode="not set" seerr="not set" proxy="not set"
	local second="" host port listen base
	if [[ -f $unit ]]; then
		mode="Loopback"
		second="$(_proxy_second_host)"
		[[ -z $second ]] || mode="Subnet Everywhere"
	fi
	port="$(_env_conf_get PORT)" || port=""
	host="$(_env_conf_get HOST)" || host=""
	if [[ $port =~ ^[0-9]+$ ]]; then
		seerr="every interface, port $port"
		[[ -z $host ]] || seerr="${host}:${port}"
	fi
	listen="$(_env_conf_get Environment=PROXY_PORT "$unit")" || listen=""
	[[ ! $listen =~ ^[0-9]+$ ]] || proxy="${second:-127.0.0.1}:${listen}"
	base="$(_env_conf_get Environment=BASE_PATH "$unit")" || base=""
	_status_set "Mode" "$mode"
	_status_set "Seerr listens on" "$seerr"
	_status_set "Proxy listens on" "$proxy"
	_status_set "Proxy serves" "${base:-not set}"
}

# Print one line per check, the proxy's under a heading of their own in proxy mode, below what is
# configured there. A proxy that listens on a second address is asked for its answer at that one in
# the group of the proxy, and at 127.0.0.1 in a group of its own, so that no group names both.
_status_print_checks() {
	local i headed=0 second=0 fallback=""
	[[ "$(_chk_state proxy_subnet)" == "na" ]] || second=1
	_heading "SEERR"
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		if [[ $CHK_MODE -eq 1 && ${CHK_GROUP[i]} == "proxy" && $headed -eq 0 ]]; then
			_gap
			_heading "SUBPATH PROXY"
			_status_print_proxy_config
			_gap
			headed=1
		fi
		if [[ $second -eq 1 && ${CHK_ID[i]} == "proxy_answers" ]]; then
			fallback="$i"
			continue
		fi
		_status_print_row "$i" "$second"
	done
	[[ -n $fallback ]] || return 0
	_gap
	_heading "FALLBACK"
	_status_print_row "$fallback" 1
	_note "Kept so a host whose route leads to 127.0.0.1 keeps working."
}

# Where to open Seerr, at the top of the page, whatever the checks say of it. Without the proxy a
# Seerr on one address is not reached from the web, so how it is reached from elsewhere is said too.
# Nothing where no port or no name of the host is known: there is no address to name then.
_status_print_address() {
	local host port
	port="$(_env_conf_get PORT)" || port=""
	host="$(_env_conf_get HOST)" || host=""
	if [[ $DET_MODE -eq 1 ]]; then
		[[ -n "$(hostname -f 2> /dev/null)" ]] || return 0
	else
		[[ $port =~ ^[0-9]+$ && -n "${host:-$(hostname -f 2> /dev/null)}" ]] || return 0
	fi
	_field "Open Seerr at" "$(_open_address "$DET_MODE")"
	if [[ $DET_MODE -ne 1 ]] && _is_one_ipv4 "$host"; then
		_field "From elsewhere" "$(_tunnel_command "$host" "$port")"
		_field "Then open" "http://localhost:${port}"
	fi
	_gap
}

# What to do about the results: where to start and every fix once, in one box, or advice where all is
# well
_status_print_guidance() {
	local i n=0 first="" critical="" fixes="" fix host
	local -a rows=()
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		[[ ${CHK_STATE[i]} == "problem" ]] || continue
		n=$((n + 1))
		first="${first:-${CHK_FIX[i]}}"
		[[ ${CHK_CRITICAL[i]} != "1" ]] || critical="${critical:-${CHK_FIX[i]}}"
		_has_line "$fixes" "${CHK_FIX[i]}" || fixes+="${CHK_FIX[i]}"$'\n'
	done
	host="$(hostname -f 2> /dev/null)" || host=""

	if ((n > 0)); then
		# Each fix is a row of the box, under the row that says where to start
		while IFS= read -r fix; do
			[[ -z $fix ]] || rows+=("- $fix")
		done <<< "$fixes"
		_warn "$n problem(s) found. Start with: ${critical:-$first}" ${rows[@]+"${rows[@]}"}
	elif [[ $CHK_MODE -eq 1 ]]; then
		_tip "If your browser still shows a proxy error, clear its cache and cookies for this site or try a private window. Browsers keep pages from Ombi and from the moments Seerr was still starting."
	elif [[ -n $host && -z "$(_env_conf_get HOST)" ]]; then
		# A browser lets no plain HTTP page replace a cookie that was set over HTTPS for the same name,
		# and no port sets the two apart. Seerr cannot remove it either, so the user has to.
		_tip "If signing in does not work, your browser may still have an old cookie from this host over HTTPS. Firefox and Zen then say in their console that the cookie \"connect.sid\" was rejected." \
			"To delete it, open https://${host} and press F12. Under Storage (Application in Chrome), then Cookies, delete every \"connect.sid\". Then sign in again at $(_open_address 0)" \
			"To see first whether that is the cause, try a private window."
	fi

	# The route is named only where an answer showed it to be the fault. A name that was not found,
	# and no answer at all, showed nothing of it. The proxy's own answer came through the route.
	if [[ "$(_chk_state proxy_answers)" == "pass" && "$(_chk_state public_url)" == "problem" ]]; then
		case "$CHK_PUBLIC_FAULT" in
			route)
				_notice "Seerr and its proxy work on this machine, but the public address does not reach them. That route belongs to the host's web server, and this script cannot repair it. Contact your host's support and give them: https://${host}${OMBI_BASE_PATH} should lead to port $(_detect_ombi_port)."
				;;
			name | silent)
				_notice "Seerr and its proxy work on this machine. Whether the public address reaches them was not seen from this host: open https://${host}${OMBI_BASE_PATH} in a browser. If it does not lead to Seerr there, the route belongs to the host's web server, and this script cannot repair it. Contact your host's support and give them: https://${host}${OMBI_BASE_PATH} should lead to port $(_detect_ombi_port)."
				;;
		esac
	fi
}

# A run that was killed while it had Seerr stopped for its backup had not begun to change Seerr and
# left no marker: only the record of what it had stopped, which the next action that changes the
# install reads and starts again (_recover_stopped_units). Says what of it is still down and what
# starts it. That the run had changed nothing at all would not be true: by then it can have dealt
# with a run before it, taken the line Wants=seerr.service out of the proxy's unit, made a backup,
# moved or removed an app folder that an earlier build had left (~/seerr.previous), and, as an
# uninstall with that option, had the host remove Ombi. None of that leaves Seerr half changed, which
# is what a start by hand needs.
# Nothing is said where a marker says that a change was not finished (the next action deals with
# both), while the run that wrote the record is still going, or once everything runs again. Looking
# changes nothing: the record stays for the next action.
_status_stopped_note() {
	local unit had="" down="" it="it" what="" count=0
	[[ -f $STOPPED_FILE && ! -f $MARKER_FILE ]] || return 0
	! _lock_holder_runs "$(cat "$LOCK_FILE" 2> /dev/null)" || return 0
	while IFS= read -r unit || [[ -n $unit ]]; do
		[[ $unit == "seerr" || $unit == "seerr-proxy" ]] || continue
		had+="${had:+ and }$unit"
		_txn_unit_running "$unit" && continue
		down+="${down:+ }$unit"
		count=$((count + 1))
	done < "$STOPPED_FILE" 2> /dev/null
	((count > 0)) || return 0
	what="$down"
	if ((count > 1)); then
		it="them" what="them"
		_warn "An earlier run was killed while it had $had stopped for a backup, and they are still stopped"
	else
		_warn "An earlier run was killed while it had $had stopped for a backup, and $down is still stopped"
	fi
	_info "That run left nothing of Seerr half changed. To start $what now, run: systemctl --user start $down"
	_info "Otherwise the next action you run starts $it again first, unless that is \"Uninstall Seerr\"."
}

# What is shown with or without an install: where the logs and the newest backup are, then what an
# earlier run left behind, a warning where it needs something done and a notice where it does not
_status_print_notes() {
	local aside newest
	_gap
	# shellcheck disable=SC2088 # shown as it is written here, not used as a path
	_field "Logs" "~/.logs/seerr.log, ~/.logs/seerr-runtime.log, ~/.logs/seerr-proxy.log"
	newest="$(_backup_list | head -n 1)"
	_field "Newest backup" "${newest:-none}"
	aside="$(_replaced_dirs | tail -n 1)"
	[[ -z $aside ]] || _note "Files set aside by an earlier recovery are kept in $aside"
	[[ ! -f $MARKER_FILE ]] \
		|| _warn "An earlier change was not finished. The next action you run deals with it first."
	_status_stopped_note
	if _first_install_was_left; then
		_warn "An install of Seerr behind the subpath proxy was not finished, and the proxy it had started is still there. It holds Ombi's port, and tells a browser that Seerr is being installed or updated."
		_info 'To go on, run "Install Seerr", which takes that proxy away first.'
		_info "To take it away without installing: systemctl --user disable --now seerr-proxy"
	fi
	# Left by a run that turned Ombi off and could tell nobody. Behind a proxy that works, Ombi is
	# meant to be off. Looking changes nothing: the record stays for the next action.
	if [[ -f $OMBI_OFF_FILE ]] && ! { [[ $DET_INSTALLED -eq 1 && $DET_MODE -eq 1 ]] && _checks_critical_ok; }; then
		_recover_ombi_note "$(cat "$OMBI_OFF_FILE" 2> /dev/null)" "and ended before it could say so"
	fi
}

# Run every check and explain the result
_action_status() {
	_detect
	_gap
	# Data that cannot be read can look like none, so that is left to the checks
	if [[ $DET_INSTALLED -ne 1 && -z $DET_UNREADABLE ]]; then
		_note 'Seerr is not installed. Run "Install Seerr" to install it.'
	else
		_resolve_latest_tag || true
		_run_checks "$DET_MODE" full
		_status_print_address
		_status_print_checks
		_status_print_guidance
	fi
	_status_print_notes
}

# Status 0 when the menu should point to Status / Help: a quick check is a problem, an earlier
# change was not finished, or a first install that was killed left its proxy. It prints nothing and
# no check of it makes a network request. One fix
# does: where settings that are not valid have an older copy, it asks Seerr whether it is set up, to
# name an action the menu lists (_chk_fix_old_settings). Sets the DET_* facts.
_status_quick_problem() {
	local i
	_detect > /dev/null 2>&1
	[[ ! -f $MARKER_FILE ]] || return 0
	! _first_install_was_left || return 0
	_run_checks "$DET_MODE" quick > /dev/null 2>&1
	for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
		[[ ${CHK_STATE[i]} != "problem" ]] || return 0
	done
	return 1
}

# --- Restore Backup and Uninstall -------------------------------------------

# Take the lock for an action, or end it
_action_lock() {
	_lock_acquire
	case $? in
		0) ;;
		2) _fail "The lock file $LOCK_FILE could not be created: check that $BACKUP_ROOT can be written to and is on a filesystem with hard links. Nothing was changed." ;;
		3) _fail "$(_lock_no_start_time)" ;;
		*) _fail "Another copy of seerr.sh is changing this install. Try again when it has finished." ;;
	esac
}

# Read one whole line as the answer to a question and set ANSWER to it, without the spaces around
# it. A single key would leave the Enter typed after it to answer the next question. Status 1 at the
# end of the input, with ANSWER empty: a line that was not ended with Enter is no answer.
_read_answer() {
	local silent="$TTY_SILENT"
	ANSWER=""
	# The question was printed on the row above
	GAP_OPEN=0
	# An answer is shown as it is typed, in a run that keeps the terminal's echo off too: the echo is
	# back before what was typed ahead is thrown away, so that nothing is typed unseen in between
	_tty_show_typed
	# What was typed before the question was asked is no answer to it
	_discard_typed
	if ! read -r ANSWER; then
		ANSWER=""
		# The prompt's line was not ended by an Enter
		echo ""
		[[ $silent -eq 0 ]] || _tty_silence
		return 1
	fi
	[[ $silent -eq 0 ]] || _tty_silence
	# The terminal showed what was typed, and the Enter ended the row of the question. Neither came
	# through the pipe to the record, so both are written to it here.
	[[ $SCREEN_RECORDED -ne 1 || -z $SCREEN_RECORD ]] || printf '%s\n' "$ANSWER" >> "$SCREEN_RECORD"
}

# Ask a question whose default answer is no. Only y or yes counts, and never without a terminal.
# $1 = question
_confirm() {
	_can_ask || return 1
	_style_text "$1" "" 2
	printf '  %s [y/N]: ' "$REPLY"
	GAP_OPEN=0
	_read_answer || return 1
	[[ $ANSWER == [yY] || $ANSWER == [yY][eE][sS] ]]
}

# Set LEFTOVER_DIRS to the folders that earlier runs left beside the app: an older app folder that
# was kept (~/seerr.previous.kept-<time>) and a build that failed (~/seerr.failed-<time>). Each can
# hold settings and a database. Only real folders directly in HOME count.
_leftovers_find() {
	local dir
	LEFTOVER_DIRS=()
	for dir in "$SEERR_PREVIOUS_DIR".kept-* "$SEERR_DIR".failed-*; do
		[[ ! -d $dir || -L $dir ]] || LEFTOVER_DIRS+=("$dir")
	done
}

# Print what the card of an uninstall says about one of those folders  $1 = folder
_leftover_describe() {
	local name="${1##*/}" kind="an older app folder"
	[[ $name != "${SEERR_DIR##*/}".failed-* ]] || kind="a build that failed"
	# shellcheck disable=SC2088 # text for the user, not a path to expand
	printf '~/%s (%s)\n' "$name" "$kind"
}

# Remove one of those folders. The path is checked again here, so that nothing else can ever be
# removed: it has to be a real folder directly in HOME with one of the two names. Status 1 when it
# is refused.  $1 = folder
_leftover_remove() {
	local dir="$1" name="${1##*/}"
	if [[ -z $HOME || $HOME == "/" || -z $name || $dir != "$HOME/$name" ]] \
		|| [[ $dir != "$SEERR_PREVIOUS_DIR".kept-* && $dir != "$SEERR_DIR".failed-* ]] || [[ -L $dir ]]; then
		_warn "Not removed, as it is not a folder this script left: $dir"
		return 1
	fi
	[[ -d $dir ]] || return 0
	rm -rf "$dir" 2> /dev/null
	[[ ! -e $dir ]] || _warn "Could not remove $dir, which can hold API keys"
}

# True when a backup holds at least one file besides its manifest  $1 = backup folder
_backup_holds_a_file() {
	local part
	for part in config-home app-config app units; do
		[[ ! -d "$1/$part" ]] || return 0
	done
	return 1
}

# Take ~/seerr.previous out of the way of a removal when it holds settings or a database, or when
# that cannot be told. A build moved that app folder aside, so it can hold the only copy of them,
# and no backup takes it. Sets KEPT_PREVIOUS to where it is now, empty when it was left alone.
# Status 1 when it could not be moved.
_keep_previous_data() {
	local state base n=2
	KEPT_PREVIOUS=""
	[[ -e $SEERR_PREVIOUS_DIR || -L $SEERR_PREVIOUS_DIR ]] || return 0
	_data_state "$SEERR_PREVIOUS_DIR/config" > /dev/null
	state=$?
	[[ $state -ne 1 ]] || return 0
	base="$SEERR_PREVIOUS_DIR.kept-$(date +%Y%m%d-%H%M%S)"
	KEPT_PREVIOUS="$base"
	# mv would put the folder inside one that is already there
	while [[ -e $KEPT_PREVIOUS || -L $KEPT_PREVIOUS ]]; do
		KEPT_PREVIOUS="$base-$n"
		n=$((n + 1))
	done
	mv -T "$SEERR_PREVIOUS_DIR" "$KEPT_PREVIOUS"
}

# Print one line about a backup: when it was taken, by which action, of which Seerr, and what it
# holds. A backup that holds a setup the user chose not to use says so, as it is the one to restore to
# get that setup back and is never removed with the old ones. Those words are as long as the ones for
# data that was not in use, so that its line is no wider than the widest of the others. So does the
# backup from before the links to the apps were taken out of a Seerr that is not set up, which is
# never removed with the old ones either, in words that are no longer.
# $1 = backup folder
_backup_describe() {
	local dir="$1" version used contents="settings only"
	version="$(_manifest_get "$dir" VERSION)"
	used="$(_manifest_get "$dir" DATA_IN_USE)"
	case "$used" in
		config-home | app-config) [[ ! -f "$dir/$used/db/db.sqlite3" ]] || contents="with database" ;;
		*)
			[[ ! -f "$dir/config-home/db/db.sqlite3" && ! -f "$dir/app-config/db/db.sqlite3" ]] \
				|| contents="with database"
			;;
	esac
	printf '%s  %s  Seerr %s  %s' "$(_backup_time "$dir")" "$(_manifest_get "$dir" ACTION)" \
		"${version:-unknown}" "$contents"
	[[ "$(_manifest_get "$dir" HAS_UNUSED_DATA)" != "1" ]] || printf '  + data that was not in use'
	[[ "$(_manifest_get "$dir" SETUP_SET_ASIDE)" != "1" ]] || printf '  + setup that was set aside'
	[[ "$(_manifest_get "$dir" LINKS_TAKEN_OUT)" != "1" ]] || printf '  + the links to the apps'
	printf '\n'
}

# True when a folder is a backup that holds everything its manifest accounts for
_restore_usable() {
	local parts
	_is_backup "$1" && parts="$(_backup_parts "$1")" && _backup_is_complete "$1" "$parts" > /dev/null 2>&1
}

# Set RESTORE_BACKUP to the backup to restore: the one given, or one picked from the list. Status 1
# when it cannot be restored or none was picked.  $1 = backup folder, "" to pick
_restore_choose_backup() {
	local dir number=""
	local -a choices=() damaged=()
	RESTORE_BACKUP="$1"
	if [[ -n $RESTORE_BACKUP ]]; then
		_restore_usable "$RESTORE_BACKUP" && return 0
		_warn "This backup is damaged or incomplete and cannot be restored: $RESTORE_BACKUP"
		return 1
	fi

	_heading "Backups, newest first:"
	while IFS= read -r dir; do
		[[ -n $dir ]] || continue
		if _restore_usable "$dir"; then
			choices+=("$dir")
			printf '  %d) %s\n' "${#choices[@]}" "$(_backup_describe "$dir")"
			GAP_OPEN=0
		else
			damaged+=("damaged, cannot be restored: $dir")
		fi
	done < <(_backup_list)
	# Under the list, in one box, not between its rows
	((${#damaged[@]} == 0)) || _warn "${damaged[@]}"
	if ((${#choices[@]} == 0)); then
		_info "There is no backup that can be restored."
		return 1
	fi

	if _can_ask; then
		printf '  Type the number of the backup to restore, or press Enter to cancel: '
		GAP_OPEN=0
		read -r number || number=""
	fi
	[[ $number =~ ^[1-9][0-9]{0,3}$ ]] && ((number <= ${#choices[@]})) || return 1
	RESTORE_BACKUP="${choices[number - 1]}"
}

# Set RESTORE_PART to the data of a backup to restore, asking when it holds two sets. Status 1 when
# it holds none or none was picked.  $1 = backup folder  $2 = config-home|app-config, "" to pick
_restore_choose_part() {
	local backup="$1" wanted="$2" used other part
	local -a parts=() names=()
	RESTORE_PART=""
	used="$(_manifest_get "$backup" DATA_IN_USE)"
	case "$used" in
		config-home | app-config)
			other="app-config"
			[[ $used != "app-config" ]] || other="config-home"
			if _holds_data "$backup/$used"; then
				parts+=("$used") names+=("the data Seerr was using")
			fi
			if [[ "$(_manifest_get "$backup" HAS_UNUSED_DATA)" == "1" ]] && _holds_data "$backup/$other"; then
				parts+=("$other") names+=("the data that was not in use")
			fi
			;;
		*)
			# Neither was in use, so each is named by where it was
			if _holds_data "$backup/config-home"; then
				parts+=(config-home) names+=("the data that was in ~/.config/seerr")
			fi
			if _holds_data "$backup/app-config"; then
				parts+=(app-config) names+=("the data that was in ~/seerr/config")
			fi
			;;
	esac

	if [[ -n $wanted ]]; then
		for part in ${parts[@]+"${parts[@]}"}; do
			[[ $part == "$wanted" ]] || continue
			RESTORE_PART="$part"
			return 0
		done
		_warn "This backup holds no data in $wanted, so there is nothing to restore"
		return 1
	fi
	case ${#parts[@]} in
		0)
			_warn "This backup holds no settings or database, so there is nothing to restore"
			return 1
			;;
		1)
			RESTORE_PART="${parts[0]}"
			return 0
			;;
	esac
	printf '  This backup holds two sets of data:\n'
	printf '    1) %s\n    2) %s\n' "${names[0]}" "${names[1]}"
	GAP_OPEN=0
	ANSWER=""
	if _can_ask; then
		printf '  Which one? [1/2, anything else cancels]: '
		_read_answer || return 1
	fi
	[[ $ANSWER == [12] ]] || return 1
	RESTORE_PART="${parts[ANSWER - 1]}"
}

# An unfinished earlier change is finished before anything else, unless the user sets it aside to
# restore a backup of their choice: the way past one whose own backup cannot be put back. Status 0
# to set it aside.
_restore_ask_set_aside() {
	_warn "An earlier change was not finished."
	_can_ask || return 1
	printf '  Finish the earlier change first (recommended), or set it aside and restore the backup you choose? [F/s]: '
	GAP_OPEN=0
	_read_answer || return 1
	[[ $ANSWER == [sS] ]]
}

# A restore puts data into ~/.config/seerr, so it is refused while Seerr keeps its data elsewhere
_restore_refuse() {
	_refuse_other_data_dir
	[[ $DET_DATA_KIND != "legacy" ]] \
		|| _fail "Seerr still keeps its data in $LEGACY_CONFIG_DIR, and a restore puts data into $CONFIG_DIR. Run \"Reinstall / Update\" first, which moves the data there, and then restore the backup."
}

# What a settings.json says of Seerr's setup, in the field Seerr answers with at
# /api/v1/settings/public. The one place that reads it from a file. Status 0 when it says that
# Seerr is set up, 1 when it says that it is not, and 2 when it says nothing: a file that is
# missing or cannot be read.  $1 = file
_settings_set_up() {
	[[ -f $1 ]] || return 2
	jq -e '.public.initialized == true' "$1" > /dev/null 2>&1
	case $? in
		0) return 0 ;;
		1) return 1 ;;
		*) return 2 ;;
	esac
}

# True when a settings.json says that Seerr was not set up. A file that is missing or cannot be
# read says nothing.  $1 = file
_settings_not_set_up() {
	_settings_set_up "$1"
	[[ $? -eq 1 ]]
}

# Print the name under which sqlite3 opens a database as a file that nobody changes: it then takes
# no lock and makes no file beside it. Only for a database without a -wal, whose rows it would not
# see.  $1 = path of the database
_sqlite_immutable() {
	jq -rn --arg path "$1" '"file:" + ($path | split("/") | map(@uri) | join("/")) + "?immutable=1"'
}

# Set by _seerr_db_users: none, some or unknown, and for unknown the reason and what helps
SEERR_DB_USERS="unknown"
SEERR_DB_WHY=""
SEERR_DB_HELP=""
# The folder that holds a copy of a backup's database while its users are counted, "" for none
DB_COPY_DIR=""

# Remove the copy of a backup's database: it holds everything that database holds
_sqlite_copy_drop() {
	[[ -n $DB_COPY_DIR ]] || return 0
	rm -rf "$DB_COPY_DIR" 2> /dev/null
	[[ ! -e $DB_COPY_DIR ]] || _warn "Could not remove $DB_COPY_DIR, which holds a copy of Seerr's database"
	DB_COPY_DIR=""
}

# Copy a database and its -wal into a new folder that only this user can open, each compared with
# what it was copied from, and set DB_COPY_DIR to that folder: the copy is db.sqlite3 in it. For a
# database of a backup that has a -wal, which cannot be read where it lies without writing beside
# it. It lies in the user's own data folder, not in the /tmp of the whole host, and a copy that a
# killed run left there is removed by _txn_drop_work_files. The -shm is not copied: sqlite3 makes
# its own from the -wal. Status 1, with nothing left behind, when no copy could be made.
# $1 = path of the database
_sqlite_copy() {
	local db="$1"
	mkdir -p "$CONFIG_DIR" 2> /dev/null || return 1
	DB_COPY_DIR="$(mktemp -d "$CONFIG_DIR/${WORK_PREFIX}db.XXXXXX" 2> /dev/null)" || DB_COPY_DIR=""
	[[ -n $DB_COPY_DIR ]] || return 1
	if cp "$db" "$DB_COPY_DIR/db.sqlite3" 2> /dev/null && cmp -s "$db" "$DB_COPY_DIR/db.sqlite3" \
		&& cp "$db-wal" "$DB_COPY_DIR/db.sqlite3-wal" 2> /dev/null && cmp -s "$db-wal" "$DB_COPY_DIR/db.sqlite3-wal"; then
		return 0
	fi
	_sqlite_copy_drop
	return 1
}

# Read whether anybody has signed in to a Seerr, from its database: the one in ~/.config/seerr, or
# the one a backup holds, which is the database of the Seerr that a restore of it gives. Seerr keeps
# its users in the table "user" of db/db.sqlite3 (v3.5.2, server/entity/User.ts), and makes whoever
# signs in while that table is empty its administrator (server/routes/auth.ts). Without a database
# file there is no user. The database is only read. One without a -wal, as a Seerr that was stopped
# leaves it, is opened as a file that nobody changes, and nothing is made beside it. One with a
# -wal, as a running Seerr has it, is read only together with it, which no reader can do without
# the -shm beside it: sqlite3 writes to that file, and makes it anew where it is missing. It holds
# no data, only where the rows of the -wal are, and Seerr makes it anew as well. In a backup nothing
# is ever written: a database there that has a -wal is read from a copy of the two, which is
# removed again. sqlite3 is told to read no start file, to ask nothing and how to print the count:
# the user's own ~/.sqliterc can turn headers on or choose another layout, so that the count would
# not be read as a number, and can open another database, which makes that file. Whatever cannot be
# read for certain is unknown, with the reason: a Seerr that uses PostgreSQL, whose users are in no
# such file, a file that cannot be read, no sqlite3 program, no copy, and an answer that is not a
# number, as from a file that is no database or has no such table. What helps is said with it:
# another backup only for the database in use, as the one of a backup is that backup's own, and
# never where sqlite3 is missing, which every backup that holds settings needs. Always succeeds and
# prints nothing.
# $1 = path of the database (default: the one in ~/.config/seerr)  $2 = backup when it is the copy
# that a backup holds (default: the one in use)
_seerr_db_users() {
	local db="${1:-$CONFIG_DIR/db/db.sqlite3}" of="${2:-use}" target="" count="" state
	local other='Restore a backup that is listed "with database" instead' again="Run this again"
	SEERR_DB_USERS="unknown" SEERR_DB_WHY="" SEERR_DB_HELP=""
	[[ $of == "backup" ]] || again="$other, or run this again"
	if [[ "$(_env_conf_get DB_TYPE)" == "postgres" ]]; then
		SEERR_DB_WHY="Seerr keeps its users in PostgreSQL, which this script does not read"
		return 0
	fi
	_path_state "$db"
	state=$?
	if [[ $state -eq 1 ]]; then
		SEERR_DB_USERS="none"
		return 0
	fi
	if [[ $state -ne 0 || ! -f $db || ! -r $db ]]; then
		SEERR_DB_WHY="$db cannot be read"
		SEERR_DB_HELP="$again once that file can be read."
		return 0
	fi
	if ! command -v sqlite3 > /dev/null 2>&1; then
		SEERR_DB_WHY="the sqlite3 program, which reads Seerr's database, is not installed"
		# No other backup is named: the users of a backup's own database are counted with it too
		SEERR_DB_HELP="Run this again once sqlite3 is installed."
		return 0
	fi
	_path_state "$db-wal"
	case $? in
		0)
			target="$db"
			if [[ $of == "backup" ]]; then
				if ! _sqlite_copy "$db"; then
					SEERR_DB_WHY="no copy of $db and its -wal could be made in $CONFIG_DIR to read them from"
					SEERR_DB_HELP="Run this again once there is room for them there."
					return 0
				fi
				target="$DB_COPY_DIR/db.sqlite3"
			fi
			;;
		1) target="$(_sqlite_immutable "$db")" || target="" ;;
	esac
	if [[ -n $target ]]; then
		count="$(sqlite3 -batch -init /dev/null -noheader -list -readonly "$target" \
			'select count(*) from "user"' 2> /dev/null)" || count=""
	fi
	_sqlite_copy_drop
	if [[ $count =~ ^[0-9]+$ ]]; then
		SEERR_DB_USERS="some"
		[[ $count -ne 0 ]] || SEERR_DB_USERS="none"
		return 0
	fi
	SEERR_DB_WHY="sqlite3 could not count the users in $db"
	[[ $of == "backup" ]] || SEERR_DB_HELP="$other."
	return 0
}

# True when one part of a backup holds settings and no database: restored, it leaves the database in
# use as it is.  $1 = backup folder  $2 = config-home|app-config
_backup_is_settings_alone() {
	[[ -f "$1/$2/settings.json" ]] || return 1
	_path_state "$1/$2/db/db.sqlite3"
	[[ $? -eq 1 ]]
}

# Put the data of a backup back into ~/.config/seerr, as a change that is undone when it leaves Seerr
# worse. The mode, the port and the service units stay as they are. Status 1 when nothing was
# restored. Settings are restored over a database: the one in use for a backup of settings alone,
# which leaves it as it is, and the backup's own for one that holds it. Where that database has no
# user, nobody has signed in to that Seerr, and whoever does so first becomes its administrator:
# settings with the keys of the apps in them would hand those keys to that visitor, whatever they
# say of the setup. So they are restored as those of a Seerr that is not set up, without the apps,
# the media server and the other secrets, which is said, and the sign-in follows as after an update.
# A Seerr that has a user gets them back whole, as a broken settings file is repaired. Where the
# database cannot be read for certain the restore is refused, before anything is changed. A backup
# that holds a database and no settings puts no settings back, and is asked nothing.
# $1 = backup folder, picked from a list when not given  $2 = config-home|app-config, asked for when
# there are two
_action_restore() {
	local wanted="${1:-}" part="${2:-}" aside="" prepared=0 seerr_ran=0 proxy_ran=0 description version
	local as_new=0 nobody="" unlinked="" agents="" proxy=0 tick=0 from=""

	_action_lock
	_detect
	if [[ -f $MARKER_FILE ]]; then
		if _restore_ask_set_aside; then
			aside="$BACKUP_ROOT/$(_marker_get BACKUP)"
		else
			_txn_prepare restore "$DET_MODE"
			prepared=1
		fi
	fi
	_restore_refuse

	if ! { _restore_choose_backup "$wanted" && _restore_choose_part "$RESTORE_BACKUP" "$part"; }; then
		_info "Cancelled."
		_lock_release
		return 1
	fi
	description="$(_backup_describe "$RESTORE_BACKUP")"
	version="$(_manifest_get "$RESTORE_BACKUP" VERSION)"
	if [[ -n $version && -n $DET_VERSION && $version != "$DET_VERSION" &&
		"$(printf '%s\n%s\n' "$DET_VERSION" "$version" | sort -V | tail -n 1)" == "$version" ]]; then
		_warn "This backup was made by a newer Seerr ($version). Its database may not open in $DET_VERSION."
		if ! _confirm "Restore anyway?"; then
			_info "Cancelled."
			_lock_release
			return 1
		fi
	fi
	if ! _confirm "Restore the data from $description? Your current data is backed up first."; then
		_info "Cancelled."
		_lock_release
		return 1
	fi

	if [[ -n $aside ]]; then
		[[ "$(_manifest_get "$aside" SEERR_ACTIVE)" != "1" ]] || seerr_ran=1
		[[ "$(_manifest_get "$aside" PROXY_ACTIVE)" != "1" ]] || proxy_ran=1
		# What a build had moved aside may be the last app that worked
		[[ ! -e $SEERR_PREVIOUS_DIR ]] || TXN_KEEP_PREVIOUS=1
	fi
	# The record of a change that was set aside is left as it is here: the restore can still be
	# refused below, and the earlier change is then still there to be finished
	[[ $prepared -eq 1 ]] || _txn_prepare restore "$DET_MODE" "${aside:+1}"
	# A recovery on the way can have changed the mode or the data folder
	TXN_MODE="$DET_MODE"
	_restore_refuse
	# A backup from before Seerr was set up gives back a Seerr that is not set up. That is what was
	# asked for, so a Seerr that was set up until now is no reason to undo the restore.
	if _settings_not_set_up "$RESTORE_BACKUP/$RESTORE_PART/settings.json"; then
		TXN_BASELINE="$(grep -vxF 'initialized=pass' <<< "$TXN_BASELINE")"
	fi
	from="$RESTORE_BACKUP/$RESTORE_PART"
	# Settings alone, over the database in use: whether anybody has signed in to that Seerr decides
	# how they are restored. Read last of all before the change, and nothing is restored on a guess.
	if _backup_is_settings_alone "$RESTORE_BACKUP" "$RESTORE_PART"; then
		_seerr_db_users
		case "$SEERR_DB_USERS" in
			some) ;;
			none)
				as_new=1
				nobody="its database has no user"
				[[ -e "$CONFIG_DIR/db/db.sqlite3" ]] || nobody="it has no database yet"
				# Not set up afterwards is what this restore does, and no reason to undo it
				TXN_BASELINE="$(grep -vxF 'initialized=pass' <<< "$TXN_BASELINE")"
				;;
			*) _fail "Could not tell whether anybody has signed in to this Seerr: ${SEERR_DB_WHY}. This backup holds settings and no database, and over a Seerr that nobody has signed in to those are restored as not set up, without the links to the apps.${SEERR_DB_HELP:+ $SEERR_DB_HELP} Nothing was changed." ;;
		esac
	elif [[ -f "$from/settings.json" ]]; then
		# Settings together with their database, which is the one Seerr has afterwards: it decides in
		# the same way, read where it lies in the backup
		_seerr_db_users "$from/db/db.sqlite3" backup
		case "$SEERR_DB_USERS" in
			some) ;;
			none)
				as_new=1
				nobody="the database of the backup has no user"
				TXN_BASELINE="$(grep -vxF 'initialized=pass' <<< "$TXN_BASELINE")"
				;;
			*) _fail "Could not tell whether anybody has signed in to the Seerr of this backup: ${SEERR_DB_WHY}. A backup whose database has no user is restored as not set up, without the links to the apps.${SEERR_DB_HELP:+ $SEERR_DB_HELP} Nothing was changed." ;;
		esac
	fi

	_txn_begin full 0
	# Only now is the earlier change set aside: the record of this one has replaced its own
	if [[ -n $aside ]]; then
		if _restore_usable "$aside"; then
			_info "The unfinished change was set aside. The backup from before it is still in $aside"
		elif _is_backup "$aside"; then
			_info "The unfinished change was set aside. The backup of the earlier change is no longer there in full: what is left of it is in $aside"
		else
			_info "The unfinished change was set aside. The backup of the earlier change is no longer there."
		fi
	fi
	_step "Restoring the data..."
	_backup_restore_data "$RESTORE_BACKUP" "$RESTORE_PART" || _fail "The data could not be restored"
	# Seerr is stopped from the backup until it is started below, so it never reads the settings as
	# the backup holds them where they are restored as not set up: that is worked out and written
	# here, in the one write that also adjusts them for this install
	SETTINGS_AS_NEW="$as_new"
	_settings_apply "$TXN_MODE" 0 || _fail "The restored settings.json could not be adjusted for this install"
	SETTINGS_AS_NEW=0
	unlinked="$AUTO_UNLINKED"
	agents="$AUTO_SECRET_AGENTS"
	proxy="$AUTO_SECRET_PROXY"
	# Never left as the backup holds them, whatever the write said
	if [[ $as_new -eq 1 ]] && ! _settings_not_set_up "$CONFIG_DIR/settings.json"; then
		_fail "The restored settings.json could not be made that of a Seerr that is not set up"
	fi

	if [[ ! -e "$SEERR_DIR/dist" ]]; then
		TXN_ACTIVE=0
		_marker_clear || _warn "Could not remove $MARKER_FILE"
		_lock_release
		_ok 'The data is restored. Run "Install Seerr" to build the app.'
		_info "What was there before the restore is in $BACKUP_DIR"
		[[ $as_new -ne 1 ]] || _restore_as_new_note "$nobody" "$unlinked" "$RESTORE_BACKUP" "$agents" "$proxy"
		return 0
	fi

	systemctl --user reset-failed seerr.service seerr-proxy.service 2> /dev/null
	if [[ $TXN_SEERR_WAS_ACTIVE == "1" || $seerr_ran -eq 1 ]]; then
		_step "Starting Seerr..."
		systemctl --user start seerr || _warn "Could not start Seerr: check $LOG_DIR/seerr-runtime.log"
	else
		_info "Seerr was not running, so it was not started. To start it: systemctl --user start seerr"
	fi
	if [[ $TXN_PROXY_WAS_ACTIVE == "1" || $proxy_ran -eq 1 ]]; then
		systemctl --user start seerr-proxy || _warn "Could not start the proxy: run 'systemctl --user start seerr-proxy'"
	fi
	_txn_commit
	_ok "Restored the data from $description"
	_info "What was there before the restore is in $BACKUP_DIR"
	[[ $as_new -eq 1 ]] || return 0
	_restore_as_new_note "$nobody" "$unlinked" "$RESTORE_BACKUP" "$agents" "$proxy"
	# A Seerr that runs and is not set up is anybody's to take: the sign-in follows as after an
	# update, and the links after it where the tick for the apps is on. The tick is read by the rule
	# of the menu, which a restore is not given it by: as it was recorded, and on where nothing was
	# recorded and an app is found. One that was not started is not asked anything.
	systemctl --user is-active --quiet seerr || return 0
	_load_ledger
	tick="$(_menu_auto_option "$(_detect_installed_apps_label)")"
	# Seerr makes that sign-in without the proxy of its network settings where this restore switched
	# it off: the sign-in is told, so that it names the proxy where Seerr does not reach the server
	[[ $proxy != "1" ]] || MEDIA_PROXY_SWITCHED_OFF=1
	_media_finish "$tick" 1
	MEDIA_PROXY_SWITCHED_OFF=""
}

# Say that settings were restored as those of a Seerr that is not set up, why, and what else was
# taken out of them, by its kind and never by its value. Seerr has a new API key: the one this
# script made, or the one Seerr makes itself when it starts without one. Not where its environment
# sets the variable API_KEY: Seerr then takes that key in place of the one in its settings each
# time it starts (v3.5.2, server/lib/settings/index.ts), and env.conf is that environment. That key
# is the user's own and stays, which is said in place of the promise of a new one.
# $1 = how it is known that nobody has signed in  $2 = the apps whose links were left out, as
# "Radarr, Sonarr", "" for none  $3 = the backup that was restored  $4 = the notification agents
# whose secrets were taken out, as "Discord, Email", "" for none  $5 = 1 when the name and the
# password of the proxy among the network settings were taken out
_restore_as_new_note() {
	local why="Whoever signs in first to a Seerr that is not set up becomes its administrator."
	local key_row="For the same reason Seerr gets a new API key, new Web Push keys and a new session secret: whatever used the old API key needs the new one, from Seerr's settings."
	local -a rows=()
	[[ -z $2 ]] \
		|| why="Whoever signs in first to a Seerr that is not set up becomes its administrator, and would hold the API keys of the apps. Once Seerr is set up, \"Auto-Configure Apps\" links them again."
	[[ -z "$(_env_conf_get API_KEY)" ]] \
		|| key_row="For the same reason Seerr gets new Web Push keys and a new session secret. It keeps the API key that env.conf sets (API_KEY in $SEERR_DIR/env.conf): change it there if anybody else may know it."
	rows=("Nobody has signed in to this Seerr ($1), so the settings were restored as those of a Seerr that is not set up: without the media server${2:+ and without the links to $2}."
		"$why"
		"$key_row")
	[[ -z ${4:-} ]] \
		|| rows+=("Also taken out: the passwords, tokens and webhook addresses of these notification agents, which are switched off: $4. Type them in again in Seerr's settings once it is set up.")
	[[ ${5:-0} != "1" ]] \
		|| rows+=("Also taken out: the name and the password of the proxy in Seerr's network settings, and that proxy is switched off. The first sign-in is therefore made without it, by this script or in a browser: where Seerr reaches the media server only through that proxy, that sign-in fails. Type them in again in Seerr's settings once it is set up.")
	rows+=("The backup itself was not changed: $3")
	_notice "${rows[@]}"
}

# Print where a path really is, with every link on the way to it followed: a folder, or else a file
# or what a link names. Status 1 when that cannot be told.  $1 = path
_real_path() {
	local real
	real="$(cd -P -- "$1" 2> /dev/null && pwd -P)" || real="$(readlink -f -- "$1" 2> /dev/null)" || return 1
	[[ -n $real ]] || return 1
	printf '%s\n' "$real"
}

# Print the first of the paths an uninstall removes that a part of the data is, or lies inside: by
# its name, or, through a link, by where it really is. Status 1 when it is outside all of them.
# A path that is removed and is itself a link goes as a link, and what it leads to stays: data in
# that place is not inside it, unless LINKS_COUNT is 1, for a path that something else than this
# script removes.
# $1 = the data folder, or a folder or file in it  $2... = the paths that are removed
_removed_folder_of() {
	local dir="$1" real folder folder_real
	shift
	real="$(_real_path "$dir")" || real=""
	for folder in "$@"; do
		if [[ $dir != "$folder" && $dir != "$folder"/* ]]; then
			[[ -n $real ]] || continue
			[[ ! -L $folder || ${LINKS_COUNT:-0} -eq 1 ]] || continue
			folder_real="$(_real_path "$folder")" || continue
			[[ $real == "$folder_real" || $real == "$folder_real"/* ]] || continue
		fi
		printf '%s\n' "$folder"
		return 0
	done
	return 1
}

# An uninstall removes whole folders, and its backup takes the files of the two data folders this
# script manages and no others. Data that Seerr keeps in a folder of its own is not touched where
# that folder is outside the ones that are removed. Inside one of them it would be deleted without a
# copy anywhere, so the uninstall ends here, before anything is stopped. So it does when the folder
# is outside them and a link in it leads into one: its db folder, the database file or its
# settings.json. And so it does when the unit names that folder in a form that cannot be read. What
# is removed is every path of Seerr, with Leftover files the folders the card named and the
# installer's logs, and with Ombi the paths of Ombi: each as the step that removes it has it. Needs
# _detect.
_uninstall_refuse_unmanaged_data() {
	local dir="$DET_DATA_DIR" part real folder="" by="" what_is="it is"
	local -a seerr_paths=() left_paths=() ombi_paths=()
	[[ $DET_DATA_KIND == "other" ]] || return 0
	# Where the data is cannot be told, so neither can whether it is inside a folder that is removed
	[[ -n $dir ]] \
		|| _fail "${SYSTEMD_DIR}/seerr.service sets CONFIG_DIRECTORY in a way this script cannot read, so it cannot tell whether Seerr's data is inside a folder that an uninstall removes. That data is in no backup. Correct that line first, then run the uninstall again, or tick Backups to remove everything with no copy kept. Nothing was removed."
	# Seerr reads a name that does not start at / from the folder it is started in, the app folder
	[[ $dir == /* ]] || dir="$SEERR_DIR/$dir"
	# A folder that is provably not there holds nothing
	_path_state "$dir"
	[[ $? -ne 1 ]] || return 0
	_remove_paths
	seerr_paths=("${UNINSTALL_PATHS[@]}")
	if [[ $UNINSTALL_LEFTOVERS -eq 1 ]]; then
		_uninstall_log_paths
		left_paths=(${UNINSTALL_NAMED_DIRS[@]+"${UNINSTALL_NAMED_DIRS[@]}"} "${UNINSTALL_PATHS[@]}")
	fi
	if [[ $UNINSTALL_OMBI -eq 1 ]]; then
		_uninstall_ombi_paths
		ombi_paths=("${UNINSTALL_PATHS[@]}")
	fi
	# Seerr follows a link, so its database and its settings can be somewhere else than the folder
	for part in "$dir" "$dir/db" "$dir/db/db.sqlite3" "$dir/settings.json"; do
		# What is provably not there holds nothing
		_path_state "$part"
		[[ $? -ne 1 ]] || continue
		# Where a link leads has to be known: it can be into a folder that is removed
		if [[ -L $part ]] && ! _real_path "$part" > /dev/null; then
			_fail "Seerr keeps its data in ${dir}, which this script does not manage: it is in no backup, and ${part} is a link that this script could not follow, so it cannot tell whether what it leads to is inside a folder that an uninstall removes. Put what it leads to in its place first, then run the uninstall again, or tick Backups to remove everything with no copy kept. Nothing was removed."
		fi
		by="an uninstall"
		if ! folder="$(_removed_folder_of "$part" "${seerr_paths[@]}")"; then
			# What an option removes besides. The host removes Ombi with rights of its own, and what
			# it does with a folder of Ombi that is a link is not known here.
			if folder="$(_removed_folder_of "$part" ${left_paths[@]+"${left_paths[@]}"})"; then
				by="an uninstall with Leftover files ticked"
			elif folder="$(LINKS_COUNT=1 _removed_folder_of "$part" ${ombi_paths[@]+"${ombi_paths[@]}"})"; then
				by="an uninstall with Ombi ticked"
			else
				continue
			fi
		fi
		# The folder is named already. Of a part of it, also where a link leads.
		if [[ $part != "$dir" ]]; then
			what_is="$part is"
			real="$(_real_path "$part")" || real=""
			[[ -z $real || $real == "$part" ]] || what_is="$part (really $real) is"
		fi
		_fail "Seerr keeps its data in ${dir}, which this script does not manage: it is in no backup, and ${what_is} inside ${folder}, which ${by} removes. Move it out of there first, then run the uninstall again, or tick Backups to remove everything with no copy kept. Nothing was removed."
	done
	return 0
}

# One option of an uninstall, on two rows: its box, name, badge and key, and under them what it
# removes  $1 = 1 when it is ticked  $2 = name  $3 = key  $4 = what it removes
_uninstall_option_row() {
	if [[ $1 -eq 1 ]]; then
		_style_text "$4" "$C_CYAN" -
		printf '    %b[x]%b %b%b%-18s%b %b ON %b  %b %s %b\033[K\n        %b(%s)%b\033[K\n' \
			"$C_GREEN" "$C_RESET" "$C_BOLD" "$C_TEXT" "$2" "$C_RESET" \
			"$C_BADGE_ON" "$C_RESET" "$C_KEY" "$3" "$C_RESET" "$C_CYAN" "$REPLY" "$C_RESET"
	else
		_style_text "$4" "$C_MUTED" -
		printf '    %b[ ]%b %b%-18s%b %b OFF %b %b %s %b\033[K\n        %b(%s)%b\033[K\n' \
			"$C_MUTED" "$C_RESET" "$C_TEXT" "$2" "$C_RESET" \
			"$C_BADGE_OFF" "$C_RESET" "$C_KEY" "$3" "$C_RESET" "$C_MUTED" "$REPLY" "$C_RESET"
	fi
	GAP_OPEN=0
}

# Ask what an uninstall removes besides Seerr, before anything else of it. Every option is off until
# its key ticks it. Ombi is offered only where it can be there: with the menu's proxy option on, with
# Seerr installed behind the proxy, or with Ombi's lock file. Elsewhere no key ticks it. The screen
# only draws and reads keys: it takes no lock and changes nothing. Enter sets UNINSTALL_BACKUPS,
# UNINSTALL_LEFTOVERS and UNINSTALL_OMBI. Status 1, with none of them set, when the user cancels or
# the input ends (a dropped session).  $1 = 1 with the menu's proxy option on
_uninstall_options() {
	local backups=0 leftovers=0 ombi=0 has_ombi=0 chosen=0 count was
	if [[ ${1:-0} -eq 1 || "$(_installed_proxy_mode)" == "1" || -e "$INSTALL_DIR/.ombi.lock" ]]; then
		has_ombi=1
	fi
	count="$(_backup_list | grep -c '')"
	[[ $count =~ ^[1-9][0-9]*$ ]] || count="none"

	_screen_enter
	_discard_typed
	while true; do
		# Drawn over the last drawing, which had the same rows. Each box leaves the blank row above
		# it and the one below it.
		printf '\033[H'
		GAP_OPEN=0
		_admonition danger -t "UNINSTALL SEERR" -- \
			"${C_TEXT}An uninstall always removes Seerr with its settings and database:${C_RESET}" \
			"${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs${C_RESET}" \
			"${C_TEXT}A backup of the settings and database is kept in${C_RESET}" \
			"${C_TEXT}~/.config/seerr-backups, unless Backups is ticked below.${C_RESET}"
		printf '  %bALSO REMOVE%b\033[K\n' "$C_MUTED" "$C_RESET"
		_uninstall_option_row "$backups" "Backups" b "every backup in ~/.config/seerr-backups: $count found"
		_uninstall_option_row "$leftovers" "Leftover files" l "older app folders, failed builds and the installer's logs"
		[[ $has_ombi -eq 0 ]] \
			|| _uninstall_option_row "$ombi" "Ombi" m "box remove ombi, ~/Apps/Ombi, ~/.config/ombi"
		_note "Nothing is removed yet: the next screen lists it all and asks first."

		# The key bar: the last row, left without a newline
		printf '  %b b %b %bBackups%b  %b l %b %bLeftovers%b  ' \
			"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
		[[ $has_ombi -eq 0 ]] || printf '%b m %b %bOmbi%b  ' "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
		printf '%b a %b %bAll%b  %b Enter %b %bContinue%b  %b q %b %bCancel%b\033[K\033[J' \
			"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
			"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"

		# Keys are read until one changes what is drawn: a key that does nothing here, and the arrow
		# keys a mouse wheel sends, draw nothing
		was="$backups $leftovers $ombi"
		while [[ "$backups $leftovers $ombi" == "$was" ]]; do
			# Input closed (dropped session, no terminal): cancelled, as by q
			_read_key || break 2
			case "$KEY" in
				b | B) backups=$((1 - backups)) ;;
				l | L) leftovers=$((1 - leftovers)) ;;
				m | M) [[ $has_ombi -eq 0 ]] || ombi=$((1 - ombi)) ;;
				a | A)
					# All that are shown, or none when all of them were on already
					if ((backups + leftovers + ombi == 2 + has_ombi)); then
						backups=0 leftovers=0 ombi=0
					else
						backups=1 leftovers=1 ombi=$has_ombi
					fi
					;;
				enter)
					chosen=1
					break 2
					;;
				q | Q | esc) break 2 ;;
			esac
		done
	done

	_screen_leave
	[[ $chosen -eq 1 ]] || return 1
	UNINSTALL_BACKUPS=$backups
	UNINSTALL_LEFTOVERS=$leftovers
	UNINSTALL_OMBI=$ombi
}

# Uninstall, as the three options have it. With none of them a backup is kept: nothing is removed
# while Seerr still runs, or without a backup unless the user says so, an older app folder that holds
# data is kept under another name, and so is everything else earlier runs left beside the app: each
# is named, as it can hold API keys. Data that Seerr keeps in a folder this script does not manage is
# in no backup: the uninstall is refused while such a folder is inside one that it removes, by an
# option as well.
# UNINSTALL_BACKUPS: no backup is taken, the backup folder goes, and nothing is refused, as nothing
# is promised to be kept. UNINSTALL_LEFTOVERS: what earlier runs left goes too, as far as the card
# named it. UNINSTALL_OMBI: Ombi is removed first. No checks and no record of a change in progress.
# Status 1 when the uninstall was not carried out or something could not be removed.
_action_uninstall() {
	local stopped="" dir named left=0 behind_proxy=0 route_port=""
	# Every path removed here is under HOME
	[[ -n $HOME && $HOME != "/" ]] || _fail "HOME does not name a home folder, so nothing was removed."
	if ! _confirm_uninstall; then
		_info "Aborted. Nothing was removed."
		return 0
	fi
	_gap
	# A change running in another copy depends on the backups, which can be removed here
	_action_lock
	_detect
	# Read now, while the ledger and the proxy's unit are still there to say it: whether Seerr is
	# served at the route for Ombi, and on which port (_route_left_note)
	if [[ "$(_installed_proxy_mode)" == "1" ]]; then
		behind_proxy=1
		route_port="$(_detect_ombi_port)"
	fi
	[[ $UNINSTALL_BACKUPS -eq 1 ]] || _uninstall_refuse_unmanaged_data
	# An earlier run that turned Ombi off and could tell nobody: Seerr goes, so it is said whatever
	# the mode. Not of an Ombi that is removed here.
	[[ $UNINSTALL_OMBI -eq 1 ]] || _ombi_off_report
	BACKUP_DIR=""
	KEPT_PREVIOUS=""
	if [[ $UNINSTALL_BACKUPS -ne 1 ]]; then
		# What a killed run had stopped counts as running
		stopped="$(cat "$STOPPED_FILE" 2> /dev/null)"
		TXN_SEERR_WAS_ACTIVE=0 TXN_PROXY_WAS_ACTIVE=0
		! { _txn_unit_running seerr || _has_line "$stopped" seerr; } || TXN_SEERR_WAS_ACTIVE=1
		! { _txn_unit_running seerr-proxy || _has_line "$stopped" seerr-proxy; } || TXN_PROXY_WAS_ACTIVE=1
		# Written down first, so that the run after one killed here starts them again. The proxy is
		# stopped as well: it goes with the uninstall.
		_txn_record_stop proxy || _fail "Could not write $STOPPED_FILE. Nothing was removed."
		TXN_STOPPED=1
		_step "Stopping Seerr to back up its data..."
		systemctl --user stop seerr-proxy 2> /dev/null
		systemctl --user stop seerr 2> /dev/null
		if ! _seerr_is_stopped; then
			_txn_restart_stopped
			_fail "Seerr could not be stopped. Nothing was removed."
		fi
		# Always, whatever looks installed: what is left of an install (a settings.old.json, the
		# installer's own record) is removed below as well
		if ! _backup_create uninstall full && ! _confirm "No backup could be made. Uninstall anyway?"; then
			_txn_restart_stopped
			_info "Nothing was removed."
			_lock_release
			return 1
		fi
		# A backup that holds no file would only be offered for a restore later
		if [[ -n $BACKUP_DIR ]] && ! _backup_holds_a_file "$BACKUP_DIR"; then
			_backup_remove "$BACKUP_DIR"
			BACKUP_DIR=""
		fi
	fi
	# With Leftover files the card named ~/seerr.previous and the user chose to remove it. One that
	# the card did not name is kept when it holds data, as it is without the option.
	if [[ $UNINSTALL_LEFTOVERS -ne 1 || $UNINSTALL_NAMED_PREVIOUS -ne 1 ]] && ! _keep_previous_data; then
		_txn_restart_stopped
		_fail "Could not move $SEERR_PREVIOUS_DIR, which holds settings or a database that are in no backup, to $KEPT_PREVIOUS. Nothing was removed."
	fi
	# Ombi first, while nothing of Seerr is removed and what was stopped still counts as stopped:
	# after an interrupt in the host's own removal, Seerr is started again. After one that comes
	# once the host has removed Ombi, the run also says where that leaves the uninstall.
	[[ $UNINSTALL_OMBI -ne 1 ]] || _uninstall_ombi || left=1
	TXN_STOPPED=0
	UNINSTALL_OMBI_GONE=0
	# Before anything of Seerr is removed: after an interrupt in the middle of it, either record
	# would have the next run start Seerr, or put an earlier backup back, on an install that is half
	# removed
	_marker_clear || _warn "Could not remove $MARKER_FILE"
	rm -f "$STOPPED_FILE"
	# From here on Seerr is removed, and the backup can be the only copy of its data: marked now, not
	# after the removal, so that the backup of a removal that is cut off half way has the mark too.
	# An uninstall that ended above, with nothing removed, leaves its backup without it.
	[[ -z $BACKUP_DIR ]] || _backup_mark_uninstalled "$BACKUP_DIR" \
		|| _warn "Could not record in $BACKUP_DIR that it is the backup of an uninstall. It is whole, but backups of later changes can clear it away: copy it elsewhere if you want to keep it."
	_remove || left=1
	[[ $UNINSTALL_LEFTOVERS -ne 1 ]] || _uninstall_leftovers || left=1
	[[ $UNINSTALL_BACKUPS -ne 1 ]] || _uninstall_backups || left=1
	[[ -z $BACKUP_DIR ]] || _ok "Backup kept at: $BACKUP_DIR"
	[[ -z $KEPT_PREVIOUS ]] || _ok "An older app folder with data in it was kept at: $KEPT_PREVIOUS"
	# Not of a folder the card named for removal: what is left of one was said as it was removed
	named="$(printf '%s\n' ${UNINSTALL_NAMED_DIRS[@]+"${UNINSTALL_NAMED_DIRS[@]}"})"
	_leftovers_find
	for dir in ${LEFTOVER_DIRS[@]+"${LEFTOVER_DIRS[@]}"}; do
		[[ $dir == "$KEPT_PREVIOUS" ]] || _has_line "$named" "$dir" \
			|| _info "Kept, remove by hand if you no longer need it: $dir"
	done
	# Last of what was done: the proxy is gone, and an Ombi that was kept keeps its route
	[[ $behind_proxy -ne 1 ]] \
		|| _route_left_note "$route_port" 'run "Uninstall Seerr" again and tick Ombi (key m).'
	# A lock that went with the backup folder is released without a word
	_lock_release || left=1
	if [[ $left -eq 1 ]]; then
		_warn "The uninstall is not complete: see above for what is left"
		return 1
	fi
}

# --- The media server and Seerr's first sign-in --------------------------------

# The media servers the host has installed for this user, in the order plex, jellyfin, emby. Set by
# _media_detect.
MEDIA_APPS=()
# What _media_detect found of each: "" without a lock file, "ready" with one and confirmed by the
# host, "stopped" with one and not confirmed.
MEDIA_PLEX=""
MEDIA_JELLYFIN=""
MEDIA_EMBY=""
# The server Seerr is to be signed in with: plex, jellyfin, emby or none
MEDIA_CHOICE="none"
# 1 once the user kept a choice. Until then _media_detect works the choice out again each time.
MEDIA_CHOICE_BY_USER=0
# 1 when Seerr uses data in the app folder that a change would carry over. Set by
# _media_existing_detect.
MEDIA_HAS_EXISTING=0
# 1 when the settings in the app folder say that Seerr was set up there
MEDIA_EXISTING_SET_UP=0
# 1 to carry that data over, which is the default, and 0 to set it aside and start empty
MEDIA_USE_EXISTING=1
# The name and the password for the sign-in to Jellyfin or Emby. Both are kept in memory only.
MEDIA_USER=""
MEDIA_PASSWORD=""
# Whether Seerr is set up: 1, 0 or unknown. Set by _media_seerr_state.
MEDIA_SEERR_SET_UP="unknown"
# The media server Seerr names as its own: plex, jellyfin, emby, or "" when it names none
MEDIA_SEERR_SERVER=""
# The menu's row "Media Server", set by _media_menu_label: the name it shows ("" for none), what will
# happen, and whether that is good (1) or leaves the apps waiting (0)
MEDIA_LABEL_NAME=""
MEDIA_LABEL_TEXT=""
MEDIA_LABEL_OK=0
# 1 once the menu has asked the host for its media servers. It asks once in a run: the screen for
# the media server asks again each time it opens.
MEDIA_DETECTED=0
# The cookie jar of the sign-in: a file while _media_bootstrap runs, and "" at every other time
MEDIA_JAR=""
# 1 while Seerr holds a session that _media_bootstrap opened and has not ended yet
MEDIA_SESSION=0
# How many libraries the last sign-in enabled in Seerr
MEDIA_LIBRARIES=0
# 1 when the last _media_bootstrap set Seerr up itself. It stays 0 for a Seerr that was set up before.
MEDIA_BOOTSTRAPPED=0
# The server that refused the password of the last sign-in (jellyfin or emby), "" when none did. The
# password was emptied then, and the menu's row says so until one is typed again and kept, or
# another server or none is chosen.
MEDIA_PASSWORD_REFUSED=""
# The file through which the process of an action tells the process of the menu that the password
# was refused, "" without one, and the process that made it. The file holds that one word or
# nothing: never a name, a password or anything else of a sign-in.
MEDIA_REFUSED_FILE=""
MEDIA_REFUSED_PID=""
# What the last _media_seerr_listens read of the listeners that a request to Seerr can reach, as
# _media_seerr_listeners prints them, and whether it read them: 1, 0 where the list could not be
# read, "" where the check ended before it asked for the list
MEDIA_SEERR_LISTENERS=""
MEDIA_SEERR_LISTENERS_READ=""

# Make the file that tells the process of the menu of a refused password, before an action is
# started. One that is still there from the action before is removed, and so is what runs that were
# killed have left. Without a file an action runs as it does with one, and the menu keeps its copy
# of the password until the next sign-in fails with it.
_media_refused_open() {
	_media_refused_drop
	find "$LOG_DIR" -maxdepth 1 -name 'seerr-signin.*' -mmin +1440 -delete 2> /dev/null || true
	MEDIA_REFUSED_FILE="$(mktemp "$LOG_DIR/seerr-signin.XXXXXX" 2> /dev/null)" || MEDIA_REFUSED_FILE=""
	MEDIA_REFUSED_PID="$BASHPID"
}

# Tell the process of the menu that the password was refused. Nothing without the file.
_media_refused_say() {
	[[ -n $MEDIA_REFUSED_FILE && -f $MEDIA_REFUSED_FILE ]] || return 0
	printf 'refused\n' > "$MEDIA_REFUSED_FILE" 2> /dev/null || true
}

# What the process of the menu does once the action has ended, however it ended: where the file
# says that the password was refused, its own copy of the password is emptied as well. The file is
# removed.
_media_refused_read() {
	local refusal=""
	[[ -n $MEDIA_REFUSED_FILE && $MEDIA_REFUSED_PID == "$BASHPID" ]] || return 0
	[[ ! -f $MEDIA_REFUSED_FILE ]] || refusal="$(< "$MEDIA_REFUSED_FILE")" || refusal=""
	if [[ $refusal == "refused" ]]; then
		MEDIA_PASSWORD=""
		MEDIA_PASSWORD_REFUSED="$MEDIA_CHOICE"
	fi
	_media_refused_drop
}

# Remove that file. Only the process that made it does. Called by _cleanup too, which can run before
# anything here is set.
_media_refused_drop() {
	[[ -n ${MEDIA_REFUSED_FILE:-} && ${MEDIA_REFUSED_PID:-} == "$BASHPID" ]] || return 0
	rm -f "$MEDIA_REFUSED_FILE"
	MEDIA_REFUSED_FILE=""
}

# Forget a password that the media server refused: at once, in this process, and told to the process
# of the menu.  $1 = the server that refused it (jellyfin | emby)
_media_password_refused() {
	MEDIA_PASSWORD=""
	MEDIA_PASSWORD_REFUSED="$1"
	_media_refused_say
}
# Print the port the host gave a media server: the first number in its lock file, and nothing when
# there is no file or no number in it. The host can change the port during a day, so it is read each
# time it is used.  $1 = plex | jellyfin | emby
_media_lock_port() {
	[[ ! -f "$INSTALL_DIR/.$1.lock" ]] \
		|| grep -m1 -oE '[0-9]+' "$INSTALL_DIR/.$1.lock" 2> /dev/null | head -n 1 || true
}

# True when the host confirms a media server: it is enabled, or it is running. Box is asked first.
# It exits 3 for a stopped service and prints other noise, so only its Loaded and Active lines count.
# Where it prints neither (sudo wants a password, or box does not know the name) systemctl answers the
# same two questions. A lock file alone does not say this: it can outlive its app.
# $1 = plex | jellyfin | emby
_media_confirmed() {
	local app="$1" unit status line answered=0 confirmed=0
	status="$(sudo -n box status "$app" 2> /dev/null)"
	while IFS= read -r line; do
		if [[ $line =~ ^[[:space:]]*Loaded:.*\;[[:space:]]*(enabled|disabled)\; ]]; then
			answered=1
			[[ ${BASH_REMATCH[1]} != "enabled" ]] || confirmed=1
		elif [[ $line =~ ^[[:space:]]*Active:[[:space:]]*([a-z]+) ]]; then
			answered=1
			[[ ${BASH_REMATCH[1]} != "active" && ${BASH_REMATCH[1]} != "activating" ]] || confirmed=1
		fi
	done <<< "$status"
	if [[ $answered -eq 0 ]]; then
		unit="$app@$(whoami)"
		[[ "$(systemctl is-enabled "$unit" 2> /dev/null)" != "enabled" ]] || confirmed=1
		case "$(systemctl is-active "$unit" 2> /dev/null)" in
			active | activating) confirmed=1 ;;
		esac
	fi
	[[ $confirmed -eq 1 ]]
}

# Say whether a media server runs now: status 0 when the host says that it does, 1 when the host says
# that it does not, and 2 when the host says neither. A server that is enabled and stopped is
# confirmed all the same (_media_confirmed), and the port in its lock file is its own only while it
# runs: another account of the host can listen there meanwhile. systemctl is asked first, as it
# answers without sudo: "active" is a yes, and every other state it names is a no. One that is still
# starting ("activating") does not listen yet, so it is a no as well. systemctl says "inactive" of a
# unit it does not know too, as on a host whose media servers are not <app>@<user> units: so
# "inactive" is a no only where systemd has loaded the unit, which its load state tells. Where
# systemd does not know the unit ("not-found", or no word on its load state) and where systemctl
# names no state at all, the Active line of box counts in the same way. Where box names none either,
# MEDIA_RUNNING_UNKNOWN says how far it came, for what the user is told: "sudo" when sudo ended with
# an error and nothing was printed, as when it wants a password and so never ran box; "silent" when
# box ran and printed nothing, as the host's box does of a name it does not know; "unnamed" when it
# printed lines and no state among them.
# Prints nothing.  $1 = plex | jellyfin | emby
MEDIA_RUNNING_UNKNOWN=""
_media_running() {
	local app="$1" unit status line load="" rc=0
	MEDIA_RUNNING_UNKNOWN=""
	unit="$app@$(whoami)"
	case "$(systemctl is-active "$unit" 2> /dev/null)" in
		active) return 0 ;;
		inactive)
			load="$(systemctl show --property=LoadState --value "$unit" 2> /dev/null)" || load=""
			[[ -z $load || $load == "not-found" ]] || return 1
			;;
		failed | activating | deactivating | reloading | refreshing | maintenance) return 1 ;;
	esac
	status="$(sudo -n box status "$app" 2> /dev/null)" || rc=$?
	while IFS= read -r line; do
		if [[ $line =~ ^[[:space:]]*Active:[[:space:]]*([a-z]+) ]]; then
			[[ ${BASH_REMATCH[1]} != "active" ]] || return 0
			return 1
		fi
	done <<< "$status"
	if [[ $status =~ [^[:space:]] ]]; then
		MEDIA_RUNNING_UNKNOWN="unnamed"
	elif [[ $rc -ne 0 ]]; then
		MEDIA_RUNNING_UNKNOWN="sudo"
	else
		MEDIA_RUNNING_UNKNOWN="silent"
	fi
	return 2
}

# Print what _media_detect found of a media server: ready, stopped or nothing
# $1 = plex | jellyfin | emby
_media_state() {
	case "$1" in
		plex) printf '%s\n' "$MEDIA_PLEX" ;;
		jellyfin) printf '%s\n' "$MEDIA_JELLYFIN" ;;
		emby) printf '%s\n' "$MEDIA_EMBY" ;;
	esac
}

# Find the media servers and set MEDIA_APPS, MEDIA_PLEX, MEDIA_JELLYFIN, MEDIA_EMBY and the choice.
# A server needs two signs: its lock file, and the host's word that it is enabled or running. Without
# the lock file it is left out whatever the host says, as the host's unit files are there for every
# user. The choice is the first ready one of plex, jellyfin, emby, and none without one. A choice the
# user kept stays while its server is ready, and "none" stays whatever is found.
_media_detect() {
	local app state
	MEDIA_APPS=()
	for app in plex jellyfin emby; do
		state=""
		if [[ -e "$INSTALL_DIR/.$app.lock" ]]; then
			MEDIA_APPS+=("$app")
			state="stopped"
			! _media_confirmed "$app" || state="ready"
		fi
		case "$app" in
			plex) MEDIA_PLEX="$state" ;;
			jellyfin) MEDIA_JELLYFIN="$state" ;;
			emby) MEDIA_EMBY="$state" ;;
		esac
	done

	if [[ $MEDIA_CHOICE_BY_USER == "1" ]] \
		&& [[ $MEDIA_CHOICE == "none" || "$(_media_state "$MEDIA_CHOICE")" == "ready" ]]; then
		return 0
	fi
	MEDIA_CHOICE="none" MEDIA_CHOICE_BY_USER=0
	for app in plex jellyfin emby; do
		if [[ "$(_media_state "$app")" == "ready" ]]; then
			MEDIA_CHOICE="$app"
			break
		fi
	done
	return 0
}

# Print the token of the Plex account this user's Plex is signed in to, from Plex's own settings.
# Status 1, printing nothing, when the file is missing or cannot be read, or holds no token. The
# token is a secret: nothing but this prints it, and no error is printed either.
_media_plex_token() {
	local file="$HOME/.plex/config/Preferences.xml" token=""
	[[ -f $file && -r $file ]] || return 1
	token="$(grep -m1 -oP '(^|[[:space:]])PlexOnlineToken="\K[^"]+' "$file" 2> /dev/null | head -n 1)"
	[[ -n $token ]] || return 1
	printf '%s\n' "$token"
}

# True when Plex's settings hold a token. Prints nothing.
_media_plex_has_token() {
	_media_plex_token > /dev/null 2>&1
}

# Print the address Seerr is given for a media server: this user's subnet address when
# _resolve_subnet_ip found one, else 127.0.0.1
_media_host() {
	_normalize_bind_host ""
}

# Print the status and the address a redirect names, as "<status> <address>", for one request that
# follows no redirect. "000 " without an answer.  $1 = the address to ask
_media_probe() {
	curl -s -o /dev/null --noproxy '*' --max-time 5 -w '%{http_code} %{redirect_url}' "$1" 2> /dev/null
}

# Print the base path a media server is served under, and an empty line for none. Jellyfin and Emby
# answer /System/Info/Public without a sign-in. A server with a base path redirects that request to
# the same path under it, which names the base path. One that does neither is asked under
# /<user>/<app>, where the host puts it. Status 1, printing nothing, when no answer can be used.
# $1 = jellyfin | emby  $2 = its port
_media_base_path() {
	local app="$1" port="$2" probe="/System/Info/Public" root answer status target guess
	[[ $port =~ ^[0-9]+$ ]] || return 1
	root="http://$(_media_host):$port"
	answer="$(_media_probe "$root$probe")"
	status="${answer%% *}"
	target="${answer#* }"
	if [[ $status == "200" ]]; then
		printf '\n'
		return 0
	fi
	if [[ $status == 3?? && $target == *"$probe" ]]; then
		# Only the path counts: the address may name the host as the web server in front knows it
		target="${target%"$probe"}"
		if [[ $target == *://* ]]; then
			target="${target#*://}"
			if [[ $target == */* ]]; then
				target="/${target#*/}"
			else
				target=""
			fi
		fi
		_normalize_url_base "$target"
		return 0
	fi
	guess="/$(whoami)/$app"
	answer="$(_media_probe "$root$guess$probe")"
	[[ ${answer%% *} == "200" ]] || return 1
	printf '%s\n' "$guess"
}

# Print the address at which a browser reaches Jellyfin or Emby: https://<this host>/<user>/<app>,
# where the host's web server puts it. Seerr makes its links to a film or a show from the address
# it is given for a browser, and without one from the address it asks the server at itself, which
# is inside the host and opens in no browser. Only an address that answers as the same server
# counts: /System/Info/Public needs no sign-in and names the server's Id, which Seerr stored when
# it was signed in to. An error page, a redirect and another server's answer do not count. Status
# 1, printing nothing, without such an address, without the Id and without the name of the host.
# $1 = jellyfin | emby  $2 = the server's Id, as Seerr stored it
_media_external_url() {
	local app="$1" id="$2" host="" url answer
	[[ -n $id ]] || return 1
	host="$(hostname -f 2> /dev/null)" || return 1
	# The name becomes part of an address that Seerr keeps
	[[ $host =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
	url="https://$host/$(whoami)/$app"
	answer="$(curl -fs --noproxy '*' --max-time 5 "$url/System/Info/Public" 2> /dev/null)" || return 1
	printf '%s' "$answer" | jq -e --arg id "$id" 'type == "object" and .Id == $id' > /dev/null 2>&1 || return 1
	printf '%s\n' "$url"
}

# Give a Seerr that the sign-in of this run has just stored Jellyfin or Emby in the address of that
# server for a browser (_media_external_url), within the session of the sign-in. Seerr has written
# the server's Id into its settings by the time it answers the sign-in. An address that the
# settings hold already is kept, and without an address that answers as this server nothing is
# sent. A Seerr that does not take the address is set up all the same: that is a warning, which
# names the address and where it is typed in. Always status 0. Needs _detect and MEDIA_JAR.
# $1 = jellyfin | emby
_media_external_signin() {
	local app="$1" file="${DET_DATA_DIR:-$CONFIG_DIR}/settings.json" id="" url name
	name="$(_media_name "$app")"
	id="$(jq -r 'if (.jellyfin.externalHostname // "") == "" then .jellyfin.serverId // "" else "" end
		| if type == "string" then . else "" end' "$file" 2> /dev/null)" || return 0
	url="$(_media_external_url "$app" "$id")" || return 0
	_media_api POST /settings/jellyfin < <(jq -cn --arg url "$url" '{externalHostname: $url}')
	[[ $HTTP_CODE == "200" ]] \
		|| _warn "Seerr did not take the address of $name for a browser ($(_media_reply_said))" \
			"Its links to a film or a show open at the address Seerr asks $name at, which no browser reaches. Type $url into Seerr's settings, under $name: External URL."
	return 0
}

# Print the name to offer for the sign-in to Jellyfin or Emby. A Jellyfin that the host set up has
# one user, whose name its database holds: that name when sqlite3 is there and the database names
# exactly one user. In every other case the account's own name, which is what the host uses.
# sqlite3 is told to read no start file, to ask nothing and how to print the names, as for the
# count of Seerr's users: the user's own ~/.sqliterc can turn headers on or choose another layout,
# and the name would be read with that around it.
# $1 = jellyfin | emby
_media_default_user() {
	local db="$HOME/.jellyfin/config/data/jellyfin.db" users=""
	if [[ $1 == "jellyfin" && -f $db ]] && command -v sqlite3 > /dev/null 2>&1; then
		users="$(sqlite3 -batch -init /dev/null -noheader -list -readonly "$db" 'select Username from Users' 2> /dev/null)"
		users="$(printf '%s\n' "$users" | tr -d '\r' | grep -v '^[[:space:]]*$')"
		if [[ -n $users && $users != *$'\n'* ]]; then
			printf '%s\n' "$users"
			return 0
		fi
	fi
	whoami
}

# True when Seerr uses data in the app folder that a change would carry over, all of which can be
# read: an existing setup. Prints nothing. Needs _detect.
_media_existing_in_use() {
	[[ $DET_LEGACY_HAS_DATA == "1" && $DET_DATA_KIND == "legacy" && -z $DET_UNREADABLE ]]
}

# Set MEDIA_HAS_EXISTING and MEDIA_EXISTING_SET_UP. Data in the app folder counts as an existing setup
# only where a change would carry it over: Seerr uses it, and all of it can be read. Data that lies
# there unused is set aside whatever is chosen. The choice to set it aside goes back to its default
# once there is nothing left to choose about. Needs _detect.
_media_existing_detect() {
	local file="$LEGACY_CONFIG_DIR/settings.json"
	MEDIA_HAS_EXISTING=0 MEDIA_EXISTING_SET_UP=0
	if _media_existing_in_use; then
		MEDIA_HAS_EXISTING=1
	else
		MEDIA_USE_EXISTING=1
	fi
	if _settings_valid "$file" && _settings_set_up "$file"; then
		MEDIA_EXISTING_SET_UP=1
	fi
	return 0
}

# Print the media server that one of Seerr's numbers stands for, and nothing for "not configured" (4)
# or anything else.  $1 = the number
_media_server_of_type() {
	case "$1" in
		1) printf 'plex\n' ;;
		2) printf 'jellyfin\n' ;;
		3) printf 'emby\n' ;;
	esac
}

# Set MEDIA_SEERR_SET_UP and MEDIA_SEERR_SERVER. Seerr itself is asked first, and only its yes or no
# counts: an error reply says nothing about the setup. Only this user's Seerr is asked. While Seerr
# is down another account of the host can listen on its port, and a "set up" from there would have
# the API keys of the apps written for a Seerr that anybody can still become the administrator of.
# So the listener is looked at before each request (_media_seerr_listens: one systemctl and one ss),
# and no request is made to any other program. Without an answer of Seerr's own, as while it is
# stopped, the settings of the data folder in use decide. A Seerr without settings is not set up.
# Broken settings, and a data folder this script does not manage, leave it unknown. Always succeeds
# and prints nothing. Needs _detect.  $1 = how many times to ask Seerr, two seconds apart (default
# 1): a Seerr that is starting is waited for, and one whose service does not run is not
_media_seerr_state() {
	local tries="${1:-1}" attempt url file
	MEDIA_SEERR_SET_UP="unknown" MEDIA_SEERR_SERVER=""
	[[ $tries =~ ^[1-9][0-9]*$ ]] || tries=1
	if [[ $DET_PORT =~ ^[0-9]+$ ]]; then
		url="$(_seerr_url)/api/v1/settings/public"
		for ((attempt = 1; attempt <= tries; attempt++)); do
			[[ $attempt -eq 1 ]] || sleep 2
			if ! _media_seerr_listens; then
				# Waiting helps only while Seerr is starting. A service that neither runs nor is
				# being started has no Seerr that could listen two seconds later.
				[[ $attempt -ge $tries ]] || _txn_unit_running seerr || break
				continue
			fi
			_chk_fetch --noproxy '*' --max-time 3 "$url"
			[[ $HTTP_CODE == "200" ]] || continue
			if jq -e '.initialized == true' <<< "$HTTP_BODY" > /dev/null 2>&1; then
				MEDIA_SEERR_SET_UP=1
			elif jq -e '.initialized == false' <<< "$HTTP_BODY" > /dev/null 2>&1; then
				MEDIA_SEERR_SET_UP=0
			else
				continue
			fi
			MEDIA_SEERR_SERVER="$(_media_server_of_type "$(jq -r '.mediaServerType // empty' <<< "$HTTP_BODY" 2> /dev/null)")"
			return 0
		done
	fi

	case "$DET_DATA_KIND" in
		none)
			MEDIA_SEERR_SET_UP=0
			return 0
			;;
		home | legacy) ;;
		*) return 0 ;;
	esac
	file="$DET_DATA_DIR/settings.json"
	if [[ ! -e $file ]]; then
		MEDIA_SEERR_SET_UP=0
	elif _settings_valid "$file"; then
		MEDIA_SEERR_SET_UP=0
		! _settings_set_up "$file" || MEDIA_SEERR_SET_UP=1
		MEDIA_SEERR_SERVER="$(_media_server_of_type "$(jq -r '.main.mediaServerType // empty' "$file" 2> /dev/null)")"
	fi
	return 0
}

# True when Seerr can be signed in with what is chosen: the server is ready, and Plex's token can be
# read, or there is a name and a password for Jellyfin or Emby. Prints nothing.
_media_signin_ready() {
	case "$MEDIA_CHOICE" in
		plex) [[ $MEDIA_PLEX == "ready" ]] && _media_plex_has_token ;;
		jellyfin | emby)
			[[ "$(_media_state "$MEDIA_CHOICE")" == "ready" && -n $MEDIA_USER && -n $MEDIA_PASSWORD ]]
			;;
		*) return 1 ;;
	esac
}

# True while the password that the chosen server refused has not been typed again: it was emptied,
# and Jellyfin or Emby is still the server that is chosen. Prints nothing.
_media_password_was_refused() {
	case "$MEDIA_CHOICE" in
		jellyfin | emby) [[ -z $MEDIA_PASSWORD && $MEDIA_PASSWORD_REFUSED == "$MEDIA_CHOICE" ]] ;;
		*) return 1 ;;
	esac
}

# True when the Seerr in use will be set aside for an empty one, so that what it reports does not
# count for what comes after the change
_media_replaces_existing() {
	[[ $MEDIA_HAS_EXISTING == "1" && $MEDIA_USE_EXISTING == "0" ]]
}

# The same, worked out from the install as _detect found it: for where _media_existing_detect has
# not run for it, as in a check and before an action has looked. Needs _detect.
_media_replaces_existing_now() {
	[[ $MEDIA_USE_EXISTING == "0" ]] && _media_existing_in_use
}

# End an action that does not build when the existing setup is to be set aside. Such an action is
# about the Seerr in use, and only a build puts an empty Seerr in its place. Called before anything
# is asked or touched. Needs _detect.
_media_refuse_replacing() {
	_media_existing_detect
	! _media_replaces_existing \
		|| _fail "\"Use the existing setup\" is not ticked under \"Media Server\", so the setup in $LEGACY_CONFIG_DIR is to be set aside. \"Reinstall / Update\" does that, as it builds Seerr anew: run it, or tick the choice again. Nothing was changed."
}

# True when the apps may be linked: Seerr holds their keys only once it has an administrator. So
# either a sign-in is ready, which makes one, or Seerr is set up and stays in use. A Seerr whose state
# is unknown never allows it.
_media_links_allowed() {
	_media_signin_ready || { [[ $MEDIA_SEERR_SET_UP == "1" ]] && ! _media_replaces_existing; }
}

# Print a media server's name as it is written for the user, and nothing for anything else
# $1 = plex | jellyfin | emby
_media_name() {
	case "$1" in
		plex) printf 'Plex\n' ;;
		jellyfin) printf 'Jellyfin\n' ;;
		emby) printf 'Emby\n' ;;
	esac
}

# Set MEDIA_LABEL_NAME, MEDIA_LABEL_TEXT and MEDIA_LABEL_OK: what the menu's row "Media Server" says.
# An existing setup that is used comes first, then a Seerr that is set up, then the server chosen.
# Where the apps wait, the text says why, as that is where a missing "Auto-Configure Apps" is looked
# for. A password that the chosen server refused was emptied, and is said to be refused until it is
# typed again. The name, two spaces and the text are never more than 48 columns.
_media_menu_label() {
	local app name="" text="" ok=0 refused="password refused: type it again"
	if [[ $MEDIA_HAS_EXISTING == "1" && $MEDIA_USE_EXISTING == "1" ]]; then
		name="Existing setup"
		if [[ $MEDIA_EXISTING_SET_UP == "1" ]]; then
			text="kept: Seerr is set up there" ok=1
		elif _media_signin_ready; then
			text="not finished: $(_media_name "$MEDIA_CHOICE") signs in" ok=1
		elif _media_password_was_refused; then
			text="$refused"
		else
			text="not finished: apps wait for you"
		fi
	elif [[ $MEDIA_SEERR_SET_UP == "1" ]] && ! _media_replaces_existing; then
		name="$(_media_name "$MEDIA_SEERR_SERVER")"
		text="Seerr is set up" ok=1
	else
		name="$(_media_name "$MEDIA_CHOICE")"
		case "$MEDIA_CHOICE" in
			plex)
				text="no token found: apps wait for your setup"
				! _media_signin_ready || text="signs in by itself" ok=1
				;;
			jellyfin | emby)
				text="no password: apps wait for your setup"
				! _media_password_was_refused || text="$refused"
				! _media_signin_ready || text="signs in with your password" ok=1
				;;
			*)
				text="none found: apps wait for your setup"
				((${#MEDIA_APPS[@]} == 0)) || text="none running: apps wait for your setup"
				for app in "${MEDIA_APPS[@]}"; do
					[[ "$(_media_state "$app")" != "ready" ]] || text="none chosen: apps wait for your setup"
				done
				;;
		esac
	fi
	MEDIA_LABEL_NAME="$name" MEDIA_LABEL_TEXT="$text" MEDIA_LABEL_OK="$ok"
	return 0
}

# A field of text on a screen that reads its keys with _read_key: the name and the password of
# Jellyfin and Emby are typed into one. The text is bytes and nothing more. It is counted and cut as
# UTF-8 whatever the locale is, as the C locale hands over a character of several bytes one byte at a
# time: a byte from \x80 to \xbf carries on the character before it and is no character of its own.

# The most bytes a field takes
readonly FIELD_MAX=1024

# Apply KEY to the text of a field. Backspace takes the last character away and Ctrl-U all of them;
# a character that was typed is added at the end; every other key is left to the screen. Status 0
# when the text changed, 1 when it did not.
# $1 = the name of the variable that holds the text
_field_edit() {
	local -n field_text="$1"
	local LC_ALL=C field_key="$KEY" field_rest=""
	case "$field_key" in
		"") return 1 ;;
		$'\x7f' | $'\b')
			[[ -n $field_text ]] || return 1
			while [[ ${#field_text} -gt 1 && ${field_text: -1} == [$'\x80'-$'\xbf'] ]]; do
				field_text="${field_text%?}"
			done
			field_text="${field_text%?}"
			return 0
			;;
		$'\x15')
			[[ -n $field_text ]] || return 1
			field_text=""
			return 0
			;;
		[$'\x01'-$'\x1f']) return 1 ;;
		?) ;;
		*)
			# Several bytes: the name of a key, unless they are one character of UTF-8
			field_rest="${field_key:1}"
			[[ ${field_key:0:1} == [$'\xc0'-$'\xff'] && -z ${field_rest//[$'\x80'-$'\xbf']/} ]] || return 1
			;;
	esac
	((${#field_text} + ${#field_key} <= FIELD_MAX)) || return 1
	field_text+="$field_key"
	return 0
}

# Print how many characters a text has
# $1 = the text
_field_length() {
	local LC_ALL=C text="$1"
	text="${text//[$'\x80'-$'\xbf']/}"
	printf '%d\n' "${#text}"
}

# Print what a field shows of its text, without a newline: the text, or one dot for each character
# of a text that must not be read. A text longer than the room shows its end, where the typing is.
# Each character counts as one column.
# $1 = the text, $2 = the columns there are, $3 = 1 to hide the text
_field_shown() {
	local LC_ALL=C text="$1" room="$2" hidden="${3:-0}" length=0 at=0 seen=0 dots=""
	[[ $room =~ ^[0-9]+$ ]] && ((room > 0)) || return 0
	length="$(_field_length "$text")"
	if [[ $hidden == "1" ]]; then
		((length <= room)) || length="$room"
		printf -v dots '%*s' "$length" ""
		printf '%s' "${dots// /$G_DOT}"
		return 0
	fi
	if ((length > room)); then
		# Back from the end to the first byte of the character that is the room's first
		at=${#text}
		while ((at > 0 && seen < room)); do
			at=$((at - 1))
			[[ ${text:at:1} == [$'\x80'-$'\xbf'] ]] || seen=$((seen + 1))
		done
		text="${text:at}"
	fi
	printf '%s' "$text"
}

# The mark of the place the typing goes to in a field: one column in reverse, which leaves the
# colours around it as they are
readonly FIELD_CURSOR=$'\033[7m \033[27m'

# The terminal's modes as a screen with a field found them: "" while they are not changed
FIELD_TTY=""

# A key is read with the terminal's echo off, but between two keys bash puts the terminal back: it
# echoes again and hands over whole lines only. What is typed or pasted while the screen is drawn
# would be shown as it is, a password too; the terminal itself would act on Backspace, Ctrl-U and
# Ctrl-R; and text that waits could not be told from none. So a screen with a field keeps the echo
# off and takes every key as it comes for as long as it is shown. Only at a terminal. A run that is
# interrupted there puts the modes back as it ends (_tty_restore).
_field_tty_enter() {
	FIELD_TTY=""
	_keys_from_terminal || return 0
	FIELD_TTY="$(stty -g 2> /dev/null)" || FIELD_TTY=""
	[[ -n $FIELD_TTY ]] || return 0
	stty -echo -icanon min 1 time 0 2> /dev/null || true
}

# Put the terminal's modes back as _field_tty_enter found them
_field_tty_leave() {
	[[ -n $FIELD_TTY ]] || return 0
	stty "$FIELD_TTY" 2> /dev/null || true
	FIELD_TTY=""
}

# One row of the screen for the media server that something is chosen on: a mark, a name and what
# there is to say of it. The highlighted row is drawn as the menu draws its highlighted action.
# $1 = 1 for the highlighted row  $2 = the colour of the mark  $3 = the mark, three columns wide
# $4 = the colour of the name  $5 = the name  $6 = the colour of what is said of it  $7 = that
_media_option_row() {
	if [[ $1 -eq 1 ]]; then
		printf '  %b %b%s%b %b%s %b%-24s%b%-44s %b\033[K\n' \
			"$C_ROW_BG" "$C_CYAN" "$G_PTR" "$C_ROW_BG" "$2" "$3" "$4" "$5" "$6" "$7" "$C_RESET"
	else
		printf '     %b%s%b %b%-24s%b%b%s%b\033[K\n' \
			"$2" "$3" "$C_RESET" "$4" "$5" "$C_RESET" "$6" "$7" "$C_RESET"
	fi
	GAP_OPEN=0
}

# One field of that screen: its label and what it shows of its text. The highlighted field has the
# mark of the typing behind its text, and is filled out to the columns it has.
# $1 = 1 for the highlighted field  $2 = the label  $3 = the text  $4 = 1 to hide the text
# $5 = the columns the field has
_media_field_row() {
	local shown="" fill=0 pad=""
	shown="$(_field_shown "$3" "$5" "$4")"
	if [[ $1 -eq 1 ]]; then
		fill=$(($5 - $(_field_length "$shown")))
		((fill >= 0)) || fill=0
		printf -v pad '%*s' "$fill" ""
		printf '  %b %b%s%b %b%-11s%s%s%s %b\033[K\n' \
			"$C_ROW_BG" "$C_CYAN" "$G_PTR" "$C_ROW_BG" "$C_TEXT" "$2" "$shown" "$FIELD_CURSOR" "$pad" "$C_RESET"
	else
		printf '     %b%-11s%b%b%s%b\033[K\n' "$C_MUTED" "$2" "$C_RESET" "$C_TEXT" "$shown" "$C_RESET"
	fi
	GAP_OPEN=0
}

# The boxes of that screen: what will happen with what is chosen, and what is missing for it.
# While the existing setup is to be set aside, the box also says which actions do that and which two
# are off the menu until then. The screen has 24 rows at its largest, so that is no box of its own:
# it is the last text of the box that is shown anyway, and where there would be two boxes, the one
# of what is missing says all of it.
# $1 = 1 when nothing on the screen is used, as Seerr is set up and stays in use  $2 = the server
# that is chosen, or none  $3 = 1 when there is a name and a password  $4 = 1 while the existing
# setup is to be set aside  $5 = 1 when the password is missing because the server refused it
_media_option_boxes() {
	local settled="$1" choice="$2" complete="$3" replaces="${4:-0}" refused="${5:-0}" app could=0
	local box_will="" box_lacks=""
	# What is said of an existing setup that is to be set aside, as the last text of a box
	local -a box_last=()
	if [[ $settled -eq 1 ]]; then
		_admonition info -- \
			"Seerr is set up already, so no sign-in is made and nothing chosen here is used."
		return 0
	fi
	[[ $replaces -ne 1 ]] || box_last=(
		'"Install Seerr" or "Reinstall / Update" replaces the existing setup. Until one of them has run, "Configure Subpath Proxy" and "Auto-Configure Apps Now" are off the menu.'
	)
	if ((${#MEDIA_APPS[@]} == 0)); then
		_admonition danger -- \
			"No media server was found on this account (Plex, Jellyfin or Emby), so this script cannot set Seerr up. Install still works: set Seerr up in your browser, and the apps are linked after that." \
			${box_last[@]+"${box_last[@]}"}
		return 0
	fi
	case "$choice" in
		plex)
			if _media_plex_has_token; then
				_admonition info -- \
					"Plex will be used to sign in to Seerr, with the account your Plex server is claimed by. Nothing is asked." \
					${box_last[@]+"${box_last[@]}"}
			else
				_admonition danger -- \
					"Plex's account token was not found in ~/.plex/config/Preferences.xml, so this script cannot sign in. The apps are linked only once you have completed Seerr's setup yourself." \
					${box_last[@]+"${box_last[@]}"}
			fi
			;;
		jellyfin | emby)
			box_will="$(_media_name "$choice") will be used to sign in to Seerr. Type the name and password of one of its administrators: used once, kept in memory for this run only, never written anywhere."
			box_lacks="Seerr cannot be set up by this script without the password. The apps are linked only once you have completed Seerr's setup yourself."
			[[ $refused -ne 1 ]] \
				|| box_lacks="$(_media_name "$choice") did not accept the name or the password, and the password was forgotten. Type it again, or this script cannot set Seerr up."
			if [[ $complete -eq 1 ]]; then
				_admonition notice -- "$box_will" ${box_last[@]+"${box_last[@]}"}
			elif [[ $replaces -eq 1 ]]; then
				_admonition danger -- "$box_will" "$box_lacks" "${box_last[@]}"
			else
				_admonition notice -- "$box_will"
				_admonition danger -- "$box_lacks"
			fi
			;;
		*)
			for app in "${MEDIA_APPS[@]}"; do
				[[ "$(_media_state "$app")" != "ready" ]] || could=1
			done
			if [[ $could -eq 1 ]]; then
				_admonition danger -- \
					"No media server is chosen, so this script does not sign in. Set Seerr up in your browser: the apps are linked only after that." \
					${box_last[@]+"${box_last[@]}"}
			else
				_admonition danger -- \
					"No media server is running, so this script cannot sign in. Start one in the panel and open this screen again, or set Seerr up yourself." \
					${box_last[@]+"${box_last[@]}"}
			fi
			;;
	esac
}

# Ask which media server Seerr is signed in with, and for the name and the password that Jellyfin
# and Emby need. Each time it opens the host is asked again what there is (_media_detect). The rows,
# from the top: the existing setup, where there is one, with its tick; each server the host has for
# this user, of which one or none is chosen; and the name and the password, while Jellyfin or Emby
# is chosen. A server that does not run cannot be chosen. While Seerr is set up and stays in use
# nothing here is used: no server can be chosen and nothing is asked, until the tick of an existing
# setup is taken away.
# Up, Down and Tab move the highlight; Space ticks, chooses, or switches the chosen server off; in
# a field every character is typed, Backspace takes one away and Ctrl-U all; Ctrl-R shows or hides
# the password. No letter is a command, as letters are typed.
# The screen works on copies. Enter sets MEDIA_CHOICE, MEDIA_USE_EXISTING, MEDIA_USER and
# MEDIA_PASSWORD, and MEDIA_CHOICE_BY_USER where a server could be chosen: where none could, "none"
# is not what the user chose. Status 1, with all of them left as they were, when the user cancels or
# the input ends (a dropped session). It prints to its standard output alone: nothing of it, and
# nothing that is typed, goes to the log or into the record of an action.
# Needs MEDIA_HAS_EXISTING, MEDIA_EXISTING_SET_UP and MEDIA_SEERR_SET_UP.
_media_options() {
	local choice="none" use_existing=1 user="" password=""
	local shown=0 entered=0 placed=0 settled=0 with_fields=0 complete=0 changed=0 typed=0
	local offered="" focus="" app="" mark="" detail="" on=0 room=0 at=0 count=0 i=0 replaces=0 refused=0
	local -a stops=()

	_media_detect
	choice="$MEDIA_CHOICE" use_existing=1
	[[ $MEDIA_USE_EXISTING != "0" ]] || use_existing=0
	user="$MEDIA_USER" password="$MEDIA_PASSWORD"

	_screen_enter
	_field_tty_enter
	_discard_typed
	while true; do
		# What the screen is in, by what is chosen now
		settled=0
		if [[ $MEDIA_SEERR_SET_UP == "1" ]] && [[ $MEDIA_HAS_EXISTING != "1" || $use_existing -eq 1 ]]; then
			settled=1
		fi
		with_fields=0
		[[ $settled -eq 1 ]] || [[ $choice != "jellyfin" && $choice != "emby" ]] || with_fields=1
		if [[ $with_fields -eq 1 ]]; then
			# The server has just become the chosen one: an empty name is filled in
			if [[ $offered != "$choice" ]]; then
				offered="$choice"
				[[ -n $user ]] || user="$(_media_default_user "$choice")"
			fi
		else
			# A password that was shown is hidden again when its field comes back
			offered="" shown=0
		fi
		complete=0
		[[ -z $user || -z $password ]] || complete=1

		# The stops of the highlight, from the top
		stops=()
		[[ $MEDIA_HAS_EXISTING != "1" ]] || stops+=("existing")
		if [[ $settled -eq 0 ]]; then
			for app in ${MEDIA_APPS[@]+"${MEDIA_APPS[@]}"}; do
				[[ "$(_media_state "$app")" != "ready" ]] || stops+=("$app")
			done
		fi
		[[ $with_fields -eq 0 ]] || stops+=("user" "password")
		count=${#stops[@]}
		# As the screen opens the highlight is where the next key is most likely meant for: the
		# password that is missing, else the server that is chosen. One that is on no stop goes to
		# the first.
		if [[ $placed -eq 0 ]]; then
			placed=1
			focus="$choice"
			[[ $with_fields -eq 0 || -n $password ]] || focus="password"
		fi
		at=-1
		for ((i = 0; i < count; i++)); do
			[[ ${stops[$i]} != "$focus" ]] || at=$i
		done
		if ((at < 0)); then
			at=0 focus="${stops[0]:-}"
		fi

		# Drawn over the last drawing, whatever rows that had: each row is erased behind what it
		# shows, and what is left under the key bar is erased after it
		printf '\033[H'
		GAP_OPEN=0
		_gap
		printf '  %b%s%b\033[K\n' "$C_TEXT" \
			"Seerr's first sign-in becomes its administrator. This script makes it, once." "$C_RESET"
		GAP_OPEN=0
		_gap
		if [[ $MEDIA_HAS_EXISTING == "1" || ${#MEDIA_APPS[@]} -gt 0 ]]; then
			printf '  %bSIGN IN WITH%b\033[K\n' "$C_MUTED" "$C_RESET"
			GAP_OPEN=0
		fi
		if [[ $MEDIA_HAS_EXISTING == "1" ]]; then
			detail="its setup was never finished"
			[[ $MEDIA_EXISTING_SET_UP != "1" ]] || detail="Seerr is set up there"
			# shellcheck disable=SC2088 # text for the user, not a path to expand
			detail="~/seerr/config: $detail"
			on=0
			[[ $focus != "existing" ]] || on=1
			if [[ $use_existing -eq 1 ]]; then
				_media_option_row "$on" "$C_GREEN" "[x]" "$C_BOLD$C_TEXT" "Use the existing setup" "$C_CYAN" "$detail"
			else
				_media_option_row "$on" "$C_MUTED" "[ ]" "$C_TEXT" "Use the existing setup" "$C_MUTED" "$detail"
			fi
		fi
		for app in ${MEDIA_APPS[@]+"${MEDIA_APPS[@]}"}; do
			mark=" $G_RING "
			[[ $choice != "$app" ]] || mark=" $G_DOT "
			if [[ "$(_media_state "$app")" != "ready" ]]; then
				_media_option_row 0 "$C_MUTED" "$mark" "$C_MUTED" "$(_media_name "$app")" \
					"$C_MUTED" "installed, not running: start it in the panel"
				continue
			fi
			# The host can change the port during a day: read for each drawing
			detail="$(_media_lock_port "$app")"
			detail="port ${detail:-not known}"
			on=0
			[[ $focus != "$app" ]] || on=1
			if [[ $settled -eq 1 ]]; then
				_media_option_row 0 "$C_MUTED" "$mark" "$C_MUTED" "$(_media_name "$app")" "$C_MUTED" "$detail"
			elif [[ $choice == "$app" ]]; then
				_media_option_row "$on" "$C_GREEN" "$mark" "$C_BOLD$C_TEXT" "$(_media_name "$app")" "$C_CYAN" "$detail"
			else
				_media_option_row "$on" "$C_MUTED" "$mark" "$C_TEXT" "$(_media_name "$app")" "$C_MUTED" "$detail"
			fi
		done
		if [[ $with_fields -eq 1 ]]; then
			# What is left of the terminal's columns behind the label, short of the last one, and
			# no more than a name or a password is likely to take
			room=$(($(_term_size cols) - 19))
			((room <= 40)) || room=40
			((room >= 1)) || room=1
			_gap
			on=0
			[[ $focus != "user" ]] || on=1
			_media_field_row "$on" "User name" "$user" 0 "$room"
			on=0
			[[ $focus != "password" ]] || on=1
			_media_field_row "$on" "Password" "$password" "$((1 - shown))" "$room"
		fi
		# By what is ticked and typed now, as all that is drawn
		replaces=0
		[[ $MEDIA_HAS_EXISTING != "1" || $use_existing -eq 1 ]] || replaces=1
		refused=0
		[[ -n $password || $choice != "$MEDIA_PASSWORD_REFUSED" ]] || refused=1
		_media_option_boxes "$settled" "$choice" "$complete" "$replaces" "$refused"

		# The key bar: the last row, left without a newline. It names the keys that do something.
		printf '  '
		((count < 2)) || printf '%b %s %b %bMove%b  ' "$C_KEY" "$G_UD" "$C_RESET" "$C_MUTED" "$C_RESET"
		((count == 0)) || printf '%b Space %b %bChoose%b  ' "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
		if [[ $with_fields -eq 1 ]]; then
			detail="Show"
			[[ $shown -eq 0 ]] || detail="Hide"
			printf '%b ^R %b %b%s%b  %b ^U %b %bClear%b  ' "$C_KEY" "$C_RESET" "$C_MUTED" "$detail" "$C_RESET" \
				"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
		fi
		printf '%b Enter %b %bKeep%b  %b Esc %b %bCancel%b\033[K\033[J' \
			"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"

		# Keys are read until one changes what is drawn: a key that does nothing here, and the arrow
		# keys a mouse wheel sends once the highlight is at an end, draw nothing. After a key that
		# changed a field, keys that wait already are taken before anything is drawn: pasted text
		# comes as many keys at once, and is drawn once.
		changed=0 typed=0
		while [[ $changed -eq 0 ]] || { [[ $typed -eq 1 ]] && read -r -t 0; }; do
			# Input closed (dropped session, no terminal): cancelled, as by Esc
			_read_key || break 2
			typed=0
			case "$KEY" in
				enter)
					entered=1
					break 2
					;;
				esc) break 2 ;;
				up)
					if ((at > 0)); then
						at=$((at - 1)) changed=1
						focus="${stops[$at]}"
					fi
					;;
				down)
					if ((at < count - 1)); then
						at=$((at + 1)) changed=1
						focus="${stops[$at]}"
					fi
					;;
				$'\t')
					# Round, from the last stop to the first
					if ((count > 1)); then
						at=$(((at + 1) % count)) changed=1
						focus="${stops[$at]}"
					fi
					;;
				$'\x12')
					if [[ $with_fields -eq 1 ]]; then
						shown=$((1 - shown)) changed=1
					fi
					;;
				*)
					case "$focus" in
						"") ;;
						user) ! _field_edit user || changed=1 typed=1 ;;
						password) ! _field_edit password || changed=1 typed=1 ;;
						*)
							# On a row only Space does something: the tick of the existing setup
							# is taken away or given back, and a server is chosen, or switched
							# off when it is the chosen one
							if [[ $KEY == " " ]]; then
								changed=1
								if [[ $focus == "existing" ]]; then
									use_existing=$((1 - use_existing))
								elif [[ $choice == "$focus" ]]; then
									choice="none"
								else
									choice="$focus"
								fi
							fi
							;;
					esac
					;;
			esac
		done
	done

	_field_tty_leave
	_screen_leave
	[[ $entered -eq 1 ]] || return 1
	MEDIA_CHOICE="$choice" MEDIA_USE_EXISTING="$use_existing"
	MEDIA_USER="$user" MEDIA_PASSWORD="$password"
	# A password that was refused is no longer spoken of once one was typed again and kept, or
	# another server or none was chosen
	[[ -z $password && $choice == "$MEDIA_PASSWORD_REFUSED" ]] || MEDIA_PASSWORD_REFUSED=""
	# With a server among the stops there was a choice to make, and this is it
	for app in ${stops[@]+"${stops[@]}"}; do
		[[ $app != "plex" && $app != "jellyfin" && $app != "emby" ]] || MEDIA_CHOICE_BY_USER=1
	done
	return 0
}

# The first sign-in. A Seerr that is not set up makes whoever signs in first its administrator, so
# the script signs in itself with the media server that was chosen, gives Seerr the server and its
# libraries, and tells Seerr that its setup is complete. The Plex token, the password and the session
# are secrets: each reaches jq in its environment and curl on standard input or in a file only the
# user can read, and none is ever on a command line, in the log or on the screen.

# Send one request to Seerr's API within the session of the sign-in. The body is read from standard
# input and sent as it is, so that a body with a secret is on no command line. An empty input is an
# empty body. A redirect is not followed: it would be sent the session. Sets HTTP_CODE (000 without
# an answer), HTTP_BODY and HTTP_EXIT, as _chk_fetch does. A reply can hold a token or an API key, so
# it is never printed and never written to the log. Once Seerr has signed the script in
# (MEDIA_SESSION is 1) every request carries the session of Seerr's administrator. Seerr can end
# after the sign-in, and another account can then listen on its port: so the listener is looked at
# again before each of these requests, and one that would reach any other program is not sent. It
# counts as not answered: HTTP_CODE 000. Needs MEDIA_JAR and _detect.
# $1 = the method  $2 = the path below /api/v1  stdin = the body
_media_api() {
	local reply
	if [[ $MEDIA_SESSION -eq 1 ]] && ! _media_seerr_listens; then
		# 7 is what curl says where nothing took the connection
		HTTP_EXIT=7 HTTP_CODE=000 HTTP_BODY=""
		return 0
	fi
	reply="$(curl -s --noproxy '*' --max-time 60 --request "$1" \
		--cookie "$MEDIA_JAR" --cookie-jar "$MEDIA_JAR" \
		--header 'Content-Type: application/json' --data-binary @- \
		-w '\n%{http_code}' "$(_seerr_url)/api/v1$2" 2> /dev/null)"
	HTTP_EXIT=$?
	HTTP_CODE="${reply##*$'\n'}"
	HTTP_BODY="${reply%$'\n'*}"
	# An answer that did not arrive whole is no answer
	[[ $HTTP_EXIT -eq 0 && $HTTP_CODE =~ ^[0-9]{3}$ ]] || HTTP_CODE=000
	[[ $HTTP_CODE != "000" ]] || HTTP_BODY=""
}

# Ask jq about Seerr's last reply, which reaches it through a pipe and is in no file on the way
# $@ = jq's arguments
_media_reply() {
	printf '%s' "$HTTP_BODY" | jq "$@" 2> /dev/null
}

# Print what may be shown of a reply that was not the one hoped for: its HTTP code and, where it has
# one, its "message" as one line of 200 characters at the most. Nothing else of a reply is shown.
# The message is somebody else's text: every control character in it and every character that only
# steers how text is laid out is made a space first, so that it cannot give the terminal a command
# or turn the line around.
_media_reply_said() {
	local message=""
	message="$(_media_reply -r 'if type == "object" and (.message | type) == "string"
		then .message | gsub("[\\p{Cc}\\p{Cf}]+"; " ") | gsub("  +"; " ") | sub("^ "; "") | sub(" $"; "") | .[0:200]
		else empty end')"
	printf 'HTTP %s%s\n' "$HTTP_CODE" "${message:+: $message}"
}

# True when the program that listens on Seerr's port is this user's Seerr. While Seerr is down, as
# during a build, another account of the host can listen on that port and would be sent whatever a
# sign-in sends. ss names the process of a listener only to the account that owns it, and Seerr is
# the main process of its service. So every listener on the port has to be named and has to be that
# process. A listener without a name, any other process, a service without a process and a list
# that cannot be read all fail this. A process of this same account could carry ",pid=<number>
# in its own name and so be read as Seerr's: that is no way in, as this account owns Seerr and its
# data anyway. Only the listeners that a request to Seerr can reach count (_media_seerr_listeners).
# What it read of them is left in MEDIA_SEERR_LISTENERS and MEDIA_SEERR_LISTENERS_READ, so that
# whoever says why this failed speaks of the same listeners and does not read them a second time.
# Prints nothing. Needs _detect.
_media_seerr_listens() {
	local out main="" rest listed listeners=0
	local entry='\("[^"]*",pid=([0-9]+)(.*)$'
	MEDIA_SEERR_LISTENERS="" MEDIA_SEERR_LISTENERS_READ=""
	[[ $DET_PORT =~ ^[0-9]+$ ]] || return 1
	main="$(systemctl --user show --property=MainPID --value seerr.service 2> /dev/null)"
	[[ $main =~ ^[1-9][0-9]*$ ]] || return 1
	if ! out="$(_media_seerr_listeners)"; then
		MEDIA_SEERR_LISTENERS_READ=0
		return 1
	fi
	MEDIA_SEERR_LISTENERS="$out" MEDIA_SEERR_LISTENERS_READ=1
	[[ -n $out ]] || return 1

	while read -r _ rest; do
		listed=0
		while [[ $rest =~ $entry ]]; do
			[[ ${BASH_REMATCH[1]} == "$main" ]] || return 1
			rest="${BASH_REMATCH[2]}" listed=1
		done
		[[ $listed -eq 1 ]] || return 1
		listeners=$((listeners + 1))
	done <<< "$out"
	[[ $listeners -gt 0 ]]
}

# Print one line for each listener that a request to Seerr can reach: "listener", and behind it what
# ss names of its processes, which is nothing for a listener of another account. Those on the
# address Seerr is asked at (_seerr_url) and those on every address count. The same port number at
# another address is another door, which nothing here knocks at. ss writes an address as 10.0.0.5 or
# [::1], with %<interface> behind one that is bound to an interface, and an IPv4 address that is
# listened on through IPv6 as [::ffff:10.0.0.5]. Where Seerr is not asked at one IPv4 address
# written the way ss writes it (a name, an IPv6 address, an address that stands for every address)
# every listener on the port counts. Status 1, printing nothing, where the port is not known or the
# list cannot be read. Needs _detect.
_media_seerr_listeners() {
	local out local_address address asked rest
	[[ $DET_PORT =~ ^[0-9]+$ ]] || return 1
	out="$(ss -Hltnp 2> /dev/null)" || return 1
	# Empty for "every listener counts"
	asked="$(_seerr_asked_ipv4)"

	while read -r _ _ _ local_address _ rest; do
		[[ ${local_address##*:} == "$DET_PORT" ]] || continue
		address="${local_address%:*}"
		address="${address//[\[\]]/}"
		address="${address%%\%*}"
		address="${address#::ffff:}"
		if [[ -n $asked ]]; then
			case "$address" in
				"$asked" | "*" | "0.0.0.0" | "::") ;;
				*) continue ;;
			esac
		fi
		printf 'listener %s\n' "$rest"
	done <<< "$out"
	return 0
}

# Print the port the host gives a media server now, as a number that JSON takes. Status 1, printing
# nothing, without one.  $1 = plex | jellyfin | emby
_media_port_now() {
	local port
	port="$(_media_lock_port "$1")"
	[[ $port =~ ^0*([0-9]{1,5})$ ]] || return 1
	printf '%s\n' "$((10#${BASH_REMATCH[1]}))"
}

# Print the body of the sign-in with Plex. The token reaches jq in its environment.
_media_plex_body() {
	local token
	token="$(_media_plex_token)" || return 1
	JQ_TOKEN="$token" jq -cn '{authToken: env.JQ_TOKEN}'
}

# Print the body of the sign-in with Jellyfin or Emby. The name and the password reach jq in its
# environment. Seerr stores the server's address at the first sign-in that works. From then on it
# refuses a sign-in that names an address, and is sent what its own sign-in page sends.
# $1 = jellyfin | emby  $2 = the server's port, "" when Seerr has the address already
# $3 = the server's base path
_media_jellyfin_body() {
	local type=2
	[[ $1 != "emby" ]] || type=3
	if [[ -z $2 ]]; then
		JQ_USER="$MEDIA_USER" JQ_PASSWORD="$MEDIA_PASSWORD" jq -cn \
			'{username: env.JQ_USER, password: env.JQ_PASSWORD, email: env.JQ_USER}'
		return
	fi
	JQ_USER="$MEDIA_USER" JQ_PASSWORD="$MEDIA_PASSWORD" jq -cn \
		--arg host "$(_media_host)" --argjson port "$2" --arg base "$3" --argjson type "$type" \
		'{username: env.JQ_USER, password: env.JQ_PASSWORD, hostname: $host, port: $port,
		urlBase: $base, useSsl: false, serverType: $type, email: env.JQ_USER}'
}

# 1 for the sign-in that follows a restore which switched off the proxy of Seerr's network settings
# (_action_restore), and empty at any other time. Seerr makes that sign-in without the proxy: where
# it then does not reach the media server, the proxy is named as the likely cause.
MEDIA_PROXY_SWITCHED_OFF=""

# The one box of a sign-in that did not set Seerr up: what failed, what that leaves, and what to do.
# With a row about the proxy that a restore switched off (MEDIA_PROXY_SWITCHED_OFF) where what
# failed is Seerr reaching outward, which is what such a proxy is for: to the media server, and for
# Plex to plex.tv, where Seerr looks up the account of the token.
# $1 = what failed  $2 = what to do  $3 = 1 when what failed is Seerr reaching outward (optional)
_media_not_set_up() {
	local reached=""
	local -a rows=("$1" "Seerr was not set up by this script, and the apps were not linked. The install is kept." "$2")
	if [[ ${3:-0} == "1" && $MEDIA_PROXY_SWITCHED_OFF == "1" ]]; then
		reached="$(_media_name "$MEDIA_CHOICE")"
		[[ $MEDIA_CHOICE != "plex" ]] || reached+=" or plex.tv"
		rows+=("The restore switched off the proxy in Seerr's network settings, so Seerr made this sign-in without it: where Seerr reaches $reached only through that proxy, that is the likely cause.")
	fi
	_warn "${rows[@]}"
}

# That box for a request that Seerr did not answer as hoped. A Seerr that gave no answer at all is
# named as that, whatever was asked of it.  $1 = what failed  $2 = what to do  $3 = 1 when what
# failed is Seerr reaching outward (optional)
_media_request_failed() {
	if [[ $HTTP_CODE == "000" ]]; then
		_media_not_set_up "Seerr did not answer at $(_seerr_url)" \
			"Check that Seerr is running (Status / Help), then run this again."
	else
		_media_not_set_up "$1 ($(_media_reply_said))" "$2" "${3:-0}"
	fi
}

# True when no program listens on Seerr's port where a request to Seerr would arrive, by what the
# last _media_seerr_listens read. Where that check ended before it asked for the listeners, as for
# a service without a process, they are read here, once, and kept as its own. A list that cannot be
# read does not say so. Prints nothing. Called after a _media_seerr_listens that failed. Needs
# _detect.
_media_seerr_nothing_listens() {
	if [[ -z $MEDIA_SEERR_LISTENERS_READ ]]; then
		if MEDIA_SEERR_LISTENERS="$(_media_seerr_listeners)"; then
			MEDIA_SEERR_LISTENERS_READ=1
		else
			MEDIA_SEERR_LISTENERS="" MEDIA_SEERR_LISTENERS_READ=0
		fi
	fi
	[[ $MEDIA_SEERR_LISTENERS_READ == "1" && -z $MEDIA_SEERR_LISTENERS ]]
}

# What _media_seerr_absent found the seerr service doing while nothing listens on Seerr's port:
# starting, failed or stopped. "" where a program listens there, where the listeners cannot be read,
# and where the service runs.
MEDIA_SEERR_ABSENT=""

# True when no program listens on Seerr's port where a request to Seerr would arrive, and its
# service does not run either: so there is no program on that port to speak of, and
# MEDIA_SEERR_ABSENT says what the service does. One that systemd is starting is either coming up
# or ends again each time it is started, which systemd then starts anew (starting). One that
# systemd gave up on is not running (failed), and any other service that does not run is a Seerr
# that is stopped (stopped). Status 1 for anything else: a program on Seerr's port that is not
# known to be this user's Seerr, whatever the service says, a list of listeners that cannot be
# read, and a service that runs and does not listen where it is asked. Both the box of a sign-in
# and the row of Status / Help choose their words by this. Prints nothing. Called after a
# _media_seerr_listens that failed. Needs _detect.
_media_seerr_absent() {
	MEDIA_SEERR_ABSENT=""
	_media_seerr_nothing_listens || return 1
	case "$(systemctl --user is-active seerr 2> /dev/null)" in
		active | reloading) return 1 ;;
		activating) MEDIA_SEERR_ABSENT="starting" ;;
		failed) MEDIA_SEERR_ABSENT="failed" ;;
		*) MEDIA_SEERR_ABSENT="stopped" ;;
	esac
}

# That box where _media_seerr_listens failed. Where nothing listens on Seerr's port and its service
# does not run, no program answers there, and the box says what the service does
# (_media_seerr_absent). One that is starting, or keeps stopping as it starts, is told that, with
# where Seerr's own log is. One that systemd gave up on is not running, and is pointed to the log
# as well, as starting it again is likely to end the same way. Any other is a Seerr that is
# stopped. Anything else is a program on Seerr's port that is not known to be this user's Seerr. A
# Seerr that runs without being the main process of seerr.service is not known either, and the
# unit is written by a build.
_media_not_your_seerr() {
	local runtime_log="$LOG_DIR/seerr-runtime.log"
	local start="Start Seerr with \"Reinstall / Update\" on the menu or with systemctl --user start seerr, then run this again."
	if _media_seerr_absent; then
		case "$MEDIA_SEERR_ABSENT" in
			starting)
				_media_not_set_up "Seerr is starting, or keeps stopping as it starts, so this script did not sign in to it" \
					"Wait a minute, then run this again. If Seerr does not come up, check $runtime_log"
				;;
			failed)
				_media_not_set_up "Seerr is not running, so this script did not sign in to it" \
					"Start Seerr with \"Reinstall / Update\" on the menu or with $START_FAILED_SEERR, then run this again. If it stops again, check $runtime_log"
				;;
			*) _media_not_set_up "Seerr is not running, so this script did not sign in to it" "$start" ;;
		esac
		return 0
	fi
	_media_not_set_up "Could not confirm that the program which answers on port $DET_PORT is your Seerr, so nothing of the sign-in was sent to it" \
		"Check that Seerr is running (Status / Help), then run this again. A Seerr that runs and was not started by seerr.service is not known as yours: \"Reinstall / Update\" writes that unit and starts Seerr with it."
}

# The steps of _media_bootstrap, from Seerr's word on its setup to its word that it is set up.
# Status 0 when Seerr is set up at the end, and 1 after the box that says what failed. Sets
# MEDIA_SESSION once Seerr has signed the script in, MEDIA_LIBRARIES, and MEDIA_BOOTSTRAPPED.
_media_bootstrap_steps() {
	local app="$MEDIA_CHOICE" name kind="jellyfin" begun="" host port="" first_port="" base="" detail="" id
	local running=0 unknown=""
	local in_browser="Open Seerr in your browser and complete the setup there." refused=0
	local -a libraries=()
	name="$(_media_name "$app")"
	[[ $app != "plex" ]] || kind="plex"
	local runs="Check that $name is running, then run this again."

	# Only Seerr's own word that it is not set up lets the sign-in go on
	_media_api GET /settings/public < /dev/null
	if [[ $HTTP_CODE != "200" ]]; then
		_media_request_failed "Seerr did not say whether it is set up" \
			"Check that Seerr is running (Status / Help), then run this again."
		return 1
	fi
	! _media_reply -e '.initialized == true' > /dev/null || return 0
	if ! _media_reply -e '.initialized == false' > /dev/null; then
		_media_not_set_up "Seerr did not say whether it is set up" \
			"Check that Seerr is running (Status / Help), then run this again."
		return 1
	fi
	# A setup that was begun has its media server already, and Seerr signs in with no other
	begun="$(_media_server_of_type "$(_media_reply -r '.mediaServerType // empty')")"
	if [[ -n $begun && $begun != "$app" ]]; then
		_media_not_set_up "Seerr's setup was begun with $(_media_name "$begun"), and $name is chosen here" \
			"Choose $(_media_name "$begun") in Media Server on the menu, or open Seerr in your browser and complete the setup there."
		return 1
	fi
	# From here on Seerr is given the port of the media server, or has it already, and is sent what
	# signs in there. Only a server that runs now is known to be the one on that port.
	_media_running "$app" || running=$?
	if [[ $running -eq 1 ]]; then
		_media_not_set_up "$name is not running, so this script did not sign in to Seerr with it" \
			"Start $name in the panel, then run this again."
		return 1
	elif [[ $running -ne 0 ]]; then
		# What would help depends on how far the question came (_media_running)
		case "$MEDIA_RUNNING_UNKNOWN" in
			sudo) unknown="'box status $app' did not run, as when sudo wants a password for it. Run 'box status $app' once in this terminal, so that sudo has your password, then run this again." ;;
			silent) unknown="'box status $app' printed nothing about it. Check in the panel that $name is installed and running, then run this again." ;;
			*) unknown="'box status $app' named no state for it. $runs" ;;
		esac
		_media_not_set_up "Could not tell whether $name is running, so this script did not sign in to Seerr with it" "$unknown"
		return 1
	fi

	_step "Signing in to Seerr with ${name}..."
	[[ -n $SUBNET_IP ]] || _quietly _resolve_subnet_ip
	host="$(_media_host)"
	if [[ $app == "plex" || -z $begun ]] && ! port="$(_media_port_now "$app")"; then
		_media_not_set_up "The port of $name was not found in $INSTALL_DIR/.$app.lock" "$runs"
		return 1
	fi
	if [[ $app != "plex" && -z $begun ]] && ! base="$(_media_base_path "$app" "$port")"; then
		_media_not_set_up "$name did not answer at http://$host:$port" "$runs"
		return 1
	fi
	# The sign-in is the first request that holds a secret, and it goes to nobody but Seerr. Seerr was
	# the program on its port before it was first asked: it is looked at again here, as it can have
	# ended since.
	if ! _media_seerr_listens; then
		_media_not_your_seerr
		return 1
	fi
	if [[ $app == "plex" ]]; then
		_media_api POST /auth/plex < <(_media_plex_body)
	else
		_media_api POST /auth/jellyfin < <(_media_jellyfin_body "$app" "$port" "$base")
	fi
	if [[ $HTTP_CODE != "200" ]]; then
		# Seerr answers 401 only where the media server refused the name or the password. Its 403 says
		# who may sign in to this Seerr, or that Seerr takes no request that changes it.
		if [[ $app != "plex" && $HTTP_CODE == "401" ]]; then
			# A password that was refused is not kept a moment longer, and is not sent a second time
			_media_password_refused "$app"
			_media_request_failed "$name did not accept the name or the password" \
				"Open Media Server on the menu and type the password again."
		elif [[ $app != "plex" && $HTTP_CODE == "403" ]] && _media_reply -e '.message == "NOT_ADMIN"' > /dev/null; then
			_media_request_failed "The name is not that of an administrator of $name" \
				"Open Media Server on the menu and type the name and the password of an administrator of $name."
		elif [[ $app == "plex" && $HTTP_CODE == "403" ]] && _media_reply -e '.message == "Access denied."' > /dev/null; then
			_media_request_failed "This Seerr has an administrator already, and the Plex account that Plex is signed in to here has no access to it" \
				"Only that administrator can go on: they sign in to Seerr in a browser and complete the setup."
		elif [[ $app != "plex" ]] \
			&& _media_reply -e '.message == "INVALID_URL" or .message == "CONNECTION_ERROR"' > /dev/null; then
			_media_request_failed "$name did not answer Seerr${port:+ at http://$host:$port$base}" "$runs" 1
		elif [[ $app != "plex" && $HTTP_CODE == "500" ]] && _media_reply -e '.error == "No hostname provided."' > /dev/null; then
			# Seerr keeps the kind of server of a sign-in that failed until it is started again, and
			# answers every sign-in that names an address with exactly these words. Only they are
			# looked for, and nothing of the reply is shown.
			_media_not_set_up "Seerr refused the sign-in with $name: a sign-in that failed before left Seerr in a state that only a restart clears" \
				"Restart Seerr (systemctl --user restart seerr), then run this again."
		else
			_media_request_failed "Seerr refused the sign-in with $name" "$in_browser" 1
		fi
		return 1
	fi
	MEDIA_SESSION=1
	# 2 is the bit of Seerr's administrator, which the first to sign in becomes
	if ! _media_reply -e '(.permissions | type) == "number" and (.permissions / 2 | floor) % 2 == 1' > /dev/null; then
		_media_not_set_up "Seerr signed in with $name, but not as its administrator: somebody else signed in to this Seerr first" \
			"Open Seerr in your browser and sign in as its administrator to complete the setup."
		return 1
	fi

	# Jellyfin's and Emby's address is stored by the sign-in itself, and Plex's by this
	if [[ $app == "plex" ]]; then
		# The host can give the server another port at any time: it is read where it is used
		first_port="$port"
		port="$(_media_port_now plex)" || port="$first_port"
		_media_api POST /settings/plex \
			< <(jq -cn --arg ip "$host" --argjson port "$port" '{ip: $ip, port: $port, useSsl: false}')
		if [[ $HTTP_CODE != "200" ]]; then
			_media_request_failed "Seerr could not connect to Plex at $host:$port" "$runs" 1
			return 1
		fi
	else
		# Plex's links open at Plex's own site. Those of the other two need the address at which a
		# browser reaches the server
		_media_external_signin "$app"
	fi

	# Every library the server has is enabled and scanned once. Whatever fails here can be put right
	# in Seerr's settings, so it is a warning and the setup goes on.
	_media_api POST "/settings/$kind/library/sync" < /dev/null
	if [[ $HTTP_CODE == "200" ]]; then
		# The id of each, as it is written in an address
		mapfile -t libraries < <(_media_reply -r '
			if type == "array" then .[] else empty end
			| objects | .id | select(. != null and . != "") | tostring | @uri')
	else
		detail=" ($(_media_reply_said))"
	fi
	if ((${#libraries[@]} == 0)); then
		_warn "Seerr found no library in ${name}${detail}" \
			"The setup goes on without one. The libraries can be enabled in Seerr's settings, under $name."
	fi
	for id in ${libraries[@]+"${libraries[@]}"}; do
		_media_api PUT "/settings/$kind/library/$id" <<< '{"enabled": true}'
		if [[ $HTTP_CODE == "200" ]]; then
			MEDIA_LIBRARIES=$((MEDIA_LIBRARIES + 1))
		else
			refused=$((refused + 1))
			detail=" ($(_media_reply_said))"
		fi
	done
	if ((refused > 0)); then
		_warn "Seerr did not enable $refused of the ${#libraries[@]} libraries of ${name}${detail}" \
			"They can be enabled in Seerr's settings, under $name."
	fi
	if ((MEDIA_LIBRARIES > 0)); then
		_media_api POST "/settings/$kind/sync" <<< '{"start": true}'
		if [[ $HTTP_CODE != "200" ]] || ! _media_reply -e '.running == true' > /dev/null; then
			detail=""
			[[ $HTTP_CODE == "200" ]] || detail=" ($(_media_reply_said))"
			_warn "The first scan of the libraries did not start${detail}" \
				"It can be started in Seerr's settings, under $name."
		fi
	fi

	_media_api POST /settings/initialize < /dev/null
	if [[ $HTTP_CODE != "200" ]]; then
		_media_request_failed "Seerr did not complete its setup" "$in_browser"
		return 1
	fi
	_media_api GET /settings/public < /dev/null
	if [[ $HTTP_CODE != "200" ]] || ! _media_reply -e '.initialized == true' > /dev/null; then
		_media_not_set_up "Seerr was told that its setup is complete, and still does not report it" "$in_browser"
		return 1
	fi
	MEDIA_BOOTSTRAPPED=1
}

# Set Seerr up by signing in with the media server that was chosen. Status 0 when Seerr reports at
# the end that it is set up. A Seerr that reports so at the start is asked that one question and
# nothing else: it is never signed in to and never changed. Status 1 otherwise, after one box that
# says why: the install is kept, and the caller must not link the apps. Without a sign-in that is
# ready, without a port of Seerr's, and while the program on that port is not known to be this
# user's Seerr, nothing is sent at all. Nothing of the sign-in is sent either unless the media
# server runs now. The cookie jar is removed however it ends, and a session with Plex is ended
# first. An interrupt leaves the jar to _txn_drop_work_files. Needs _detect, and the lock held by
# the caller.
_media_bootstrap() {
	local rc=0 count="no library"
	MEDIA_BOOTSTRAPPED=0 MEDIA_SESSION=0 MEDIA_LIBRARIES=0 MEDIA_JAR=""
	if ! _media_signin_ready; then
		_notice "This script has no sign-in with a media server ready, so it did not set Seerr up." \
			"Open Seerr in your browser and complete the setup there. The apps can be linked once that is done."
		return 1
	fi
	# An address without a port is the host's web server, not Seerr
	if [[ ! $DET_PORT =~ ^[0-9]+$ ]]; then
		_media_not_set_up "Seerr did not answer: the port it listens on is not known" \
			"Check that Seerr is running (Status / Help), then run this again."
		return 1
	fi
	# Nothing is asked of a program that is not this user's Seerr, not even whether Seerr is set up:
	# its "set up" would be taken for Seerr's
	if ! _media_seerr_listens; then
		_media_not_your_seerr
		return 1
	fi

	if ! mkdir -p "$CONFIG_DIR"; then
		_media_not_set_up "Could not create $CONFIG_DIR, where the sign-in keeps its session" \
			"Check that your home folder can be written to, then run this again."
		return 1
	fi
	chmod 700 "$CONFIG_DIR" 2> /dev/null || true
	if ! MEDIA_JAR="$(mktemp "$CONFIG_DIR/${WORK_PREFIX}cookies.XXXXXX" 2> /dev/null)"; then
		MEDIA_JAR=""
		_media_not_set_up "Could not make a file in $CONFIG_DIR, where the sign-in keeps its session" \
			"Check that the folder can be written to, then run this again."
		return 1
	fi

	_media_bootstrap_steps || rc=1
	# Seerr forgets a session with Plex here. What it answers changes nothing, so it is not looked at.
	# For Jellyfin and Emby the same request also has Seerr ask the media server to delete the device
	# of the sign-in, so it is not sent: that session ends with its cookie, which is removed below.
	[[ $MEDIA_SESSION -eq 0 || $MEDIA_CHOICE != "plex" ]] || _media_api POST /auth/logout < /dev/null
	MEDIA_SESSION=0
	rm -f "$MEDIA_JAR" || _warn "Could not remove $MEDIA_JAR, which holds the session of the sign-in"
	MEDIA_JAR="" HTTP_BODY=""

	if [[ $rc -eq 0 && $MEDIA_BOOTSTRAPPED -eq 1 ]]; then
		[[ $MEDIA_LIBRARIES -lt 1 ]] || count="$MEDIA_LIBRARIES libraries"
		[[ $MEDIA_LIBRARIES -ne 1 ]] || count="1 library"
		_ok "Seerr is set up with $(_media_name "$MEDIA_CHOICE"): $count enabled"
	fi
	return "$rc"
}

# The box for a Seerr that was not set up when it was asked, or is new and so was not set up when
# it started, is set up now, and was not set up by this run: somebody else completed its setup in
# between, and may be its administrator. Such a Seerr is not given the API keys of the apps. The
# option for the apps stays as the user set it, so both actions that link them are named.
# $1 = 1 when the apps were to be linked
_media_set_up_by_another() {
	if [[ ${1:-0} -eq 1 ]]; then
		_warn "Seerr was set up by someone else while this ran, so the apps were not linked." \
			"Open Seerr and check who its administrator is before you run \"Auto-Configure Apps Now\" or \"Reinstall / Update\": with \"Auto-Configure Apps\" on, both link the apps."
	else
		_warn "Seerr was set up by someone else while this ran." \
			"Open Seerr and check who its administrator is."
	fi
}

# The box for a Seerr that an update kept in use without knowing whether it was set up, and that
# says "set up" once it is updated. Nothing says who set it up: most likely it was set up all along
# and is the user's own, so nobody else is named. It is given no API key of an app all the same,
# as that cannot be told from here.  $1 = 1 when the apps were to be linked
_media_set_up_unread_before() {
	if [[ ${1:-0} -eq 1 ]]; then
		_warn "Seerr's setup could not be read before the update, so the apps were not linked." \
			"If this Seerr is your own (open it and check that you are its administrator), \"Auto-Configure Apps Now\" links them."
	else
		_warn "Seerr's setup could not be read before the update." \
			"Open Seerr and check that you are its administrator."
	fi
}

# What follows an install once Seerr answers: the first sign-in, and only then the app links.
# Seerr is asked whether it is set up. One that is not is signed in to when a sign-in is ready,
# whether or not there is an app to link: a Seerr nobody has signed in to is anybody's to take.
# Links to the apps that such a Seerr still holds are taken out before that, by
# _auto_config_unlink_alone, and that is said: what is said of the apps afterwards is then so.
# Without a sign-in the user is told to sign in now. Then, with the tick on and an app found, the
# apps are linked by _action_auto_config, which takes the lock, backs up, writes, checks and undoes
# as it always does: but only where Seerr says that it is set up, and either said so from the
# start or was set up by this run's sign-in. A Seerr that this run installed anew, with no data from
# before, cannot say so from the start, and neither can one that was not set up before it was
# updated: nobody but this run can have set it up rightly, so one that is set up when it is first
# asked was set up by somebody else in the seconds since it started, and is not linked. One whose
# setup could not be read before it was updated is not linked either when it is set up as it is
# first asked, and is told that, not that somebody else set it up. Nothing here ends the run but a
# lock that another copy holds and what _action_auto_config and _auto_config_unlink_alone end it
# for: a sign-in that fails keeps the install, and has said why. Always status 0.
# The mode is not passed: the links take it from the install itself.
# $1 = the tick for the apps (0|1): 0 as well where the links were written already, so nothing is
# said of them here
# $2 = what is known of this Seerr as it started. 0 (default): it was set up before and stays in
# use. 1: it was not set up, as after a first install, in place of a setup that was set aside, or
# after an update of one that said so. 2: an update kept it, and its setup could not be read before.
_media_finish() {
	local auto_apps="${1:-0}" new_seerr="${2:-0}" apps="" first="" wanted=0 may_link=0
	MEDIA_BOOTSTRAPPED=0
	_action_lock
	_detect
	_media_seerr_state 3
	first="$MEDIA_SEERR_SET_UP"
	# The apps that are to be linked: none without the tick
	[[ $auto_apps -ne 1 ]] || apps="$(_detect_installed_apps_label)"
	[[ -z $apps ]] || wanted=1

	case "$first" in
		1) may_link=1 ;;
		0)
			# First of all, and whatever follows: it holds no key of an app while it is anybody's
			# to take. The change before this took them out of a Seerr that said so then. One whose
			# setup could not be read before it still has them, and says only now that it is not
			# set up.
			_auto_config_unlink_alone
			if _media_signin_ready; then
				# It says what it does, and why when it fails
				! _media_bootstrap || may_link=1
			elif [[ $wanted -eq 1 ]]; then
				_notice "Seerr is not set up yet. Whoever signs in to it first becomes its administrator, so open it and sign in now." \
					"Not linked yet: ${apps}. The menu offers \"Auto-Configure Apps\" again once Seerr is set up."
			else
				_notice "Seerr is not set up yet. Whoever signs in to it first becomes its administrator, so open it and sign in now."
			fi
			;;
		*)
			# Only links that were to be made here are said not to be made
			if [[ $wanted -eq 1 ]]; then
				_warn "Seerr's setup could not be read, so this script did not sign in to Seerr and did not link the apps." \
					"Check that Seerr is running (Status / Help)."
			else
				_warn "Seerr's setup could not be read, so this script did not sign in to Seerr." \
					"Check that Seerr is running (Status / Help)."
			fi
			;;
	esac
	_media_seerr_state
	_lock_release

	# Set up, and not by this run: from the first asking on for a Seerr that was not set up as it
	# started, and since then for any other. This comes before the links, so such a Seerr gets none.
	# Nor does one that is set up from the first asking on and of which nothing was known before.
	if [[ $first == "1" && $new_seerr -eq 2 ]]; then
		_media_set_up_unread_before "$wanted"
		return 0
	fi
	if [[ $first == "1" && $new_seerr -eq 1 ]] \
		|| [[ $first == "0" && $MEDIA_SEERR_SET_UP == "1" && $MEDIA_BOOTSTRAPPED -ne 1 ]]; then
		_media_set_up_by_another "$wanted"
		return 0
	fi
	[[ $may_link -eq 1 && $wanted -eq 1 ]] || return 0
	if [[ $MEDIA_SEERR_SET_UP != "1" ]]; then
		_warn "Seerr no longer says that it is set up, so the apps were not linked." \
			"Check that Seerr is running (Status / Help), then run \"Auto-Configure Apps Now\" from the menu."
		return 0
	fi
	# The login defaults go with the links to a Seerr that this run has just set up, and to no other
	[[ $MEDIA_BOOTSTRAPPED -ne 1 ]] || SETTINGS_LOGIN_DEFAULTS=1
	_action_auto_config
	SETTINGS_LOGIN_DEFAULTS=0
	return 0
}

# Print whether the option "Auto-Configure Apps" is on when the menu opens (1) or off (0): as it was
# recorded, on when nothing was, and off without an app to link. Needs _load_ledger.
# $1 = the apps that were found, "" for none
_menu_auto_option() {
	if [[ -n $1 && (-z $LEDGER_AUTO_CONFIG_APPS || $LEDGER_AUTO_CONFIG_APPS == "1") ]]; then
		printf '1\n'
	else
		printf '0\n'
	fi
}

# Print whether the option "Subnet Everywhere" is on in the install in use (1) or off (0), for the mode
# given. Behind the proxy that is what was recorded. Without it, it is what Seerr does: an install that
# listens on one address has it on, whatever an earlier version recorded, so that an update opens
# nothing to the web that was not open. env.conf is what Seerr goes by, and one without HOST means
# every interface, whatever address the ledger still holds. An install in the other mode says nothing
# of this one: off. Needs _detect.  $1 = proxy mode (0|1)
_subnet_option_in_use() {
	local on=0 host="$DET_HOST"
	[[ ! -f "$SEERR_DIR/env.conf" ]] || host="$(_env_conf_get HOST)"
	if [[ $DET_INSTALLED -eq 1 && $DET_MODE == "$1" ]]; then
		if [[ $1 -eq 1 ]]; then
			[[ $LEDGER_SUBNET_ALL != "1" ]] || on=1
		else
			case "$host" in
				"" | "*" | 0.0.0.0 | :: | "[::]") ;;
				*) on=1 ;;
			esac
		fi
	fi
	printf '%s\n' "$on"
}

# What the menu learns about the media server and Seerr's setup each time it opens, and never for a
# key: the host's media servers, once in a run; whether an existing setup is in use; and what Seerr
# says of itself, in one request. A password is not kept once Seerr is set up and stays in use, as
# no sign-in is made then. Needs _detect.
_menu_media_facts() {
	if [[ $MEDIA_DETECTED != "1" ]]; then
		_media_detect
		MEDIA_DETECTED=1
	fi
	_media_existing_detect
	_media_seerr_state
	if [[ $MEDIA_SEERR_SET_UP == "1" ]] && ! _media_replaces_existing; then
		MEDIA_PASSWORD=""
	fi
	return 0
}

# True when the menu has the option "Auto-Configure Apps": an app to link was found, and the apps
# may be linked. Until then the option, its key and its action are left out, and the row "Media
# Server" says what they wait for.  $1 = the apps that were found, "" for none
_menu_has_apps_option() {
	[[ -n $1 ]] && _media_links_allowed
}

# True when the menu lists "Auto-Configure Apps Now": the menu has the option for the apps, the
# option is on, Seerr is built, and the existing setup is not to be set aside. The action is about
# the Seerr in use and refuses while that one is to be replaced, so it is not offered then: the
# install and the update, which replace it, link the apps themselves. The one rule for it: the menu
# asks it for every screen it draws, and so does whatever names the entry to the user. Needs what
# _menu_media_facts learns.  $1 = the apps that were found, "" for none  $2 = the option
_menu_has_auto_config() {
	[[ $2 -eq 1 && -d "$SEERR_DIR/dist" ]] && ! _media_replaces_existing && _menu_has_apps_option "$1"
}

# True when the menu lists "Configure Subpath Proxy": the proxy option is on, and the existing setup
# is not to be set aside. The action is about the Seerr in use and refuses while that one is to be
# replaced, so it is not offered then. The one rule for it, as _menu_has_auto_config is for its
# action. Needs what _menu_media_facts learns.  $1 = the proxy option
_menu_has_proxy_action() {
	[[ $1 -eq 1 ]] && ! _media_replaces_existing
}

# True when the menu lists "Auto-Configure Apps Now" as it opens, before a key changes an option.
# It learns what the menu learns as it opens, so it asks Seerr once. Needs _detect.
_menu_opens_with_auto_config() {
	local apps
	apps="$(_detect_installed_apps_label)"
	_load_ledger
	_menu_media_facts
	_menu_has_auto_config "$apps" "$(_menu_auto_option "$apps")"
}

# Print the size of the terminal: what tput says, else what bash keeps in $LINES or $COLUMNS, else
# the 24 rows and 80 columns of a plain terminal  $1 = lines or cols
_term_size() {
	local size in_bash="${LINES:-}" plain=24
	if [[ $1 == "cols" ]]; then
		in_bash="${COLUMNS:-}" plain=80
	fi
	size="$(tput "$1" 2> /dev/null)" || size=""
	[[ $size =~ ^[1-9][0-9]*$ ]] || size="$in_bash"
	[[ $size =~ ^[1-9][0-9]*$ ]] || size="$plain"
	printf '%s\n' "$size"
}

# Print the rows the actions of the menu take beyond one each: an action too wide for the terminal
# runs on into the next row. Before its description come 33 columns and, when it is the highlighted
# one, one more comes after it.  $1 = the columns of the terminal  $2... = the descriptions
_menu_wrapped_rows() {
	local cols="$1" extra=0 desc
	shift
	for desc in "$@"; do
		extra=$((extra + (33 + ${#desc}) / cols))
	done
	printf '%s\n' "$extra"
}

# Print the rows a drawing of the menu takes. Its last row is the key bar, which ends without a
# newline, so the terminal needs no row below it.
# $1 = full or compact  $2 = how many actions are listed  $3 = 1 when the option for the apps is drawn
# $4 = 1 with the line "Problems found"  $5 = what _menu_wrapped_rows printed, which only the full
# drawing takes
_menu_rows() {
	if [[ $1 == "compact" ]]; then
		# Header card 3, disclaimer 1, the row on the mode 1, blank, OPTIONS, the proxy option, the
		# option "Subnet Everywhere" and the row "Media Server", blank, ACTIONS, key bar. An action
		# that is too wide is cut short.
		printf '%s\n' "$((13 + $2 + $3 + $4))"
	else
		# Blank, header card 3, blank, disclaimer card 5, blank, OPTIONS, the proxy option, the option
		# "Subnet Everywhere" and the row "Media Server", blank, ACTIONS, blank, rule, key bar
		printf '%s\n' "$((20 + $2 + $3 + $4 + $5))"
	fi
}

# Print the drawing the menu uses: full where the terminal has the rows for it, else compact
# $1 = the rows of the terminal  $2 to $5 = as $2 to $5 of _menu_rows
_menu_layout() {
	if (($(_menu_rows full "$2" "$3" "$4" "$5") <= $1)); then
		printf 'full\n'
	else
		printf 'compact\n'
	fi
}

# Print the key bar of the menu, without a newline: the keys of the options that are drawn, each
# with its name, two spaces apart. It stays on one row of 80 columns: with the key for the apps in
# it there is no room to say that a number jumps, which it still does.
# $1 = 1 when the option for the apps is drawn  $2 = how many actions are listed
_menu_key_bar() {
	local entries=("$G_UD" "Move" "o" "Proxy") i
	[[ $1 -eq 0 ]] || entries+=("a" "Apps")
	entries+=("s" "Subnet" "m" "Media" "Enter" "Run")
	[[ $1 -eq 1 ]] || entries+=("1-$2" "Jump")
	entries+=("q" "Quit")
	for ((i = 0; i < ${#entries[@]}; i += 2)); do
		printf '  %b %s %b %b%s%b' "$C_KEY" "${entries[i]}" "$C_RESET" "$C_MUTED" "${entries[i + 1]}" "$C_RESET"
	done
	printf '\033[K'
}

# One option of the menu, on one row: its box, its name in a column of 24, its note in brackets in a
# column of its own, its badge and its key
# $1 = 1 when it is ticked  $2 = name  $3 = note  $4 = key  $5 = the columns of the widest note
_menu_option_row() {
	local pad=$(($5 - ${#3}))
	((pad >= 0)) || pad=0
	if [[ $1 -eq 1 ]]; then
		printf '    %b[x]%b %b%b%-24s%b%b(%s)%b%*s   %b ON %b  %b %s %b\033[K\n' \
			"$C_GREEN" "$C_RESET" "$C_BOLD" "$C_TEXT" "$2" "$C_RESET" \
			"$C_CYAN" "$3" "$C_RESET" "$pad" "" "$C_BADGE_ON" "$C_RESET" "$C_KEY" "$4" "$C_RESET"
	else
		printf '    %b[ ]%b %b%-24s%b%b(%s)%b%*s   %b OFF %b %b %s %b\033[K\n' \
			"$C_MUTED" "$C_RESET" "$C_TEXT" "$2" "$C_RESET" \
			"$C_MUTED" "$3" "$C_RESET" "$pad" "" "$C_BADGE_OFF" "$C_RESET" "$C_KEY" "$4" "$C_RESET"
	fi
}

# Show the menu until an action is chosen. Sets MENU_ACTION, USE_OMBI_PROXY, AUTO_CONFIG_APPS and
# USE_SUBNET_ALL. When the menu comes back after Status / Help it is as it was left:  $1 = the proxy
# option  $2 = the apps option  $3 = the action the highlight is on  $4 = the option "Subnet
# Everywhere". Each is "" or left out on the first showing, where the install decides.
# The option for the apps is drawn, and its key is one, only while the apps may be linked
# (_menu_has_apps_option). Its tick is kept while it is hidden, and is what AUTO_CONFIG_APPS is set
# to, so that the option comes back as it was. m opens the screen for the media server.
# "Configure Subpath Proxy" and "Auto-Configure Apps Now" are not listed while the existing setup is
# to be set aside (_menu_has_proxy_action, _menu_has_auto_config): both refuse then.
_menu() {
	local selected=0
	# The action the highlight goes to when the list is next built: the one it was on when a key
	# changed an option, or the one the menu was left on. "" when neither.
	local keep="${3:-}" i
	local user_name
	user_name="$(whoami)"

	_load_ledger
	local checked=0
	if [[ "$(_installed_proxy_mode)" == "1" ]]; then
		checked=1
	fi
	[[ -z ${1:-} ]] || checked="$1"

	local apps_label
	apps_label="$(_detect_installed_apps_label)"

	local auto_checked
	auto_checked="$(_menu_auto_option "$apps_label")"
	[[ -z ${2:-} ]] || auto_checked="$2"

	_status_summary
	local problems=0
	# Without an install there is nothing to check, so no problem to point to: but for the proxy
	# that a first install left when it was killed, after which nothing counts as installed
	if _status_quick_problem && { [[ $DET_INSTALLED -eq 1 ]] || _first_install_was_left; }; then
		problems=1
	fi
	local has_backups=0
	[[ -z "$(_backup_list)" ]] || has_backups=1
	# After _status_quick_problem, which has read the facts of _detect
	_menu_media_facts

	# The option "Subnet Everywhere" has a tick for each mode, by the value of the proxy option: off is
	# open to the web without the proxy and 127.0.0.1 behind it, so neither is taken for the other
	local -a subnet_on=("$(_subnet_option_in_use 0)" "$(_subnet_option_in_use 1)")
	[[ -z ${4:-} ]] || subnet_on[checked]="$4"
	local subnet_note

	_screen_enter
	_discard_typed

	while true; do
		local titles=()
		local descs=()
		local actions=()

		if [[ $checked -eq 1 ]]; then
			titles+=("Install Seerr" "Reinstall / Update")
			descs+=(
				"Build latest release + proxy ${OMBI_BASE_PATH}"
				"Update to latest release, keep settings & repair units"
			)
			actions+=("install" "reinstall")
			# Not while the existing setup is to be set aside: worked out for each drawing, as the
			# screen for the media server can have changed it
			if _menu_has_proxy_action "$checked"; then
				titles+=("Configure Subpath Proxy")
				descs+=("Refresh proxy.mjs & port mapping without rebuilding")
				actions+=("proxy")
			fi
		else
			titles+=("Install Seerr" "Reinstall / Update")
			descs+=(
				"Build latest release on standalone URL:port"
				"Update to latest release, keep settings & repair units"
			)
			actions+=("install" "reinstall")
		fi

		if _menu_has_auto_config "$apps_label" "$auto_checked"; then
			titles+=("Auto-Configure Apps Now")
			descs+=("Sync ${apps_label} into settings.json")
			actions+=("auto_config")
		fi

		titles+=("Status / Help")
		descs+=("Check every part and explain any problem")
		actions+=("status")

		if [[ $has_backups -eq 1 ]]; then
			titles+=("Restore Backup")
			descs+=("Restore settings and data from a backup")
			actions+=("restore")
		fi

		titles+=("Uninstall Seerr" "Exit")
		descs+=("Remove Seerr; choose what else goes" "Quit installer")
		actions+=("uninstall" "exit")

		local count=${#titles[@]}
		# An option that was switched changed the list: the highlight stays on the action it was
		# on, and goes to the first row when that action is no longer listed
		if [[ -n $keep ]]; then
			selected=0
			for i in "${!actions[@]}"; do
				[[ ${actions[$i]} != "$keep" ]] || selected=$i
			done
			keep=""
		fi
		if ((selected >= count)); then
			selected=$((count - 1))
		fi

		# Worked out for each drawing from what is known: the screen for the media server can have
		# changed it
		local apps_option=0
		! _menu_has_apps_option "$apps_label" || apps_option=1

		# A terminal too short for the drawing gets a compact one, so that the header card, which
		# holds the line "Problems found", does not scroll off: the largest menu then takes 23 rows
		local cols layout
		cols="$(_term_size cols)"
		layout="$(_menu_layout "$(_term_size lines)" "$count" "$apps_option" "$problems" \
			"$(_menu_wrapped_rows "$cols" "${descs[@]}")")"

		# Move cursor home without screen-flash clear (every newline clears to EOL with \033[K)
		printf '\033[H'
		GAP_OPEN=0
		[[ $layout == "compact" ]] || _gap

		# 1. Header Card with live service telemetry
		local header=("${C_TEXT}Seerr:${C_RESET} ${STATUS_SEERR}     ${C_TEXT}Proxy:${C_RESET} ${STATUS_PROXY}     ${C_MUTED}User: ${user_name}${C_RESET}")
		[[ $problems -eq 0 ]] || header+=("${C_AMBER}Problems found: open Status / Help${C_RESET}")
		# Not an admonition: the card of the menu itself, drawn by the same function, its row as written
		_box "$C_BORDER" "$C_ACCENT" "${G_DIAMOND}  SEERR INSTALLER" 0 "${header[@]}"

		# 2. Disclaimer / Warning Card (adapts dynamically to Ombi toggle). The box of a warning
		# with the blank row above it and the one below it, its rows as written, as _menu_rows
		# counts them. The compact drawing has no rows for a box: there the warning is one row, and
		# with the proxy on two.
		if [[ $layout == "compact" ]]; then
			printf '  %b%s%b  %bCommunity script — unsupported by official Seerr / Swizzin teams.%b\033[K\n' \
				"$C_AMBER" "$G_WARN" "$C_RESET" "$C_TEXT" "$C_RESET"
			if [[ $checked -eq 1 ]]; then
				printf '     %bProxy: installs Ombi if missing, then disables it: Seerr takes its port.%b\033[K\n' \
					"$C_TEXT" "$C_RESET"
			elif [[ ${subnet_on[0]} -eq 1 ]]; then
				printf '     %bSubnet only: from elsewhere Seerr is reached through an SSH tunnel.%b\033[K\n' \
					"$C_TEXT" "$C_RESET"
			else
				printf '     %bOpen to the web: anyone can reach Seerr, over plain HTTP.%b\033[K\n' \
					"$C_RED" "$C_RESET"
			fi
			printf '\033[K\n'
		elif [[ $checked -eq 1 ]]; then
			_admonition warning -r -t "DISCLAIMER & OMBI NOTICE" -- \
				"${C_TEXT}${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams.${C_RESET}" \
				"${C_TEXT}${G_BULLET} Ombi proxy will auto-install Ombi (if missing) and stop/disable${C_RESET}" \
				"${C_TEXT}  it so Seerr takes Ombi's port (shows disabled in Swizzin panel).${C_RESET}"
		elif [[ ${subnet_on[0]} -eq 1 ]]; then
			_admonition warning -r -t "DISCLAIMER" -- \
				"${C_TEXT}${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams.${C_RESET}" \
				"${C_TEXT}${G_BULLET} Subnet only: from elsewhere it is reached through an SSH tunnel.${C_RESET}" \
				"${C_MUTED}${G_BULLET} Press [o] below to enable the ${OMBI_BASE_PATH} subpath proxy.${C_RESET}"
		else
			_admonition warning -r -t "DISCLAIMER" -- \
				"${C_TEXT}${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams.${C_RESET}" \
				"${C_RED}${G_BULLET} Open to the web: anyone can reach Seerr, over plain HTTP.${C_RESET}" \
				"${C_TEXT}${G_BULLET} Press [s] for your subnet only, or [o] for HTTPS at ${OMBI_BASE_PATH}.${C_RESET}"
		fi

		# 3. Interactive Checkboxes (Ombi Proxy + Installed Apps Auto-Config while the apps may be
		# linked), and the row of the media server
		# The rows are a table: the names in one column, the notes in the next, then the badges and
		# the keys. The column of the notes is as wide as the widest note any ticking can show, so
		# that a key which ticks an option moves nothing.
		printf '  %bOPTIONS%b\033[K\n' "$C_MUTED" "$C_RESET"
		local note_width=20 note
		for note in "$OMBI_BASE_PATH" "$apps_label"; do
			((${#note} <= note_width)) || note_width=${#note}
		done
		_menu_option_row "$checked" "Use Ombi Subpath Proxy" "$OMBI_BASE_PATH" o "$note_width"
		[[ $apps_option -eq 0 ]] \
			|| _menu_option_row "$auto_checked" "Auto-Configure Apps" "$apps_label" a "$note_width"
		# The widest of the three is 20 columns, which note_width begins with
		subnet_note="behind the proxy too"
		if [[ $checked -eq 0 ]]; then
			subnet_note="open to the web"
			[[ ${subnet_on[0]} -eq 0 ]] || subnet_note="subnet only"
		fi
		_menu_option_row "${subnet_on[checked]}" "Subnet Everywhere" "$subnet_note" s "$note_width"
		# The media server Seerr is signed in with, and what will happen: a mark where the options
		# have their tick, green when it is good and amber where the apps wait. What it says begins
		# in the column of the notes where it then ends short of the column of the keys, and 3
		# columns after the name where it is too long for that. Its key is in the column of the keys
		# unless what it says reaches past it.
		local media_mark="$G_RING" media_colour="$C_AMBER" media_said media_gap=12 media_pad
		_media_menu_label
		if [[ $MEDIA_LABEL_OK == "1" ]]; then
			media_mark="$G_DOT" media_colour="$C_GREEN"
		fi
		media_said=${#MEDIA_LABEL_TEXT}
		[[ -z $MEDIA_LABEL_NAME ]] || media_said=$((media_said + ${#MEDIA_LABEL_NAME} + 2))
		# From the column of the notes to the column of the keys: the note in its brackets, 3 columns,
		# the badge and the column after it
		((media_said + 3 <= note_width + 11)) || media_gap=3
		media_pad=$((note_width + 11 - (media_gap - 12) - media_said))
		((media_pad >= 3)) || media_pad=3
		printf '    %b %s %b %bMedia Server%b%*s' "$media_colour" "$media_mark" "$C_RESET" "$C_TEXT" "$C_RESET" \
			"$media_gap" ""
		[[ -z $MEDIA_LABEL_NAME ]] || printf '%b%s%b  ' "$C_BOLD$media_colour" "$MEDIA_LABEL_NAME" "$C_RESET"
		printf '%b%s%b%*s%b m %b\033[K\n' "$C_TEXT" "$MEDIA_LABEL_TEXT" "$C_RESET" "$media_pad" "" "$C_KEY" "$C_RESET"
		printf '\033[K\n'

		# 4. Dynamic Actions List (two-column modern layout)
		printf '  %bACTIONS%b\033[K\n' "$C_MUTED" "$C_RESET"
		# The compact drawing keeps each action on one row, short of the last column: a description
		# too wide for that is cut. Not under 76 columns, where the highlighted row, which is filled
		# out to 41, takes that much whatever it says.
		local i desc room=$((cols - 35))
		for i in "${!titles[@]}"; do
			desc="${descs[$i]}"
			if [[ $layout == "compact" ]] && ((room >= 41 && ${#desc} > room)); then
				desc="${desc:0:room-3}"
				desc="${desc% }..."
			fi
			if [[ $i -eq $selected ]]; then
				printf '  %b %b%s%b %b%d%b  %b%-24s%b %b%-41s%b \033[K\n' \
					"$C_ROW_BG" "$C_CYAN" "$G_PTR" "$C_ROW_BG" \
					"$C_CYAN" "$((i + 1))" "$C_ROW_BG" \
					"$C_BOLD$C_TEXT" "${titles[$i]}" "$C_ROW_BG" \
					"$C_TEXT" "$desc" "$C_RESET"
			else
				printf '     %b%d%b  %b%-24s%b %b%s%b\033[K\n' \
					"$C_MUTED" "$((i + 1))" "$C_RESET" \
					"$C_TEXT" "${titles[$i]}" "$C_RESET" \
					"$C_MUTED" "$desc" "$C_RESET"
			fi
		done

		# 5. Footer Keycap Bar: the last row, left without a newline (see _menu_rows)
		[[ $layout == "compact" ]] || printf '\033[K\n  %b%s%b\033[K\n' "$C_BORDER" "$(_repeat_char "$G_HZ" 72)" "$C_RESET"
		_menu_key_bar "$apps_option" "$count"
		printf '\033[J'

		# Keys are read until one changes what is drawn. A key that does nothing here draws
		# nothing, and the highlight stops at the first and at the last action: the arrow keys a
		# mouse wheel sends by the hundred run it to one end, where the rest of them change
		# nothing, so they are worked off at once and a held key does not carry it round to Exit.
		local changed=0
		while [[ $changed -eq 0 ]]; do
			# Input closed (dropped session, no terminal): leave via Exit, never run an action
			if ! _read_key; then
				selected=$((count - 1))
				break 2
			fi
			case "$KEY" in
				up | k)
					if ((selected > 0)); then
						selected=$((selected - 1))
						changed=1
					fi
					;;
				down | j)
					if ((selected < count - 1)); then
						selected=$((selected + 1))
						changed=1
					fi
					;;
				o | O)
					checked=$((1 - checked))
					keep="${actions[$selected]}"
					changed=1
					;;
				a | A)
					if [[ $apps_option -eq 1 ]]; then
						auto_checked=$((1 - auto_checked))
						keep="${actions[$selected]}"
						changed=1
					fi
					;;
				s | S)
					subnet_on[checked]=$((1 - subnet_on[checked]))
					keep="${actions[$selected]}"
					changed=1
					;;
				m | M)
					# A screen inside this one, drawn where the menu is drawn. Kept or cancelled,
					# the menu is drawn again: what was chosen there can change its rows.
					_media_options || true
					keep="${actions[$selected]}"
					changed=1
					;;
				enter) break 2 ;;
				q | Q | esc)
					selected=$((count - 1))
					break 2
					;;
				[1-9])
					# Jump only: Enter runs the highlighted action
					if ((KEY <= count && KEY - 1 != selected)); then
						selected=$((KEY - 1))
						changed=1
					fi
					;;
			esac
		done
	done

	_screen_leave
	USE_OMBI_PROXY=$checked
	AUTO_CONFIG_APPS=$auto_checked
	USE_SUBNET_ALL=${subnet_on[checked]}
	MENU_ACTION="${actions[$selected]}"
}

# --- The pager -----------------------------------------------------------------
# What is taller than the terminal is shown a screenful at a time, as the alternate screen has no
# scrollback: Status / Help, and what an action that is done has said.

# The rows to show, as they were printed, and as a terminal of PAGE_COLS columns shows them
PAGE_ROWS=()
PAGE_FOLDED=()
PAGE_COLS=0
# 1 once the terminal has changed its size while a page is shown
PAGE_RESIZED=0
# What a terminal acts on and does not show, at the start of a text, and the text after it
readonly PAGE_RE_SEQ=$'^(\033\\[[0-9;?]*[A-Za-z])(.*)$'

# Set PAGE_FOLDED to the rows of PAGE_ROWS as a terminal shows them: a row wider than the terminal
# takes as many rows as it runs on into, so that all of it can be read. The colour a row is cut in
# is carried into the next.  $1 = the columns of the terminal
_page_fold() {
	local cols="$1" row rest run out sgr width room
	PAGE_FOLDED=()
	PAGE_COLS="$cols"
	for row in ${PAGE_ROWS[@]+"${PAGE_ROWS[@]}"}; do
		# With what is not shown counted in, it is no wider than this
		if ((${#row} <= cols)); then
			PAGE_FOLDED+=("$row")
			continue
		fi
		rest="$row" out="" sgr="" width=0
		while [[ -n $rest ]]; do
			if [[ $rest =~ $PAGE_RE_SEQ ]]; then
				out+="${BASH_REMATCH[1]}" rest="${BASH_REMATCH[2]}"
				[[ ${BASH_REMATCH[1]} != *m ]] || sgr="${BASH_REMATCH[1]}"
				continue
			fi
			# The text up to what is not shown next, or the Esc that starts nothing known
			run="${rest%%$'\033'*}"
			[[ -n $run ]] || run="${rest:0:1}"
			rest="${rest:${#run}}"
			while [[ -n $run ]]; do
				room=$((cols - width))
				if ((room <= 0)); then
					PAGE_FOLDED+=("$out")
					out="$sgr" width=0 room=$cols
				fi
				out+="${run:0:room}"
				((${#run} > room)) || room=${#run}
				width=$((width + room))
				run="${run:room}"
			done
		done
		PAGE_FOLDED+=("$out")
	done
}

# Show PAGE_ROWS on the alternate screen, which is entered already. The arrow keys, which are also
# what a mouse wheel sends there, scroll by a row, Space and b or Page Down and Page Up by a
# screenful, g and G or Home and End to either end. It stops at both ends and is drawn only when it
# moves, so the keys of a wheel are worked off at once. Enter, q and Esc leave, and no other key
# does. After the terminal changed its size, the next key draws it again for the new one. Status 1
# when the input is closed (a dropped session).  $1 = end to start at the last screenful (optional)
_page_show() {
	local at="${1:-}" top=0 shown=-1 view=1 blank=1 lowest=0 total=0 bottom i frame rc=0 tall=0 cols=0
	PAGE_RESIZED=1
	trap 'PAGE_RESIZED=1' WINCH
	_discard_typed
	while :; do
		if [[ $PAGE_RESIZED -eq 1 ]]; then
			PAGE_RESIZED=0
			tall="$(_term_size lines)" cols="$(_term_size cols)"
			[[ $cols == "$PAGE_COLS" && ${#PAGE_FOLDED[@]} -gt 0 ]] || _page_fold "$cols"
			total=${#PAGE_FOLDED[@]}
			# All rows but two are the page's: a blank row and the key bar stand under it. A
			# terminal of fewer than four rows has no room for the blank row.
			view=$((tall - 2)) blank=1
			((tall >= 4)) || view=$((tall - 1)) blank=0
			((view >= 1)) || view=1
			lowest=$((total - view))
			((lowest >= 0)) || lowest=0
			[[ $at != "end" ]] || top=$lowest
			at=""
			shown=-1
		fi
		((top >= 0)) || top=0
		((top <= lowest)) || top=$lowest
		if ((top != shown)); then
			bottom=$((top + view))
			((bottom <= total)) || bottom=$total
			# One write for the whole drawing. Lines do not wrap while it is made: a row that is
			# too wide after all would push the top of the drawing off the screen.
			frame=$'\033[H\033[?7l'
			for ((i = top; i < top + view; i++)); do
				frame+="${PAGE_FOLDED[i]:-}"$'\033[K\n'
			done
			[[ $blank -eq 0 ]] || frame+=$'\033[K\n'
			printf '%s' "$frame"
			# The key bar: the last row, left without a newline
			if ((lowest > 0)); then
				printf '  %b %s %b %bScroll%b   %b Space %b %bPage%b   %b q %b %bBack to the menu%b   %b%d-%d of %d%b' \
					"$C_KEY" "$G_UD" "$C_RESET" "$C_MUTED" "$C_RESET" \
					"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
					"$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
					"$C_MUTED" "$((top + 1))" "$bottom" "$total" "$C_RESET"
			else
				printf '  %b q %b %bBack to the menu%b' "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
			fi
			printf '\033[K\033[?7h\033[J'
			shown=$top
		fi
		if ! _read_key; then
			rc=1
			break
		fi
		case "$KEY" in
			up | k) top=$((top - 1)) ;;
			down | j) top=$((top + 1)) ;;
			pgup | b) top=$((top - view)) ;;
			pgdn | " ") top=$((top + view)) ;;
			home | g) top=0 ;;
			end | G) top=$lowest ;;
			enter | q | Q | esc) break ;;
		esac
	done
	trap - WINCH
	return "$rc"
}

# Show Status / Help on the alternate screen, as the menu is shown, so that nothing of it is left on
# the terminal's own screen. The page can be taller than the terminal: so it is run first, with
# what it prints kept, and then shown by the pager. Status 1 when the input is closed (a dropped
# session).
_status_page() {
	local text rich=0 rc=0
	_screen_enter
	# The checks can take seconds
	GAP_OPEN=0
	_gap
	_step "Checking every part..."
	# What the page prints goes into a variable: styled as at a terminal when that is where it is
	# shown. Its errors are part of the page.
	! _style_rich 1 || rich=1
	text="$(
		[[ $rich -eq 0 ]] || STYLE_RICH=1
		_action_status 2>&1
	)"
	mapfile -t PAGE_ROWS <<< "$text"
	PAGE_FOLDED=()
	_page_show || rc=1
	_screen_leave
	return "$rc"
}

# After an action that ended well: what it said stays on the screen until Enter, q or Esc brings the
# menu back. Where it said more than the terminal has rows, the top of it has run off a screen
# that has no scrollback: it is then shown by the pager, from its record, at its end, which is what
# the screen showed. The record is removed. Status 1 when the input is closed (a dropped session).
_action_done() {
	local rc=0
	PAGE_ROWS=() PAGE_FOLDED=()
	[[ -z $SCREEN_RECORD || ! -s $SCREEN_RECORD ]] || mapfile -t PAGE_ROWS < "$SCREEN_RECORD"
	_screen_record_drop
	if ((${#PAGE_ROWS[@]} > 0)); then
		_page_fold "$(_term_size cols)"
		# Its rows, the row that asks for Enter and the row the cursor is left in
		if ((${#PAGE_FOLDED[@]} + 2 > $(_term_size lines))); then
			_screen_enter
			_page_show end || rc=1
			_screen_leave
			return "$rc"
		fi
	fi
	_wait_for_key
}

# Show the menu until an action is chosen that is run, or Exit. Status / Help changes nothing, so
# after it the menu comes back, as it was left. Input that is closed on the status page (a dropped
# session) ends the run through Exit. The menu, the page and the menu after it are one stay on the
# alternate screen.
_menu_until_action() {
	_screen_enter
	_menu
	while [[ $MENU_ACTION == "status" ]]; do
		if ! _status_page; then
			MENU_ACTION="exit"
			break
		fi
		_menu "$USE_OMBI_PROXY" "$AUTO_CONFIG_APPS" status "$USE_SUBNET_ALL"
	done
	_screen_leave
}

# The action the menu gave, as the process of its own that _action_shown starts for it. What it
# sets, the lock it holds and a change it has in progress end with that process, which undoes and
# lets go as a whole run does when it ends, so the menu that follows starts as the first one did.
# The traps are set again: a process started this way does not have them.
_action_process() {
	local chosen=1
	trap _cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	trap _tty_resumed CONT
	if [[ -n $SCREEN_PIPE ]]; then
		# What is printed from here on goes through the pipe to the record. Errors go the same way
		# where they were shown on the same terminal, so that the record has them in their place.
		# The file descriptor this process was given the pipe as is closed: see _screen_recorded.
		exec {SCREEN_PIPE}>&-
		SCREEN_RECORDED=1
		[[ ! /dev/fd/2 -ef /dev/fd/$SCREEN_FD ]] || exec 2>&1
	fi
	# The options of an uninstall are a screen of their own, drawn on the terminal itself
	[[ $MENU_ACTION != "uninstall" ]] || _uninstall_options "$USE_OMBI_PROXY" 1>&"${SCREEN_FD:-1}" || chosen=0
	# An action starts on an empty screen, one blank row above what it says
	_screen_fresh
	_gap
	case "$MENU_ACTION" in
		"install")
			_start_log
			_action_install "$USE_OMBI_PROXY" "$AUTO_CONFIG_APPS" || exit 1
			;;
		"reinstall")
			_start_log
			_action_update "$USE_OMBI_PROXY" "$AUTO_CONFIG_APPS" 0 || exit 1
			;;
		"proxy")
			_start_log
			_action_proxy || exit 1
			;;
		"auto_config")
			_start_log
			# In the mode Seerr is installed in, not the one the on-screen proxy toggle shows
			_action_auto_config || exit 1
			;;
		"restore")
			_action_restore
			;;
		"uninstall")
			if [[ $chosen -eq 0 ]]; then
				_info "Aborted. Nothing was removed."
			else
				_action_uninstall || exit 1
			fi
			;;
	esac
	# One blank row above the row that asks for a key, also after a box, which left its own
	_gap
	exit 0
}

# Run the action the menu gave and show it on the alternate screen, recorded where that is a
# terminal. Status: that of the action. The record is left: _action_done shows or removes that of
# an action that ended well, and _cleanup prints that of one that did not as the run ends, also
# after Ctrl-C, where the run ends the moment the action has.
_action_shown() {
	local rc=0
	SCREEN_RECORD="" SCREEN_PIPE="" SCREEN_TEE_PID=""
	# The process of the action has a copy of the password of its own, and empties it when the media
	# server refuses it. It says so through this file, for the copy that is kept here.
	_media_refused_open
	if _screen_is_terminal; then
		# What runs that were killed have left
		find "$LOG_DIR" -maxdepth 1 -name 'seerr-screen.*' -mmin +1440 -delete 2> /dev/null || true
		SCREEN_RECORD="$(mktemp "$LOG_DIR/seerr-screen.XXXXXX" 2> /dev/null)" || SCREEN_RECORD=""
		SCREEN_RECORD_PID="$BASHPID"
		# Without a record the action is printed where what it says stays, as it was before the
		# alternate screen
		[[ -n $SCREEN_RECORD ]] || _screen_leave all
	fi
	if [[ -n $SCREEN_RECORD ]]; then
		# What writes the record must outlive all that ends a run, or the action would lose where
		# it prints and end before it has undone its change: Ctrl-C, and a terminate or a hangup
		# sent to the whole run. It adds to the record, as does an answer that was typed.
		exec {SCREEN_PIPE}> >(
			trap '' HUP TERM
			exec tee -ia "$SCREEN_RECORD"
		)
		SCREEN_TEE_PID="${!:-}"
		(_action_process) 1>&"$SCREEN_PIPE" || rc=$?
		_screen_record_end
	else
		(_action_process) || rc=$?
	fi
	# However the action ended: a password that was refused in it is not kept here either
	_media_refused_read
	# The process of the action put the terminal's modes back as it ended. After one that ended well
	# the run goes on, with the echo off as before.
	[[ $rc -ne 0 || $TTY_SILENT -ne 1 ]] || _tty_silence
	return "$rc"
}

_main() {
	if [[ ! -t 0 ]]; then
		printf '%s\n' "seerr.sh is interactive and needs a terminal on stdin. Run it directly: ./seerr.sh" >&2
		exit 1
	fi

	_tty_save
	# From here to the end of the run the terminal shows what is typed only where it is asked for
	_tty_silence
	_preflight
	# At a terminal what an action prints is recorded: this is the terminal itself, for what is
	# drawn on it and is no part of the record
	! _screen_is_terminal || exec {SCREEN_FD}>&1
	# An action that is done does not end the run: Enter brings the menu back, drawn again from
	# what is installed now, until Exit is chosen. One that failed or was interrupted has said why,
	# and the run ends there with its status.
	while :; do
		# The whole run is one stay on the alternate screen: the menu, the action it gave and the
		# menu after it. Exit says nothing, and the run leaves the terminal's own screen as it was.
		((ALT_SCREEN > 0)) || _screen_enter
		_menu_until_action
		[[ $MENU_ACTION != "exit" ]] || exit 0
		_action_shown || exit
		# Input that is closed here (a dropped session) ends the run
		_action_done || exit 0
	done
}

# Run only when executed, so that the functions can be loaded without running anything
if ! (return 0 2> /dev/null); then _main "$@"; fi
