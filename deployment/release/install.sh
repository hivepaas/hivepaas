#!/usr/bin/env bash
#
# Installs HivePaaS on this server.
#
#   curl -fsSL https://get.hivepaas.com -o install.sh
#   sudo bash install.sh
#
# `curl -fsSL https://get.hivepaas.com | sudo bash` works too, but not where
# sudo is a sudo-rs before 0.2.14, such as Ubuntu's from 25.10 on: see
# sudo_rs_stuck.
#
# It installs Docker when it is missing, makes the server a single-node swarm
# and deploys the HivePaaS stack of a release channel, beta for now. The
# settings end up where HivePaaS reads them: the app secret in
# <app data>/hivepaas.toml, the rest in the environment of its services, where a
# second run reads them back. Running it again finishes an interrupted install
# or re-checks the host: it never resets a swarm, removes a service, network or
# volume, or generates a secret a second time - unless told to reset: after an
# error, at a terminal, it offers to delete an earlier HivePaaS and all it ran
# and install from scratch, and --reset does that up front. For a silent
# install, fill in deployment/release/install.env and pass it with --config;
# see --help.
#
# To try HivePaaS out, it also installs on a Mac, run as the user rather than
# with sudo (`bash install.sh`): HivePaaS then runs in the Linux VM of Docker
# Desktop, OrbStack or Colima, which has to be installed and running, and keeps
# its data in the user's home directory. It installs in WSL 2 on Windows as on
# any Linux, and says what WSL changes. Neither is for serving apps.
#
# For tests only:
#   HIVEPAAS_INSTALL_LIB=1       define the functions and stop (install_test.sh)
#   HIVEPAAS_INSTALL_FILES_DIR   copy the stack files from this directory
#   HIVEPAAS_RELEASE_URL         read the release info from this URL
#   HIVEPAAS_TTY                 read answers from this file, not the terminal
#   HIVEPAAS_WAIT_SECONDS        how long to wait for the dashboard (300)

# ------------------------------------------------------------------- Output

STEP_NO=0
STEP_TOTAL=9
C_RESET='' C_BOLD='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_LOGO='' C_LOGO_DARK=''
# LOG_FILE: where the run's own lines also go, without colour; save_log keeps
# them in the app data directory. The output of the commands it runs is not
# in it, and neither are questions or answers.
LOG_FILE=''

setup_colors() {
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != dumb ]; then
    C_RESET=$'\033[0m' C_BOLD=$'\033[1m' C_RED=$'\033[31m' C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m' C_BLUE=$'\033[34m'
    # The logo's two colours, logo.svg's amber and brown, as near as the
    # terminal shows them.
    case "${COLORTERM:-}:${TERM:-}" in
      truecolor:* | 24bit:*)
        C_LOGO=$'\033[1;38;2;245;158;11m' C_LOGO_DARK=$'\033[38;2;84;61;43m' ;;
      *256color*)
        C_LOGO=$'\033[1;38;5;214m' C_LOGO_DARK=$'\033[38;5;94m' ;;
      *)
        C_LOGO=$'\033[1;33m' C_LOGO_DARK=$'\033[33m' ;;
    esac
  fi
}

log_line() {
  if [ -n "$LOG_FILE" ]; then printf '%s\n' "$*" >>"$LOG_FILE"; fi
}

info() {
  printf '  %s\n' "$*"
  log_line "  $*"
}
ok() {
  printf '  %s✔%s %s\n' "$C_GREEN" "$C_RESET" "$*"
  log_line "  ok: $*"
}
warn() {
  printf '  %s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2
  log_line "  !: $*"
}
die() {
  printf '\n%s✘ %s%s\n' "$C_RED" "$*" "$C_RESET" >&2
  log_line "error: $*"
  offer_reset
  exit 1
}
# halt: a stop the person asked for, by answering no. Not an error, so no reset
# is offered.
halt() {
  printf '\n%s%s%s\n' "$C_YELLOW" "$*" "$C_RESET" >&2
  log_line "stopped: $*"
  exit 1
}
step() {
  STEP_NO=$((STEP_NO + 1))
  printf '\n%s%s[%d/%d] %s%s\n' "$C_BOLD" "$C_BLUE" "$STEP_NO" "$STEP_TOTAL" "$*" "$C_RESET"
  log_line "[$STEP_NO/$STEP_TOTAL] $*"
}

# on_error runs for a command that failed where nothing expected it to. Inside
# a subshell it stays quiet: the caller sees the status and reports it there.
on_error() {
  [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
  printf '\n%s✘ The installer stopped at line %s (exit status %s).%s\n' "$C_RED" "$2" "$1" "$C_RESET" >&2
  log_line "error: the installer stopped at line $2 (exit status $1)"
  printf '  Fix what the output above says, then run it again: it picks up where it stopped.\n' >&2
  offer_reset
  exit "$1"
}

print_logo() {
  local cols
  cols=$(stty size 2>/dev/null </dev/tty | awk '{print $2}') || cols=
  if [ -n "$cols" ] && [ "$cols" -lt 94 ]; then
    printf '\n%sHivePaaS%s\n' "$C_LOGO" "$C_RESET"
    return 0
  fi
  local a="$C_LOGO" d="$C_LOGO_DARK" r="$C_RESET"
  printf '\n'
  printf '%s\n' \
    "   ${d}▄██▄${r}  ${a}▄██▄${r}       ${a} ██      ██ ██                  ███████                       ████████${r}" \
    "   ${d}▀██▀${r}  ${a}▀██▀${r}       ${a}░██     ░██░░                  ░██░░░░██                     ██░░░░░░${r}" \
    "                    ${a}░██     ░██ ██ ██    ██  █████ ░██   ░██  ██████    ██████  ░██${r}" \
    "${d}▄██▄${r}  ${a}▄██▄${r}  ${a}▄██▄${r}    ${a}░██████████░██░██   ░██ ██░░░██░███████  ░░░░░░██  ░░░░░░██ ░█████████${r}" \
    "${d}▀██▀${r}  ${a}▀██▀${r}  ${a}▀██▀${r}    ${a}░██░░░░░░██░██░░██ ░██ ░███████░██░░░░    ███████   ███████ ░░░░░░░░██${r}" \
    "                    ${a}░██     ░██░██ ░░████  ░██░░░░ ░██       ██░░░░██  ██░░░░██        ░██${r}" \
    "   ${d}▄██▄${r}  ${a}▄██▄${r}       ${a}░██     ░██░██  ░░██   ░░██████░██      ░░████████░░████████ ████████${r}" \
    "   ${d}▀██▀${r}  ${a}▀██▀${r}       ${a}░░      ░░ ░░    ░░     ░░░░░░ ░░        ░░░░░░░░  ░░░░░░░░ ░░░░░░░░${r}"
}

# ----------------------------------------------------------------- Platform

# HOST_OS: linux; macos, where HivePaaS runs in the Linux VM of Docker Desktop,
# OrbStack or Colima, to try it out; or what `uname -s` says of another, which
# preflight refuses. Empty until detect_platform runs - the tests leave it so -
# and taken for linux. WSL: 2 or 1 inside that WSL, empty elsewhere.
HOST_OS='' WSL=''
# DOCKER_RUNTIME: on macOS, what runs Docker's VM, for messages.
DOCKER_RUNTIME='Docker'

# wsl_version OSRELEASE: 2 or 1 for the kernel release WSL 2 or WSL 1 runs -
# 6.6.87.2-microsoft-standard-WSL2, 4.4.0-19041-Microsoft - nothing for another.
wsl_version() {
  case "$(lowercase "$1")" in
    *microsoft-standard* | *wsl2*) printf '2' ;;
    *microsoft*) printf '1' ;;
  esac
}

detect_platform() {
  local os osrelease=''
  os=$(uname -s)
  case "$os" in
    Linux) HOST_OS=linux ;;
    Darwin) HOST_OS=macos ;;
    *) HOST_OS=$os ;;
  esac
  if [ "$HOST_OS" = linux ] && [ -r "$PROC_DIR/sys/kernel/osrelease" ]; then
    IFS= read -r osrelease <"$PROC_DIR/sys/kernel/osrelease" || true
  fi
  WSL=$(wsl_version "$osrelease")
}

# trial_host: a Mac, or WSL - a machine HivePaaS is tried out on, not one that
# serves apps.
trial_host() {
  [ "$HOST_OS" = macos ] || [ -n "$WSL" ]
}

# install_command: how this installer is run here.
install_command() {
  if [ "$HOST_OS" = macos ]; then printf 'bash install.sh'; else printf 'sudo bash install.sh'; fi
}

# default_data_dir: the app data directory unless one is given: on macOS in the
# home directory, which Docker's VM is given; /var/lib/hivepaas elsewhere.
default_data_dir() {
  if [ "$HOST_OS" = macos ]; then
    normalize_dir "$HOME/.hivepaas"
  else
    printf '/var/lib/hivepaas'
  fi
}

# default_app_domain: the app domain unless one is given: on a trial host a
# name under localhost, which needs no DNS; none elsewhere.
default_app_domain() {
  if trial_host; then printf 'hivepaas.localhost'; fi
}

# ------------------------------------------------------------------- Checks

# Suffixes under which a registrable domain has three labels, not two. No list
# is complete, which is why the derived root domain is shown for correction.
TWO_LEVEL_SUFFIXES="co.uk org.uk ac.uk gov.uk me.uk ltd.uk plc.uk com.vn net.vn org.vn edu.vn gov.vn
com.au net.au org.au co.jp ne.jp or.jp com.br com.cn com.tw com.hk com.sg com.my co.nz co.za co.in
co.id co.kr com.tr com.mx com.ar"

lowercase() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

valid_email() {
  [[ $1 =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]
}

valid_password() {
  [ "${#1}" -ge 10 ]
}

# valid_hostname: a lowercase domain name with at least two labels, the last
# one starting with a letter - which rules out an IP address.
valid_hostname() {
  [ "${#1}" -le 253 ] &&
    [[ $1 =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}

# valid_domain: a hostname as typed, in any case.
valid_domain() {
  valid_hostname "$(lowercase "$1")"
}

# local_domain DOMAIN: a name under localhost, which reaches this machine with
# no DNS and which no certificate authority issues for (RFC 6761): HivePaaS
# installed to try it out locally.
local_domain() {
  case "$(lowercase "$1")" in *.localhost) return 0 ;; esac
  return 1
}

# root_domain_of: the registrable part of a domain - its last two labels, or
# three under a known two-level suffix; localhost for a name under it.
root_domain_of() {
  local domain="$1" last2 suffix
  if local_domain "$domain"; then
    printf 'localhost\n'
    return 0
  fi
  last2=$(printf '%s' "$domain" | awk -F. 'NF >= 2 {print $(NF-1) "." $NF}')
  for suffix in $TWO_LEVEL_SUFFIXES; do
    if [ "$last2" = "$suffix" ]; then
      printf '%s' "$domain" | awk -F. 'NF >= 3 {print $(NF-2) "." $(NF-1) "." $NF; exit} {print}'
      return 0
    fi
  done
  printf '%s\n' "${last2:-$domain}"
}

# valid_root_domain ROOT: a hostname the app domain is, or is under; or
# localhost, for an app domain under it.
valid_root_domain() {
  local root
  root=$(lowercase "$1")
  if [ "$root" != localhost ]; then valid_hostname "$root" || return 1; fi
  case "$(lowercase "${HIVEPAAS_APP_DOMAIN:-}")" in
    "$root" | *".$root") return 0 ;;
  esac
  return 1
}

# normalize_dir: one slash between names and none at the end.
normalize_dir() {
  local dir
  dir=$(printf '%s' "$1" | tr -s /)
  if [ "$dir" != / ]; then
    dir=${dir%/}
  fi
  printf '%s' "$dir"
}

# valid_data_dir: an absolute path Docker can bind as it is written, outside
# the directories the system owns or clears. Checked as normalize_dir leaves it.
valid_data_dir() {
  local dir
  dir=$(normalize_dir "$1")
  [[ $dir =~ ^(/[A-Za-z0-9._-]+)+$ ]] || return 1
  case "$dir/" in
    */./* | */../*) return 1 ;;
  esac
  case "$dir/" in
    /bin/* | /boot/* | /dev/* | /etc/* | /lib/* | /lib32/* | /lib64/* | /libx32/* | /proc/* | \
      /run/* | /sbin/* | /sys/* | /tmp/* | /usr/* | /var/run/* | /var/tmp/* | /var/lib/docker/*)
      return 1
      ;;
    /var/ | /home/ | /root/)
      return 1
      ;;
  esac
  # On macOS, inside a home directory or a volume - what Docker's VM is given
  # - and not the whole of one, which a reset would delete.
  if [ "$HOST_OS" = macos ]; then
    case "$dir/" in
      /Users/*/*/* | /Volumes/*/*/*) ;;
      *) return 1 ;;
    esac
  fi
  return 0
}

# data_dir_error: what a data directory valid_data_dir refuses should be.
data_dir_error() {
  if [ "$HOST_OS" = macos ]; then
    printf '%s' "Enter an absolute path of letters, digits, '.', '_' and '-' inside your home directory," \
      " such as $(default_data_dir)."
  else
    printf '%s' "Enter an absolute path of letters, digits, '.', '_' and '-', outside the system's directories."
  fi
}

# valid_project_data_dir: a data directory that is not the app data directory
# or one above it, where project directories would land among HivePaaS's own.
valid_project_data_dir() {
  local dir
  valid_data_dir "$1" || return 1
  dir=$(normalize_dir "$1")
  case "$(normalize_dir "${HIVEPAAS_DATA_DIR:-}")/" in
    "$dir"/*) return 1 ;;
  esac
  return 0
}

# valid_app_secret: 32 characters or more, with nothing TOML would have to
# escape in hivepaas.toml - no spaces, quotes or backslashes.
valid_app_secret() {
  [ "${#1}" -ge 32 ] && [[ ! $1 =~ [[:space:]\"\'\\] ]]
}

# Where the timezone is read from and checked against; the tests point them
# elsewhere.
ZONEINFO_DIR=/usr/share/zoneinfo
LOCALTIME_LINK=/etc/localtime
TIMEZONE_FILE=/etc/timezone

# valid_timezone NAME: a zone name such as UTC or America/New_York. With the
# server's zone files there, it is one of them - a file of zone data, not one
# of the tables beside them; without, a name of the right shape is taken, and
# the app, which knows every zone, refuses one that is none.
valid_timezone() {
  [[ $1 =~ ^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$ ]] || return 1
  case "$1" in Local | localtime | posixrules) return 1 ;; esac
  if [ -d "$ZONEINFO_DIR" ]; then
    [ "$(head -c 4 "$ZONEINFO_DIR/$1" 2>/dev/null)" = TZif ] || return 1
  fi
  return 0
}

# timedatectl_zone: the timezone systemd says the server is in, if it says.
timedatectl_zone() {
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl show -p Timezone --value 2>/dev/null
  fi
}

# host_timezone: the server's own timezone, the default answer: systemd's, or
# the zone /etc/localtime links to, or /etc/timezone's. UTC when none names
# one this server knows.
host_timezone() {
  local tz candidates=()
  tz=$(timedatectl_zone) || tz=''
  candidates+=("$tz")
  if [ -L "$LOCALTIME_LINK" ]; then
    tz=$(readlink "$LOCALTIME_LINK") || tz=''
    tz=${tz#*zoneinfo/}
    tz=${tz#posix/}
    candidates+=("${tz#right/}")
  fi
  if [ -r "$TIMEZONE_FILE" ]; then
    candidates+=("$(head -n 1 "$TIMEZONE_FILE")")
  fi
  for tz in "${candidates[@]}"; do
    if [ -n "$tz" ] && valid_timezone "$tz"; then
      printf '%s' "$tz"
      return 0
    fi
  done
  printf 'UTC'
}

valid_ipv4() {
  local octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
  [[ $1 =~ ^$octet\.$octet\.$octet\.$octet$ ]]
}

# rand_alnum N: N random letters and digits.
rand_alnum() {
  local out=''
  while [ "${#out}" -lt "$1" ]; do
    out="$out$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "${out:0:$1}"
}

# version_ge A B: A is B or later. Compares numbers part by part and ignores
# anything after a - or +.
version_ge() {
  local a="${1%%[-+]*}" b="${2%%[-+]*}" i x y
  local -a pa pb
  IFS=. read -r -a pa <<<"$a"
  IFS=. read -r -a pb <<<"$b"
  for i in 0 1 2 3; do
    x=${pa[i]:-0}
    y=${pb[i]:-0}
    x=${x//[!0-9]/}
    y=${y//[!0-9]/}
    x=$((10#${x:-0}))
    y=$((10#${y:-0}))
    if [ "$x" -gt "$y" ]; then return 0; fi
    if [ "$x" -lt "$y" ]; then return 1; fi
  done
  return 0
}

# ----------------------------------------------------------- Settings files

# kv_quote: a value in single quotes, for a file a shell reads.
kv_quote() {
  local q="'"
  printf "'%s'" "${1//$q/$q\\$q$q}"
}

# kv_unquote: the value of a KEY=VALUE line - taken literally, or from single
# or double quotes. Nothing in it is expanded or executed.
kv_unquote() {
  local v="$1" q="'" esc="'\\''"
  case "$v" in
    "'"*"'") v=${v#\'}; v=${v%\'}; v=${v//"$esc"/$q} ;;
    '"'*'"') v=${v#\"}; v=${v%\"} ;;
  esac
  printf '%s' "$v"
}

# read_kv_file FILE FN: calls FN KEY VALUE for each KEY=VALUE line of FILE.
# Blank lines and # comments are skipped, and so is an `export ` in front.
read_kv_file() {
  local file="$1" fn="$2" line key value n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    case "$line" in
      '' | '#'*) continue ;;
    esac
    line=${line#export }
    case "$line" in
      *=*) ;;
      *)
        warn "$file line $n is not KEY=VALUE; ignored."
        continue
        ;;
    esac
    key=${line%%=*}
    key=${key%"${key##*[![:space:]]}"}
    value=${line#*=}
    value=${value#"${value%%[![:space:]]*}"}
    value=${value%"${value##*[![:space:]]}"}
    "$fn" "$key" "$(kv_unquote "$value")"
  done <"$file"
}

# ------------------------------------------------------------------ Release

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

# release_payload FILE: the release info inside release.signed.json. Returns 2
# when the payload does not match its sha256, 1 when the file is not an
# envelope at all.
release_payload() {
  local payload want got
  payload=$(jq -r '.payload // empty' "$1" 2>/dev/null) || return 1
  want=$(jq -r '.sha256 // empty' "$1" 2>/dev/null) || return 1
  if [ -z "$payload" ] || [ -z "$want" ]; then return 1; fi
  got=$(printf '%s' "$payload" | b64_decode | sha256_of) || return 1
  if [ "$got" != "$want" ]; then return 2; fi
  printf '%s' "$payload" | b64_decode
}

# b64_decode: stdin, base64-decoded. macOS's base64 decodes with -D, which
# older ones alone know; BusyBox's with -d, and no long option.
b64_decode() {
  if [ "$HOST_OS" = macos ]; then base64 -D; else base64 -d; fi
}

# The image that checks release.signed.json's signatures (tools/releaseverify),
# pinned by digest, and the fingerprint of the keys it trusts. The image is
# built once and rebuilt only when the keys or the signature format change; its
# digest is copied here from the "Release verifier" workflow (docs/RELEASING.md).
# A test holds VERIFY_KEYS to the keys the app trusts.
VERIFY_IMAGE=ghcr.io/hivepaas/release-verify@sha256:35de0b938dbba7f06de41947d87dea67a284150a8ea3ad081c8c45d46f8b385a
VERIFY_KEYS=sha256:fc4218bb0788a087f4dbe3737ccad268ed927b9d827bc6f5b578596a17d29d78

# verify_release FILE: the release info inside release.signed.json, once the
# verifier has checked its signatures. The verifier runs with no network, no
# root and nothing writable: it only reads the envelope and writes release.json.
# Returns 3 when the signatures do not verify and 4 when the verifier cannot
# run. Without a pinned verifier it checks the checksum only (release_payload),
# and says so.
verify_release() {
  local status=0
  if [ -z "$VERIFY_IMAGE" ]; then
    warn "This installer pins no release verifier: the release info is checked against its checksum only."
    release_payload "$1"
    return
  fi
  docker run --rm -i --network none --read-only --user 65534:65534 \
    --cap-drop ALL --security-opt no-new-privileges "$VERIFY_IMAGE" <"$1" || status=$?
  case "$status" in
    0) return 0 ;;
    1) return 3 ;;
    *) return 4 ;;
  esac
}

# release_field FILE CHANNEL FIELD: one field of a channel of the release info.
release_field() {
  jq -r --arg ch "$2" --arg f "$3" '.[$ch][$f] // empty' "$1"
}

release_channels() {
  jq -r 'keys | join(", ")' "$1"
}

# app_env_of_channel CHANNEL: the app's env, and config file, for a channel.
app_env_of_channel() {
  case "$1" in
    beta) printf 'beta' ;;
    stable) printf 'production' ;;
    *) return 1 ;;
  esac
}

# image_name IMAGE / image_tag IMAGE: an image reference without, and its tag
# alone. A digest is dropped, and a registry's port is not taken for a tag.
image_name() {
  local image="${1%%@*}" last
  last=${image##*/}
  case "$last" in
    *:*) printf '%s' "${image%:*}" ;;
    *) printf '%s' "$image" ;;
  esac
}

