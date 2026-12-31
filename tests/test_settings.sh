#!/bin/bash
# Changes to settings.json: a working link is left alone, a broken one is repaired, a new one is added
# only when the app answers, and an unknown shape is never overwritten.
# shellcheck disable=SC2329 # the stubs are called by seerr.sh

USER_LINK='{"id":0,"name":"My Radarr","hostname":"host.test","port":443,"apiKey":"KEY1","useSsl":true,"baseUrl":"/u/radarr","activeProfileId":7,"activeProfileName":"Ultra","activeDirectory":"/data/m","is4k":false,"tags":[3],"isDefault":true,"syncEnabled":true,"minimumAvailability":"announced","preventSearch":true,"tagRequests":true}'
ARR=127.0.0.1:7878/u/radarr/api/v3

_t_settings() {
    printf '%s\n' "$HOME/.config/seerr/settings.json"
}

# Edit settings.json the way a user or Seerr would  $@ = jq arguments
_t_edit() {
    jq "$@" "$(_t_settings)" > "$HOME/t" && mv "$HOME/t" "$(_t_settings)"
}

_t_radarr_xml() {
    printf '<Config>\n  <BindAddress>*</BindAddress>\n  <Port>7878</Port>\n  <ApiKey>%s</ApiKey>\n  <UrlBase>/u/radarr</UrlBase>\n  <EnableSsl>False</EnableSsl>\n</Config>\n' "$1" > "$HOME/radarr.xml"
}

_t_no_apps() {
    _find_radarr_xml() { return 1; }
    _find_sonarr_xml() { return 1; }
    _find_tautulli_ini() { return 1; }
}

s_radarr() {
    fx_ours standalone
    _t_radarr_xml KEY1
    _t_no_apps
    _find_radarr_xml() { echo "$HOME/radarr.xml"; }
    fake_http "$ARR/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$ARR/rootfolder" 200 '[{"path":"/m"}]'
    fake_http "$ARR/system/status" 200 '{"version":"5"}'
}

s_tautulli() {
    fx_ours standalone
    _t_no_apps
    printf 'http_host = 0.0.0.0\nhttp_port = 8181\napi_key = TKEY\nhttp_root = /u/tautulli\nenable_https = 0\n' > "$HOME/t.ini"
    _find_tautulli_ini() { echo "$HOME/t.ini"; }
}

put_radarr() {
    # shellcheck disable=SC2016 # $r is a jq variable
    _t_edit --argjson r "$1" '.radarr = $r'
}

_t_sum() {
    cksum < "$(_t_settings)"
}

# No working or temporary file may be left beside settings.json
_t_no_leftovers() {
    t_eq "" "$(find "$HOME/.config/seerr" \( -name 'settings.*' -o -name '.seerr-work.*' \) ! -name settings.json ! -name settings.old.json)"
}

# --- Links to Radarr and Sonarr --------------------------------------------

test_working_public_link_is_byte_for_byte_unchanged() {
    s_radarr; put_radarr "[$USER_LINK]"; fake_http https://host.test:443/u/radarr/api/v3/system/status 200 '{"version":"5"}'
    local before; before="$(_t_sum)"
    fake_unit seerr.service active enabled 4242 0
    _settings_apply 0 1 > "$HOME/out"; t_eq "0" "$SETTINGS_CHANGED"
    t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "nothing to change"; t_not_called '^systemctl --user (stop|restart) seerr'
    t_contains "$(cat "$HOME/out")" "Radarr: already linked, left unchanged"
    _t_no_leftovers
}

test_working_link_gets_only_missing_keys_and_no_connection_field() {
    s_radarr
    # A link with no URL base and no SSL key, although config.xml has a URL base
    put_radarr "[$(jq -c 'del(.baseUrl,.useSsl,.tagRequests) | .port=80' <<< "$USER_LINK")]"
    fake_http http://host.test:80/api/v3/system/status 200 '{"version":"5"}'
    _settings_apply 0 1 > "$HOME/out"
    t_eq 'false|false|false|7|host.test|80' \
        "$(jq -r '.radarr[0]|[has("baseUrl"),has("useSsl"),.tagRequests,.activeProfileId,.hostname,.port]|map(tostring)|join("|")' "$(_t_settings)")"
    t_eq "1" "$(grep -c ' → ' "$HOME/out")"
    t_contains "$(cat "$HOME/out")" "Radarr: already linked, missing options filled in"
    t_eq "" "$(grep 'already linked, left unchanged' "$HOME/out" || true)"
}

# --- Profile, folder and anime values are chosen only for a new link --------

# A Sonarr link with the user's own profile and folder, and no anime profile or folder
USER_SONARR='{"id":0,"name":"My Sonarr","hostname":"host.test","port":443,"apiKey":"KEY1","useSsl":true,"baseUrl":"/u/radarr","activeProfileId":7,"activeProfileName":"Ultra","activeDirectory":"/data/tv","is4k":false,"tags":[],"isDefault":true,"syncEnabled":true,"preventSearch":false,"tagRequests":false,"seriesType":"standard","animeSeriesType":"anime","animeTags":[],"enableSeasonFolders":true,"monitorNewItems":"all"}'
USER_PUBLIC=https://host.test:443/u/radarr/api/v3

# The stub app answers on the same port and URL base, whichever of the two it stands for
s_sonarr() {
    fx_ours standalone
    _t_radarr_xml KEY1
    _t_no_apps
    _find_sonarr_xml() { echo "$HOME/radarr.xml"; }
    fake_http "$ARR/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$ARR/rootfolder" 200 '[{"path":"/m"}]'
    fake_http "$ARR/system/status" 200 '{"version":"4"}'
}

# The keys of the first entry of an app that begin with "active", as sorted JSON
_t_active() {
    jq -cS --arg app "$1" '.[$app][0] | with_entries(select(.key | startswith("active")))' "$(_t_settings)"
}

# $1 = radarr|sonarr  $2 = the entry, which the public address answers for
_t_working_link_stays() {
    # shellcheck disable=SC2016 # $app and $e are jq variables
    _t_edit --arg app "$1" --argjson e "$2" '.[$app] = [$e]'
    fake_http "$USER_PUBLIC/system/status" 200 '{"version":"5"}'
    fake_http "$USER_PUBLIC/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$USER_PUBLIC/rootfolder" 200 '[{"path":"/m"}]'
    fake_unit seerr.service active enabled 4242 0
    local before; before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"; t_eq "0" "$SETTINGS_CHANGED"
    t_eq "$before" "$(_t_sum)"
    t_not_called '^systemctl --user (stop|start|restart) seerr'
    t_contains "$(cat "$HOME/out")" "already linked, left unchanged"
}

test_working_sonarr_link_without_anime_keys_is_unchanged() {
    s_sonarr
    _t_working_link_stays sonarr "$USER_SONARR"
}

test_working_radarr_link_without_a_profile_name_is_unchanged() {
    s_radarr
    _t_working_link_stays radarr "$(jq -c 'del(.activeProfileName,.activeDirectory)' <<< "$USER_LINK")"
}

