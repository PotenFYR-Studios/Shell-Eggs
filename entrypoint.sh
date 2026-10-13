#!/usr/bin/env bash
# ============================================================================
#  PotenFYR Studios - Multi-Shell Universal Egg :: entrypoint.sh
#  One egg. Every shell. Every direction. Every panel.
#
#  Pterodactyl / Pelican / Feather / Wisp / Docker entrypoint.
#  Responsibilities (thin layer - all logic lives in run.sh + scripts/):
#    1. Panel detection (Pterodactyl/Pelican/Feather/Wisp/Docker/standalone)
#    2. Environment sync: egg variables -> .env persistence
#    3. AUTO mode interactive shell picker with smooth pagination
#    4. Boot card, banner, and exec into run.sh
#
#  PANEL DETECTION: Feather sets P_SERVER_UUID_SHORT, Pterodactyl/Pelican
#  expose P_SERVER_* + PeltD stack; bare Docker falls back to hostname shape.
# ============================================================================
set -u
# 022 (org convention): server files stay world-readable so the panel file
# manager and later non-root starts can read them; 077 hid everything.
umask 022

# --- Startup variable rules (shared with run.sh / entrypoint.sh) -------------
# The panel stores what the user typed. Booleans are checked by the egg against
# "boolean" (which also allows true/false/yes/no), enums and numbers are not
# checked at all. Every value is normalized here, once, so the rest of the
# launcher only ever compares against 1/0 and known enum words. An invalid
# value is never silently treated as "off": it is reported and the documented
# default is used instead.
_pf_lc() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'
}
_pf_bad() {
    printf '[PotenFYR][!] %s\n' "$*" >&2
}

normalize_flag() { # normalize_flag NAME DEFAULT   (DEFAULT is 1 or 0)
    local v
    eval "v=\${$1-}"
    v="$(_pf_lc "${v}")"
    case "${v}" in
        1|true|yes|on|enabled)   v=1 ;;
        0|false|no|off|disabled) v=0 ;;
        "")                      v="$2" ;;
        *) _pf_bad "$1='${v}' is not a boolean (use 1 or 0) - using $2."; v="$2" ;;
    esac
    export "$1=${v}"
}

normalize_enum() { # normalize_enum NAME DEFAULT ALLOWED...
    local name="$1" def="$2" v a
    shift 2
    eval "v=\${${name}-}"
    v="$(_pf_lc "${v}")"
    [ -n "${v}" ] || { export "${name}=${def}"; return 0; }
    for a in "$@"; do
        [ "${v}" = "${a}" ] && { export "${name}=${v}"; return 0; }
    done
    _pf_bad "${name}='${v}' is not one of: $* - using ${def}."
    export "${name}=${def}"
}