image_tag() {
  local image="${1%%@*}" last
  last=${image##*/}
  case "$last" in
    *:*) printf '%s' "${last##*:}" ;;
  esac
}

# derive_agent_image APP_IMAGE: the agent image built with an app image -
# `-agent` after `hivepaas`, the same tag.
derive_agent_image() {
  local name tag prefix='' repo
  name=$(image_name "$1")
  tag=$(image_tag "$1")
  case "$name" in
    */*) prefix="${name%/*}/" ;;
  esac
  repo=${name##*/}
  case "$repo" in
    hivepaas) repo=hivepaas-agent ;;
    hivepaas-*) repo="hivepaas-agent-${repo#hivepaas-}" ;;
    *) return 1 ;;
  esac
  printf '%s%s%s' "$prefix" "$repo" "${tag:+:$tag}"
}

# pg_major_of_image IMAGE: the Postgres major an image's tag names.
pg_major_of_image() {
  local tag major
  tag=$(image_tag "$1")
  major=${tag%%[!0-9]*}
  if [ -z "$major" ]; then return 1; fi
  printf '%s' "$major"
}

# docker_static_arch MACHINE: the directory of Docker's static builds for an
# architecture `uname -m` names.
docker_static_arch() {
  case "$1" in
    x86_64 | amd64) printf 'x86_64' ;;
    aarch64 | arm64) printf 'aarch64' ;;
    armv6l | armv7l | armhf) printf 'armhf' ;;
    ppc64le | s390x) printf '%s' "$1" ;;
    *) return 1 ;;
  esac
}

# latest_docker_from_index: the newest version an index page of Docker's
# static builds lists, read from stdin.
latest_docker_from_index() {
  local v
  v=$(grep -oE 'docker-[0-9]+\.[0-9]+\.[0-9]+\.tgz' | sed -e 's/^docker-//' -e 's/\.tgz$//' |
    sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1) || true
  if [ -z "$v" ]; then return 1; fi
  printf '%s\n' "$v"
}

# ------------------------------------------------------------------ Network

HOST_IP='' PUBLIC_IP=''

# route_src: the source address in `ip route get` output, read from stdin.
route_src() {
  awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}'
}

# route_interface: the interface in macOS's `route -n get` output, read from
# stdin.
route_interface() {
  awk '$1 == "interface:" {print $2; exit}'
}

# host_ip: this host's address on its default route.
host_ip() {
  local ip iface
  if [ "$HOST_OS" = macos ]; then
    iface=$(route -n get 1.1.1.1 2>/dev/null | route_interface) || return 1
    [ -n "$iface" ] || return 1
    ip=$(ipconfig getifaddr "$iface" 2>/dev/null) || return 1
    valid_ipv4 "$ip" || return 1
    printf '%s' "$ip"
    return 0
  fi
  command -v ip >/dev/null 2>&1 || return 1
  ip=$(ip route get 1.1.1.1 2>/dev/null | route_src) || return 1
  valid_ipv4 "$ip" || return 1
  printf '%s' "$ip"
}

# public_ip: the address the internet sees this host at.
public_ip() {
  local ip
  ip=$(curl -4 -fsS --max-time 5 https://ifconfig.io 2>/dev/null | tr -d '[:space:]') || return 1
  valid_ipv4 "$ip" || return 1
  printf '%s' "$ip"
}

ip4_to_int() {
  local a b c d
  IFS=. read -r a b c d <<<"$1"
  printf '%s' $(((a << 24) + (b << 16) + (c << 8) + d))
}

# cidr_overlaps A B: two IPv4 networks share an address. An address without a
# prefix length is a network of one.
cidr_overlaps() {
  local a="${1%/*}" b="${2%/*}" an=32 bn=32 n mask
  case "$1" in */*) an=${1#*/} ;; esac
  case "$2" in */*) bn=${2#*/} ;; esac
  if ! valid_ipv4 "$a" || ! valid_ipv4 "$b"; then return 1; fi
  n=$an
  if [ "$bn" -lt "$n" ]; then n=$bn; fi
  if [ "$n" -eq 0 ]; then return 0; fi
  mask=$(((0xFFFFFFFF << (32 - n)) & 0xFFFFFFFF))
  [ $(($(ip4_to_int "$a") & mask)) -eq $(($(ip4_to_int "$b") & mask)) ]
}

# routes_overlap CIDR: a route in `ip route show` output, read from stdin,
# reaches into CIDR.
routes_overlap() {
  local first second dest
  while read -r first second _; do
    case "$first" in
      default) continue ;;
      [0-9]*) dest=$first ;;
      *) dest=$second ;;
    esac
    if cidr_overlaps "$1" "$dest"; then return 0; fi
  done
  return 1
}

# ip_host_rule IP...: the Traefik rule matching requests made to these
# addresses. Empty and repeated ones are skipped; with none left the rule
# matches only 127.0.0.1, so the router still has one.
ip_host_rule() {
  local ip rule='' seen=' '
  for ip in "$@"; do
    if [ -z "$ip" ]; then continue; fi
    case "$seen" in *" $ip "*) continue ;; esac
    seen="$seen$ip "
    rule="${rule:+$rule || }Host(\`$ip\`)"
  done
  printf '%s' "${rule:-Host(\`127.0.0.1\`)}"
}

addresses_line() {
  local line="https://$HIVEPAAS_APP_DOMAIN"
  if [ -n "$PUBLIC_IP" ]; then line="$line, https://$PUBLIC_IP"; fi
  if [ -n "$HOST_IP" ] && [ "$HOST_IP" != "$PUBLIC_IP" ]; then line="$line, https://$HOST_IP"; fi
  printf '%s' "$line"
}

# ---------------------------------------------------------------- Questions

ADMIN_USERNAME='admin'

# The settings a later run may not change: the secrets open data already
# written with them, and the rest says where that data is and what serves it.
FIXED_KEYS="HIVEPAAS_CHANNEL HIVEPAAS_APP_DOMAIN HIVEPAAS_ROOT_DOMAIN HIVEPAAS_APP_SECRET
HIVEPAAS_DATA_DIR HIVEPAAS_PROJECT_DATA_DIR HIVEPAAS_JWT_SECRET HIVEPAAS_DB_PASSWORD
HIVEPAAS_REDIS_PASSWORD HIVEPAAS_AGENT_TOKEN"

ASSUME_YES=0
CONFIG_FILE=''
HAVE_TTY=0
MISSING=''
RELEASE_FILE=''
# INSTALLED=1: HivePaaS runs here and has created its admin.
INSTALLED=0
# CERT_TRUSTED=1: the dashboard answers with its certificate from Let's Encrypt.
CERT_TRUSTED=0
# EXISTING_DB: keep or reset, for the database an earlier HivePaaS left here.
EXISTING_DB=''

# PROC_DIR: where processes are read from; the tests point it elsewhere.
PROC_DIR=/proc

# sudo_rs_stuck PID: whether PID, the installer, runs where a sudo-rs before
# 0.2.14 - Ubuntu's sudo from 25.10 on - leaves it stopped for good; prints
# that sudo-rs's version. `curl | sudo bash` makes stdin a pipe, so sudo starts
# the command in a terminal of its own, outside its foreground. The first
# command to touch that terminal - stty, in print_logo - is stopped with its
# process group, and sudo-rs hands the terminal over but continued the shell
# alone, not the group (sudo-rs #1527): the stopped command never ends, and the
# shell waits for it. The sudo of sudo.ws continues the group.
sudo_rs_stuck() {
  local stat ppid pgrp tty tpgid exe out version
  [ -r "$PROC_DIR/$1/stat" ] || return 1
  IFS= read -r stat <"$PROC_DIR/$1/stat" || return 1
  # After the command's name, which may hold spaces and parentheses:
  # state ppid pgrp session tty_nr tpgid.
  read -r _ ppid pgrp _ tty tpgid _ <<<"${stat##*) }"
  # On a terminal, outside its foreground.
  [ "${tty:-0}" != 0 ] || return 1
  [ "${tpgid:--1}" -gt 0 ] || return 1
  [ "$tpgid" != "$pgrp" ] || return 1
  exe=$(readlink "$PROC_DIR/$ppid/exe" 2>/dev/null) || return 1
  case "${exe##*/}" in *sudo*) ;; *) return 1 ;; esac
  # Away from the terminal: touching it is what stops a command here.
  out=$("$exe" --version </dev/null 2>/dev/null | head -n 1) || true
  case "$out" in "sudo-rs "*) ;; *) return 1 ;; esac
  version=${out#sudo-rs }
  version=${version%%[[:space:]]*}
  if [ -n "$version" ] && version_ge "$version" 0.2.14; then return 1; fi
  printf '%s' "${version:-unknown}"
}

# refuse_sudo_rs VERSION ARGS...: stop before anything touches the terminal,
# with the two lines that run the installer all the same.
refuse_sudo_rs() {
  local version=$1 args=''
  shift
  if [ $# -gt 0 ]; then args=$(printf ' %q' "$@"); fi
  printf '\n%s✘ This sudo is sudo-rs %s, which leaves a script piped into it (curl | sudo bash)\n' \
    "$C_RED" "$version" >&2
  printf '  stopped as it starts; sudo-rs 0.2.14 fixed it. Download the installer, then run it:%s\n\n' \
    "$C_RESET" >&2
  printf '    curl -fsSL https://get.hivepaas.com -o install.sh\n    sudo bash install.sh%s\n\n' "$args" >&2
  exit 1
}

# open_tty: questions are read from the terminal, not from stdin, which
# `curl | bash` makes the script itself. fd 3 reads answers, fd 4 shows the
# questions.
open_tty() {
  if [ -n "${HIVEPAAS_TTY:-}" ]; then
    exec 3<"$HIVEPAAS_TTY" 4>/dev/null
    HAVE_TTY=1
  elif (exec </dev/tty) 2>/dev/null; then
    exec 3</dev/tty 4>/dev/tty
    HAVE_TTY=1
  fi
}

# ask VAR PROMPT: one line from the terminal into VAR.
ask() {
  printf '  %s' "$2" >&4
  IFS= read -r -u 3 "$1" || die "No answer to '$2'."
}

# ask_secret VAR PROMPT: the same, not echoed.
ask_secret() {
  printf '  %s' "$2" >&4
  IFS= read -r -s -u 3 "$1" || die "No answer to '$2'."
  printf '\n' >&4
}

# confirm QUESTION: yes unless answered no. --yes answers it; with no terminal
# and no --yes the installer stops rather than guess.
confirm() {
  local reply
  if [ "$ASSUME_YES" = 1 ]; then return 0; fi
  if [ "$HAVE_TTY" != 1 ]; then die "$1 Nothing to answer on; run again with --yes to answer yes."; fi
  ask reply "$1 [Y/n] "
  case "$reply" in
    '' | [Yy] | [Yy][Ee][Ss]) return 0 ;;
  esac
  return 1
}

# offer QUESTION: no unless answered yes. --yes and a missing terminal both
# leave it at no.
offer() {
  local reply
  if [ "$ASSUME_YES" = 1 ] || [ "$HAVE_TTY" != 1 ]; then return 1; fi
  ask reply "$1 [y/N] "
  case "$reply" in
    [Yy] | [Yy][Ee][Ss]) return 0 ;;
  esac
  return 1
}

# answer VAR PROMPT CHECK ERROR [DEFAULT [DEFAULT_LABEL]]: VAR as given, as
# answered, or its default. A given value that fails CHECK stops the install;
# an answer that fails it is asked again. With no terminal and no default the
# variable goes on the MISSING list.
answer() {
  local var="$1" prompt="$2" check="$3" error="$4" default="${5:-}" label="${6:-${5:-}}" value
  value=${!var:-}
  if [ -n "$value" ]; then
    "$check" "$value" || die "$var: $error"
    return 0
  fi
  if [ "$HAVE_TTY" != 1 ]; then
    if [ -n "$default" ]; then
      printf -v "$var" '%s' "$default"
    else
      MISSING="$MISSING $var"
    fi
    return 0
  fi
  while :; do
    ask value "$prompt${label:+ [$label]}: "
    value=${value:-$default}
    if [ -n "$value" ] && "$check" "$value"; then break; fi
    warn "$error"
  done
  printf -v "$var" '%s' "$value"
}

answer_password() {
  local p1 p2
  if [ -n "${HIVEPAAS_ADMIN_PASSWORD:-}" ]; then
    valid_password "$HIVEPAAS_ADMIN_PASSWORD" || die "HIVEPAAS_ADMIN_PASSWORD: it needs at least 10 characters."
    return 0
  fi
  if [ "$HAVE_TTY" != 1 ]; then
    MISSING="$MISSING HIVEPAAS_ADMIN_PASSWORD"
    return 0
  fi
  while :; do
    ask_secret p1 "Admin password (at least 10 characters): "
    if ! valid_password "$p1"; then
      warn "The password needs at least 10 characters."
      continue
    fi
    ask_secret p2 "Admin password, again: "
    if [ "$p1" = "$p2" ]; then break; fi
    warn "The two passwords differ; try again."
  done
  HIVEPAAS_ADMIN_PASSWORD=$p1
}

# take_setting KEY VALUE: a line of a --config file. The environment wins over
# the file; anything but a HIVEPAAS_ setting is ignored, and the name is
# checked before it is assigned, so the file cannot run anything.
take_setting() {
  if [[ ! $1 =~ ^HIVEPAAS_[A-Z0-9_]+$ ]]; then
    warn "$CONFIG_FILE: $1 is not a HivePaaS setting; ignored."
    return 0
  fi
  if [ -n "${!1:-}" ] || [ -z "$2" ]; then return 0; fi
  printf -v "$1" '%s' "$2"
}

# take_installed KEY VALUE: a setting of the HivePaaS already on this server,
# for what the environment and --config left unset. One they set to another
# value stops the install when the setting is fixed; otherwise theirs wins.
take_installed() {
  if [ -z "$2" ]; then return 0; fi
  if [ -z "${!1:-}" ]; then
    printf -v "$1" '%s' "$2"
    return 0
  fi
  if [ "${!1}" != "$2" ]; then
    case " $FIXED_KEYS " in
      *[[:space:]]"$1"[[:space:]]*)
        die "$1 differs from what the HivePaaS on this server runs with, and it cannot change once" \
          "installed. Leave it out of the environment and of --config."
        ;;
    esac
  fi
}

