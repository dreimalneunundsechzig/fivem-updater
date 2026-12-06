#!/usr/bin/env bash
#
# FiveM Updater - automatic FXServer artifact updates with Discord announcements
# Based on Twe3x/fivem-installer (GPL-3.0)
#

# ------------------------------------------------------------------ config ---

WEBHOOK_URL="https://discord.com/api/webhooks/XXXXXXXX/YYYYYYYY"
MENTION_ROLE_ID=""

FIVEM_EDITION="legacy"              # legacy | enhanced

BASE_DIR="/home/FiveM"
SERVER_DIR="${BASE_DIR}/server"
START_SCRIPT="${BASE_DIR}/start.sh"
SCREEN_NAME="fivem"
TXADMIN_PORT=40120
GAME_PORT=30120                     # "" disables the game port health check

CHECK_TIME="18:00"
UPDATE_TIME="00:00"
EXPECTED_DOWNTIME="Approx. 2-5 minutes"

BRAND_NAME="Mandora Roleplay"
BRAND_TEAM="Mandora Roleplay | Development"
BRAND_COLOR="#C9A227"
BRAND_LOGO_URL=""
BRAND_WEBSITE=""
NOTIFY_RESULT=true

STATE_DIR="/var/lib/fivem-updater"
LOG_FILE="/var/log/fivem-updater.log"
CRON_FILE="/etc/cron.d/fivem-updater"
INSTALL_PATH="/usr/local/sbin/fivem-updater"
CONFIG_FILE="/etc/fivem-updater.conf"
DOWNLOAD_PAGE="https://docs.fivem.net/docs/server-download/"