normalize_int() { # normalize_int NAME DEFAULT MIN MAX
    local name="$1" def="$2" min="$3" max="$4" v
    eval "v=\${${name}-}"
    v="$(_pf_lc "${v}")"
    case "${v}" in
        "") v="${def}" ;;
        *[!0-9]*) _pf_bad "${name}='${v}' is not a number - using ${def}."; v="${def}" ;;
        *)
            if [ $((10#${v})) -lt "${min}" ] || [ $((10#${v})) -gt "${max}" ]; then
                _pf_bad "${name}=${v} is outside ${min}-${max} - using ${def}."
                v="${def}"
            else
                v=$((10#${v}))
            fi
            ;;
    esac
    export "${name}=${v}"
}

normalize_settings() {
    local pair
    for pair in SHELL_SHOW_CREDENTIALS:1 AUTO_GENERATE_CREDENTIALS:1 SHELL_REVERSE_TLS:0 \
                GIT_ARCHIVE_ON_UPDATE:1 GIT_PRESERVE_ENV:1 GIT_AUTO_UPDATE:1 AUTO_UPDATE_EGG:1; do
        normalize_flag "${pair%%:*}" "${pair#*:}"
    done
    normalize_enum CLI_THEME sh sh classic
    normalize_enum PANEL_STOP_WATCHER auto auto 0 1 false true off on no yes disabled enabled
    normalize_enum CLI_BANNER_GRADIENT auto auto aurora candy citrus forest sunset ocean none
    # sshd takes yes/no verbatim into sshd_config, so anything else would break it
    normalize_enum SHELL_SSH_PASSWORD_AUTH yes yes no
    normalize_int SHELL_REVERSE_PORT 4444 1 65535
    normalize_int SHELL_MOSH_UDP_START 60000 1024 65000
    normalize_int GIT_POLL_SECONDS 300 30 86400
}

# Scratch space lives in the server directory, never /tmp. Leftovers from
# killed runs are swept at the next boot (see entrypoint.sh).
_pf_scratch_dir() {
    local d="${POTENFYR_SCRATCH:-${SERVER_DIR:-$PWD}/.scratch}"
    mkdir -p "$d" 2>/dev/null || true
    printf '%s' "$d"
}

_pf_prune_archives() { # keep the 5 newest git-sync snapshots
    local adir="${SERVER_DIR:-$PWD}/archive/git-sync" f
    [ -d "${adir}" ] || return 0
    ls -1t "${adir}"/files-*.tar.gz 2>/dev/null | tail -n +6 \
        | while IFS= read -r f; do rm -f "${f}" 2>/dev/null || true; done
    return 0
}

# Sweep scratch left by a previous boot or install that was killed before its
# cleanup ran. Nothing is running yet, so it is safe to remove it now.
export POTENFYR_SCRATCH="${PWD}/.scratch"
rm -rf "${POTENFYR_SCRATCH}" 2>/dev/null || true
mkdir -p "${POTENFYR_SCRATCH}" 2>/dev/null || true
export POTENFYR_SWEPT=1
normalize_settings

# If a panel overrides the image USER and starts the container as root,
# switch back to the image's dedicated runtime account (uid/gid 988) before
# touching the server volume: fix ownership while still root, then drop
# privileges via gosu and re-exec this entrypoint. Root-owned volume files
# would otherwise break the panel file manager and later non-root starts.
if [ "$(id -u 2>/dev/null || echo 1)" = "0" ]; then
    _SH_BOOT_UID="${RUNTIME_UID:-988}"
    _SH_BOOT_GID="${RUNTIME_GID:-988}"

    for _vol in /home/container /mnt/server; do
        [ -d "${_vol}" ] && chown -R "${_SH_BOOT_UID}:${_SH_BOOT_GID}" "${_vol}" 2>/dev/null || true
    done
    unset _vol

    if command -v gosu >/dev/null 2>&1 && getent passwd "${_SH_BOOT_UID}" >/dev/null 2>&1; then
        exec gosu "${_SH_BOOT_UID}:${_SH_BOOT_GID}" /entrypoint.sh "$@"
    fi
fi

# ---------------------------------------------------------------- constants
SHELL_EGGS_VERSION="1.0.0"
EGG_REPO_RAW="https://raw.githubusercontent.com/PotenFYR-Studios/Shell-Eggs/master"
AUTOSTART_MARKER=".sh-autostart"
ENV_FILE="${ENV_FILE:-$PWD/.env}"
# Runtime scripts: panel installs put them in the server dir; the ghcr image
# ships them under /usr/local/bin/scripts.
if [ -d "${PWD}/scripts" ]; then
    SCRIPTS_DIR="${PWD}/scripts"
else
    SCRIPTS_DIR="/usr/local/bin/scripts"
fi
export SCRIPTS_DIR

# ---------------------------------------------------------------- ui state
if [ -t 0 ] && [ -t 1 ]; then
    TTY_INTERACTIVE=1
else
    TTY_INTERACTIVE=0
    export SHELL_EGGS_NON_INTERACTIVE=1
fi
CLI_THEME="${CLI_THEME:-sh}"
CLI_BANNER_GRADIENT="${CLI_BANNER_GRADIENT:-auto}"
export CLI_THEME CLI_BANNER_GRADIENT

# ---------------------------------------------------------------- egg defaults
# Panels inject these; bare Docker/standalone boots need them defined because
# the entrypoint runs with `set -u`.
: "${SHELL_TYPE:=auto}"
: "${SHELL_USERS:=}"
: "${SHELL_PASSWORDS:=}"
: "${AUTO_GENERATE_CREDENTIALS:=1}"
: "${SHELL_MOTD:=Welcome to the Multi-Shell Universal Egg (PotenFYR Studios).}"
: "${ENABLE_SFTP:=1}"
: "${SHELL_SFTP_SUBSYSTEM:=internal-sftp}"
: "${SHELL_ENABLE_NOTIFICATIONS:=0}"
: "${SHELL_NOTIFICATION_COMMAND:=}"
: "${AUTO_UPDATE_EGG:=1}"
: "${EGG_UPDATE_URL:=${EGG_REPO_RAW}/egg-shell-multi.json}"
: "${PANEL_STOP_WATCHER:=auto}"
: "${GIT_REPO_URL:=}"
: "${GIT_BRANCH:=}"
: "${GIT_TOKEN:=}"
: "${GIT_ARCHIVE_ON_UPDATE:=1}"
: "${GIT_AUTO_UPDATE:=1}"
: "${GIT_POLL_SECONDS:=300}"
export SHELL_TYPE SHELL_USERS SHELL_PASSWORDS AUTO_GENERATE_CREDENTIALS SHELL_MOTD \
       ENABLE_SFTP SHELL_SFTP_SUBSYSTEM SHELL_ENABLE_NOTIFICATIONS SHELL_NOTIFICATION_COMMAND \
       AUTO_UPDATE_EGG EGG_UPDATE_URL PANEL_STOP_WATCHER \
       GIT_REPO_URL GIT_BRANCH GIT_TOKEN GIT_ARCHIVE_ON_UPDATE GIT_AUTO_UPDATE GIT_POLL_SECONDS

# ---------------------------------------------------------------- logging
# Same console theme family as Multi-Minecraft / Multi-Language eggs:
# `</> shell-eggs` prefix with ▸/✔/⚠/✖/ℹ markers, [PotenFYR] fallback for the
# classic theme and non-TTY boots. `fail` is kept as an alias of `error`
# because the launcher scripts and user hooks call it.
C_RESET=$'\033[0m'
C_BOLD=$'\033[1m'
C_DIM=$'\033[2m'
C_CYAN=$'\033[36m'
C_LIME=$'\033[92m'
C_GOLD=$'\033[93m'
C_GREEN=$'\033[32m'
C_YELLOW=$'\033[33m'
C_RED=$'\033[31m'
C_BLUE=$'\033[34m'
if [ "${CLI_THEME}" = "classic" ] || [ "${TTY_INTERACTIVE}" = "0" ]; then
    log()   { printf "%b %b\n" "${C_CYAN}${C_BOLD}[PotenFYR]${C_RESET}" "$*"; }
    ok()    { printf "%b %b\n" "${C_GREEN}${C_BOLD}[PotenFYR][✓]${C_RESET}" "$*"; }
    warn()  { printf "%b %b\n" "${C_YELLOW}${C_BOLD}[PotenFYR][!]${C_RESET}" "${C_YELLOW}$*${C_RESET}"; }
    error() { printf "%b %b\n" "${C_RED}${C_BOLD}[PotenFYR][✗]${C_RESET}" "${C_RED}$*${C_RESET}"; }
    info()  { printf "%b %b\n" "${C_BLUE}${C_BOLD}[PotenFYR][i]${C_RESET}" "$*"; }
else
    log()   { printf "%b %b\n" "${C_LIME}${C_BOLD}</> shell-eggs${C_RESET}${C_DIM} ▸${C_RESET}" "$*"; }
    ok()    { printf "%b %b\n" "${C_LIME}${C_BOLD}</> shell-eggs ✔${C_RESET}" "${C_GREEN}$*${C_RESET}"; }
    warn()  { printf "%b %b\n" "${C_GOLD}${C_BOLD}</> shell-eggs ⚠${C_RESET}" "${C_YELLOW}$*${C_RESET}"; }
    error() { printf "%b %b\n" "${C_RED}${C_BOLD}</> shell-eggs ✖${C_RESET}" "${C_RED}$*${C_RESET}"; }
    info()  { printf "%b %b\n" "${C_CYAN}${C_BOLD}</> shell-eggs ℹ${C_RESET}" "$*"; }
fi
fail() { error "$@"; }

# ---------------------------------------------------------------- panel detect
detect_panel() {
    if [ -n "${P_SERVER_UUID_SHORT:-}" ]; then
        PANEL_NAME="Feather Panel"; PANEL_KIND="feather"
    elif [ -n "${P_SERVER_UUID:-}" ] && [ -n "${P_SERVER_PORT:-}" ]; then
        PANEL_NAME="Pterodactyl/Pelican"; PANEL_KIND="pterodactyl"
    elif [ -n "${SERVER_IP:-}" ] && [ -n "${SERVER_PORT:-}" ] && grep -qs 'docker\|containerd\|/docker/' /proc/1/cgroup 2>/dev/null; then
        PANEL_NAME="Docker"; PANEL_KIND="docker"
    else
        PANEL_NAME="Standalone/Docker"; PANEL_KIND="standalone"
    fi
}

# Port shims: every panel talks different variable names. Normalize once.
apply_port_shims() {
    if [ -n "${P_SERVER_IP:-}" ] && [ -z "${SERVER_IP:-}" ];    then SERVER_IP="${P_SERVER_IP}"; fi
    if [ -n "${P_SERVER_PORT:-}" ] && [ -z "${SERVER_PORT:-}" ]; then SERVER_PORT="${P_SERVER_PORT}"; fi
    if [ -z "${SERVER_IP:-}" ] || [ "${SERVER_IP:-}" = "0.0.0.0" ] || [ "${SERVER_IP:-}" = "1.1.1.1" ]; then
        SERVER_IP="0.0.0.0"
    fi
    export SERVER_IP SERVER_PORT
}

# ---------------------------------------------------------------- persistence
# Egg variables start with known prefixes; on every boot we mirror them into
# .env (mode 600) so credentials survive container recreation. Values already
# persisted win over generated ones (restarts never rotate secrets).
read_env_val() {
    sed -n "s/^${1}=//p" "${ENV_FILE}" 2>/dev/null | tail -n 1 | tr -d '\r'
}

apply_persisted() {
    [ -f "${ENV_FILE}" ] || { : > "${ENV_FILE}"; chmod 600 "${ENV_FILE}"; }
    local v
    for key in SHELL_TYPE SHELL_USERS SHELL_PASSWORDS AUTO_GENERATE_CREDENTIALS \
               SHELL_REFRESH_TOKENS SHELL_MOTD ENABLE_SFTP SHELL_SFTP_SUBSYSTEM \
               TELNET_BANNER SHELL_ENABLE_NOTIFICATIONS SHELL_NOTIFICATION_COMMAND \
               CLI_THEME CLI_BANNER_GRADIENT AUTO_UPDATE_EGG; do
        v=$(read_env_val "${key}")
        if [ -n "${v}" ]; then
            eval "export ${key}=\"\${v}\""
        fi
    done

    # Generated credential pairs recorded by run.sh (name=hash/metadata only).
    local creds
    creds=$(read_env_val "GENERATED_CREDENTIALS")
    if [ -n "${creds}" ]; then
        export GENERATED_CREDENTIALS="${creds}"
    fi
}

sync_env() {
    {
        printf 'SHELL_TYPE=%s\n'    "${SHELL_TYPE:-auto}"
        [ -n "${SHELL_USERS:-}" ]      && printf 'SHELL_USERS=%s\n' "${SHELL_USERS}"
        [ -n "${SHELL_PASSWORDS:-}" ]  && printf 'SHELL_PASSWORDS=%s\n' "${SHELL_PASSWORDS}"
        printf 'AUTO_GENERATE_CREDENTIALS=%s\n' "${AUTO_GENERATE_CREDENTIALS}"
        [ -n "${GENERATED_CREDENTIALS:-}" ] && printf 'GENERATED_CREDENTIALS=%s\n' "${GENERATED_CREDENTIALS}"
    } > "${ENV_FILE}"
    chmod 600 "${ENV_FILE}" 2>/dev/null || true
}

# ---------------------------------------------------------------- secrets
gen_rand() {
    local n="${1:-32}" s
    s=$(head -c 256 /dev/urandom 2>/dev/null | base64 | tr -d '/+=\n' | cut -c1-"${n}")
    if [ -z "${s}" ] || [ "${#s}" -lt "${n}" ]; then
        s=$(od -An -N64 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' | cut -c1-"${n}")
    fi
    printf '%s' "${s:-changeMe$(date +%s)}"
}

# ---------------------------------------------------------------- banner
# SHELL ASCII-shadow art, 7 lines, printable width 66 columns. Gradient is
# applied per line; narrow consoles (<68 cols) get a compact one-liner.
SHELL_ART_LINES=(
'  ____  _          _ _    _____ '
' / ___|| |__   ___| | |  / ____|'
' \___ \| \ \ / / _ \ | | | (___  '
'  ___) | \ V /  __/ | |  \___ \ '
' |____/   \_/ \___|_|_|  _____) |'
'        |____/ '
)
print_banner() {
    local cols
    cols=$(tput cols 2>/dev/null || printf '80')
    if [ "${CLI_BANNER_GRADIENT}" = "none" ] || [ "${TTY_INTERACTIVE}" = "0" ]; then
        printf '== Multi-Shell Universal Egg v%s ==\n' "${SHELL_EGGS_VERSION}"
        return 0
    fi
    printf '\n'
    local gradients=(
        "36;1:94:96" "35;1:95:34" "33;1:93:31" "32;1:92:34" "31;1:91:35" "34;1:96:36"
    )
    local g pick
    if [ "${CLI_BANNER_GRADIENT}" = "auto" ]; then
        pick="${gradients[$((RANDOM % ${#gradients[@]}))]}"
    else
        case "${CLI_BANNER_GRADIENT}" in
            aurora)  pick="36;1:94:96" ;;
            candy)   pick="35;1:95:34" ;;
            citrus)  pick="33;1:93:31" ;;
            forest)  pick="32;1:92:34" ;;
            sunset)  pick="31;1:91:35" ;;
            ocean)   pick="34;1:96:36" ;;
            *)       pick="36;1:94:96" ;;
        esac
    fi
    IFS=':' read -r c1 c2 c3 <<< "${pick}"
    local i=0 line
    for line in "${SHELL_ART_LINES[@]}"; do
        local cc
        case $((i % 3)) in
            0) cc="${c1}" ;; 1) cc="${c2}" ;; 2) cc="${c3}" ;;
        esac
        printf '\033[%sm%s\033[0m\n' "${cc}" "${line}"
        i=$((i + 1))
    done
    printf '\033[2mOne egg. Every shell. Every direction. v%s :: PotenFYR Studios\033[0m\n\n' "${SHELL_EGGS_VERSION}"
}