# channel_of_app_env ENV: the channel an app env runs, app_env_of_channel undone.
channel_of_app_env() {
  case "$1" in
    beta) printf 'beta' ;;
    production) printf 'stable' ;;
    *) return 1 ;;
  esac
}

# take_installed_env ENV: the settings in the environment of the hivepaas_app
# service, one VAR=VALUE a line - where they live once installed. The
# first-boot settings still in the data directory mean the app has not made its
# admin yet: the install has not finished.
take_installed_env() {
  local line key value
  INSTALLED=1
  while IFS= read -r line; do
    key=${line%%=*}
    value=${line#*=}
    case "$key" in
      HP_ENV) take_installed HIVEPAAS_CHANNEL "$(channel_of_app_env "$value")" ;;
      HP_APP_DOMAIN) take_installed HIVEPAAS_APP_DOMAIN "$value" ;;
      HP_ROOT_DOMAIN) take_installed HIVEPAAS_ROOT_DOMAIN "$value" ;;
      HP_TIMEZONE) take_installed HIVEPAAS_TIMEZONE "$value" ;;
      HP_STORAGE_HOST_DIR) take_installed HIVEPAAS_DATA_DIR "$value" ;;
      HP_STORAGE_PROJECT_DATA_HOST_DIR) take_installed HIVEPAAS_PROJECT_DATA_DIR "$value" ;;
      HP_SESSION_JWT_SECRET) take_installed HIVEPAAS_JWT_SECRET "$value" ;;
      HP_DB_PASSWORD) take_installed HIVEPAAS_DB_PASSWORD "$value" ;;
      HP_CACHE_URL)
        value=${value#*://*:}
        take_installed HIVEPAAS_REDIS_PASSWORD "${value%@*}"
        ;;
      HP_AGENT_SECRET_TOKEN) take_installed HIVEPAAS_AGENT_TOKEN "$value" ;;
    esac
  done <<<"$1"
  if [ -n "${HIVEPAAS_DATA_DIR:-}" ] && [ -f "$(first_boot_env_file)" ]; then
    INSTALLED=0
    take_first_boot_env "$(first_boot_env_file)"
  fi
}

# first_boot_env_file: the settings the app's first boot reads once and then
# deletes - the admin's account - so that no service's environment carries
# them, and nothing has to be taken out of a service after the first boot.
first_boot_env_file() {
  printf '%s/first-boot.env' "$HIVEPAAS_DATA_DIR"
}

# write_first_boot_env: the admin's account for the first boot, one KEY=VALUE a
# line. The app takes a value as it stands after the first '=', so a password
# needs no quoting; it cannot hold a line break, which valid_password refuses.
write_first_boot_env() {
  local file tmp
  file=$(first_boot_env_file)
  tmp="$file.tmp"
  (
    umask 077
    {
      printf '# Read once by the first boot of HivePaaS, which deletes it once the admin exists.\n'
      printf 'HP_USER_ADMIN_USERNAME=%s\n' "$ADMIN_USERNAME"
      printf 'HP_USER_ADMIN_EMAIL=%s\n' "$HIVEPAAS_ADMIN_EMAIL"
      printf 'HP_USER_ADMIN_PASSWORD=%s\n' "$HIVEPAAS_ADMIN_PASSWORD"
    } >"$tmp"
  ) && chmod 600 "$tmp" && mv -f "$tmp" "$file"
}

# take_first_boot_env FILE: the admin's account an unfinished install wrote,
# read as the app reads it.
take_first_boot_env() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in '' | '#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    case "$key" in
      HP_USER_ADMIN_EMAIL) take_installed HIVEPAAS_ADMIN_EMAIL "$value" ;;
      HP_USER_ADMIN_PASSWORD) take_installed HIVEPAAS_ADMIN_PASSWORD "$value" ;;
    esac
  done <"$1"
}

# secret_file: where the app keeps its secret - its managed settings file, in
# the app data directory.
secret_file() {
  printf '%s/hivepaas.toml' "$HIVEPAAS_DATA_DIR"
}

# toml_secret FILE: the top-level `secret` of a TOML file, quoted as the app or
# write_secret_file writes it.
toml_secret() {
  sed -n -e '/^[[:space:]]*\[/q' \
    -e 's/^[[:space:]]*secret[[:space:]]*=[[:space:]]*"\([^"\\]*\)".*/\1/p' \
    -e "s/^[[:space:]]*secret[[:space:]]*=[[:space:]]*'\\([^']*\\)'.*/\\1/p" "$1" | head -n 1
}

# write_secret_file FILE SECRET: the app's managed settings file, with the
# settings it may hold explained. The app rewrites it itself, without the
# comments, when its secret is rotated or a security setting is saved.
write_secret_file() {
  (
    umask 077
    cat >"$1.tmp" <<EOF
# HivePaaS's own settings. The app reads this file whenever it starts, and
# writes it when its secret is rotated or a security setting is saved in the
# dashboard. It must stay readable by its owner alone (0600): the app refuses more.
#
# Every other setting is the environment of the HivePaaS services:
#   docker service inspect hivepaas_app --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}'

# The key every stored secret is encrypted with, and the only one. Back this
# file up somewhere other than this server: without it the data is unreadable.
secret = "$2"

[security]
# Show stored secrets' values through the API and the dashboard. Default: false.
# return_secrets_via_api = false
# Secret types shown even while the switch above is off: "swarm-join-token".
# always_return_secret_types = ["swarm-join-token"]
# Let apps mount the Docker socket or a host directory, which makes them root
# on their node. Default: false.
# allow_privileged_apps = false

[license]
# Once a license key is installed, HivePaaS asks the license portal daily for a
# newer one, sending the key and this installation's ID and nothing else. Set
# this to true to switch that off; renewed keys are then pasted in System >
# License, where "Check for a newer key" still asks. The variable
# HP_LICENSE_REFRESH_DISABLED=true on the app and the worker does the same, but
# only until the stack is deployed again. A change takes effect as the app and
# the worker restart. Default: false.
# refresh_disabled = false
EOF
  ) && mv -f "$1.tmp" "$1"
}

# load_secret_file: the app secret already in the app data directory, left by
# an earlier run or rotated by the app. It wins over one generated here, and
# one given that differs stops the install.
load_secret_file() {
  local file secret
  file=$(secret_file)
  if [ ! -f "$file" ]; then return 0; fi
  secret=$(toml_secret "$file") || secret=''
  if [ -z "$secret" ]; then die "Cannot read the secret in $file."; fi
  take_installed HIVEPAAS_APP_SECRET "$secret"
}

# normalize_settings: settings put in the form they are saved and compared in.
normalize_settings() {
  if [ -n "${HIVEPAAS_APP_DOMAIN:-}" ]; then HIVEPAAS_APP_DOMAIN=$(lowercase "$HIVEPAAS_APP_DOMAIN"); fi
  if [ -n "${HIVEPAAS_ROOT_DOMAIN:-}" ]; then HIVEPAAS_ROOT_DOMAIN=$(lowercase "$HIVEPAAS_ROOT_DOMAIN"); fi
  if [ -n "${HIVEPAAS_DATA_DIR:-}" ]; then HIVEPAAS_DATA_DIR=$(normalize_dir "$HIVEPAAS_DATA_DIR"); fi
  if [ -n "${HIVEPAAS_PROJECT_DATA_DIR:-}" ]; then
    HIVEPAAS_PROJECT_DATA_DIR=$(normalize_dir "$HIVEPAAS_PROJECT_DATA_DIR")
  fi
}


# credentials_file: the secrets a person may need, next to hivepaas.toml.
credentials_file() {
  printf '%s/credentials.txt' "$HIVEPAAS_DATA_DIR"
}

# write_credentials FILE: the passwords and tokens the services run with, for a
# person to read and for a run whose services are gone - Postgres only ever
# takes the password it was created with. KEY=VALUE lines, so the file also
# works as a --config file. Never the app secret, nor the admin's password.
write_credentials() {
  (
    umask 077
    {
      printf '# HivePaaS credentials, written by install.sh on %s.\n' "$(date -u '+%Y-%m-%d %H:%M UTC')"
      printf '# Keep this file private: do not paste it into an issue or a chat.\n'
      printf '# The app secret is not here: it is in hivepaas.toml, next to this file.\n'
      printf '# The admin password is not kept anywhere: it is the one you chose.\n'
      printf '# These are also in the environment of the HivePaaS services.\n\n'
      printf "# The database's password. Postgres only takes the password it was created\n"
      printf "# with: without it, a database left after 'docker stack rm' cannot be opened.\n"
      printf 'HIVEPAAS_DB_PASSWORD=%s\n\n' "$(kv_quote "$HIVEPAAS_DB_PASSWORD")"
      printf "# Redis's password; the cache keeps nothing across a restart.\n"
      printf 'HIVEPAAS_REDIS_PASSWORD=%s\n\n' "$(kv_quote "$HIVEPAAS_REDIS_PASSWORD")"
      printf '# The token the app and its agents authenticate each other with.\n'
      printf 'HIVEPAAS_AGENT_TOKEN=%s\n\n' "$(kv_quote "$HIVEPAAS_AGENT_TOKEN")"
      printf '# The key sessions are signed with; a new one signs everyone out.\n'
      printf 'HIVEPAAS_JWT_SECRET=%s\n' "$(kv_quote "$HIVEPAAS_JWT_SECRET")"
    } >"$1.tmp"
  ) && mv -f "$1.tmp" "$1"
}

# choose_existing_db: what to do with the database an earlier HivePaaS left on
# this server - given in HIVEPAAS_EXISTING_DB, or asked. Nothing is assumed:
# old data can be what the person wants back, or what broke the old install.
# --yes does not answer it.
choose_existing_db() {
  local reply
  if [ -n "${HIVEPAAS_EXISTING_DB:-}" ]; then
    case "$HIVEPAAS_EXISTING_DB" in
      keep | reset)
        EXISTING_DB=$HIVEPAAS_EXISTING_DB
        return 0
        ;;
    esac
    die "HIVEPAAS_EXISTING_DB: '$HIVEPAAS_EXISTING_DB' is neither keep nor reset."
  fi
  if [ "$HAVE_TTY" != 1 ]; then
    die "This server has the database of an earlier HivePaaS. Set HIVEPAAS_EXISTING_DB to keep, to use" \
      "it again, or to reset, to delete it; then run the installer again."
  fi
  warn "This server has the database of an earlier HivePaaS."
  info "  keep:  use it again, with its password and the hivepaas.toml of its app data"
  info "  reset: delete everything in it, and install afresh"
  while :; do
    ask reply "Keep it or reset it? Type keep or reset: "
    case "$reply" in
      keep | reset)
        EXISTING_DB=$reply
        return 0
        ;;
    esac
  done
}

# take_kept_credentials: what a kept database needs - its password, given or
# from credentials.txt in the app data directory, and hivepaas.toml there, whose
# secret is the only key to its encrypted data. Either missing stops the install.
take_kept_credentials() {
  local creds
  creds=$(credentials_file)
  if [ -z "${HIVEPAAS_DB_PASSWORD:-}" ] && [ -f "$creds" ]; then
    read_kv_file "$creds" take_credential
  fi
  if [ -z "${HIVEPAAS_DB_PASSWORD:-}" ]; then
    die "To keep the database, the installer needs its password: set HIVEPAAS_DB_PASSWORD, or put" \
      "credentials.txt back in $HIVEPAAS_DATA_DIR - or run again and reset the database."
  fi
  if [ ! -f "$(secret_file)" ]; then
    die "To keep the database, the installer needs $(secret_file): its secret is the only key to" \
      "the encrypted data. Put the file back - or run again and reset the database."
  fi
}

# take_credential KEY VALUE: a line of credentials.txt - the four keys it holds,
# and nothing else.
take_credential() {
  case "$1" in
    HIVEPAAS_DB_PASSWORD | HIVEPAAS_REDIS_PASSWORD | HIVEPAAS_AGENT_TOKEN | HIVEPAAS_JWT_SECRET)
      take_installed "$1" "$2"
      ;;
  esac
}
# load_settings INSTALLED_ENV: the environment, then --config, then the
# HivePaaS already on this server - each only for what the ones before it left
# unset. INSTALLED_ENV is the hivepaas_app service's environment, empty when
# there is no such service.
load_settings() {
  if [ -n "$CONFIG_FILE" ]; then
    [ -r "$CONFIG_FILE" ] || die "Cannot read $CONFIG_FILE."
    read_kv_file "$CONFIG_FILE" take_setting
  fi
  normalize_settings
  if [ -n "${1:-}" ]; then take_installed_env "$1"; fi
  HIVEPAAS_CHANNEL=${HIVEPAAS_CHANNEL:-beta}
  app_env_of_channel "$HIVEPAAS_CHANNEL" >/dev/null ||
    die "HIVEPAAS_CHANNEL: '$HIVEPAAS_CHANNEL' is not a channel; it is beta or stable."
}

# ask_questions: every setting still missing. The admin is asked for only until
# HivePaaS has created them, and the app secret only when the app data
# directory has none.
ask_questions() {
  if [ "$INSTALLED" != 1 ]; then
    answer HIVEPAAS_ADMIN_EMAIL "Admin email" valid_email "Enter an email address, like you@example.com."
    answer_password
  fi
  answer HIVEPAAS_APP_DOMAIN "App domain, the dashboard's address (e.g. hivepaas.example.com or hivepaas.localhost)" \
    valid_domain \
    "Enter a domain name of two labels or more, like hivepaas.example.com." "$(default_app_domain)"
  normalize_settings
  if [ -n "${HIVEPAAS_APP_DOMAIN:-}" ]; then
    answer HIVEPAAS_ROOT_DOMAIN "Root domain, which apps get subdomains of" valid_root_domain \
      "Enter the app domain or a domain it is under, like example.com." "$(root_domain_of "$HIVEPAAS_APP_DOMAIN")"
  fi
  answer HIVEPAAS_DATA_DIR "App data directory" valid_data_dir "$(data_dir_error)" "$(default_data_dir)"
  normalize_settings
  answer HIVEPAAS_PROJECT_DATA_DIR "Project data directory" valid_project_data_dir \
    "Enter an absolute path outside the system's directories, and not the app data directory or one above it." \
    "$HIVEPAAS_DATA_DIR/project_data"
  normalize_settings
  # Once installed, only a redeploy gives the services a timezone: asked
  # without one, the answer would go nowhere.
  if [ "$INSTALLED" != 1 ] || [ "$REDEPLOY" = 1 ]; then
    answer HIVEPAAS_TIMEZONE "Timezone, the hours scheduled jobs run at (e.g. America/New_York)" valid_timezone \
      "Enter a zone name such as UTC or Europe/Berlin; 'timedatectl list-timezones' lists them." \
      "$(host_timezone)"
  fi
  if [ "$EXISTING_DB" = keep ]; then take_kept_credentials; fi
  load_secret_file
  answer HIVEPAAS_APP_SECRET "App secret, which encrypts stored secrets" valid_app_secret \
    "The app secret needs 32 characters or more, and no spaces, quotes or backslashes." \
    "$(openssl rand -hex 32)" "Enter to generate"
  if [ -n "$MISSING" ]; then
    die "No terminal to ask on, and these settings are missing:$MISSING. Set them in the environment" \
      "or in a --config file (deployment/release/install.env is one to fill in); install.sh --help lists them."
  fi
}

generate_secrets() {
  HIVEPAAS_JWT_SECRET=${HIVEPAAS_JWT_SECRET:-$(rand_alnum 32)}
  HIVEPAAS_DB_PASSWORD=${HIVEPAAS_DB_PASSWORD:-$(rand_alnum 32)}
  HIVEPAAS_REDIS_PASSWORD=${HIVEPAAS_REDIS_PASSWORD:-$(rand_alnum 32)}
  HIVEPAAS_AGENT_TOKEN=${HIVEPAAS_AGENT_TOKEN:-$(rand_alnum 32)}
}



mask() {
  printf '****%s' "${1: -4}"
}

print_summary() {
  printf '\n'
  if [ -n "$RELEASE_FILE" ]; then
    info "Release        HivePaaS $(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" appVersion) ($HIVEPAAS_CHANNEL)"
  fi
  if [ "$INSTALLED" != 1 ]; then
    info "Admin          $ADMIN_USERNAME, $HIVEPAAS_ADMIN_EMAIL, a password of ${#HIVEPAAS_ADMIN_PASSWORD} characters"
  fi
  info "App domain     $HIVEPAAS_APP_DOMAIN"
  info "Root domain    $HIVEPAAS_ROOT_DOMAIN"
  case "$EXISTING_DB" in
    keep) info "Database       the earlier one, kept" ;;
    reset) info "Database       the earlier one is DELETED, and a new one made" ;;
  esac
  info "App secret     $(mask "$HIVEPAAS_APP_SECRET"), kept in $(secret_file)"
  info "App data       $HIVEPAAS_DATA_DIR"
  info "Project data   $HIVEPAAS_PROJECT_DATA_DIR"
  info "Timezone       ${HIVEPAAS_TIMEZONE:-UTC}"
  info "Addresses      $(addresses_line)"
  printf '\n'
}

# --------------------------------------------------------------------- Host

# earlyoom never kills these. postgres and redis-server are HivePaaS's own, but
# the names also cover user apps' databases: earlyoom sees process names, not
# services. The kernel cuts a name at 15 characters, hence the wildcards.
EARLYOOM_AVOID='^(hivepaas|hivepaas-agent|traefik|postgres|redis-server|dockerd|containerd|containerd-shim|sshd|systemd|systemd-.*'
EARLYOOM_AVOID+='|vlagent.*|victoria-logs.*|zot-linux-.*)$'