test_repaired_sonarr_link_gets_no_anime_keys() {
    s_sonarr
    _settings_apply 0 1 >/dev/null
    # The user cleared the anime values in Seerr, and the link broke later
    _t_edit '.sonarr[0] |= (del(.activeAnimeProfileId,.activeAnimeProfileName,.activeAnimeDirectory) | .hostname = "gone.test")'
    local active; active="$(_t_active sonarr)"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Sonarr: connection repaired"
    t_eq "127.0.0.1" "$(jq -r '.sonarr[0].hostname' "$(_t_settings)")"
    t_eq "$active" "$(_t_active sonarr)"
    t_eq "1" "$(grep -c ' → ' "$HOME/out")"
}

test_repaired_radarr_link_gets_no_profile_name() {
    s_radarr
    put_radarr "[$(jq -c 'del(.activeProfileName,.activeDirectory)' <<< "$USER_LINK")]"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Radarr: connection repaired"
    t_eq '{"activeProfileId":7}' "$(_t_active radarr)"
}

# A repair also fills the missing options, so that a second run finds nothing to do. The active*
# keys an entry does not have stay missing.
test_repair_fills_missing_options_in_the_same_write() {
    s_radarr
    local link
    link="$(jq -c 'del(.tagRequests,.syncEnabled,.tags,.isDefault,.id,.name,.activeProfileName,.activeDirectory)' <<< "$USER_LINK")"
    put_radarr "[$link]"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Radarr: connection repaired"
    t_eq "$(jq -cS '.hostname="127.0.0.1" | .port=7878 | .useSsl=false | .name="Radarr" | .id=0 | .isDefault=true
            | .tags=[] | .syncEnabled=false | .tagRequests=false' <<< "$link")" \
        "$(jq -cS '.radarr[0]' "$(_t_settings)")"
    t_eq '{"activeProfileId":7}' "$(_t_active radarr)"
    local after; after="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"; t_eq "0" "$SETTINGS_CHANGED"
    t_eq "$after" "$(_t_sum)"
}

test_broken_link_gets_only_its_connection_repaired() {
    s_radarr; put_radarr "[$USER_LINK]"          # the public address does not answer
    _settings_apply 0 1 > "$HOME/out"; local e; e="$(jq -c '.radarr[0]' "$(_t_settings)")"
    t_eq '127.0.0.1|7878|false|/u/radarr|KEY1' "$(jq -r '[.hostname,.port,.useSsl,.baseUrl,.apiKey]|map(tostring)|join("|")' <<< "$e")"
    t_eq '7|Ultra|/data/m|announced|true|My Radarr|[3]' "$(jq -r '[.activeProfileId,.activeProfileName,.activeDirectory,.minimumAvailability,.preventSearch,.name,(.tags|tostring)]|map(tostring)|join("|")' <<< "$e")"
    t_contains "$(cat "$HOME/out")" "radarr[0].hostname: host.test → 127.0.0.1"
    t_contains "$(cat "$HOME/out")" "Radarr: connection repaired"
}

test_stale_key_is_refreshed_and_masked_in_the_report() {
    s_radarr; put_radarr "[$(jq -c '.hostname="127.0.0.1"|.port=7878|.useSsl=false|.apiKey="XOLDKEY99"' <<< "$USER_LINK")]"
    _arr_api_get() { [[ "$3" == KEY1 ]] && echo '{"version":"5"}'; }     # the stored key is refused, the one from config.xml works
    _settings_apply 0 1 > "$HOME/out"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "radarr[0].apiKey: ****EY99 → ****"; t_eq "" "$(grep OLDKEY99 "$HOME/out" || true)"
}

test_link_that_neither_address_answers_is_unchanged() {
    s_radarr; put_radarr "[$USER_LINK]"; fake_http 127.0.0.1:7878 502 ''
    local before; before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"
    t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" 'Radarr: not answering, left unchanged. Start it and run "Auto-Configure Apps" again'
}

test_another_instances_server_is_untouched_and_ours_is_added() {
    s_radarr; local other='{"id":5,"name":"Friend","hostname":"other.host","port":7878,"apiKey":"OTHER","is4k":true,"isDefault":true}'
    put_radarr "[$other]"; _settings_apply 0 1 >/dev/null
    t_eq "$(jq -cS . <<< "$other")" "$(jq -cS '.radarr[0]' "$(_t_settings)")"
    t_eq '6|KEY1|4|HD-1080p|/m|true' "$(jq -r '.radarr[1]|[.id,.apiKey,.activeProfileId,.activeProfileName,.activeDirectory,.isDefault]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_second_instance_keeps_its_place_and_values_when_ours_is_repaired() {
    s_radarr
    local second='{"id":2,"name":"4K","hostname":"127.0.0.1","port":7979,"apiKey":"KEY4K","is4k":true,"isDefault":true}'
    local ours; ours="$(jq -c '.id=9' <<< "$USER_LINK")"
    put_radarr "[$second,$ours]"
    _settings_apply 0 1 >/dev/null
    t_eq "2" "$(jq '.radarr|length' "$(_t_settings)")"
    t_eq "$(jq -cS . <<< "$second")" "$(jq -cS '.radarr[0]' "$(_t_settings)")"
    t_eq '9|127.0.0.1' "$(jq -r '.radarr[1]|[.id,.hostname]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_unknown_shape_is_skipped() {
    s_radarr; put_radarr '"oops"'; _settings_apply 0 1 > "$HOME/out"
    t_eq '"oops"' "$(jq -c '.radarr' "$(_t_settings)")"; t_contains "$(cat "$HOME/out")" "unknown shape"
    local shape
    for shape in '{"servers":[{"id":1}]}' 'false' '3'; do
        put_radarr "$shape"
        local before; before="$(_t_sum)"
        _settings_apply 0 1 > "$HOME/out"
        t_eq "$before" "$(_t_sum)" "radarr = $shape"
        t_contains "$(cat "$HOME/out")" "Radarr: settings have an unknown shape, left unchanged"
    done
}

test_sonarr_is_added_with_its_own_keys() {
    fx_ours standalone; _t_radarr_xml KEY1; _t_no_apps
    _find_sonarr_xml() { echo "$HOME/radarr.xml"; }
    fake_http "$ARR/qualityprofile" 200 '[{"id":2,"name":"Any"},{"id":3,"name":"Web-1080p"}]'
    fake_http "$ARR/rootfolder" 200 '[{"path":"/tv"}]'
    _settings_apply 0 1 >/dev/null
    t_eq '3|3|/tv|/tv|true|false' "$(jq -r '.sonarr[0]|[.activeProfileId,.activeAnimeProfileId,.activeDirectory,.activeAnimeDirectory,.enableSeasonFolders,has("minimumAvailability")]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_entry_without_a_numeric_id_does_not_fail_the_run() {
    s_radarr
    local odd='{"id":"5","name":"Friend","hostname":"other.host","port":7878,"apiKey":"OTHER"}'
    local numbered='{"id":2,"name":"4K","hostname":"other.host","port":7979,"apiKey":"KEY4K","is4k":true}'
    put_radarr "[$odd,$numbered,{\"id\":null,\"apiKey\":\"NONE\"}]"
    _settings_apply 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq '3|KEY1' "$(jq -r '.radarr[3]|[.id,.apiKey]|map(tostring)|join("|")' "$(_t_settings)")"
    t_eq "$(jq -cS . <<< "$odd")" "$(jq -cS '.radarr[0]' "$(_t_settings)")"
}