# ---------------------------------------------------------------- boot card
_padrow() { # _padrow <label> <value>
    printf '  \033[36m%-18s\033[0m %s\n' "${1}" "${2}"
}
print_boot_card() {
    printf '\033[36m+----------------------------------------------------------+\033[0m\n'
    _padrow "Panel"       "${PANEL_NAME}"
    _padrow "Mode"        "${SHELL_MODE_DESC:-interactive AUTO picker}"
    _padrow "Shell"       "${SHELL_TYPE_RESOLVED:-${SHELL_TYPE}}"
    _padrow "Bind"        "${SHELL_BIND_IP:-0.0.0.0}:${SHELL_BIND_PORT:-${SERVER_PORT:-8888}}"
    _padrow "Users"       "${SHELL_USERS_DESC:-ask-on-connect}"
    _padrow "Extra Ports" "${EXTRA_PORTS_DESC:-none}"
    _padrow "Egg Version" "${SHELL_EGGS_VERSION}"
    printf '\033[36m+----------------------------------------------------------+\033[0m\n'
}

# ---------------------------------------------------------------- picker
pick_shell_interactive() {
    [ "${SHELL_EGGS_NON_INTERACTIVE:-0}" = "1" ] && return 0
    [ "${SHELL_TYPE:-auto}" != "auto" ] && return 0
    "${SCRIPTS_DIR}/shell-picker.sh" || return $?
    [ -f "${AUTOSTART_MARKER}" ] && . "${AUTOSTART_MARKER}"
    return 0
}