OS_ID='' OS_ID_LIKE='' OS_CODENAME='' OS_UBUNTU_CODENAME='' OS_DEBIAN_CODENAME='' OS_NAME=''
PKG_MANAGER=''
PKG_INDEX_FRESH=0

take_os_release() {
  case "$1" in
    ID) OS_ID=$(lowercase "$2") ;;
    ID_LIKE) OS_ID_LIKE=$(lowercase "$2") ;;
    VERSION_CODENAME) OS_CODENAME=$2 ;;
    UBUNTU_CODENAME) OS_UBUNTU_CODENAME=$2 ;;
    DEBIAN_CODENAME) OS_DEBIAN_CODENAME=$2 ;;
    PRETTY_NAME) OS_NAME=$2 ;;
  esac
}

# read_os_release FILE: the distribution, read as data rather than sourced.
read_os_release() {
  read_kv_file "$1" take_os_release
  OS_NAME=${OS_NAME:-$OS_ID}
}

# package_manager_of ID ID_LIKE: the package manager of a distribution, by its
# /etc/os-release ID or, for a derivative, the IDs it is like.
package_manager_of() {
  local id
  for id in $1 $2; do
    case "$id" in
      debian | ubuntu | raspbian) printf 'apt' && return 0 ;;
      fedora | rhel | centos | rocky | almalinux | ol | amzn) printf 'dnf' && return 0 ;;
      sles | suse | opensuse | opensuse-*) printf 'zypper' && return 0 ;;
      arch | manjaro) printf 'pacman' && return 0 ;;
      alpine) printf 'apk' && return 0 ;;
    esac
  done
  return 1
}

# docker_install_method ID ID_LIKE: how Docker is installed on a distribution.
#   getdocker  Docker's convenience script, for the distributions it supports
#   apt-repo   Docker's apt repository, for derivatives of Ubuntu and Debian
#   dnf-rhel   Docker's RHEL repository, for the RHEL rebuilds it leaves out -
#              and Rocky, whose repository the script uses holds containerd.io
#              alone, no docker-ce; and Amazon Linux, whose own Docker is too old
#   dnf, zypper, pacman, apk   the distribution's own package
docker_install_method() {
  case "$1" in
    ubuntu | debian | raspbian | centos | fedora | rhel) printf 'getdocker' && return 0 ;;
    amzn) printf 'dnf-rhel' && return 0 ;;
  esac
  case " $2 " in
    *" ubuntu "* | *" debian "*) printf 'apt-repo' && return 0 ;;
    *" rhel "* | *" centos "* | *" fedora "*) printf 'dnf-rhel' && return 0 ;;
  esac
  case "$(package_manager_of "$1" "$2")" in
    zypper) printf 'zypper' ;;
    pacman) printf 'pacman' ;;
    apk) printf 'apk' ;;
    *) return 1 ;;
  esac
}

# earlyoom_config_file PKG_MANAGER: where the distribution's earlyoom service
# reads its arguments.
earlyoom_config_file() {
  case "$1" in
    zypper) printf '/etc/sysconfig/earlyoom' ;;
    apk) printf '/etc/conf.d/earlyoom' ;;
    *) printf '/etc/default/earlyoom' ;;
  esac
}

# earlyoom_config PKG_MANAGER: act when available memory is under 5% and free
# swap under 20% - the swap is there to be used first. Under systemd the regex
# is unquoted: $EARLYOOM_ARGS is split on whitespace, and it has none.
earlyoom_config() {
  if [ "$1" = apk ]; then
    printf 'mem_min_percent=5\nswap_min_percent=20\navoid_cmds=%s\ncommand_args="-r 3600"\n' \
      "$(kv_quote "$EARLYOOM_AVOID")"
  else
    printf 'EARLYOOM_ARGS="-m 5 -s 20 -r 3600 --avoid %s"\n' "$EARLYOOM_AVOID"
  fi
}

pm_install() {
  case "$PKG_MANAGER" in
    apt)
      if [ "$PKG_INDEX_FRESH" != 1 ]; then
        apt-get update -qq </dev/null || return 1
        PKG_INDEX_FRESH=1
      fi
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" </dev/null
      ;;
    dnf) dnf install -y -q "$@" </dev/null ;;
    zypper) zypper --non-interactive --quiet install "$@" </dev/null ;;
    pacman)
      # Arch has no partial upgrades: the index is refreshed with the system.
      if [ "$PKG_INDEX_FRESH" != 1 ]; then
        pacman -Syu --noconfirm </dev/null || return 1
        PKG_INDEX_FRESH=1
      fi
      pacman -S --noconfirm --needed "$@" </dev/null
      ;;
    apk) apk add --no-cache "$@" </dev/null ;;
    *) return 1 ;;
  esac
}

has_systemd() {
  command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]
}

# service_start NAME: started now and at every boot.
service_start() {
  if has_systemd; then
    systemctl enable --now "$1" >/dev/null 2>&1
  elif command -v rc-service >/dev/null 2>&1; then
    rc-update add "$1" default >/dev/null 2>&1 || true
    rc-service "$1" status >/dev/null 2>&1 || rc-service "$1" start >/dev/null 2>&1
  else
    return 1
  fi
}

# service_restart NAME: restarted now, so it reads its configuration, and
# started at every boot.
service_restart() {
  if has_systemd; then
    systemctl enable "$1" >/dev/null 2>&1 && systemctl restart "$1" >/dev/null 2>&1
  elif command -v rc-service >/dev/null 2>&1; then
    rc-update add "$1" default >/dev/null 2>&1 || true
    rc-service "$1" restart >/dev/null 2>&1
  else
    return 1
  fi
}

ca_bundle_present() {
  [ -s /etc/ssl/certs/ca-certificates.crt ] || [ -s /etc/pki/tls/certs/ca-bundle.crt ] ||
    [ -s /etc/ssl/ca-bundle.pem ] || [ -s /etc/ssl/cert.pem ]
}

install_tools() {
  local tool
  local -a missing=()
  for tool in curl openssl jq; do
    if ! command -v "$tool" >/dev/null 2>&1; then missing+=("$tool"); fi
  done
  if ! ca_bundle_present; then missing+=(ca-certificates); fi
  if [ "${#missing[@]}" -eq 0 ]; then
    ok "curl, openssl and jq are here."
    return 0
  fi
  info "Installing ${missing[*]}..."
  pm_install "${missing[@]}" || die "Could not install ${missing[*]}. Install them, then run the installer again."
  ok "Installed ${missing[*]}."
}

# check_resources: the server against what HivePaaS recommends - 4 CPUs, 8 GB
# of memory, a 100 GB disk. Less only warns: HivePaaS runs on less, with less
# room for apps. The sizes a server reports are a little under the ones it is
# sold with - the kernel keeps some memory, the filesystem some disk - so the
# thresholds sit a little under too.
check_resources() {
  local cpus mem_mb disk_mb
  cpus=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null) || cpus=
  mem_mb=$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null) || mem_mb=
  check_cpus_memory "This server" "$cpus" "$mem_mb"
  disk_mb=$(df -Pm /var/lib 2>/dev/null | awk 'NR == 2 {print $2}') || disk_mb=
  if [ -n "$disk_mb" ] && [ "$disk_mb" -lt 89600 ]; then
    warn "The disk of /var/lib holds $((disk_mb / 1024)) GB; 100 GB or more is recommended."
  fi
}

# check_cpus_memory WHAT CPUS MEM_MB [HINT]: the warnings of check_resources,
# for WHAT - this server, or Docker's VM - and what to do about them.
check_cpus_memory() {
  if [ -n "$2" ] && [ "$2" -lt 4 ]; then
    warn "$1 has $2 CPU(s); 4 or more are recommended.${4:+ $4}"
  fi
  if [ -n "$3" ] && [ "$3" -lt 7500 ]; then
    warn "$1 has $(($3 / 1024)).$((($3 % 1024) * 10 / 1024)) GB of memory; 8 GB or more is recommended.${4:+ $4}"
  fi
}

# check_vm_resources: on macOS, what Docker's VM is given, which is what
# HivePaaS and its apps run in - not what the Mac has.
check_vm_resources() {
  local cpus mem
  read -r cpus mem <<<"$(docker info --format '{{.NCPU}} {{.MemTotal}}' 2>/dev/null)" || true
  if [[ ! ${cpus:-} =~ ^[0-9]+$ ]]; then cpus=''; fi
  if [[ ! ${mem:-} =~ ^[0-9]+$ ]]; then mem=''; else mem=$((mem / 1048576)); fi
  check_cpus_memory "Docker's VM" "$cpus" "$mem" "$DOCKER_RUNTIME's settings give it more."
}

preflight() {
  case "$HOST_OS" in
    macos)
      preflight_macos
      return 0
      ;;
    linux | '') ;;
    *) die "HivePaaS installs on Linux, or on macOS to try it out; this is $HOST_OS. On Windows, run it in WSL 2." ;;
  esac
  if [ "$WSL" = 1 ]; then
    die "This is WSL 1, which cannot run Docker. Make this distribution WSL 2 - in Windows:" \
      "'wsl --set-version <distribution> 2' - then run the installer again."
  fi
  if [ "$(id -u)" -ne 0 ]; then die "Run the installer as root, e.g. with sudo."; fi
  if [ ! -r /etc/os-release ]; then die "Cannot tell which Linux this is: /etc/os-release is missing."; fi
  read_os_release /etc/os-release
  PKG_MANAGER=$(package_manager_of "$OS_ID" "$OS_ID_LIKE") ||
    die "$OS_NAME is not supported. The installer knows Debian, Ubuntu and their derivatives;" \
      "Fedora, RHEL, CentOS, Rocky, AlmaLinux, Oracle Linux and Amazon Linux; SLES and openSUSE;" \
      "Arch and Manjaro; and Alpine."
  ok "$OS_NAME ($PKG_MANAGER)"
  if [ "$WSL" = 2 ]; then preflight_wsl; fi
  check_resources
  install_tools
}

# preflight_wsl: WSL 2 runs HivePaaS as any Linux does, once systemd starts
# Docker - unless a Docker runs here already; what it changes is said, and
# HivePaaS installed all the same.
preflight_wsl() {
  if ! has_systemd && ! docker_answers; then
    die "This WSL distribution runs without systemd, which starts Docker. Turn it on - '[boot]' and" \
      "'systemd=true' in /etc/wsl.conf - run 'wsl --shutdown' in Windows, then run the installer again."
  fi
  warn "This is WSL 2 on Windows: HivePaaS installs here to try it out, not to serve apps."
  info "  - Windows stops WSL a little after its last terminal closes, and does not start it when it"
  info "    boots: HivePaaS stops with it."
  info "  - Ports are forwarded to this Windows machine's localhost. Other machines reach HivePaaS only"
  info "    with networkingMode=mirrored in %UserProfile%\\.wslconfig (Windows 11)."
  info "  - A name under localhost, such as hivepaas.localhost, makes an app domain that needs no DNS."
}

# preflight_macos: the Mac's part - the user, not root, and the tools the
# installer runs. Docker is checked next, and its VM's size with it.
preflight_macos() {
  local tool missing=''
  if [ "$(id -u)" -eq 0 ]; then
    die "On macOS, run the installer as yourself, without sudo ('bash install.sh'): HivePaaS keeps its" \
      "data in your home directory, and Docker answers you there."
  fi
  ok "macOS $(sw_vers -productVersion 2>/dev/null): HivePaaS runs in Docker's Linux VM, to try it out."
  for tool in curl openssl jq; do
    if ! command -v "$tool" >/dev/null 2>&1; then missing="$missing $tool"; fi
  done
  if [ -n "$missing" ]; then
    die "Missing:$missing. Install it with Homebrew ('brew install$missing'), then run the installer again."
  fi
  ok "curl, openssl and jq are here."
}

make_swap_file() {
  { fallocate -l "${2}M" "$1" 2>/dev/null || dd if=/dev/zero of="$1" bs=1M count="$2" 2>/dev/null; } &&
    chmod 600 "$1" && mkswap "$1" >/dev/null 2>&1 && swapon "$1" 2>/dev/null || return 1
  if ! grep -q "^$1 " /etc/fstab 2>/dev/null; then
    printf '%s none swap sw 0 0\n' "$1" >>/etc/fstab
  fi
}

# setup_swap: without swap, a host out of memory can only drop program code
# and file cache, and everything on it crawls - healthchecks included - long
# before the kernel's OOM killer acts. A failure here is a warning.
setup_swap() {
  local size="${HIVEPAAS_SWAP_SIZE_MB:-2048}" file=/swapfile free_mb
  if [ "${HIVEPAAS_SWAP:-true}" = false ]; then
    info "Swap: skipped (HIVEPAAS_SWAP=false)."
    return 0
  fi
  if [ "$(awk 'NR > 1' /proc/swaps 2>/dev/null | wc -l)" -gt 0 ]; then
    ok "Swap is on already."
  elif [ -e "$file" ]; then
    warn "Swap: $file exists but is not in use; left as it is."
  else
    free_mb=$(df -Pm / | awk 'NR == 2 {print $4}') || free_mb=0
    if [ "${free_mb:-0}" -lt $((size + 1024)) ]; then
      warn "Swap: not enough free disk for a ${size} MB swap file; skipped."
    elif make_swap_file "$file" "$size"; then
      ok "Swap: ${size} MB at $file."
    else
      rm -f "$file"
      warn "Swap: this host would not take a swap file; skipped."
    fi
  fi
  # Swap only what is really idle: at the default of 60 the kernel also swaps
  # out memory that services touch regularly.
  if mkdir -p /etc/sysctl.d 2>/dev/null &&
    printf 'vm.swappiness = 10\n' 2>/dev/null >/etc/sysctl.d/99-hivepaas-memory.conf &&
    sysctl -w vm.swappiness=10 >/dev/null 2>&1; then
    ok "vm.swappiness = 10"
  else
    warn "Could not set vm.swappiness to 10."
  fi
}

# setup_earlyoom: kills the largest process that is not a system one before a
# host out of memory stalls. A failure here is a warning.
setup_earlyoom() {
  local conf
  local -a packages=(earlyoom)
  if [ "${HIVEPAAS_EARLYOOM:-true}" = false ]; then
    info "earlyoom: skipped (HIVEPAAS_EARLYOOM=false)."
    return 0
  fi
  if ! command -v earlyoom >/dev/null 2>&1; then
    if [ "$PKG_MANAGER" = apk ]; then packages+=(earlyoom-openrc); fi
    if ! pm_install "${packages[@]}" >/dev/null 2>&1; then
      warn "earlyoom: $OS_NAME does not package it (RHEL-like systems have it in EPEL); skipped."
      return 0
    fi
  fi
  conf=$(earlyoom_config_file "$PKG_MANAGER")
  if mkdir -p "${conf%/*}" && earlyoom_config "$PKG_MANAGER" >"$conf" && service_restart earlyoom; then
    ok "earlyoom is on, and leaves HivePaaS's own processes alone."
  else
    warn "earlyoom: installed, but its service would not start."
  fi
}

# ------------------------------------------------------------------- Docker

# Docker 29.0, and its API, 1.52.
MIN_DOCKER_VERSION=29.0
MIN_DOCKER_API=1.52
DOCKER_VERSION='' DOCKER_API=''
WORK_DIR=''

read_docker_versions() {
  DOCKER_VERSION=$(docker version --format '{{.Server.Version}}' 2>/dev/null) || DOCKER_VERSION=
  DOCKER_API=$(docker version --format '{{.Server.APIVersion}}' 2>/dev/null) || DOCKER_API=
}

docker_new_enough() {
  [ -n "$DOCKER_VERSION" ] && version_ge "$DOCKER_VERSION" "$MIN_DOCKER_VERSION" &&
    version_ge "$DOCKER_API" "$MIN_DOCKER_API"
}

wait_for_docker() {
  for _ in $(seq 30); do
    if docker info >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  return 1
}

# latest_docker_version: the newest Docker release, from the index of Docker's
# static builds for this architecture.
latest_docker_version() {
  local arch
  arch=$(docker_static_arch "$(uname -m)") || return 1
  curl -fsSL --max-time 10 "https://download.docker.com/linux/static/stable/$arch/" 2>/dev/null |
    latest_docker_from_index
}

install_docker_apt_repo() {
  local dist=debian codename
  codename=${OS_DEBIAN_CODENAME:-$OS_CODENAME}
  case " $OS_ID_LIKE " in
    *" ubuntu "*)
      dist=ubuntu
      codename=$OS_UBUNTU_CODENAME
      ;;
  esac
  if [ -z "$codename" ]; then return 1; fi
  pm_install ca-certificates curl &&
    install -m 0755 -d /etc/apt/keyrings &&
    curl -fsSL "https://download.docker.com/linux/$dist/gpg" -o /etc/apt/keyrings/docker.asc &&
    chmod a+r /etc/apt/keyrings/docker.asc &&
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
      "$(dpkg --print-architecture)" "$dist" "$codename" >/etc/apt/sources.list.d/docker.list &&
    apt-get update -qq </dev/null &&
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
      docker-buildx-plugin docker-compose-plugin </dev/null
}