test_app_with_ssl_enabled_is_reached_over_http_on_its_port() {
    s_radarr
    # EnableSsl adds an HTTPS listener on SslPort; Port stays plain HTTP
    sed -i 's|<EnableSsl>False</EnableSsl>|<EnableSsl>True</EnableSsl>\n  <SslPort>9898</SslPort>|' "$HOME/radarr.xml"
    fake_http https://127.0.0.1:7878 502 ''
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '127.0.0.1|7878|false' "$(jq -r '.radarr[0]|[.hostname,.port,.useSsl]|map(tostring)|join("|")' "$(_t_settings)")"
    # A link that no longer answers is repaired the same way
    _t_edit '.radarr[0] |= (.hostname = "gone.test" | .useSsl = true)'
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Radarr: connection repaired"
    t_eq '127.0.0.1|7878|false' "$(jq -r '.radarr[0]|[.hostname,.port,.useSsl]|map(tostring)|join("|")' "$(_t_settings)")"
    t_not_called 'https://127\.0\.0\.1'
}

test_app_that_does_not_answer_adds_nothing() {
    s_radarr; fake_http 127.0.0.1:7878 502 ''; _settings_apply 0 1 > "$HOME/out"
    t_eq "0" "$(jq '.radarr|length' "$(_t_settings)")"; t_contains "$(cat "$HOME/out")" 'run "Auto-Configure Apps" again'
}

test_nothing_is_guessed_for_a_new_link() {
    s_radarr
    fake_http "$ARR/qualityprofile" 200 '[]'
    _settings_apply 0 1 > "$HOME/out"
    t_eq "0" "$(jq '.radarr|length' "$(_t_settings)")"; t_contains "$(cat "$HOME/out")" "not answering"
    fake_http "$ARR/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$ARR/rootfolder" 200 '{"message":"error"}'
    _settings_apply 0 1 > "$HOME/out"
    t_eq "0" "$(jq '.radarr|length' "$(_t_settings)")"; t_contains "$(cat "$HOME/out")" "not answering"
    fake_http "$ARR/rootfolder" 200 '[]'
    _settings_apply 0 1 > "$HOME/out"
    t_eq "0" "$(jq '.radarr|length' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: no root folder yet, not added"
    mkdir -p "$HOME/media/Movies"
    _settings_apply 0 1 >/dev/null
    t_eq "$HOME/media/Movies" "$(jq -r '.radarr[0].activeDirectory' "$(_t_settings)")"
}

# --- Writing and restarting -------------------------------------------------

test_second_run_writes_nothing() {
    s_radarr; _settings_apply 0 1 >/dev/null; t_eq "1" "$SETTINGS_CHANGED"
    local before; before="$(_t_sum)"; : > "$HOME/.fake/calls"
    fake_unit seerr.service active enabled 4242 0; _settings_apply 0 1 >/dev/null
    t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"; t_not_called '^systemctl --user stop'
}

test_active_seerr_is_stopped_for_the_write_and_started_again() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    _settings_apply 0 1 >/dev/null
    t_eq "1" "$SETTINGS_CHANGED"
    t_eq "stop start" "$(grep -oE '^systemctl --user (stop|start|restart) seerr' "$HOME/.fake/calls" | awk '{ print $3 }' | tr '\n' ' ' | sed 's/ $//')"
    t_eq "active" "$(systemctl --user is-active seerr)"
    _t_no_leftovers
}

test_stopped_seerr_is_not_started() {
    s_radarr; fake_unit seerr.service inactive enabled
    _settings_apply 0 1 >/dev/null
    t_eq "1" "$SETTINGS_CHANGED"; t_not_called '^systemctl --user (stop|start|restart) seerr'
}

test_failed_write_leaves_the_original_and_starts_seerr_again() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    local before; before="$(_t_sum)"
    mv() { return 1; }
    _settings_apply 0 1 > "$HOME/out"; t_eq 1 "$?"
    t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_eq "active" "$(systemctl --user is-active seerr)"
    t_called '^systemctl --user stop seerr'
    _t_no_leftovers
}

test_nothing_is_written_when_seerr_cannot_be_stopped() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    local before; before="$(_t_sum)"
    systemctl() { [[ "$2" != stop ]] || return 1; t_systemctl "$@"; }
    _settings_apply 0 1 >/dev/null; t_eq 1 "$?"
    t_eq "$before" "$(_t_sum)"
    _t_no_leftovers
}

test_a_stop_that_reports_a_failure_is_followed_by_a_start() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    local before; before="$(_t_sum)"
    # The stop takes effect and still reports a failure
    systemctl() { [[ "$2" != stop ]] || { t_systemctl "$@"; return 1; }; t_systemctl "$@"; }
    _settings_apply 0 1 > "$HOME/out"; t_eq 1 "$?"
    t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_eq "active" "$(systemctl --user is-active seerr)"
    t_called '^systemctl --user start seerr'
    _t_no_leftovers
}

_t_service_calls() {
    grep -oE '^systemctl --user (stop|start|restart) seerr' "$HOME/.fake/calls" | awk '{ print $3 }' | tr '\n' ' ' | sed 's/ $//'
}

test_seerr_is_stopped_first_in_every_running_state() {
    s_radarr
    local original state
    original="$(cat "$(_t_settings)")"
    for state in active activating reloading deactivating; do
        printf '%s\n' "$original" > "$(_t_settings)"
        : > "$HOME/.fake/calls"
        fake_unit seerr.service "$state" enabled 4242 0
        _settings_apply 0 1 >/dev/null; t_eq 0 "$?" "$state"
        t_eq "1" "$SETTINGS_CHANGED" "$state"
        t_eq "stop start" "$(_t_service_calls)" "$state"
    done
}

test_seerr_that_is_not_running_is_not_stopped() {
    s_radarr
    local original state
    original="$(cat "$(_t_settings)")"
    for state in inactive failed unknown; do
        printf '%s\n' "$original" > "$(_t_settings)"
        : > "$HOME/.fake/calls"
        fake_unit seerr.service "$state" enabled
        _settings_apply 0 1 >/dev/null; t_eq 0 "$?" "$state"
        t_eq "1" "$SETTINGS_CHANGED" "$state"
        t_not_called '^systemctl --user (stop|start|restart) seerr'
    done
}