# ---------------------------------------------------------------- self-update
maybe_self_update() {
    [ "${AUTO_UPDATE_EGG:-1}" = "1" ] || return 0
    [ -n "${EGG_UPDATE_URL:-}" ] || return 0
    local tmp staged
    tmp=$(mktemp -p "$(_pf_scratch_dir)" 2>/dev/null) || return 0
    if curl -fsSL --max-time 20 "${EGG_UPDATE_URL}" -o "${tmp}" 2>/dev/null \
       || wget -qT 20 "${EGG_UPDATE_URL}" -O "${tmp}" 2>/dev/null; then
        if grep -q "PotenFYR Studios" "${tmp}" 2>/dev/null; then
            staged="${PWD}/.entrypoint.sh.update"
            mv "${tmp}" "${staged}"
            chmod +x "${staged}"
            if bash -n "${staged}" 2>/dev/null; then
                log "Updated entrypoint from ${EGG_UPDATE_URL} (applies next boot)."
            else
                rm -f "${staged}"
                warn "Downloaded entrypoint failed syntax check; keeping current."
            fi
        fi
    fi
    rm -f "${tmp}" 2>/dev/null || true
}

# ---------------------------------------------------------------- main
main() {
    cd "${PWD}" || exit 1
    detect_panel
    apply_port_shims
    apply_persisted
    maybe_self_update

    print_banner
    log "Detected panel: ${PANEL_NAME}"
    log "Workspace: ${PWD}"

    pick_shell_interactive

    sync_env
    print_boot_card

    export PANEL_NAME PANEL_KIND SHELL_EGGS_VERSION
    exec bash "${SCRIPTS_DIR}/../run.sh"
}

main "$@"