# Amazon Linux 2023 is none of the releases the repository has, and its own
# Docker is too old for HivePaaS: it takes RHEL 9's, in place of its own.
install_docker_rhel_repo() {
  local repo=https://download.docker.com/linux/rhel/docker-ce.repo
  local erase=()
  dnf install -y -q dnf-plugins-core </dev/null &&
    { dnf config-manager --add-repo "$repo" >/dev/null 2>&1 ||
      dnf config-manager addrepo --overwrite --from-repofile="$repo" >/dev/null; } || return 1
  if [ "$OS_ID" = amzn ]; then
    # dnf's $releasever, in the repository's URLs.
    # shellcheck disable=SC2016
    sed -i 's/\$releasever/9/g' /etc/yum.repos.d/docker-ce.repo || return 1
    erase=(--allowerasing)
  fi
  dnf install -y -q ${erase[@]+"${erase[@]}"} docker-ce docker-ce-cli containerd.io docker-buildx-plugin \
    docker-compose-plugin </dev/null
}

# install_docker: installs Docker, or upgrades it to the latest release, the
# way the distribution takes it; then starts it at boot and now.
# install_running_kernel_modules: where dnf installs, the running kernel's
# kernel-modules-extra, which holds xt_addrtype, the module Docker's iptables
# rules need. Docker's iptables-nft requires the package; without the running
# kernel's, dnf takes the newest kernel's, with that kernel, and Docker does not
# start until a reboot - as on Rocky 10's cloud image. A distribution with no
# such package is left as it is.
install_running_kernel_modules() {
  local release
  release=$(uname -r)
  if rpm -q "kernel-modules-extra-$release" >/dev/null 2>&1; then return 0; fi
  dnf install -y -q "kernel-modules-extra-$release" </dev/null >/dev/null 2>&1 || true
}

install_docker() {
  local method
  method=$(docker_install_method "$OS_ID" "$OS_ID_LIKE") ||
    die "The installer cannot install Docker on $OS_NAME. Install Docker $MIN_DOCKER_VERSION or newer" \
      "(https://docs.docker.com/engine/install/), then run it again."
  info "Installing Docker ($method)..."
  if [ "$PKG_MANAGER" = dnf ]; then install_running_kernel_modules; fi
  case "$method" in
    getdocker)
      curl -fsSL https://get.docker.com -o "$WORK_DIR/get-docker.sh" && sh "$WORK_DIR/get-docker.sh" </dev/null
      ;;
    apt-repo) install_docker_apt_repo ;;
    dnf-rhel) install_docker_rhel_repo ;;
    dnf | zypper) pm_install docker ;;
    pacman) pm_install docker ;;
    apk) apk add --no-cache --upgrade docker </dev/null ;;
  esac || die "Installing Docker failed; see the output above."
  service_start docker || true
  if ! wait_for_docker; then
    if kernel_modules_gone; then
      die "Installing Docker upgraded the kernel, and took the running kernel's modules away: Docker cannot" \
        "start until the server runs the new one. Reboot, then run the installer again."
    fi
    die "Docker is installed but does not answer. Look at 'systemctl status docker', then run the installer again."
  fi
  read_docker_versions
}

# Where kernels keep their modules; the tests point it elsewhere.
MODULES_DIR=/lib/modules

# kernel_modules_gone: the running kernel's modules are not there - an upgrade
# of the kernel removed them, as Arch's does, and Docker cannot load the ones
# it needs until a reboot.
kernel_modules_gone() {
  [ ! -d "$MODULES_DIR/$(uname -r)" ]
}

# docker_runtime INFO: what runs Docker on a Mac, from `docker info`'s
# "OperatingSystem|Name": Docker Desktop, OrbStack or Colima, whose VMs are
# named for them; plain Docker for another.
docker_runtime() {
  case "$1" in
    *"Docker Desktop"*) printf 'Docker Desktop' ;;
    *OrbStack* | *"|orbstack") printf 'OrbStack' ;;
    *"|colima" | *"|colima-"*) printf 'Colima' ;;
    *) printf 'Docker' ;;
  esac
}

# ensure_docker_macos: Docker as the person installed it - Docker Desktop,
# OrbStack or Colima, each with Docker's Linux VM. The installer neither
# installs nor upgrades it, nor turns its settings.
ensure_docker_macos() {
  if ! command -v docker >/dev/null 2>&1; then
    die "Docker is not installed. On macOS, HivePaaS runs in the Linux VM of Docker Desktop, OrbStack or" \
      "Colima: install one and start it, then run the installer again."
  fi
  docker info >/dev/null 2>&1 ||
    die "Docker does not answer. Start Docker Desktop, OrbStack or Colima, then run the installer again."
  DOCKER_RUNTIME=$(docker_runtime "$(docker info --format '{{.OperatingSystem}}|{{.Name}}' 2>/dev/null)")
  read_docker_versions
  docker_new_enough ||
    die "Docker $DOCKER_VERSION (API $DOCKER_API) is older than HivePaaS needs ($MIN_DOCKER_VERSION, API" \
      "$MIN_DOCKER_API). Update $DOCKER_RUNTIME, then run the installer again."
  ok "Docker $DOCKER_VERSION (API $DOCKER_API), in $DOCKER_RUNTIME's VM"
  check_vm_resources
}

# refuse_docker_desktop_wsl: in WSL, a Docker that is Docker Desktop's, shared
# into the distribution, runs in Docker Desktop's VM: the agent, which reads
# the host at /host, would find that VM there, not this distribution and the
# data HivePaaS keeps in it.
refuse_docker_desktop_wsl() {
  [ -n "$WSL" ] || return 0
  case "$(docker info --format '{{.OperatingSystem}}' 2>/dev/null)" in
    *"Docker Desktop"*)
      die "This Docker is Docker Desktop's, shared into WSL; HivePaaS needs Docker Engine in this" \
        "distribution itself. Turn Docker Desktop's WSL integration off for it (Settings > Resources >" \
        "WSL integration), then run the installer again: it installs Docker Engine here."
      ;;
  esac
}

ensure_docker() {
  local latest just_installed=0
  if [ "$HOST_OS" = macos ]; then
    ensure_docker_macos
    return 0
  fi
  if docker_answers; then refuse_docker_desktop_wsl; fi
  if ! command -v docker >/dev/null 2>&1; then
    confirm "Docker is not installed. Install it now?" ||
      die "HivePaaS needs Docker $MIN_DOCKER_VERSION or newer. Install it, then run the installer again."
    install_docker
    just_installed=1
  elif ! docker info >/dev/null 2>&1; then
    service_start docker || true
    wait_for_docker || die "Docker does not answer. Start it ('systemctl start docker'), then run the installer again."
  fi
  read_docker_versions
  if ! docker_new_enough; then
    if [ "$just_installed" = 1 ]; then
      die "$OS_NAME's Docker is $DOCKER_VERSION (API $DOCKER_API); HivePaaS needs $MIN_DOCKER_VERSION" \
        "(API $MIN_DOCKER_API) or newer. Install a newer Docker (https://docs.docker.com/engine/install/)," \
        "then run the installer again."
    fi
    confirm "Docker $DOCKER_VERSION (API $DOCKER_API) is older than HivePaaS needs ($MIN_DOCKER_VERSION, API $MIN_DOCKER_API). Upgrade it now? Its containers restart." ||
      die "HivePaaS needs Docker $MIN_DOCKER_VERSION or newer. Upgrade it, then run the installer again."
    install_docker
    if ! docker_new_enough; then
      die "Docker is still $DOCKER_VERSION after the upgrade: $OS_NAME does not package a newer one." \
        "Install Docker $MIN_DOCKER_VERSION or newer (https://docs.docker.com/engine/install/), then run the installer again."
    fi
  elif [ "$just_installed" = 0 ] && latest=$(latest_docker_version) && ! version_ge "$DOCKER_VERSION" "$latest"; then
    if [ "${HIVEPAAS_UPGRADE_DOCKER:-}" = true ] ||
      offer "Docker $DOCKER_VERSION is installed and $latest is out. Upgrade? Its containers restart."; then
      install_docker
    fi
  fi
  ensure_docker_selinux_off
  ok "Docker $DOCKER_VERSION (API $DOCKER_API)"
}

# Where Docker reads its settings; the tests point it elsewhere.
DOCKER_DAEMON_JSON=/etc/docker/daemon.json

# docker_selinux: Docker labels its containers for SELinux, as openSUSE's does;
# Docker's own packages leave that off.
docker_selinux() {
  docker info --format '{{json .SecurityOptions}}' 2>/dev/null | grep -q 'name=selinux'
}

# daemon_json_without_selinux FILE: FILE's settings, or none, with
# "selinux-enabled": false.
daemon_json_without_selinux() {
  if [ -s "$1" ]; then
    jq '."selinux-enabled" = false' "$1"
  else
    jq -n '{"selinux-enabled": false}'
  fi
}

# ensure_docker_selinux_off: HivePaaS's services cannot run in containers
# Docker labels for SELinux: they read their data on the host and talk to
# Docker's socket, which such a container may not, and a swarm service cannot be
# told otherwise. So Docker stops labelling its containers, as Docker's own
# packages have it; SELinux still guards the rest of the server.
ensure_docker_selinux_off() {
  local tmp="$DOCKER_DAEMON_JSON.hivepaas"
  docker_selinux || return 0
  warn "Docker labels its containers for SELinux here, which HivePaaS's services cannot run in. Turning that"
  info "  off: \"selinux-enabled\": false in $DOCKER_DAEMON_JSON, as Docker's own packages have it. SELinux"
  info "  still guards the rest of the server. Docker restarts, and the containers it runs with it."
  if ! { mkdir -p "${DOCKER_DAEMON_JSON%/*}" &&
    daemon_json_without_selinux "$DOCKER_DAEMON_JSON" >"$tmp" && mv -f "$tmp" "$DOCKER_DAEMON_JSON"; }; then
    rm -f "$tmp"
    die "Could not write $DOCKER_DAEMON_JSON; is it JSON? Set \"selinux-enabled\": false in it, then run the" \
      "installer again."
  fi
  service_restart docker || true
  wait_for_docker || die "Docker does not answer since its SELinux setting changed. Look at 'systemctl status docker'."
  if docker_selinux; then
    die "Docker still labels its containers for SELinux: an option of its own turns it on, such as" \
      "--selinux-enabled in /etc/sysconfig/docker. Remove it, then run the installer again."
  fi
  ok "Docker no longer labels its containers for SELinux."
}

# ---------------------------------------------------------- Swarm and files

SUBNET=10.11.0.0/16
SUBNET_GATEWAY=10.11.0.1
REPO_RAW=https://raw.githubusercontent.com/hivepaas/hivepaas
# The ref the stack files are downloaded from: the release's own tag in an
# installer attached to a release, where the release workflow writes it
# (scripts/release/bake-install-ref.sh), so the stack matches the installer.
# main in the repository's copy.
INSTALL_REF_DEFAULT=main

# install_ref: the ref this run downloads the stack files from.
install_ref() {
  printf '%s' "${HIVEPAAS_INSTALL_REF:-$INSTALL_REF_DEFAULT}"
}

# SWARM_DEFAULT_POOL is where a swarm takes its networks' addresses from when it
# is not told otherwise, a /24 each.
SWARM_DEFAULT_POOL=10.0.0.0/8
POOL_OVERLAPS_DOCS=https://docs.hivepaas.com/docs/troubleshooting/common-issues#a-network-cannot-start-pool-overlaps

# swarm_pools: the ranges this node's swarm takes its networks' addresses from.
swarm_pools() {
  local pools
  pools=$(docker info --format '{{range .Swarm.Cluster.DefaultAddrPool}}{{.}} {{end}}' 2>/dev/null)
  printf '%s' "${pools:-$SWARM_DEFAULT_POOL}"
}

# local_pool_clash POOL...: the first range Docker gives its own local networks -
# a pool of default-address-pools in daemon.json, or a bridge network it already
# made - that overlaps one of the swarm's pools. The two hand out the same
# subnets in the same order, and a swarm network given one that a local network
# holds cannot be created on this node: "invalid pool request: Pool overlaps with
# other one on this address space", the ingress network first.
local_pool_clash() {
  local ranges id cidr pool
  ranges=$(docker info --format '{{range .DefaultAddressPools}}{{.Base}} {{end}}' 2>/dev/null)
  for id in $(docker network ls --filter driver=bridge --format '{{.ID}}' 2>/dev/null); do
    ranges="$ranges $(docker network inspect "$id" --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' 2>/dev/null)"
  done
  for cidr in $ranges; do
    for pool in "$@"; do
      if cidr_overlaps "$pool" "$cidr"; then
        printf '%s' "$cidr"
        return 0
      fi
    done
  done
  return 1
}

# ingress_ready [TRIES]: whether this node has set up the swarm's ingress
# network, which it does within a second or two of joining a swarm, asking once
# a second. It cannot when a local network holds the ingress network's addresses
# (see local_pool_clash): Docker logs "Failed creating ingress network: invalid
# pool request: Pool overlaps with other one on this address space". A swarm
# whose ingress network was removed has nothing to wait for.
ingress_ready() {
  local tries=${1:-20} sandboxes
  while :; do
    sandboxes=$(docker network inspect ingress --format '{{range $k, $v := .Containers}}{{$k}} {{end}}' \
      2>/dev/null) || return 0
    case " $sandboxes " in *" ingress-sbox "*) return 0 ;; esac
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || return 1
    sleep 1
  done
}

# die_pool_clash LOCAL POOLS: stop, saying a local network range overlaps the
# swarm's.
die_pool_clash() {
  die "Docker gives this server's own networks addresses from $1, inside the range its swarm takes its" \
    "networks from ($2): the two would clash, and the swarm's networks fail to start. Give Docker's own" \
    "networks another range ('default-address-pools' in /etc/docker/daemon.json), as $POOL_OVERLAPS_DOCS" \
    "shows, then run the installer again."
}

ensure_swarm() {
  local state node clash pools
  state=$(docker info --format '{{.Swarm.LocalNodeState}}')
  case "$state" in
    active)
      if [ "$(docker info --format '{{.Swarm.ControlAvailable}}')" != true ]; then
        die "This server is a worker in a swarm, and HivePaaS runs on a manager. Run the installer on a manager."
      fi
      pools=$(swarm_pools)
      # shellcheck disable=SC2086 # the pools are one word each
      if clash=$(local_pool_clash $pools); then die_pool_clash "$clash" "$pools"; fi
      ok "This server is a swarm manager."
      ;;
    inactive)
      if clash=$(local_pool_clash "$SWARM_DEFAULT_POOL"); then die_pool_clash "$clash" "$SWARM_DEFAULT_POOL"; fi
      # A host with more than one address has swarm init refuse to guess which
      # to advertise; the default route's is the one other nodes would reach.
      # Not on macOS: the swarm is in Docker's VM, whose address is not the Mac's.
      if [ -n "$HOST_IP" ] && [ "$HOST_OS" != macos ]; then
        docker swarm init --advertise-addr "$HOST_IP" >/dev/null || die "docker swarm init failed; see above."
      else
        docker swarm init >/dev/null || die "docker swarm init failed; see above."
      fi
      ok "Swarm started${HOST_IP:+, advertising $HOST_IP}."
      ;;
    *)
      die "The swarm on this server is '$state'. Bring it back to active ('docker swarm unlock', if it is" \
        "locked), then run the installer again."
      ;;
  esac
  if ! ingress_ready 20; then
    die "Docker could not set up the swarm's network on this server: a network of its own holds the" \
      "addresses ('Pool overlaps with other one on this address space' in 'journalctl -u docker')." \
      "$POOL_OVERLAPS_DOCS shows how to give Docker's own networks another range; then run the" \
      "installer again."
  fi
  node=$(docker info --format '{{.Swarm.NodeID}}')
  docker node update --label-add hivepaas.role=control-plane "$node" >/dev/null
  ok "Node labeled hivepaas.role=control-plane."
}

# ensure_network: the network Traefik finds services on. Its subnet is dev's
# when no route of this host reaches into it; nothing depends on the subnet.
ensure_network() {
  if docker network inspect hivepaas_net >/dev/null 2>&1; then
    ok "Network hivepaas_net is there."
    return 0
  fi
  if ! (command -v ip >/dev/null 2>&1 && ip route show 2>/dev/null | routes_overlap "$SUBNET") &&
    docker network create --driver overlay --attachable --subnet "$SUBNET" --gateway "$SUBNET_GATEWAY" \
      --opt com.docker.network.driver.mtu=1380 hivepaas_net >/dev/null 2>&1; then
    ok "Network hivepaas_net ($SUBNET)."
    return 0
  fi
  docker network create --driver overlay --attachable --opt com.docker.network.driver.mtu=1380 \
    hivepaas_net >/dev/null || die "Could not create the network hivepaas_net; see above."
  ok "Network hivepaas_net, on a subnet Docker picked: $SUBNET is in use on this host."
}

# write_self_signed_cert DIR ROOT APP: the certificate the app would otherwise
# make on its first boot, and adopts when it finds one. Traefik serves it from
# its first second instead of a default of its own.
write_self_signed_cert() {
  local san="DNS:$2,DNS:*.$2"
  if [ "$3" != "$2" ]; then san="$san,DNS:$3"; fi
  openssl req -x509 -days 365 -nodes -sha256 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$1/self-signed.key" -out "$1/self-signed.crt" -subj "/CN=$2" \
    -addext "subjectAltName=$san" >/dev/null 2>&1 && chmod 600 "$1/self-signed.key"
}

# ensure_self_signed_cert DIR ROOT APP: a new self-signed certificate on every
# run. One kept from an earlier run can have expired while HivePaaS was not
# here to renew it, or name a domain this run does not have; making it costs
# nothing, and a running HivePaaS renews its own copy by its own dates.
ensure_self_signed_cert() {
  write_self_signed_cert "$1" "$2" "$3" || die "Could not make the self-signed certificate."
  ok "Self-signed certificate for $2, *.$2 and $3."
}