test_nothing_is_written_without_an_answer_about_seerr() {
    s_radarr
    local before; before="$(_t_sum)"
    # The user bus cannot be reached
    systemctl() { [[ "$2" != is-active ]] || return 1; t_systemctl "$@"; }
    _settings_apply 0 1 > "$HOME/out"; t_eq 1 "$?"
    t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "Could not tell whether Seerr is running"
    t_not_called '^systemctl --user (stop|start|restart) seerr'
    _t_no_leftovers
}

test_nothing_is_written_when_seerr_is_still_up_after_the_stop() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    local before; before="$(_t_sum)"
    # The stop reports success, and the service carries on
    systemctl() { [[ "$2" != stop ]] || return 0; t_systemctl "$@"; }
    _settings_apply 0 1 > "$HOME/out"; t_eq 1 "$?"
    t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "Could not confirm that Seerr stopped"
    t_called '^systemctl --user start seerr'
    _t_no_leftovers
}

test_the_file_as_seerr_left_it_is_the_one_changed() {
    s_radarr; fake_unit seerr.service active enabled 4242 0
    systemctl() {
        # Seerr writes its settings while it shuts down
        [[ "$2" != stop ]] || _t_edit '.main.applicationTitle = "written on stop"'
        t_systemctl "$@"
    }
    _settings_apply 0 1 >/dev/null
    t_eq "written on stop|1" "$(jq -r '[.main.applicationTitle,(.radarr|length)]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_old_settings_are_used_when_asked() {
    fx_ours standalone; _t_no_apps
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"
    echo '{broken' > "$(_t_settings)"
    # shellcheck disable=SC2034 # read by _settings_apply
    SETTINGS_USE_OLD=1
    _settings_apply 0 0 > "$HOME/out"; t_eq 0 "$?"
    t_eq "1" "$SETTINGS_CHANGED"; t_eq "SEERRKEY" "$(jq -r '.main.apiKey' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "settings.old.json"
}

test_old_settings_are_used_only_once() {
    fx_ours standalone; _t_no_apps
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"
    echo '{broken' > "$(_t_settings)"
    SETTINGS_USE_OLD=1
    _settings_apply 0 0 >/dev/null; t_eq 0 "$?"
    t_eq "0" "$SETTINGS_USE_OLD"
    _t_edit '.main.applicationTitle = "written in between"'
    _settings_apply 0 0 >/dev/null; t_eq 0 "$?"
    t_eq "0" "$SETTINGS_CHANGED"
    t_eq "written in between" "$(jq -r '.main.applicationTitle' "$(_t_settings)")"
}

test_proxy_mode_only_sets_trust_proxy_and_url() {
    fx_ours proxy; _t_no_apps
    _settings_apply 1 0 > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "main.applicationUrl: \"\" → https://host.test$OMBI_BASE_PATH"
    t_contains "$(cat "$HOME/out")" "network.trustProxy: false → true"; t_eq "2" "$(grep -c ' → ' "$HOME/out")"
}

# Without the host's name the address would be written as https:///<user>/ombi
test_proxy_mode_writes_nothing_without_the_name_of_the_host() {
    fx_ours proxy; _t_no_apps
    local before answer; before="$(_t_sum)"
    for answer in "return 1" ":"; do
        eval "hostname() { $answer; }"
        _settings_apply 1 0 > "$HOME/out" 2>&1; t_eq 1 "$?" "hostname: $answer"
        t_eq "$before" "$(_t_sum)"; t_contains "$(cat "$HOME/out")" "Could not read this host's name"
    done
    _t_no_leftovers
    # Standalone writes no address, so it does not need the name
    _settings_apply 0 0 > /dev/null 2>&1; t_eq 0 "$?"; t_eq "$before" "$(_t_sum)"
}

test_standalone_mode_changes_nothing() {
    fx_ours standalone; _t_no_apps
    _t_edit '.main.applicationUrl="https://my.domain" | .network.trustProxy=true'
    _settings_apply 0 0 >/dev/null; t_eq "0" "$SETTINGS_CHANGED"       # the user's own URL and proxy setting are not undone
}

test_invalid_settings_are_never_merged_into() {             # Review Focus 3
    s_radarr
    local bad
    for bad in '[]' 'null' '' '{broken'; do
        printf '%s' "$bad" > "$(_t_settings)"
        _settings_apply 0 1 >/dev/null 2>&1; t_eq 1 "$?" "[$bad]"; t_eq "$bad" "$(cat "$(_t_settings)")"
        _apply_base_settings 1 0 >/dev/null 2>&1; t_eq 1 "$?" "base [$bad]"; t_eq "$bad" "$(cat "$(_t_settings)")"
    done
    _t_no_leftovers
}

test_new_settings_file_gets_the_login_defaults() {
    fx_ours proxy; _t_no_apps
    rm "$(_t_settings)"
    # The node that seerr.service starts is the one that creates the file
    # shellcheck disable=SC2016 # $1 and CONFIG_DIRECTORY belong to the script being written
    printf '%s\n' '#!/bin/sh' 'echo "{\"main\":{},\"network\":{}}" > "$CONFIG_DIRECTORY/settings.json"' > "$HOME/.fake/bin/node"
    _apply_base_settings 1 1 >/dev/null; t_eq 0 "$?"
    t_eq 'false|true|false|true' "$(jq -r '[.main.localLogin,.main.mediaServerLogin,.main.newPlexLogin,.network.trustProxy]|map(tostring)|join("|")' "$(_t_settings)")"
    # An existing file keeps the login options chosen in Seerr
    _t_edit '.main.localLogin = true'
    _apply_base_settings 1 1 >/dev/null
    t_eq "true" "$(jq -r '.main.localLogin' "$(_t_settings)")"
}

# The node that seerr.service starts, making an empty settings.json as Seerr does
_t_node_makes_settings() {
    # shellcheck disable=SC2016 # CONFIG_DIRECTORY belongs to the script being written
    printf '%s\n' '#!/bin/sh' 'echo "{\"main\":{},\"network\":{}}" > "$CONFIG_DIRECTORY/settings.json"' > "$HOME/.fake/bin/node"
}

test_missing_settings_file_is_made_only_when_something_goes_in_it() {
    fx_ours proxy; _t_no_apps; _t_node_makes_settings
    rm "$(_t_settings)"
    fake_unit seerr.service active enabled 4242 0
    _settings_apply 0 0 >/dev/null; t_eq 0 "$?"; t_eq "0" "$SETTINGS_CHANGED"; t_nofile "$(_t_settings)"
    _settings_apply 1 0 >/dev/null; t_eq 0 "$?"; t_eq "1" "$SETTINGS_CHANGED"
    t_eq 'true|false' "$(jq -r '[.network.trustProxy,(.main|has("localLogin"))]|map(tostring)|join("|")' "$(_t_settings)")"
    t_eq "stop start" "$(grep -oE '^systemctl --user (stop|start|restart) seerr' "$HOME/.fake/calls" | awk '{ print $3 }' | tr '\n' ' ' | sed 's/ $//')"
    _t_no_leftovers
}