# shellcheck disable=SC1090
[[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"


set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

COLOR_SUCCESS=3908956
COLOR_FAILURE=15548997
STAGING_DIR="${SERVER_DIR}/.update-staging"
BACKUP_DIR="${SERVER_DIR}/.update-backup"

usage() {
    cat <<EOF
Usage: fivem-updater <command>

  install         Install cron jobs and record the current build
  uninstall       Remove the cron jobs
  check           Look for a new build and announce it
  run             Apply a scheduled update
  now [--force]   Update immediately
  status          Show installed, pending and latest build
  test            Send a test message to the Discord webhook
EOF
}

log() {
    local line
    line="[$(date '+%F %T')] $*"
    echo "$line" >>"$LOG_FILE"
    [[ -t 1 ]] && echo "$line"
    return 0
}

die() { log "ERROR: $*"; exit 1; }

low() { nice -n 19 ionice -c3 "$@"; }

require_root() { [[ $EUID -eq 0 ]] || { echo "Please run as root." >&2; exit 1; }; }

require_tools() {
    local missing=() tool
    for tool in curl jq screen lsof tar xz flock nice ionice pgrep; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    ((${#missing[@]})) && die "Missing tools: ${missing[*]} (apt install -y curl jq screen lsof tar xz-utils util-linux procps)"
    return 0
}

state_get() { [[ -f "${STATE_DIR}/$1" ]] && cat "${STATE_DIR}/$1"; return 0; }
state_set() { printf '%s\n' "$2" >"${STATE_DIR}/$1"; }
state_del() { rm -f "${STATE_DIR}/$1"; }

acquire_lock() {
    exec 9>"${STATE_DIR}/lock"
    flock -n 9 || { log "Another run is active, exiting."; exit 0; }
}

edition_label() {
    case "$FIVEM_EDITION" in
        legacy)   echo "Legacy" ;;
        enhanced) echo "GTA V Enhanced" ;;
    esac
}

build_of() {
    local b
    b=$(grep -oE '/[0-9]{3,}-[0-9a-f]+/' <<<"$1" | head -n1 | grep -oE '[0-9]{3,}' | head -n1)
    echo "${b:-unknown}"
}

next_update_ts() {
    local ts
    ts=$(date -d "today ${UPDATE_TIME}" +%s)
    ((ts <= $(date +%s))) && ts=$(date -d "tomorrow ${UPDATE_TIME}" +%s)
    echo "$ts"
}

fetch_latest() {
    local key url
    case "$FIVEM_EDITION" in
        legacy)   key='.props.pageProps.legacy.latest.linux[0].downloadURL' ;;
        enhanced) key='.props.pageProps.enhanced.linux[0].downloadURL' ;;
        *)        die "FIVEM_EDITION must be 'legacy' or 'enhanced'" ;;
    esac

    url=$(curl -fsSL --max-time 30 "$DOWNLOAD_PAGE" \
        | sed -n 's/.*__NEXT_DATA__" type="application\/json">\(.*\)<\/script>.*/\1/p' \
        | jq -r "${key} // empty" 2>/dev/null)

    [[ "$url" == https://* ]] || return 1
    echo "$url"
}


field() {
    jq -cn --arg n "$1" --arg v "$2" --argjson i "${3:-true}" '{name:$n, value:$v, inline:$i}'
}

send_embed() {
    local title=$1 desc=$2 color=$3 fields=$4 ping=${5:-false} payload

    [[ "$WEBHOOK_URL" == https://* && "$WEBHOOK_URL" != *XXXXXXXX* ]] || {
        log "Webhook not configured, skipping Discord message."; return 0; }

    payload=$(jq -cn \
        --arg user "$BRAND_NAME" --arg logo "$BRAND_LOGO_URL" --arg site "$BRAND_WEBSITE" \
        --arg title "$title" --arg desc "$desc" --argjson color "$color" \
        --argjson fields "$fields" --arg footer "$BRAND_TEAM" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg role "$MENTION_ROLE_ID" --argjson ping "$ping" '
        def opt($k; $v): if $v != "" then {($k): $v} else {} end;
        {
          username: $user,
          allowed_mentions: { parse: [], roles: (if $ping and $role != "" then [$role] else [] end) },
          embeds: [
            {
              title: $title,
              description: $desc,
              color: $color,
              fields: $fields,
              timestamp: $ts,
              author: ({ name: $user } + opt("url"; $site) + opt("icon_url"; $logo)),
              footer: ({ text: $footer } + opt("icon_url"; $logo))
            } + (if $logo != "" then { thumbnail: { url: $logo } } else {} end)
          ]
        }
        + opt("avatar_url"; $logo)
        + (if $ping and $role != "" then { content: ("<@&" + $role + ">") } else {} end)')

    curl -fsS --max-time 15 --retry 2 -H 'Content-Type: application/json' \
        -d "$payload" "$WEBHOOK_URL" >/dev/null \
        || log "WARNING: Discord webhook request failed."
}

announce_update() {
    local ts=$1 old_build=$2 new_build=$3 fields desc
    desc="A new FiveM server build has been released. To keep ${BRAND_NAME} stable, secure and up to date, the server will be updated during a short maintenance window."
    desc+=$'\n\n'"Please finish your current activities and leave the server safely before the scheduled time. The server will come back online automatically once the update is complete."

    fields=$(jq -cs '.' \
        <(field "Scheduled for" "<t:${ts}:F>"$'\n'"<t:${ts}:R>") \
        <(field "Expected downtime" "$EXPECTED_DOWNTIME") \
        <(field "Component" "FXServer Artifacts ($(edition_label))") \
        <(field "Build" "\`${old_build}\` to \`${new_build}\`"))

    send_embed "Scheduled Maintenance" "$desc" "$((16#${BRAND_COLOR#\#}))" "$fields" true
}

notify_success() {
    [[ "$NOTIFY_RESULT" == true ]] || return 0
    local build=$1 duration=$2 fields
    fields=$(jq -cs '.' \
        <(field "Status" "Online") \
        <(field "Build" "\`${build}\`") \
        <(field "Duration" "${duration}s"))
    send_embed "Maintenance Complete" \
        "The scheduled server update has been completed successfully. ${BRAND_NAME} is back online and ready to join." \
        "$COLOR_SUCCESS" "$fields"
}

notify_failure() {
    [[ "$NOTIFY_RESULT" == true ]] || return 0
    local reason=$1 fields
    fields=$(jq -cs '.' <(field "Status" "Online - previous build") <(field "Details" "$reason" false))
    send_embed "Maintenance Postponed" \
        "The scheduled server update could not be completed. The server continues to run on the previous build. Our development team has been notified and will reschedule the update." \
        "$COLOR_FAILURE" "$fields"
}


port_listening() { lsof -Pi ":$1" -sTCP:LISTEN -t >/dev/null 2>&1; }

server_running() {
    pgrep -f -- "${SERVER_DIR}/alpine" >/dev/null 2>&1 || port_listening "$TXADMIN_PORT"
}

wait_stopped() {
    local i
    for ((i = 0; i < $1; i++)); do server_running || return 0; sleep 1; done
    return 1
}

kill_server() {
    local sig=$1 pids
    pkill "-${sig}" -f -- "${SERVER_DIR}/alpine" >/dev/null 2>&1
    pids=$(lsof -Pi ":${TXADMIN_PORT}" -sTCP:LISTEN -t 2>/dev/null)
    # shellcheck disable=SC2086
    [[ -n "$pids" ]] && kill "-${sig}" $pids 2>/dev/null
    return 0
}

stop_server() {
    log "Stopping server..."
    screen -S "$SCREEN_NAME" -X quit >/dev/null 2>&1
    wait_stopped 30 && return 0
    log "Server still running, sending SIGTERM."
    kill_server TERM
    wait_stopped 15 && return 0
    log "Server still running, sending SIGKILL."
    kill_server KILL
    wait_stopped 5
}

start_server() {
    log "Starting server..."
    [[ -f "$START_SCRIPT" ]] || { log "Start script $START_SCRIPT not found."; return 1; }
    (cd "$SERVER_DIR" && bash "$START_SCRIPT" >/dev/null 2>&1)
}

wait_online() {
    local i
    for ((i = 0; i < 120; i++)); do port_listening "$TXADMIN_PORT" && break; sleep 1; done
    port_listening "$TXADMIN_PORT" || return 1
    [[ -z "$GAME_PORT" ]] && return 0
    for ((i = 0; i < 180; i++)); do port_listening "$GAME_PORT" && return 0; sleep 1; done
    return 1
}


NEW_ENTRIES=()

swap_in() {
    local entry name
    rm -rf "$BACKUP_DIR"
    mkdir -p "$BACKUP_DIR"
    NEW_ENTRIES=()
    shopt -s dotglob nullglob
    for entry in "$STAGING_DIR"/*; do
        name=${entry##*/}
        [[ -e "${SERVER_DIR}/${name}" ]] && mv "${SERVER_DIR}/${name}" "$BACKUP_DIR/"
        mv "$entry" "${SERVER_DIR}/"
        NEW_ENTRIES+=("$name")
    done
    shopt -u dotglob nullglob
}

rollback() {
    local name entry
    log "Rolling back to previous build..."
    for name in "${NEW_ENTRIES[@]}"; do rm -rf "${SERVER_DIR:?}/${name}"; done
    shopt -s dotglob nullglob
    for entry in "$BACKUP_DIR"/*; do mv "$entry" "${SERVER_DIR}/"; done
    shopt -u dotglob nullglob
}

do_update() {
    local url=$1 archive started build
    archive=${url##*/}
    build=$(build_of "$url")
    started=$(date +%s)
    log "Starting update to build ${build} ($(edition_label))."

    # Prepare the new build while the server keeps running
    rm -rf "$STAGING_DIR"
    mkdir -p "$STAGING_DIR"
    if ! low curl -fsSL --retry 3 --retry-delay 10 --max-time 1200 -o "${STAGING_DIR}/${archive}" "$url"; then
        rm -rf "$STAGING_DIR"
        log "Download failed."; notify_failure "Download of the new build failed."; return 1
    fi
    if ! low tar -xf "${STAGING_DIR}/${archive}" -C "$STAGING_DIR"; then
        rm -rf "$STAGING_DIR"
        log "Unpacking failed."; notify_failure "The downloaded archive could not be unpacked."; return 1
    fi
    rm -f "${STAGING_DIR:?}/${archive}"

    if ! stop_server; then
        rm -rf "$STAGING_DIR"
        start_server
        log "Server could not be stopped."; notify_failure "The server could not be stopped."; return 1
    fi

    swap_in
    rm -rf "$STAGING_DIR"
    start_server

    if wait_online; then
        state_set installed "$url"
        state_del pending
        state_del pending_ts
        log "Update to build ${build} completed in $(( $(date +%s) - started ))s."
        notify_success "$build" "$(( $(date +%s) - started ))"
        return 0
    fi

    log "Server did not come online with the new build."
    stop_server
    rollback
    start_server
    wait_online || log "WARNING: Server did not come online after rollback either!"
    notify_failure "The new build did not start correctly. The previous build has been restored."
    return 1
}


cmd_check() {
    local latest installed pending ts
    latest=$(fetch_latest) || die "Could not determine the latest artifact version."
    installed=$(state_get installed)

    if [[ -z "$installed" ]]; then
        state_set installed "$latest"
        log "No installed build recorded. Baseline set to $(build_of "$latest")."
        return 0
    fi

    if [[ "$latest" == "$installed" ]]; then
        state_del pending; state_del pending_ts
        log "Up to date (build $(build_of "$installed"))."
        return 0
    fi

    pending=$(state_get pending)
    if [[ "$latest" == "$pending" ]]; then
        log "Build $(build_of "$latest") is already scheduled."
        return 0
    fi

    ts=$(next_update_ts)
    state_set pending "$latest"
    state_set pending_ts "$ts"
    log "New build $(build_of "$latest") found, scheduled for $(date -d "@$ts" '+%F %T')."
    announce_update "$ts" "$(build_of "$installed")" "$(build_of "$latest")"
}

cmd_run() {
    local pending ts
    pending=$(state_get pending)
    [[ -n "$pending" ]] || return 0
    ts=$(state_get pending_ts)
    [[ -n "$ts" ]] && (( $(date +%s) < ts - 120 )) && return 0
    do_update "$pending"
}

cmd_now() {
    local latest
    latest=$(fetch_latest) || die "Could not determine the latest artifact version."
    if [[ "$latest" == "$(state_get installed)" && "${1:-}" != "--force" ]]; then
        log "Already on the latest build $(build_of "$latest"). Use 'now --force' to reinstall."
        return 0
    fi
    do_update "$latest"
}

cmd_status() {
    local latest installed pending ts
    installed=$(state_get installed); pending=$(state_get pending); ts=$(state_get pending_ts)
    latest=$(fetch_latest) || latest=""
    echo "Edition:     $(edition_label)"
    echo "Installed:   $( [[ -n $installed ]] && build_of "$installed" || echo "not recorded")"
    echo "Latest:      $( [[ -n $latest ]] && build_of "$latest" || echo "could not fetch")"
    echo "Pending:     $( [[ -n $pending ]] && echo "$(build_of "$pending") at $(date -d "@$ts" '+%F %T')" || echo "none")"
    echo "Server:      $(server_running && echo running || echo stopped)"
    echo "Timezone:    $(cat /etc/timezone 2>/dev/null || date +%Z)"
}

cmd_test() {
    local fields
    fields=$(jq -cs '.' <(field "Edition" "$(edition_label)") <(field "Host" "$(hostname)"))
    send_embed "Webhook Test" "This is a test message from the ${BRAND_NAME} update service." \
        "$((16#${BRAND_COLOR#\#}))" "$fields"
    echo "Test message sent, check your Discord channel."
}

cmd_install() {
    local self ch cm uh um latest
    self=$(readlink -f "$0")
    [[ "$self" != "$INSTALL_PATH" ]] && install -m 700 -o root -g root "$self" "$INSTALL_PATH"
    IFS=: read -r ch cm <<<"$CHECK_TIME"
    IFS=: read -r uh um <<<"$UPDATE_TIME"

    cat >"$CRON_FILE" <<EOF
# FiveM Updater
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
$((10#$cm)) $((10#$ch)) * * * root $INSTALL_PATH check >/dev/null 2>&1
$((10#$um)) $((10#$uh)) * * * root $INSTALL_PATH run >/dev/null 2>&1
EOF
    chmod 644 "$CRON_FILE"

    if [[ -z "$(state_get installed)" ]]; then
        latest=$(fetch_latest) && state_set installed "$latest" \
            && echo "Recorded current build as baseline: $(build_of "$latest")"
    fi

    echo "Installed to $INSTALL_PATH"
    echo "Cron jobs:   check daily at $CHECK_TIME, update at $UPDATE_TIME ($CRON_FILE)"
    echo "Timezone:    $(cat /etc/timezone 2>/dev/null || date +%Z)"
}

cmd_uninstall() {
    rm -f "$CRON_FILE"
    echo "Cron jobs removed. $INSTALL_PATH and $STATE_DIR were kept."
}

main() {
    require_root
    mkdir -p "$STATE_DIR"
    touch "$LOG_FILE"
    require_tools

    case "${1:-}" in
        install)   cmd_install ;;
        uninstall) cmd_uninstall ;;
        status)    cmd_status ;;
        test)      cmd_test ;;
        check)     acquire_lock; cmd_check ;;
        run)       acquire_lock; cmd_run ;;
        now)       acquire_lock; cmd_now "${2:-}" ;;
        *)         usage; exit 1 ;;
    esac
}

main "$@"