# fetch_install_file NAME DEST: a file of deployment/release, from the ref the
# installer came from.
fetch_install_file() {
  local tmp="$2.tmp"
  mkdir -p "${2%/*}"
  if [ -n "${HIVEPAAS_INSTALL_FILES_DIR:-}" ]; then
    cp "$HIVEPAAS_INSTALL_FILES_DIR/$1" "$tmp"
  else
    curl -fsSL --retry 3 "$REPO_RAW/$(install_ref)/deployment/release/$1" -o "$tmp"
  fi || {
    rm -f "$tmp"
    die "Could not get $1."
  }
  mv -f "$tmp" "$2"
}

prepare_files() {
  local data="$HIVEPAAS_DATA_DIR" certs="$HIVEPAAS_DATA_DIR/ssl/certs"
  mkdir -p "$certs" "$data/traefik/etc/dynamic" "$data/traefik/var/log" "$HIVEPAAS_PROJECT_DATA_DIR"
  ok "Directories: $data, $HIVEPAAS_PROJECT_DATA_DIR."
  ensure_self_signed_cert "$certs" "$HIVEPAAS_ROOT_DOMAIN" "$HIVEPAAS_APP_DOMAIN"
  # The app keeps its secret here, and rotates it here; a run after the first
  # leaves the file alone.
  if [ -f "$(secret_file)" ]; then
    ok "App secret: kept in $(secret_file)."
  else
    write_secret_file "$(secret_file)" "$HIVEPAAS_APP_SECRET" || die "Could not write $(secret_file)."
    ok "App secret: in $(secret_file)."
  fi
  write_credentials "$(credentials_file)" || die "Could not write $(credentials_file)."
  ok "Passwords and tokens, for you to keep private: $(credentials_file)."
  fetch_install_file hivepaas.yaml "$WORK_DIR/hivepaas.yaml"
  fetch_install_file hivepaas.first-boot.yaml "$WORK_DIR/hivepaas.first-boot.yaml"
  # The app writes Traefik's configuration from here on; a run after the first
  # leaves it alone.
  if [ ! -f "$data/traefik/etc/dynamic/dynamic_conf.yml" ]; then
    fetch_install_file traefik/dynamic_conf.yml "$data/traefik/etc/dynamic/dynamic_conf.yml"
  fi
}

# ------------------------------------------------------------------- Deploy

STACK=hivepaas
REDEPLOY=0
INSTALL_STATE=''
HP_DB_VOLUME='' HP_DB_MAJOR=''
UPDATE_ARGS=()
HIVEPAAS_IP_RULE=''

fetch_release() {
  local url="${HIVEPAAS_RELEASE_URL:-$REPO_RAW/${HIVEPAAS_RELEASE_BRANCH:-release}/release.signed.json}" status=0
  curl -fsSL --retry 3 "$url" -o "$WORK_DIR/release.signed.json" 2>/dev/null ||
    die "Could not read the release info from $url. HIVEPAAS_RELEASE_BRANCH names the branch it is read from."
  verify_release "$WORK_DIR/release.signed.json" >"$WORK_DIR/release.json" || status=$?
  case "$status" in
    0) ;;
    2) die "The release info from $url does not match its checksum; nothing is installed from it." ;;
    3) die "The release info from $url is not signed by HivePaaS's release keys ($VERIFY_KEYS); nothing is installed from it." ;;
    4) die "Could not run the release verifier $VERIFY_IMAGE; nothing is installed without it." ;;
    *) die "$url is not release info." ;;
  esac
  RELEASE_FILE=$WORK_DIR/release.json
  if [ -z "$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" appImage)" ]; then
    die "The release info has no '$HIVEPAAS_CHANNEL' channel. It has: $(release_channels "$RELEASE_FILE")."
  fi
}

gather_addresses() {
  HOST_IP=$(host_ip) || HOST_IP=
  PUBLIC_IP=$(public_ip) || PUBLIC_IP=
  HIVEPAAS_IP_RULE=$(ip_host_rule "$PUBLIC_IP" "$HOST_IP")
}

service_exists() {
  docker service inspect "${STACK}_$1" >/dev/null 2>&1
}

# service_update SERVICE ARGS...: docker service update ARGS on SERVICE, tried
# again while swarm answers "update out of sequence": right after a deploy it
# updates the services it just created - their virtual IPs - between the CLI's
# reading a service and its update. Another error is shown, and fails.
service_update() {
  local svc=$1 err tries=0
  shift
  while ! err=$(docker service update "$@" "$svc" 2>&1 >/dev/null); do
    tries=$((tries + 1))
    case "$err" in
      *"update out of sequence"*)
        if [ "$tries" -lt "${HIVEPAAS_UPDATE_TRIES:-10}" ]; then
          sleep 1
          continue
        fi
        ;;
    esac
    printf '%s\n' "$err" >&2
    return 1
  done
}

# db_volumes: the volumes a HivePaaS database is on - hivepaas_db, and the
# hivepaas_db_<major> a Postgres major upgrade moves it to.
db_volumes() {
  docker volume ls -q 2>/dev/null | grep -E "^${STACK}_db(_[0-9]+)?\$" || true
}

db_volume_exists() {
  [ -n "$(db_volumes)" ]
}

# DB_CHECK_SCRIPT: run as postgres in a throwaway container of the database's
# image, on its volume: start it on loopback with a password check there, try
# the password, stop it. Exit 0: it opens the database; 3: Postgres would not
# start on the volume; anything else: it does not.
# shellcheck disable=SC2016 # expanded in the container
DB_CHECK_SCRIPT='
printf "host all all 127.0.0.1/32 scram-sha-256\n" >/tmp/hba.conf &&
  pg_ctl -D "$PGDATA" -o "-c listen_addresses=127.0.0.1 -c hba_file=/tmp/hba.conf" -w -t 60 start >/dev/null 2>&1 ||
  exit 3
PGPASSWORD=$HP_DB_PASSWORD psql -h 127.0.0.1 -U hivepaas -d hivepaas -tAc "select 1" >/dev/null 2>&1
status=$?
pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null 2>&1
exit $status'

# wait_volume_free VOLUME: until no container uses the volume. Right after
# `docker stack rm`, swarm is still stopping and removing the old tasks: a
# second Postgres on the same data, or a volume still in use, would follow.
wait_volume_free() {
  local start=$SECONDS
  while [ -n "$(docker ps -aq --filter "volume=$1" 2>/dev/null)" ]; do
    if [ $((SECONDS - start)) -ge 120 ]; then
      die "The volume $1 is still in use: 'docker ps -a --filter volume=$1' says by what. Stop that," \
        "then run the installer again."
    fi
    sleep 2
  done
}

# check_kept_db: the password opens the kept database, tried before anything
# changes, in a throwaway Postgres with no network. It fails, and the install
# stops: a run again can keep it with the right password, or reset it.
check_kept_db() {
  local status=0
  resolve_images
  wait_volume_free "${HP_DB_VOLUME:-${STACK}_db}"
  HP_DB_PASSWORD=$HIVEPAAS_DB_PASSWORD docker run --rm --network none --user postgres -e HP_DB_PASSWORD \
    -e PGDATA="/var/lib/postgresql/$HP_DB_MAJOR/docker" -v "${HP_DB_VOLUME:-${STACK}_db}:/var/lib/postgresql" \
    --entrypoint sh "$HIVEPAAS_IMAGE_DB" -c "$DB_CHECK_SCRIPT" >/dev/null 2>&1 || status=$?
  case "$status" in
    0) ok "The database's password opens it: it is kept." ;;
    3)
      die "Postgres $HP_DB_MAJOR ($HIVEPAAS_IMAGE_DB) would not start on the volume" \
        "${HP_DB_VOLUME:-${STACK}_db}. Run the installer again and reset the database."
      ;;
    *)
      die "The password does not open the database. Run the installer again with its password in" \
        "HIVEPAAS_DB_PASSWORD, or reset the database."
      ;;
  esac
}

# reset_db: the earlier database deleted - every volume it was on, and the
# record of the one a major upgrade moved it to.
reset_db() {
  local volume
  for volume in $(db_volumes); do
    wait_volume_free "$volume"
    docker volume rm "$volume" >/dev/null || die "Could not delete the volume $volume; see above."
    ok "Deleted the database volume $volume."
  done
  rm -f "$HIVEPAAS_DATA_DIR/system/update/db-volume.env"
}

# service_env SERVICE: the service's environment, one VAR=VALUE a line; empty
# when there is no such service.
service_env() {
  docker service inspect "${STACK}_$1" \
    --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}' 2>/dev/null || true
}

# detect_install_state: fresh, unfinished (deployed, the admin's password not
# yet removed) or installed. It stops where a run could only guess: HivePaaS
# running without the file its secret is in, or a database volume left
# without the services that held its password.
detect_install_state() {
  if service_exists app; then
    if [ "$INSTALLED" = 1 ]; then INSTALL_STATE=installed; else INSTALL_STATE=unfinished; fi
    if [ ! -f "$(secret_file)" ]; then
      die "HivePaaS runs here, but $(secret_file) is not there, and the secret in it is the only key to" \
        "the encrypted data. Put your copy of the file back, then run the installer again."
    fi
  else
    INSTALL_STATE=fresh
    if db_volume_exists; then
      choose_existing_db
      # A kept database has its admin.
      if [ "$EXISTING_DB" = keep ]; then INSTALLED=1; fi
    fi
  fi
}

# port_taken PORT: something on this host takes connections on PORT.
port_taken() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

# check_ports: Traefik publishes 80 and 443 on the host, and a task that cannot
# bind them never starts. Another web server there would leave a first install
# waiting for a dashboard that cannot come, so it stops before anything else.
check_ports() {
  local port taken=''
  for port in 80 443; do
    if port_taken "$port"; then taken="$taken $port"; fi
  done
  if [ -n "$taken" ]; then
    die "Port(s)$taken on this server are taken already - by a web server? HivePaaS's Traefik needs" \
      "ports 80 and 443. Stop what holds them, then run the installer again."
  fi
}

running_image() {
  docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "${STACK}_$1" 2>/dev/null
}

# image_for SERVICE RELEASE_IMAGE: a running service keeps its image. Images
# are the updater's to move, with whatever a move needs, which a deploy does
# not do.
image_for() {
  local image
  image=$(running_image "$1") || image=
  printf '%s' "${image:-$2}"
}

take_db_volume() {
  case "$1" in
    HP_DB_VOLUME) if [[ $2 =~ ^[A-Za-z0-9_.-]+$ ]]; then HP_DB_VOLUME=$2; fi ;;
    HP_DB_MAJOR) if [[ $2 =~ ^[0-9]+$ ]]; then HP_DB_MAJOR=$2; fi ;;
  esac
}