# Every temporary file made beside settings.json has a name that no user and no Seerr gives a file,
# so that a clean-up can never take a file of theirs
test_work_files_carry_the_scripts_own_name() {
    fx_ours proxy; _t_no_apps; _t_node_makes_settings
    mktemp() { _t_record "mktemp $*"; command mktemp "$@"; }
    _settings_apply 1 0 > /dev/null; t_eq "1" "$SETTINGS_CHANGED"       # an existing file is changed
    rm "$(_t_settings)"
    _settings_apply 1 0 > /dev/null; t_eq "1" "$SETTINGS_CHANGED"       # a missing one is made
    local made; made="$(grep -c '^mktemp ' "$HOME/.fake/calls")"
    [[ "$made" -ge 4 ]] || _t_die "expected the work files of both runs, got $made"
    t_eq "$made" "$(grep -cF "mktemp $HOME/.config/seerr/.seerr-work." "$HOME/.fake/calls")"
    _t_no_leftovers
}

test_missing_settings_file_gets_login_defaults_and_links_with_the_apps() {
    s_radarr; _t_node_makes_settings
    rm "$(_t_settings)"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"; t_eq "1" "$SETTINGS_CHANGED"
    t_eq 'false|KEY1' "$(jq -r '[.main.localLogin,.radarr[0].apiKey]|map(tostring)|join("|")' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: added"
}

# --- The report -------------------------------------------------------------

test_report_masks_secrets_and_names_missing_values() {
    printf '%s' '{"a":{"apiKey":"12345678","Token":"abcdefghi","clientSecret":"","gone":1},"list":[{"tags":[]}]}' > "$HOME/old"
    printf '%s' '{"a":{"apiKey":"87654321x","Token":"","clientSecret":"s","PASSWORD":"hunter2hunter2"},"list":[{"tags":[5]}]}' > "$HOME/new"
    local out; out="$(_settings_diff_report "$HOME/old" "$HOME/new")"
    t_contains "$out" 'a.apiKey: **** → ****321x'
    t_contains "$out" 'a.Token: ****fghi → ""'
    t_contains "$out" 'a.clientSecret: "" → ****'
    t_contains "$out" 'a.PASSWORD: (not set) → ****ter2'
    t_contains "$out" 'a.gone: 1 → (not set)'
    t_contains "$out" 'list[0].tags[0]: (not set) → 5'
    t_eq "6" "$(wc -l <<< "$out" | tr -d ' ')"
    t_eq "nothing to change" "$(_settings_diff_report "$HOME/old" "$HOME/old")"
}

# The report and the list of changed names write a path the same way
test_a_changed_setting_is_named_one_way() {
    _t_path_name() { jq -rn --argjson p "$1" "$JQ_PATH_NAME"' $p | path_name'; }
    t_eq "network.trustProxy" "$(_t_path_name '["network","trustProxy"]')"
    t_eq "radarr[1]" "$(_t_path_name '["radarr",1]')"
    t_eq "radarr[1].tags[0]" "$(_t_path_name '["radarr",1,"tags",0]')"
    t_eq "" "$(_t_path_name '[]')"
    fx_ours standalone; _detect; _backup_create x settings > /dev/null
    cp "$(_t_settings)" "$HOME/old"
    _t_edit '.network.trustProxy = true | .radarr = [{"tags":[1]},{"tags":[2,3]}]'
    t_contains "$(_settings_diff_report "$HOME/old" "$(_t_settings)")" "radarr[1].tags[0]: (not set) → 2"
    t_contains "$(_settings_changed_names "$BACKUP_DIR")" "Changed in settings.json: network.trustProxy, radarr[0], radarr[1]"
}

test_report_masks_notification_and_push_secrets() {
    printf '%s' '{}' > "$HOME/old"
    printf '%s' '{"email":{"authPass":"mailpass-1111"},"discord":{"webhookUrl":"https://hooks.example/abc-2222"},"telegram":{"botAPI":"123456:bot-3333"},"webhook":{"authHeader":"Bearer head-4444"},"vapidPrivate":"private-5555","vapidPublic":"public-6666"}' > "$HOME/new"
    local out; out="$(_settings_diff_report "$HOME/old" "$HOME/new")"
    t_contains "$out" 'email.authPass: (not set) → ****1111'
    t_contains "$out" 'discord.webhookUrl: (not set) → ****2222'
    t_contains "$out" 'telegram.botAPI: (not set) → ****3333'
    t_contains "$out" 'webhook.authHeader: (not set) → ****4444'
    t_contains "$out" 'vapidPrivate: (not set) → ****5555'
    t_contains "$out" 'vapidPublic: (not set) → public-6666'
}

test_report_masks_private_keys() {
    printf '%s' '{"main":{"pgpPrivateKey":"old-pgp-key-0000"}}' > "$HOME/old"
    printf '%s' '{"main":{"pgpPrivateKey":"new-pgp-key-7777","PRIVATEKEY":"upper-8888"},"vapidPrivate":"vapid-5555","list":[{"privateToken":"listed-9999"}],"vapidPublic":"public-6666"}' > "$HOME/new"
    local out; out="$(_settings_diff_report "$HOME/old" "$HOME/new")"
    t_contains "$out" 'main.pgpPrivateKey: ****0000 → ****7777'
    t_contains "$out" 'main.PRIVATEKEY: (not set) → ****8888'
    t_contains "$out" 'vapidPrivate: (not set) → ****5555'
    t_contains "$out" 'list[0].privateToken: (not set) → ****9999'
    t_contains "$out" 'vapidPublic: (not set) → public-6666'
    [[ "$out" != *pgp-key* && "$out" != *upper-* ]] || _t_die "a private key was printed"
}

# What a notification agent holds is shown without any part of it: a password can be short enough
# for its last four characters to be half of it, and an address can hold a token in any place. What
# is no text, as a port or a switch, is shown as it is.
test_report_shows_nothing_of_the_text_a_notification_agent_holds() {
    printf '%s' '{"notifications":{"agents":{"email":{"enabled":true,"options":{"authPass":"hunter2xy","smtpHost":"smtp.mail.test","smtpPort":465}},"gotify":{"options":{"url":"https://gotify.test/app-5678","token":"tok"}},"webhook":{"options":{"customHeaders":[{"key":"X-Token","value":"headervalue-1234"}]}}}}}' > "$HOME/old"
    printf '%s' '{"notifications":{"agents":{"email":{"enabled":false,"options":{"smtpHost":"","smtpPort":587}},"gotify":{"options":{"url":"","token":"newtoken-9999"}},"webhook":{"options":{}}}}}' > "$HOME/new"
    local out; out="$(_settings_diff_report "$HOME/old" "$HOME/new")"
    t_contains "$out" 'notifications.agents.email.options.authPass: **** → (not set)'
    t_contains "$out" 'notifications.agents.email.options.smtpHost: **** → ""'
    t_contains "$out" 'notifications.agents.email.options.smtpPort: 465 → 587'
    t_contains "$out" 'notifications.agents.email.enabled: true → false'
    t_contains "$out" 'notifications.agents.gotify.options.url: **** → ""'
    t_contains "$out" 'notifications.agents.gotify.options.token: **** → ****'
    t_contains "$out" 'notifications.agents.webhook.options.customHeaders[0].key: **** → (not set)'
    t_contains "$out" 'notifications.agents.webhook.options.customHeaders[0].value: **** → (not set)'
    t_eq "8" "$(wc -l <<< "$out" | tr -d ' ')"
    t_eq "" "$(grep -E 'r2xy|mail\.test|5678|9999|1234|X-Token' <<< "$out" || true)" "parts of what the agents hold"
}

test_api_keys_are_not_printed_or_put_on_a_command_line() {
    local key=0123456789abcdef0123456789abcdef
    s_radarr; _t_radarr_xml "$key"
    _settings_apply 0 1 > "$HOME/out" 2>&1
    t_eq "$key" "$(jq -r '.radarr[0].apiKey' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "radarr[0].apiKey: (not set) → ****cdef"
    t_eq "" "$(grep -h "$key" "$HOME/out" "$HOME/.fake/calls" || true)"
}

# A proxy named in the environment would be sent the API key
test_app_probes_never_go_through_a_proxy() {
    s_radarr; _settings_apply 0 1 > /dev/null 2>&1
    t_called '^curl .*/api/v3/'
    t_eq "" "$(grep '^curl ' "$HOME/.fake/calls" | grep -v -- '--noproxy \* ' || true)"
    rm "$HOME/.fake/calls"
    s_tautulli; fake_http "$LOCAL_TAUTULLI" 200 "$OK_REPLY"; _settings_apply 0 1 > /dev/null 2>&1
    t_called '^curl .*/api/v2'
    t_eq "" "$(grep '^curl ' "$HOME/.fake/calls" | grep -v -- '--noproxy \* ' || true)"
}

# curl repeats a key to whatever host a redirect names: a header it was given, and a query the
# redirect keeps. So no redirect is followed where a key is sent, and an app that answers with one
# does not answer there.
test_radarr_that_answers_with_a_redirect_is_not_followed_with_the_key() {
    fx_ours standalone
    fake_http '127.0.0.1:7878/api/v3/system/status' 307 'http://other.test:7878/api/v3/system/status'
    fake_http 'other.test:7878/api/v3/system/status' 200 '{"version":"5"}'
    ! _arr_answers 127.0.0.1 http://127.0.0.1:7878 KEY1 || _t_die "took a redirect for an answer"
    t_called '^curl .*http://127\.0\.0\.1:7878/api/v3/system/status$'
    t_not_called 'other\.test'
    t_eq 1 "$(grep -c 'X-Api-Key: KEY1' "$HOME/.fake/curl_stdin")"
}

test_tautulli_that_answers_with_a_redirect_is_not_followed_with_the_key() {
    fx_ours standalone
    fake_http '127.0.0.1:8181/api/v2' 302 'http://other.test:8181/api/v2'
    fake_http 'other.test:8181/api/v2' 200 "$OK_REPLY"
    ! _tautulli_answers 127.0.0.1 http://127.0.0.1:8181 TKEY || _t_die "took a redirect for an answer"
    t_called '^curl .*http://127\.0\.0\.1:8181/api/v2$'
    t_not_called 'other\.test'
}

# Radarr sends a request that lacks its URL base on to the same path under it, so a link stored
# without the base answered only through that redirect. It now counts as one that does not answer,
# and is repaired to the address the app's own config names.
test_link_that_answers_only_through_a_redirect_is_repaired_to_the_apps_own_address() {
    s_radarr; put_radarr "[$(jq -c '.hostname="127.0.0.1"|.port=7878|.useSsl=false|.baseUrl=""' <<< "$USER_LINK")]"
    fake_http 'http://127.0.0.1:7878/api/v3/system/status' 307 "http://$ARR/system/status"
    _settings_apply 0 1 > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Radarr: connection repaired"
    t_eq '127.0.0.1|7878|false|/u/radarr|KEY1' "$(jq -r '.radarr[0]|[.hostname,.port,.useSsl,.baseUrl,.apiKey]|map(tostring)|join("|")' "$(_t_settings)")"
    t_not_called 'followed a redirect'
}

# The curl calls that do follow redirects are the downloads from GitHub, which carry no key and take
# no redirect to anything but https
test_only_the_downloads_follow_redirects() {
    local line found=0
    while IFS= read -r line; do
        found=$((found + 1))
        [[ "$line" == *"--proto-redir '=https'"* ]] || _t_die "follows redirects: $line"
    done < <(grep -E 'curl |opts=' "$T_ROOT/seerr.sh" | grep -E -- '(^|[[:space:](])-[A-Za-z]*L[A-Za-z]*([[:space:])]|$)|--location')
    ((found >= 3)) || _t_die "found only $found curl calls that follow redirects"
}

# --- Tautulli ---------------------------------------------------------------

LOCAL_TAUTULLI=http://127.0.0.1:8181/u/tautulli/api/v2
OK_REPLY='{"response":{"result":"success"}}'

put_tautulli() {
    # shellcheck disable=SC2016 # $t is a jq variable
    _t_edit --argjson t "$1" '.tautulli = $t'
}

test_tautulli_working_link_is_unchanged() {
    s_tautulli
    put_tautulli '{"hostname":"host.test","port":443,"useSsl":true,"urlBase":"/u/tautulli","apiKey":"TKEY","externalUrl":"https://x"}'
    fake_http 'https://host.test:443/u/tautulli/api/v2' 200 "$OK_REPLY"
    _settings_apply 0 1 >/dev/null; t_eq "0" "$SETTINGS_CHANGED"
}

test_tautulli_key_goes_to_curl_on_stdin_with_the_status_command() {
    s_tautulli
    fake_http "$LOCAL_TAUTULLI" 200 "$OK_REPLY"
    curl() { cat >> "$HOME/sent"; _t_curl "$@"; }
    _settings_apply 0 1 >/dev/null
    t_contains "$(cat "$HOME/sent")" "apikey=TKEY&cmd=status"
    t_not_called 'TKEY'
    t_eq '127.0.0.1|8181|false|/u/tautulli|TKEY' "$(jq -r '.tautulli|[.hostname,.port,.useSsl,.urlBase,.apiKey]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_tautulli_broken_link_is_repaired_only_when_the_local_one_answers() {
    s_tautulli
    put_tautulli '{"hostname":"host.test","port":443,"useSsl":true,"apiKey":"TKEY","externalUrl":"https://x"}'
    fake_http "$LOCAL_TAUTULLI" 200 '{"response":{"result":"error"}}'
    local before; before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"
    t_eq "$before" "$(_t_sum)"; t_contains "$(cat "$HOME/out")" "Tautulli: not answering, left unchanged"
    fake_http "$LOCAL_TAUTULLI" 200 "$OK_REPLY"
    _settings_apply 0 1 > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Tautulli: connection repaired"
    t_eq '127.0.0.1|8181|false|/u/tautulli|https://x' "$(jq -r '.tautulli|[.hostname,.port,.useSsl,.urlBase,.externalUrl]|map(tostring)|join("|")' "$(_t_settings)")"
}