resolve_images() {
  local app agent db_env="$HIVEPAAS_DATA_DIR/system/update/db-volume.env"
  HP_DB_VOLUME='' HP_DB_MAJOR=
  app=$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" appImage)
  agent=${HIVEPAAS_AGENT_IMAGE:-$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" agentImage)}
  if [ -z "$agent" ]; then
    agent=$(derive_agent_image "$app") ||
      die "Cannot tell the agent image of $app; set HIVEPAAS_AGENT_IMAGE."
  fi
  HIVEPAAS_IMAGE_APP=$(image_for app "$app")
  HIVEPAAS_IMAGE_WORKER=$(image_for worker "$app")
  HIVEPAAS_IMAGE_UPDATER=$(image_for updater "$app")
  HIVEPAAS_IMAGE_AGENT=$(image_for agent "$agent")
  HIVEPAAS_IMAGE_DB=$(image_for db "$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" dbImage)")
  HIVEPAAS_IMAGE_REDIS=$(image_for redis "$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" redisImage)")
  HIVEPAAS_IMAGE_TRAEFIK=$(image_for traefik "$(release_field "$RELEASE_FILE" "$HIVEPAAS_CHANNEL" traefikImage)")
  # A Postgres major upgrade moves the database to a volume of its own, and
  # the updater records where. Deploying without it would put the database
  # back as it was before the upgrade.
  if [ -f "$db_env" ]; then read_kv_file "$db_env" take_db_volume; fi
  if [ -z "$HP_DB_MAJOR" ]; then
    HP_DB_MAJOR=$(pg_major_of_image "$HIVEPAAS_IMAGE_DB") ||
      die "Cannot tell the Postgres major version of $HIVEPAAS_IMAGE_DB."
  fi
}

# ------------------------------------------------------------------- macOS
#
# On a Mac the stack runs in Docker's Linux VM. Docker gives the VM the Mac's
# directories - a bind of /Users/me/.hivepaas works as written - but the agent,
# which reads the VM's / at /host, can find a directory there as a symbolic
# link: Docker Desktop's /Users leads to /host_mnt/Users. Followed inside the
# agent's container, where /host_mnt does not exist, it leads nowhere, and
# every file the agent reads or writes in a data directory - an upload, a
# backup - is "not found". The agent is given the directory where the link
# leads, as deployment/local/hivepaas.darwin.yaml does for development.

# top_dirs DIR...: the first directory of each path, once each: /Users for
# /Users/me/.hivepaas.
top_dirs() {
  local dir top seen=' '
  for dir in "$@"; do
    top=${dir#/}
    top=/${top%%/*}
    case "$seen" in *" $top "*) continue ;; esac
    seen="$seen$top "
    printf '%s\n' "$top"
  done
}

# VM_LINKS_SCRIPT: run in a throwaway container with the VM's / at /host, for
# each directory it is given: "DIR TARGET" where the VM has DIR as a symbolic
# link to the absolute TARGET.
# shellcheck disable=SC2016 # expanded in the container
VM_LINKS_SCRIPT='for dir in "$@"; do
  target=$(readlink "/host$dir") || continue
  case "$target" in /*) printf "%s %s\n" "$dir" "$target" ;; esac
done'

# macos_overlay LINKS: the stack file that gives the agent each link's target,
# from "DIR TARGET" lines; nothing when there are none.
macos_overlay() {
  local dir target binds=''
  while read -r dir target; do
    if [ -n "$dir" ] && [ -n "$target" ]; then binds="$binds      - $dir:$target"$'\n'; fi
  done <<<"$1"
  if [ -z "$binds" ]; then return 0; fi
  printf '# Written by install.sh on macOS: the agent is given the directories that\n'
  printf "# Docker's VM has as symbolic links, where they lead. install.sh says why.\n"
  printf 'services:\n  agent:\n    volumes:\n%s' "$binds"
}

# write_macos_overlay FILE: macos_overlay for the data directories, into FILE,
# once Docker's VM is found to see them; fails when there is nothing to write.
# Both are read in throwaway containers of the agent's image, with no network.
write_macos_overlay() {
  local links overlay
  if [ ! -f "$1" ]; then
    docker run --rm --network none -v "$HIVEPAAS_DATA_DIR:/hp/data:ro" \
      -v "$HIVEPAAS_PROJECT_DATA_DIR:/hp/projects:ro" --entrypoint sh "$HIVEPAAS_IMAGE_AGENT" \
      -c 'test -f /hp/data/hivepaas.toml && test -d /hp/projects' >/dev/null 2>&1 ||
      die "Docker's VM does not see $HIVEPAAS_DATA_DIR or $HIVEPAAS_PROJECT_DATA_DIR: $DOCKER_RUNTIME gives" \
        "it only some of the Mac's directories. Give it these (Docker Desktop: Settings > Resources > File" \
        "sharing; Colima: mounts in its colima.yaml), or install inside your home directory; then run the" \
        "installer again."
    # shellcheck disable=SC2046 # one word a directory: valid_data_dir has no spaces
    links=$(docker run --rm --network none -v /:/host:ro --entrypoint sh "$HIVEPAAS_IMAGE_AGENT" \
      -c "$VM_LINKS_SCRIPT" sh $(top_dirs "$HIVEPAAS_DATA_DIR" "$HIVEPAAS_PROJECT_DATA_DIR") 2>/dev/null) ||
      die "Could not read Docker's VM with $HIVEPAAS_IMAGE_AGENT; see 'docker run $HIVEPAAS_IMAGE_AGENT'."
    overlay=$(macos_overlay "$links")
    if [ -z "$overlay" ]; then
      : >"$1"
    else
      printf '%s\n' "$overlay" >"$1"
    fi
  fi
  [ -s "$1" ]
}

# deploy_stack HOLD_APP: docker stack deploy with the settings in the
# environment it interpolates. HOLD_APP=1 deploys the app with no replicas, for
# start_app to start once the database is migrated and every service tuned: a
# first boot that nothing restarts.
deploy_stack() {
  local -a files=(-c "$WORK_DIR/hivepaas.yaml")
  if [ "$1" = 1 ]; then files+=(-c "$WORK_DIR/hivepaas.first-boot.yaml"); fi
  if [ "$HOST_OS" = macos ] && write_macos_overlay "$WORK_DIR/hivepaas.macos.yaml"; then
    files+=(-c "$WORK_DIR/hivepaas.macos.yaml")
  fi
  (
    HIVEPAAS_APP_ENV=$(app_env_of_channel "$HIVEPAAS_CHANNEL")
    export HIVEPAAS_APP_ENV HIVEPAAS_APP_DOMAIN HIVEPAAS_ROOT_DOMAIN HIVEPAAS_TIMEZONE \
      HIVEPAAS_JWT_SECRET HIVEPAAS_DATA_DIR HIVEPAAS_PROJECT_DATA_DIR HIVEPAAS_DB_PASSWORD \
      HIVEPAAS_REDIS_PASSWORD HIVEPAAS_AGENT_TOKEN HIVEPAAS_IP_RULE HP_DB_MAJOR HIVEPAAS_IMAGE_APP \
      HIVEPAAS_IMAGE_WORKER HIVEPAAS_IMAGE_UPDATER HIVEPAAS_IMAGE_AGENT HIVEPAAS_IMAGE_DB HIVEPAAS_IMAGE_REDIS \
      HIVEPAAS_IMAGE_TRAEFIK
    if [ -n "$HP_DB_VOLUME" ]; then export HP_DB_VOLUME; fi
    docker stack deploy --with-registry-auth --detach=true "${files[@]}" "$STACK"
  ) || die "docker stack deploy failed; see the output above."
}

# run_migrations IMAGE: the app does not migrate its database on boot; the
# updater does, on an update. The first time is here: retried until the
# database takes connections. The app is held back meanwhile (deploy_stack).
run_migrations() {
  local log="$WORK_DIR/migrate.log" start=$SECONDS limit="${HIVEPAAS_WAIT_SECONDS:-300}"
  info "Migrating the database, once it is up..."
  until HP_DB_PASSWORD=$HIVEPAAS_DB_PASSWORD docker run --rm --network "${STACK}_local_net" \
    -e HP_DB_HOST=db -e HP_DB_PORT=5432 -e HP_DB_USER=hivepaas -e HP_DB_PASSWORD -e HP_DB_DB_NAME=hivepaas \
    "$1" sql-migrate up -config=hivepaas_app/db/dbconfig.yml -env=main >"$log" 2>&1; do
    if [ $((SECONDS - start)) -ge "$limit" ]; then
      tail -n 20 "$log" >&2
      die "The database migrations did not run within $limit seconds. See 'docker service ps ${STACK}_db'" \
        "and 'docker service logs ${STACK}_db', then run the installer again."
    fi
    sleep 5
  done
  ok "Database migrated: $(tail -n 1 "$log")"
}

# start_app: the app, held back by deploy_stack, started once: its first boot
# runs on a migrated database with every service already tuned, so nothing
# restarts it while it asks for the dashboard's certificate.
start_app() {
  local replicas
  replicas=$(docker service inspect "${STACK}_app" --format '{{.Spec.Mode.Replicated.Replicas}}' 2>/dev/null) ||
    replicas=''
  if [ "$replicas" != 0 ]; then return 0; fi
  service_update "${STACK}_app" --detach --quiet --replicas 1 || die "Could not start ${STACK}_app."
  info "Starting HivePaaS..."
}

update_state() {
  docker service inspect "${STACK}_$1" --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' 2>/dev/null
}

# wait_for_update SERVICE: until swarm is done updating the service, or has
# given up on the update.
wait_for_update() {
  local start=$SECONDS limit="${HIVEPAAS_WAIT_SECONDS:-300}"
  while [ $((SECONDS - start)) -lt "$limit" ]; do
    case "$(update_state "$1")" in
      updating | rollback_started) sleep 3 ;;
      *) return 0 ;;
    esac
  done
  return 1
}

task_template() {
  docker service inspect "${STACK}_$1" --format '{{json .Spec.TaskTemplate}}' 2>/dev/null
}

# redeploy_stack: docker stack deploy over a running installation. The deploy
# resets the OOM priority tune_services gives every service, so the database
# restarts along with the app; an app started while the database is down
# cannot connect, exits, and has swarm roll its update back. The stack is then
# deployed once more, with the database back.
redeploy_stack() {
  local old_task before after attempt
  for attempt in 1 2; do
    old_task=$(running_task app) || old_task=''
    before=$(task_template app) || before=''
    deploy_stack 0
    # Read at once: a rollback would put the old template back.
    after=$(task_template app) || after=''
    if ! { wait_for_update db && wait_for_update redis; }; then
      die "The database did not come back within ${HIVEPAAS_WAIT_SECONDS:-300} seconds. See" \
        "'docker service ps ${STACK}_db --no-trunc', then run the installer again."
    fi
    # A deploy that left the app's tasks as they were has nothing to wait for.
    if [ "$after" = "$before" ]; then return 0; fi
    wait_for_new_task app "$old_task" || die_waiting
    case "$(update_state app)" in
      rollback_*) ;;
      *) return 0 ;;
    esac
    if [ "$attempt" = 2 ]; then
      local failed words=''
      failed=$(failed_app_tasks | head -n 1)
      if [ -n "$failed" ]; then words=$(app_last_words "$failed"); fi
      die "Swarm rolled back the app's update twice.${words:+ The app said: $words.} See" \
        "'docker service ps ${STACK}_app --no-trunc' and 'docker service logs ${STACK}_app', then run the" \
        "installer again."
    fi
    info "The app's update was rolled back while the database restarted; deploying again..."
  done
}

deploy() {
  case "$INSTALL_STATE" in
    fresh)
      if [ "$EXISTING_DB" = reset ]; then reset_db; fi
      resolve_images
      # Over a database already here, the admin exists: no first boot.
      if [ "$INSTALLED" != 1 ]; then
        write_first_boot_env || die "Could not write $(first_boot_env_file)."
      fi
      deploy_stack 1
      tune_services
      run_migrations "$HIVEPAAS_IMAGE_APP"
      start_app
      ;;
    unfinished)
      if [ "$REDEPLOY" = 1 ]; then
        resolve_images
        deploy_stack 1
      else
        info "Deployed by an earlier run; finishing what it started."
      fi
      tune_services
      run_migrations "$(running_image app)"
      start_app
      ;;
    installed)
      if [ "$REDEPLOY" = 1 ]; then
        resolve_images
        redeploy_stack
      else
        ok "Deployed already, and left as it is (--redeploy deploys it again)."
        update_ip_routes
      fi
      ;;
  esac
}

# update_ip_routes: the routers by address follow an address that changed.
# They are service labels, so changing them restarts nothing. Without the
# public address this run, they are left alone rather than lose it.
update_ip_routes() {
  local current
  if [ -z "$PUBLIC_IP" ]; then
    warn "Could not look up this server's public address; the routes by address are left as they are."
    return 0
  fi
  current=$(docker service inspect "${STACK}_app" \
    --format '{{index .Spec.Labels "traefik.http.routers.x-custom-router-ip.rule"}}' 2>/dev/null) || return 0
  if [ "$current" = "$HIVEPAAS_IP_RULE" ]; then return 0; fi
  service_update "${STACK}_app" --detach --quiet \
    --label-add "traefik.http.routers.x-custom-router-ip.rule=$HIVEPAAS_IP_RULE" \
    --label-add "traefik.http.routers.x-custom-router-ip-http.rule=$HIVEPAAS_IP_RULE" ||
    die "Could not update the routes by address."
  ok "Routes by address now: $HIVEPAAS_IP_RULE"
}

# -------------------------------------------------------------------- Waits

dashboard_answers() {
  curl -fsSk --max-time 5 --resolve "$HIVEPAAS_APP_DOMAIN:443:127.0.0.1" \
    "https://$HIVEPAAS_APP_DOMAIN/api/ping" >/dev/null 2>&1
}

# APP_START_FAILURES: how often the app may stop as it starts, once the
# database runs, before the wait gives up on it. Once may be the database just
# come up; three times is a setting it refuses, which waiting will not mend.
APP_START_FAILURES=3

# failed_app_tasks: the app's tasks swarm keeps as failed - stopped with an
# error, or refused by every node - the newest first.
failed_app_tasks() {
  docker service ps "${STACK}_app" --no-trunc --format '{{.ID}} {{.CurrentState}}' 2>/dev/null |
    awk '$2 == "Failed" || $2 == "Rejected" {print $1}'
}

# app_last_words TASK: what the app said last before the task stopped: its
# panic, for one that panicked, or else its log's last line - for a start that
# failed, the cause.
app_last_words() {
  local log
  log=$(docker service logs --raw --tail 40 "$1" 2>/dev/null) || log=''
  printf '%s\n' "$log" | grep -m 1 '^panic: ' ||
    printf '%s\n' "$log" | awk 'NF {last = $0} END {print last}'
}

# die_app_failing COUNT TASK: the app stops as it starts, and says why - such
# as a timezone that is no zone.
die_app_failing() {
  local words
  words=$(app_last_words "$2")
  die "HivePaaS stopped as it started, $1 times: ${words:-its log says nothing}." \
    "Put right what that names, then run the installer again with --redeploy." \
    "'docker service logs ${STACK}_app' has its whole log."
}

# wait_for_dashboard: until the dashboard answers - or the wait's time runs
# out, or the app has stopped as it started APP_START_FAILURES times since the
# database runs. Before that - on a first install, its image pulling and its
# files being made - the app stops for want of it, as often as it takes; the
# database's task runs only once its healthcheck passes.
wait_for_dashboard() {
  local start=$SECONDS limit="${HIVEPAAS_WAIT_SECONDS:-300}" said=0 known id failed newest
  known=" $(failed_app_tasks | tr '\n' ' ') "
  until dashboard_answers; do
    if [ $((SECONDS - start)) -ge "$limit" ]; then return 1; fi
    if [ -z "$(running_task db)" ]; then
      known=" $(failed_app_tasks | tr '\n' ' ') "
    else
      failed=0 newest=''
      for id in $(failed_app_tasks); do
        case "$known" in *" $id "*) continue ;; esac
        failed=$((failed + 1))
        newest=${newest:-$id}
      done
      if [ "$failed" -ge "$APP_START_FAILURES" ]; then die_app_failing "$failed" "$newest"; fi
    fi
    if [ $((SECONDS - start)) -ge $((said + 30)) ]; then
      said=$((SECONDS - start))
      info "Still waiting (${said}s)..."
    fi
    sleep 5
  done
}

# cert_wait_seconds: how long to wait for the dashboard's certificate from
# Let's Encrypt before saying done anyway (HIVEPAAS_CERT_WAIT_SECONDS).
cert_wait_seconds() {
  local value="${HIVEPAAS_CERT_WAIT_SECONDS:-20}"
  if [[ ! $value =~ ^[0-9]+$ ]]; then
    warn "HIVEPAAS_CERT_WAIT_SECONDS: '$value' is not a number of seconds; waiting 20."
    value=20
  fi
  printf '%s' "$value"
}

# dashboard_trusted: the dashboard answers with a certificate this host trusts
# - the one HivePaaS asks Let's Encrypt for on its first boot.
dashboard_trusted() {
  curl -fsS --max-time 5 --resolve "$HIVEPAAS_APP_DOMAIN:443:127.0.0.1" \
    "https://$HIVEPAAS_APP_DOMAIN/api/ping" >/dev/null 2>&1
}

# wait_for_trusted_cert LIMIT: CERT_TRUSTED=1 once the dashboard has its
# certificate, asked at least once and then for up to LIMIT seconds. A browser
# that opens the dashboard before it arrives keeps its warning until it is
# restarted, so this is worth a short wait; not a long one, since it cannot
# arrive while the domain points elsewhere.
wait_for_trusted_cert() {
  local start=$SECONDS
  CERT_TRUSTED=0
  until dashboard_trusted; do
    if [ $((SECONDS - start)) -ge "$1" ]; then return 0; fi
    sleep 2
  done
  CERT_TRUSTED=1
}

die_waiting() {
  die "HivePaaS did not answer within ${HIVEPAAS_WAIT_SECONDS:-300} seconds. See what it is doing with" \
    "'docker service ps ${STACK}_app --no-trunc' and 'docker service logs ${STACK}_app', then run the" \
    "installer again."
}

# running_task SERVICE: the ID of the service's task that is running, if any.
running_task() {
  docker service ps "${STACK}_$1" --filter desired-state=running --format '{{.ID}} {{.CurrentState}}' \
    2>/dev/null | awk '$2 == "Running" {print $1; exit}'
}

# wait_for_new_task SERVICE OLD_TASK: until a task other than OLD_TASK runs.
# A task with a healthcheck only counts as running once it is healthy.
wait_for_new_task() {
  local start=$SECONDS limit="${HIVEPAAS_WAIT_SECONDS:-300}" task
  while [ $((SECONDS - start)) -lt "$limit" ]; do
    task=$(running_task "$1") || task=
    if [ -n "$task" ] && [ "$task" != "$2" ]; then return 0; fi
    sleep 3
  done
  return 1
}

# service_update_args SERVICE: what the service still needs, into UPDATE_ARGS:
# the OOM priority of a system service.
service_update_args() {
  local svc="${STACK}_$1" oom
  UPDATE_ARGS=()
  oom=$(docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.OomScoreAdj}}' "$svc" 2>/dev/null) ||
    return 1
  if [ "$oom" != -500 ]; then UPDATE_ARGS+=(--oom-score-adj -500); fi
}

# tune_services: the system services get the kernel's OOM priority -500, so
# that a user app is what the kernel kills when memory runs out - `docker stack
# deploy` drops oom_score_adj. Each update restarts the service, which is why a
# first deploy does this while the app is still held back (deploy_stack), and
# not after its first boot.
#
# Only what differs is changed, one service at a time, each waited for: an app
# restarted while the database restarts cannot connect, exits, and has swarm
# roll its update back. The database goes first and the app last. An update
# swarm rolled back anyway stops the install rather than pass for done.
tune_services() {
  local svc old_task
  for svc in db redis traefik agent worker updater app; do
    service_update_args "$svc" || continue
    if [ "${#UPDATE_ARGS[@]}" -eq 0 ]; then continue; fi
    old_task=$(running_task "$svc") || old_task=''
    info "Updating ${STACK}_$svc..."
    service_update "${STACK}_$svc" --detach --quiet "${UPDATE_ARGS[@]}" ||
      die "Could not update ${STACK}_$svc."
    if [ -n "$old_task" ]; then
      wait_for_new_task "$svc" "$old_task" ||
        die "${STACK}_$svc did not come back within ${HIVEPAAS_WAIT_SECONDS:-300} seconds. See" \
          "'docker service ps ${STACK}_$svc --no-trunc', then run the installer again."
    fi
    service_update_args "$svc" || true
    if [ "${#UPDATE_ARGS[@]}" -gt 0 ]; then
      die "Swarm rolled back the update of ${STACK}_$svc: its new task did not stay up. See" \
        "'docker service ps ${STACK}_$svc --no-trunc', then run the installer again."
    fi
  done
}

# ------------------------------------------------------------------- Finish

# finish_install: the app deletes the first-boot settings once its admin
# exists, which it has once it answers; one it could not delete goes here.
finish_install() {
  rm -f "$(first_boot_env_file)"
  HIVEPAAS_ADMIN_PASSWORD=''
  INSTALLED=1
  ok "The admin's password is gone from $(first_boot_env_file)."
}

# silent_hint: how to install without being asked, for the next server.
silent_hint() {
  info "To install without questions, fill in the settings file and pass it:"
  info "  curl -fsSLO $REPO_RAW/$(install_ref)/deployment/release/install.env"
  info "  $(install_command) --config install.env --yes"
}

print_done() {
  local ips=''
  print_logo
  printf '\n  %s%sHivePaaS is running.%s\n\n' "$C_BOLD" "$C_GREEN" "$C_RESET"
  info "Dashboard   https://$HIVEPAAS_APP_DOMAIN"
  if local_domain "$HIVEPAAS_APP_DOMAIN"; then
    info "            on this machine: a browser sends a name under localhost here, with no DNS."
  else
    info "            once DNS points $HIVEPAAS_APP_DOMAIN at this server; point *.$HIVEPAAS_ROOT_DOMAIN"
    info "            at it too, for your apps."
    if [ -n "$PUBLIC_IP" ]; then ips=" https://$PUBLIC_IP"; fi
    if [ -n "$HOST_IP" ] && [ "$HOST_IP" != "$PUBLIC_IP" ]; then ips="$ips https://$HOST_IP"; fi
    if [ -n "$ips" ]; then info "            Until then:$ips"; fi
  fi
  if [ "$1" = 1 ]; then
    info "Sign in     as $ADMIN_USERNAME ($HIVEPAAS_ADMIN_EMAIL), with the password you chose."
  fi
  printf '\n'
  if [ "$CERT_TRUSTED" = 1 ]; then
    ok "The dashboard has its certificate from Let's Encrypt."
  elif local_domain "$HIVEPAAS_APP_DOMAIN"; then
    warn "The dashboard's certificate is self-signed: no certificate authority issues one for a name"
    info "  under localhost, so the browser warns about it."
  else
    warn "The dashboard's certificate is self-signed until Let's Encrypt issues one, so the browser"
    info "  warns about it. HivePaaS asks for it once $HIVEPAAS_APP_DOMAIN points at this server and"
    info "  port 80 is open; the Get started card on the home page follows it. Once it arrives, quit"
    info "  and reopen the browser: an open browser keeps the certificate it was first shown."
  fi
  warn "After a restart, HivePaaS can take 30 to 60 seconds to answer."
  if [ "$HOST_OS" = macos ]; then
    warn "HivePaaS runs while $DOCKER_RUNTIME does: it stops when Docker quits or the Mac sleeps."
  elif [ -n "$WSL" ]; then
    warn "HivePaaS runs while WSL does: Windows stops it a little after its last terminal closes."
  fi
  warn "$(secret_file) holds the app secret, the only key to your encrypted data."
  info "  Keep a copy of it somewhere other than this server."
  info "The other settings are the environment of the services: docker service inspect hivepaas_app"
  printf '\n'
  silent_hint
  printf '\n'
}

# -------------------------------------------------------------------- Reset

# A reset deletes the HivePaaS on this server and everything it ran, then
# installs from scratch. It is offered after any error, at a terminal, when
# something of an earlier HivePaaS is here; --reset asks for it up front.
# Docker, the swarm, the swap file, earlyoom and the images stay.

# RESET=1: --reset. RESET_OFFERED=1 once a reset was offered or has run: an
# error after that is not offered another. RESET_SUBSHELL: the subshell level
# the installer runs at; an error in a subshell deeper than it is reported by
# its caller, which offers the reset.
RESET=0
RESET_OFFERED=0
RESET_SUBSHELL=0
# INSTALLER_PATH: this script, run again after a reset; empty when it came
# through a pipe. INSTALLER_ARGS: the arguments it ran with.
INSTALLER_PATH=''
if [ -f "${BASH_SOURCE[0]:-}" ]; then
  INSTALLER_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
fi
INSTALLER_ARGS=()

docker_answers() {
  command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1
}

# reset_objects: what of HivePaaS's Docker on this node holds, one
# "KIND ID NAME" a line, in the order a reset deletes them: the services of
# HivePaaS and of its apps, its helper containers, the configs and secrets of
# apps' setting mounts, its networks, and its volumes and its apps'. An app
# volume whose mount had labels of its own carries none of HivePaaS's and is
# not found, nor is what other nodes hold.
reset_objects() {
  local filter
  for filter in label=hivepaas.app.info label=hivepaas.system.temp; do
    docker service ls --filter "$filter" --format 'service {{.ID}} {{.Name}}' 2>/dev/null || true
  done | LC_ALL=C sort -u
  for filter in label=hivepaas.system.temp label=hivepaas.dockerApi.app label=hivepaas.component \
    name=^buildx_buildkit_hivepaas_builder; do
    docker ps -a --filter "$filter" --format 'container {{.ID}} {{.Names}}' 2>/dev/null || true
  done | LC_ALL=C sort -u
  docker config ls --filter label=hivepaas.settingMount.entry --format 'config {{.ID}} {{.Name}}' \
    2>/dev/null || true
  docker secret ls --filter label=hivepaas.settingMount.entry --format 'secret {{.ID}} {{.Name}}' \
    2>/dev/null || true
  {
    for filter in label=hivepaas.project.id label=hivepaas.dockerApi.network; do
      docker network ls --filter "$filter" --format 'network {{.ID}} {{.Name}}' 2>/dev/null || true
    done
    docker network ls --format 'network {{.ID}} {{.Name}}' 2>/dev/null |
      awk '$3 == "hivepaas_net" || $3 == "hivepaas_local_net" || $3 == "hivepaas_docker_proxy_net"' || true
  } | LC_ALL=C sort -u
  {
    for filter in label=hivepaas.volume.name label=hivepaas.dockerApi.socket; do
      docker volume ls --filter "$filter" --format 'volume {{.Name}} {{.Name}}' 2>/dev/null || true
    done
    docker volume ls --format 'volume {{.Name}} {{.Name}}' 2>/dev/null |
      awk '$3 ~ /^hivepaas_db(_[0-9]+)?$/ || $3 ~ /^buildx_buildkit_hivepaas_builder[0-9]*_state$/' || true
  } | LC_ALL=C sort -u
}

# env_value KEY ENV: KEY's value in ENV, one VAR=VALUE a line.
env_value() {
  printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1
}

# hivepaas_data_dir DIR: DIR holds what HivePaaS keeps in its app data directory.
hivepaas_data_dir() {
  local name
  for name in hivepaas.toml credentials.txt config.toml first-boot.env traefik ssl system; do
    if [ -e "$1/$name" ]; then return 0; fi
  done
  return 1
}

# reset_dirs: the data directories of the HivePaaS here, one a line - the app
# data directory, as the settings, the app's service or the default say, when
# it holds what HivePaaS keeps there, and the projects' data directory when it
# is not inside it. Never one valid_data_dir refuses: the root, or one of the
# system's.
reset_dirs() {
  local env data project
  env=$(service_env app)
  data=${HIVEPAAS_DATA_DIR:-$(env_value HP_STORAGE_HOST_DIR "$env")}
  data=$(normalize_dir "${data:-$(default_data_dir)}")
  project=${HIVEPAAS_PROJECT_DATA_DIR:-$(env_value HP_STORAGE_PROJECT_DATA_HOST_DIR "$env")}
  project=$(normalize_dir "${project:-$data/project_data}")
  if ! valid_data_dir "$data" || ! hivepaas_data_dir "$data"; then return 0; fi
  printf '%s\n' "$data"
  case "$project/" in
    "$data"/*) return 0 ;;
  esac
  if [ -d "$project" ] && valid_data_dir "$project"; then printf '%s\n' "$project"; fi
}

# objects_of KIND OBJECTS: the IDs of OBJECTS (reset_objects's lines) of KIND.
objects_of() {
  printf '%s\n' "$2" | awk -v kind="$1" '$1 == kind { print $2 }'
}

# describe_reset OBJECTS DIRS: what a reset deletes, a line a kind.
describe_reset() {
  local kind names count more dir
  for kind in service container config secret network volume; do
    names=$(printf '%s\n' "$1" | awk -v kind="$kind" '$1 == kind { print $3 }')
    if [ -z "$names" ]; then continue; fi
    count=$(printf '%s\n' "$names" | wc -l | tr -d ' ')
    more=''
    if [ "$count" -gt 5 ]; then more=" and $((count - 5)) more"; fi
    info "  ${kind}s ($count): $(printf '%s\n' "$names" | head -n 5 | tr '\n' ' ' | sed 's/ $//')$more"
  done
  while IFS= read -r dir; do
    if [ -n "$dir" ]; then info "  the directory $dir, and all in it"; fi
  done <<<"$2"
}

# confirm_reset: the word typed, not a y: what a reset deletes does not come
# back.
confirm_reset() {
  local reply
  ask reply "Type reset to delete it all: "
  if [ "$reply" = reset ]; then return 0; fi
  info "Not reset; nothing was deleted."
  return 1
}

# remove_objects KIND OBJECTS: each of OBJECTS of KIND deleted, and tried again
# for a while: a network or a volume is in use until the containers of the
# services just removed are gone. What is left is said, not fatal.
remove_objects() {
  local kind=$1 ids id left tries=0 force=''
  if [ "$kind" = container ]; then force=-f; fi
  ids=$(objects_of "$kind" "$2")
  while [ -n "$ids" ]; do
    left=''
    for id in $ids; do
      docker "$kind" rm $force "$id" >/dev/null 2>&1 || true
      if docker "$kind" inspect "$id" >/dev/null 2>&1; then left="$left $id"; fi
    done
    ids=${left# }
    tries=$((tries + 1))
    if [ -z "$ids" ] || [ "$tries" -ge "${HIVEPAAS_RESET_TRIES:-30}" ]; then break; fi
    sleep 2
  done
  if [ -n "$ids" ]; then warn "Could not delete the ${kind}s $ids; delete them by hand."; fi
}

# reset_install OBJECTS DIRS: the services first, so that nothing holds what
# comes after them, then the rest, then the data directories.
reset_install() {
  local dir count
  RESET_OFFERED=1
  remove_objects service "$1"
  remove_objects container "$1"
  # A service's containers go after the service, and keep its networks and
  # volumes until they do.
  for count in $(seq 1 "${HIVEPAAS_RESET_TRIES:-30}"); do
    if [ -z "$(objects_of service "$(reset_objects)")$(service_containers "$1")" ]; then break; fi
    sleep 2
  done
  remove_objects container "$(reset_objects)"
  remove_objects config "$1"
  remove_objects secret "$1"
  remove_objects network "$1"
  remove_objects volume "$1"
  while IFS= read -r dir; do
    if [ -z "$dir" ]; then continue; fi
    if rm -rf -- "$dir"; then ok "Deleted $dir."; else warn "Could not delete $dir; delete it by hand."; fi
  done <<<"$2"
  count=$(printf '%s\n' "$1" | grep -c . || true)
  ok "Reset: deleted what an earlier HivePaaS left here ($count Docker objects)."
}

# service_containers OBJECTS: the containers still running a task of the
# services in OBJECTS.
service_containers() {
  local id
  for id in $(objects_of service "$1"); do
    docker ps -aq --filter "label=com.docker.swarm.service.id=$id" 2>/dev/null || true
  done
}

# restart_installer: the install from scratch, run as this one was - or, for
# an installer that came through a pipe, what to run.
restart_installer() {
  if [ -z "$INSTALLER_PATH" ]; then
    info "Run the installer again to install HivePaaS from scratch."
    return 0
  fi
  info "The installer starts again."
  cleanup
  trap - EXIT
  exec bash "$INSTALLER_PATH" ${INSTALLER_ARGS[@]+"${INSTALLER_ARGS[@]}"}
}

# offer_reset: after an error, at a terminal, the choice to delete the
# HivePaaS on this server and install from scratch - when there is one, and
# Docker answers to delete it. Offered once, and --yes never takes it.
offer_reset() {
  local objects dirs
  if [ "$RESET_OFFERED" = 1 ] || [ "${BASH_SUBSHELL:-0}" -ne "$RESET_SUBSHELL" ] || [ "$HAVE_TTY" != 1 ] ||
    [ "$ASSUME_YES" = 1 ]; then
    return 0
  fi
  RESET_OFFERED=1
  docker_answers || return 0
  objects=$(reset_objects)
  dirs=$(reset_dirs)
  if [ -z "$objects$dirs" ]; then return 0; fi
  printf '\n'
  info "This server has an earlier HivePaaS. A reset deletes it and all it ran, then installs"
  info "from scratch. It deletes:"
  describe_reset "$objects" "$dirs"
  offer "Reset?" || return 0
  confirm_reset || return 0
  reset_install "$objects" "$dirs"
  restart_installer
}

# reset_requested: --reset, before the settings are read: a run that resets,
# then installs from scratch. --yes answers it; otherwise the word is typed.
reset_requested() {
  local objects dirs
  objects=$(reset_objects)
  dirs=$(reset_dirs)
  if [ -z "$objects$dirs" ]; then
    ok "No earlier HivePaaS here to reset."
    return 0
  fi
  info "--reset deletes the HivePaaS on this server and all it ran:"
  describe_reset "$objects" "$dirs"
  if [ "$ASSUME_YES" != 1 ]; then
    if [ "$HAVE_TTY" != 1 ]; then die "--reset without --yes needs a terminal to confirm on."; fi
    confirm_reset || halt "Stopped; nothing was deleted."
  fi
  reset_install "$objects" "$dirs"
}

# --------------------------------------------------------------------- Main

usage() {
  cat <<'USAGE'
Usage: install.sh [--yes] [--config FILE] [--redeploy] [--reset]

Installs HivePaaS on this server, as root - or, to try it out, on a Mac, as
yourself, in the Linux VM of Docker Desktop, OrbStack or Colima. The app
secret is written to <app data>/hivepaas.toml - back that file up - and every
other setting is the environment of the HivePaaS services, where a second run
reads it back. Running it again finishes an interrupted install or re-checks
the host.

Options:
  -y, --yes        answer yes to installing or upgrading Docker and to the
                   final confirmation; with every setting given, nothing is asked
  --config FILE    read settings from FILE: KEY=VALUE lines, never executed
  --redeploy       deploy the stack again on an installed server. What HivePaaS
                   changed on its own services since goes back to the stack file.
  --reset          delete the HivePaaS on this server first - its services and
                   its apps', their networks and volumes, its app data and
                   project data directories - then install from scratch.
                   Docker, the swarm and the images stay. Asks to type 'reset';
                   --yes answers it. After an error, at a terminal, the
                   installer offers the same.
  -h, --help       show this help

Settings, from the environment or --config (the environment wins):
  HIVEPAAS_ADMIN_EMAIL         the admin's email
  HIVEPAAS_ADMIN_PASSWORD      the admin's password, 10 characters or more
  HIVEPAAS_APP_DOMAIN          the dashboard's domain, e.g. hivepaas.example.com or
                               hivepaas.localhost, to try HivePaaS on this machine
                               (default on macOS and in WSL: hivepaas.localhost)
  HIVEPAAS_ROOT_DOMAIN         the domain apps get subdomains of (default: from the app domain)
  HIVEPAAS_APP_SECRET          the key stored secrets are encrypted with, 32 characters or
                               more, no spaces, quotes or backslashes (default: generated)
  HIVEPAAS_DATA_DIR            HivePaaS's data (default: /var/lib/hivepaas; on macOS
                               ~/.hivepaas, and always inside a home directory)
  HIVEPAAS_PROJECT_DATA_DIR    projects' data (default: <data dir>/project_data)
  HIVEPAAS_TIMEZONE            the timezone scheduled jobs' hours are read in, a zone name
                               such as America/New_York (default: the server's, or UTC)
  HIVEPAAS_CHANNEL             beta or stable (default: beta)
  HIVEPAAS_SWAP=false          do not add a swap file (Linux)
  HIVEPAAS_SWAP_SIZE_MB        the swap file's size (default: 2048)
  HIVEPAAS_EARLYOOM=false      do not install earlyoom (Linux)
  HIVEPAAS_UPGRADE_DOCKER=true upgrade Docker to its latest release without asking (Linux)
  HIVEPAAS_EXISTING_DB         keep or reset, when this server has the database of an
                               earlier HivePaaS; asked when not set, and never assumed
  HIVEPAAS_DB_PASSWORD         with keep: the database's password, when
                               <data dir>/credentials.txt is gone
  HIVEPAAS_CERT_WAIT_SECONDS   how long to wait for the dashboard's certificate from
                               Let's Encrypt before saying done (default: 20)

For trying a release before it is published; an install never needs them:
  HIVEPAAS_RELEASE_BRANCH      the branch the release info is read from (default: release)
  HIVEPAAS_INSTALL_REF         the ref the stack files are downloaded from (default:
                               the release this installer came with)
  HIVEPAAS_AGENT_IMAGE         the agent's image (default: from the release)

Silent install - a settings file to fill in, with every setting explained:
USAGE
  # The settings file of the release this installer came with, as silent_hint
  # gives it: the repository's copy reads main.
  printf '  curl -fsSLO %s/%s/deployment/release/install.env\n' "$REPO_RAW" "$(install_ref)"
  printf '  %s --config install.env --yes\n' "$(install_command)"
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -y | --yes) ASSUME_YES=1 ;;
      --redeploy) REDEPLOY=1 ;;
      --reset) RESET=1 ;;
      --config)
        if [ $# -lt 2 ]; then die "--config needs a file."; fi
        CONFIG_FILE=$2
        shift
        ;;
      --config=*) CONFIG_FILE=${1#--config=} ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "Unknown option: $1. See --help." ;;
    esac
    shift
  done
}

# save_log: the run's lines, appended under a dated header to install.log in the
# app data directory - once that exists, which a run stopped early leaves it
# without.
save_log() {
  local log="${HIVEPAAS_DATA_DIR:-}/install.log"
  if [ -z "$LOG_FILE" ] || [ ! -f "$LOG_FILE" ] || [ ! -d "${HIVEPAAS_DATA_DIR:-/nonexistent}" ]; then
    return 0
  fi
  {
    printf '\n=== install.sh, %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    cat "$LOG_FILE"
  } >>"$log" && chmod 600 "$log"
}

cleanup() {
  save_log || true
  if [ -n "$WORK_DIR" ]; then rm -rf "$WORK_DIR"; fi
}

main() {
  local just_installed=0 sudo_rs
  set -Eeuo pipefail
  trap 'on_error $? $LINENO' ERR
  trap cleanup EXIT
  INSTALLER_ARGS=("$@")
  detect_platform
  parse_args "$@"
  setup_colors
  if sudo_rs=$(sudo_rs_stuck "$$"); then refuse_sudo_rs "$sudo_rs" "$@"; fi
  print_logo
  open_tty
  WORK_DIR=$(mktemp -d)
  LOG_FILE=$WORK_DIR/install.log

  step "Preflight"
  preflight

  step "Docker"
  ensure_docker

  step "Settings"
  if [ "$RESET" = 1 ]; then reset_requested; fi
  load_settings "$(service_env app)"
  detect_install_state
  if [ "$INSTALL_STATE" = fresh ] && ! service_exists traefik; then check_ports; fi
  if [ "$INSTALL_STATE" = fresh ] && [ "$HAVE_TTY" = 1 ] && [ -z "$CONFIG_FILE" ]; then
    silent_hint
    printf '\n'
  fi
  ask_questions
  generate_secrets
  gather_addresses
  if [ "$INSTALL_STATE" = fresh ] || [ "$REDEPLOY" = 1 ]; then fetch_release; fi
  if [ "$EXISTING_DB" = keep ]; then check_kept_db; fi
  if [ "$INSTALL_STATE" = installed ]; then
    ok "HivePaaS is installed here; its settings are read from its services."
    if [ "$REDEPLOY" = 1 ]; then
      warn "--redeploy puts HivePaaS's services back as the stack file has them: Traefik's settings, the"
      info "  worker and updater replicas and the app's routing labels, if HivePaaS changed them since."
      confirm "Redeploy the stack?" || halt "Stopped; the stack was not redeployed."
    fi
  else
    print_summary
    confirm "Install HivePaaS with these settings?" || halt "Stopped; HivePaaS was not installed."
  fi

  step "Host memory"
  if [ "$HOST_OS" = macos ]; then
    info "Left to $DOCKER_RUNTIME: memory and swap are its VM's, set in its settings."
  else
    setup_swap || true
    setup_earlyoom || true
  fi

  step "Swarm"
  ensure_swarm
  ensure_network

  step "Files"
  prepare_files

  step "Deploy"
  deploy

  step "Waiting for HivePaaS"
  wait_for_dashboard || die_waiting
  # A first deploy tuned the services before the app started; this is for a
  # run over an installation, whose deploy put their OOM priority back.
  tune_services
  wait_for_dashboard || die_waiting
  ok "HivePaaS answers."

  step "Finish"
  if [ "$INSTALLED" != 1 ]; then
    finish_install
    just_installed=1
  fi
  if local_domain "$HIVEPAAS_APP_DOMAIN"; then
    CERT_TRUSTED=0
  elif [ "$just_installed" = 1 ]; then
    info "Waiting up to $(cert_wait_seconds)s for the dashboard's certificate from Let's Encrypt..."
    wait_for_trusted_cert "$(cert_wait_seconds)"
  else
    wait_for_trusted_cert 0
  fi
  print_done "$just_installed"
}

if [ "${HIVEPAAS_INSTALL_LIB:-}" != 1 ]; then
  main "$@"
fi