test_tautulli_is_not_added_without_an_answer_or_over_another_server_or_shape() {
    s_tautulli
    local before; before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"
    t_eq "$before" "$(_t_sum)" "no answer"; t_contains "$(cat "$HOME/out")" "Tautulli: not answering"
    fake_http "$LOCAL_TAUTULLI" 200 "$OK_REPLY"
    put_tautulli '{"hostname":"other.host","port":8181,"apiKey":"OTHER"}'
    before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"
    t_eq "$before" "$(_t_sum)" "another server"; t_contains "$(cat "$HOME/out")" "different Tautulli"
    put_tautulli '[]'
    before="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"
    t_eq "$before" "$(_t_sum)" "a list"; t_contains "$(cat "$HOME/out")" "Tautulli: settings have an unknown shape, left unchanged"
}

# --- An app that answers on every address --------------------------------------

# Its link gets this user's subnet address when one was found, and 127.0.0.1 when none was. An app
# that names an address of its own keeps it.
test_bind_address_for_every_address_becomes_the_subnet_address_or_loopback() {
    local any own
    for any in "" "*" "0.0.0.0" "::" "[::]"; do
        SUBNET_IP=""; t_eq "127.0.0.1" "$(_normalize_bind_host "$any")" "[$any] without a subnet address"
        SUBNET_IP=10.0.0.5; t_eq "10.0.0.5" "$(_normalize_bind_host "$any")" "[$any] with a subnet address"
    done
    for own in 10.9.9.9 127.0.0.1 localhost 192.168.1.2 "::1" app.test; do
        SUBNET_IP=""; t_eq "$own" "$(_normalize_bind_host "$own")" "[$own] without a subnet address"
        SUBNET_IP=10.0.0.5; t_eq "$own" "$(_normalize_bind_host "$own")" "[$own] with a subnet address"
    done
}

# Radarr answers at this address and no longer at 127.0.0.1  $1 = the address
s_radarr_answers_at() {
    fake_http 127.0.0.1:7878 502 ''
    fake_http "$1:7878/u/radarr/api/v3/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$1:7878/u/radarr/api/v3/rootfolder" 200 '[{"path":"/m"}]'
    fake_http "$1:7878/u/radarr/api/v3/system/status" 200 '{"version":"5"}'
}

test_radarr_on_every_address_is_linked_at_the_subnet_address() {
    s_radarr; s_radarr_answers_at 10.0.0.5
    SUBNET_IP=10.0.0.5
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '10.0.0.5|7878|false|/u/radarr|KEY1' "$(jq -r '.radarr[0]|[.hostname,.port,.useSsl,.baseUrl,.apiKey]|map(tostring)|join("|")' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: added (10.0.0.5:7878/u/radarr,"
    t_not_called '127\.0\.0\.1:7878'
    # A second run finds its own link there and changes nothing
    local after; after="$(_t_sum)"
    _settings_apply 0 1 > "$HOME/out"; t_eq "0" "$SETTINGS_CHANGED"; t_eq "$after" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "Radarr: already linked, left unchanged"
}

test_radarr_with_an_address_of_its_own_keeps_it_whatever_the_subnet_address() {
    s_radarr; s_radarr_answers_at 10.9.9.9
    sed -i 's|<BindAddress>\*</BindAddress>|<BindAddress>10.9.9.9</BindAddress>|' "$HOME/radarr.xml"
    SUBNET_IP=10.0.0.5
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '10.9.9.9|7878' "$(jq -r '.radarr[0]|[.hostname,.port]|map(tostring)|join("|")' "$(_t_settings)")"
    t_not_called '10\.0\.0\.5'
}

# A link that works is never moved: one made at 127.0.0.1 stays there once a subnet address is known
test_a_working_link_at_loopback_stays_when_a_subnet_address_is_found_later() {
    s_radarr; _settings_apply 0 1 > /dev/null
    t_eq "127.0.0.1" "$(jq -r '.radarr[0].hostname' "$(_t_settings)")"
    local before; before="$(_t_sum)"
    SUBNET_IP=10.0.0.5
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"; t_eq "0" "$SETTINGS_CHANGED"
    t_eq "$before" "$(_t_sum)"; t_eq 1 "$(jq '.radarr | length' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: already linked, left unchanged"
}

# A Tautulli that serves HTTPS itself has a certificate that is checked at every address but a
# loopback one, so that one stays at 127.0.0.1
test_tautulli_on_every_address_is_linked_at_the_subnet_address_unless_it_serves_https() {
    s_tautulli; SUBNET_IP=10.0.0.5
    fake_http http://10.0.0.5:8181/u/tautulli/api/v2 200 "$OK_REPLY"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '10.0.0.5|8181|false' "$(jq -r '.tautulli|[.hostname,.port,.useSsl]|map(tostring)|join("|")' "$(_t_settings)")"
    t_contains "$(cat "$HOME/out")" "Tautulli: added (10.0.0.5:8181/u/tautulli)"
    s_tautulli; sed -i 's/^enable_https = 0$/enable_https = 1/' "$HOME/t.ini"; rm "$HOME/.fake/calls"
    fake_http https://127.0.0.1:8181/u/tautulli/api/v2 200 "$OK_REPLY"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '127.0.0.1|8181|true' "$(jq -r '.tautulli|[.hostname,.port,.useSsl]|map(tostring)|join("|")' "$(_t_settings)")"
    t_not_called '10\.0\.0\.5'
    # Without a subnet address it is 127.0.0.1 either way
    s_tautulli
    # shellcheck disable=SC2034 # read by seerr.sh
    SUBNET_IP=""
    fake_http "$LOCAL_TAUTULLI" 200 "$OK_REPLY"
    _settings_apply 0 1 > "$HOME/out"; t_eq 0 "$?"
    t_eq '127.0.0.1|8181|false' "$(jq -r '.tautulli|[.hostname,.port,.useSsl]|map(tostring)|join("|")' "$(_t_settings)")"
}

# --- The address of Jellyfin or Emby for a browser ---------------------------
# Seerr makes its links to a film or a show from this address, and from the one it asks the server
# at itself when it has none: an address inside the host, which no browser reaches.

# Seerr's settings name Jellyfin or Emby as its server, at an address inside the host, and hold no
# address for a browser  $1 = Seerr's number for the server (2 Jellyfin, 3 Emby)
s_media() {
    fx_ours standalone; _t_no_apps
    # shellcheck disable=SC2016 # $type is a jq variable
    _t_edit --argjson type "$1" '.main.mediaServerType = $type
        | .jellyfin = {name: "home", ip: "10.9.8.7", port: 8096, useSsl: false, urlBase: "",
            externalHostname: "", serverId: "abc123", apiKey: "MEDIAKEY", libraries: []}'
}

# The host's web server answers for a media server at /<user>/<app>
# $1 = jellyfin | emby  $2 = the status  $3 = the reply
s_media_public() {
    fake_http "https://host.test/$(whoami)/$1/System/Info/Public" "$2" "$3"
}

_t_external() {
    jq -r '.jellyfin.externalHostname' "$(_t_settings)"
}

test_external_address_of_jellyfin_is_the_one_the_host_serves_it_at() {
    s_media 2; s_media_public jellyfin 200 '{"Id":"abc123","ServerName":"home"}'
    local url; url="https://host.test/$(whoami)/jellyfin"
    _settings_apply 0 0 > "$HOME/out"; t_eq "1" "$SETTINGS_CHANGED"
    t_eq "$url" "$(_t_external)"
    t_contains "$(cat "$HOME/out")" "Jellyfin: links in Seerr open at $url"
    t_contains "$(cat "$HOME/out")" "jellyfin.externalHostname: \"\" → $url"; t_eq "1" "$(grep -c ' → ' "$HOME/out")"
    # Asked without a proxy, and an error page is no answer
    t_called "^curl .*--noproxy \* .*$url/System/Info/Public\$"
    t_called "^curl .*(--fail|-[a-zA-Z]*f)[a-zA-Z]* .*$url/System/Info/Public\$"
    _t_no_leftovers
}

test_external_address_of_emby_is_the_one_the_host_serves_it_at() {
    s_media 3; s_media_public emby 200 '{"Id":"abc123","ServerName":"home"}'
    # Jellyfin is served too, and is not the server Seerr is signed in to
    s_media_public jellyfin 200 '{"Id":"abc123","ServerName":"other"}'
    _settings_apply 0 0 > "$HOME/out"; t_eq "1" "$SETTINGS_CHANGED"
    t_eq "https://host.test/$(whoami)/emby" "$(_t_external)"
    t_contains "$(cat "$HOME/out")" "Emby: links in Seerr open at https://host.test/$(whoami)/emby"
    t_not_called "/$(whoami)/jellyfin/System/Info/Public"
}

test_external_address_is_written_once() {
    s_media 2; s_media_public jellyfin 200 '{"Id":"abc123"}'
    _settings_apply 0 0 > /dev/null; t_eq "1" "$SETTINGS_CHANGED"
    local before; before="$(_t_sum)"; : > "$HOME/.fake/calls"
    fake_unit seerr.service active enabled 4242 0
    _settings_apply 0 0 > "$HOME/out"; t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "nothing to change"
    t_not_called 'System/Info/Public'; t_not_called '^systemctl --user stop'
}

# Only the server that Seerr is signed in to counts: it names the Id that Seerr stored
test_external_address_is_not_written_where_another_server_or_none_answers() {
    local reply before
    s_media 2; before="$(_t_sum)"
    _settings_apply 0 0 > "$HOME/out"; t_eq "0" "$SETTINGS_CHANGED" "nothing answers"; t_eq "$before" "$(_t_sum)"
    t_contains "$(cat "$HOME/out")" "nothing to change"
    for reply in '{"Id":"another"}' '{"ServerName":"abc123"}' '{"Id":["abc123"]}' '"abc123"' '<html>abc123</html>' ''; do
        s_media_public jellyfin 200 "$reply"
        _settings_apply 0 0 > "$HOME/out"; t_eq "0" "$SETTINGS_CHANGED" "[$reply]"; t_eq "$before" "$(_t_sum)" "[$reply]"
        t_contains "$(cat "$HOME/out")" "nothing to change"
    done
    # An error page that names the Id is no answer of the server's either
    for reply in 404 502; do
        s_media_public jellyfin "$reply" '{"Id":"abc123"}'
        _settings_apply 0 0 > /dev/null; t_eq "0" "$SETTINGS_CHANGED" "status $reply"; t_eq "$before" "$(_t_sum)" "status $reply"
    done
    _t_no_leftovers
}

test_external_address_of_the_users_own_is_kept() {
    s_media 2; s_media_public jellyfin 200 '{"Id":"abc123"}'
    _t_edit '.jellyfin.externalHostname = "https://my.domain/jf"'
    local before; before="$(_t_sum)"
    _settings_apply 0 0 > /dev/null; t_eq "0" "$SETTINGS_CHANGED"; t_eq "$before" "$(_t_sum)"
    t_not_called 'System/Info/Public'
}

test_external_address_is_for_jellyfin_and_emby_alone() {
    local type before
    s_media 2
    s_media_public jellyfin 200 '{"Id":"abc123"}'; s_media_public emby 200 '{"Id":"abc123"}'
    s_media_public plex 200 '{"Id":"abc123"}'
    # Plex, and a Seerr without a media server
    for type in 1 4 null '"2"'; do
        # shellcheck disable=SC2016 # $type is a jq variable
        _t_edit --argjson type "$type" '.main.mediaServerType = $type'; before="$(_t_sum)"
        _settings_apply 0 0 > /dev/null; t_eq "0" "$SETTINGS_CHANGED" "type $type"; t_eq "$before" "$(_t_sum)" "type $type"
    done
    # A server that Seerr holds no Id of, or no address of, is not one it is signed in to
    _t_edit '.main.mediaServerType = 2 | .jellyfin.serverId = ""'; before="$(_t_sum)"
    s_media_public jellyfin 200 '{"Id":""}'
    _settings_apply 0 0 > /dev/null; t_eq "0" "$SETTINGS_CHANGED" "no Id"; t_eq "$before" "$(_t_sum)" "no Id"
    s_media_public jellyfin 200 '{"Id":"abc123"}'
    _t_edit '.jellyfin.serverId = "abc123" | .jellyfin.ip = ""'; before="$(_t_sum)"
    _settings_apply 0 0 > /dev/null; t_eq "0" "$SETTINGS_CHANGED" "no address"; t_eq "$before" "$(_t_sum)" "no address"
    t_not_called 'System/Info/Public'
}

# The address is made of the host's name: without one nothing is asked, and nothing fails
test_external_address_is_not_written_without_the_name_of_the_host() {
    s_media 2; s_media_public jellyfin 200 '{"Id":"abc123"}'
    local before answer; before="$(_t_sum)"
    for answer in "return 1" ":" "printf 'not a/name\n'"; do
        eval "hostname() { $answer; }"
        _settings_apply 0 0 > /dev/null 2>&1; t_eq 0 "$?" "hostname: $answer"
        t_eq "$before" "$(_t_sum)" "hostname: $answer"
    done
    t_not_called 'System/Info/Public'
}

# Settings that are restored as not set up hold no media server any more
test_external_address_is_not_written_to_settings_made_as_new() {
    s_media 2; s_media_public jellyfin 200 '{"Id":"abc123"}'
    # shellcheck disable=SC2034 # read by seerr.sh
    SETTINGS_AS_NEW=1
    _settings_apply 0 0 > /dev/null; t_eq 0 "$?"
    t_eq "" "$(_t_external)"
    t_not_called 'System/Info/Public'
}
