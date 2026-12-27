#!/usr/bin/env bash
#
# Tests for install.sh: `make test-installer`, or `bash install_test.sh`.
#
# install.sh is sourced with HIVEPAAS_INSTALL_LIB=1, which defines its
# functions and runs nothing. Each test_ function runs in a subshell, so what
# one sets cannot leak into the next. The stack render test needs the docker
# CLI and is skipped without it. Runs under bash 3.2 (macOS) as under bash 5.
#
# The tests feed install.sh literal $, `...` and $(...) on purpose, and set
# the settings it reads:
# shellcheck disable=SC2016,SC2030,SC2031,SC2153

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
RESULTS=$TMP/results
trap 'rm -rf "$TMP"' EXIT

# shellcheck disable=SC2034 # read by install.sh
HIVEPAAS_INSTALL_LIB=1
# shellcheck source=install.sh
. "$HERE/install.sh" || {
  printf 'cannot load %s\n' "$HERE/install.sh" >&2
  exit 1
}

# The server's timezone, as every test sees it: zone files of their own, and
# nothing that names one - so UTC - unless a test says otherwise.
zone_file() {
  mkdir -p "$(dirname "$ZONEINFO_DIR/$1")"
  printf 'TZif2 zone data' >"$ZONEINFO_DIR/$1"
}
ZONEINFO_DIR=$TMP/zoneinfo
LOCALTIME_LINK=$TMP/localtime
TIMEZONE_FILE=$TMP/timezone
zone_file UTC
zone_file America/New_York
zone_file Europe/Berlin
printf '# a table, no zone\n' >"$ZONEINFO_DIR/zone.tab"
printf '# leap seconds, no zone\n' >"$ZONEINFO_DIR/leapseconds"
timedatectl_zone() { :; }

record() {
  printf '%s\n' "$1" >>"$RESULTS"
}

# check NAME WANT GOT
check() {
  if [ "$2" = "$3" ]; then
    record pass
  else
    record fail
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"
  fi
}

# check_ok NAME CMD...: CMD succeeds. check_fails NAME CMD...: it fails.
check_ok() {
  local name="$1"
  shift
  if "$@"; then record pass; else
    record fail
    printf 'FAIL %s: expected success\n' "$name"
  fi
}

check_fails() {
  local name="$1"
  shift
  if "$@"; then
    record fail
    printf 'FAIL %s: expected failure\n' "$name"
  else record pass; fi
}

matches() {
  [[ $1 =~ $2 ]]
}

# check_contains NAME TEXT PART / check_lacks NAME TEXT PART
check_contains() {
  case "$2" in
    *"$3"*) record pass ;;
    *)
      record fail
      printf 'FAIL %s: missing %s\n  in: %s\n' "$1" "$3" "$2"
      ;;
  esac
}

check_lacks() {
  case "$2" in
    *"$3"*)
      record fail
      printf 'FAIL %s: should not contain %s\n' "$1" "$3"
      ;;
    *) record pass ;;
  esac
}

# ------------------------------------------------------------------- Checks

test_valid_email() {
  local e
  for e in you@example.com a.b+c@sub.example.co.uk; do
    check_ok "email $e" valid_email "$e"
  done
  for e in "" you you@ @example.com you@example "you @example.com" a@b@c.com; do
    check_fails "email '$e'" valid_email "$e"
  done
}

test_valid_password() {
  check_ok "10 characters" valid_password 1234567890
  check_ok "spaces count" valid_password "pass word!!"
  check_fails "9 characters" valid_password 123456789
}

test_valid_hostname() {
  local h
  for h in hivepaas.dev.mydomain.com a.io x-1.example.com xn--80ak6aa92e.com; do
    check_ok "hostname $h" valid_hostname "$h"
  done
  for h in "" localhost Example.com 1.2.3.4 -a.example.com a-.example.com a..b.com a.b.c. "exa mple.com" \
    a_b.example.com "$(printf 'a%.0s' $(seq 64)).com"; do
    check_fails "hostname '$h'" valid_hostname "$h"
  done
  check_ok "a typed domain in capitals" valid_domain HivePaaS.Example.COM
}

test_root_domain_of() {
  check "subdomain" mydomain.com "$(root_domain_of hivepaas.dev.mydomain.com)"
  check "two labels" mydomain.com "$(root_domain_of mydomain.com)"
  check "co.uk" example.co.uk "$(root_domain_of app.example.co.uk)"
  check "co.uk itself" example.co.uk "$(root_domain_of example.co.uk)"
  check "com.vn" example.com.vn "$(root_domain_of a.b.example.com.vn)"
  check "a bare suffix" co.uk "$(root_domain_of co.uk)"
  check "under localhost" localhost "$(root_domain_of hivepaas.localhost)"
  check "deeper under localhost" localhost "$(root_domain_of a.hivepaas.localhost)"
}

test_local_domain() {
  local d
  for d in hivepaas.localhost a.b.localhost HivePaaS.LocalHost; do
    check_ok "local $d" local_domain "$d"
  done
  for d in localhost hivepaas.example.com localhost.example.com hivepaas.localhostx ""; do
    check_fails "not local '$d'" local_domain "$d"
  done
  check_ok "a typed local app domain" valid_domain hivepaas.localhost
}

test_valid_root_domain() {
  HIVEPAAS_APP_DOMAIN=hivepaas.dev.mydomain.com
  local r
  for r in mydomain.com dev.mydomain.com hivepaas.dev.mydomain.com MyDomain.com; do
    check_ok "root $r" valid_root_domain "$r"
  done
  for r in other.com ydomain.com com localhost ""; do
    check_fails "root '$r'" valid_root_domain "$r"
  done
}

test_valid_root_domain_localhost() {
  HIVEPAAS_APP_DOMAIN=hivepaas.localhost
  local r
  for r in localhost LocalHost hivepaas.localhost; do
    check_ok "root $r of hivepaas.localhost" valid_root_domain "$r"
  done
  for r in example.com host ""; do
    check_fails "root '$r' of hivepaas.localhost" valid_root_domain "$r"
  done
}

test_normalize_dir() {
  check "trailing slash" /var/lib/hivepaas "$(normalize_dir /var/lib/hivepaas/)"
  check "repeated slashes" /data/hp "$(normalize_dir //data///hp//)"
  check "root" / "$(normalize_dir /)"
}

test_valid_data_dir() {
  local d
  for d in /var/lib/hivepaas /var/lib/hivepaas/ /data /srv/hive-paas_1.0 /home/me/hivepaas /root/hivepaas \
    /opt/hivepaas; do
    check_ok "data dir $d" valid_data_dir "$d"
  done
  for d in "" / relative "/var/lib/hive paas" /data:/x /data/../etc /data/./x /etc /etc/hivepaas \
    /usr/local/hp /tmp/hp /var /home /var/lib/docker/x /run/hp /proc; do
    check_fails "data dir '$d'" valid_data_dir "$d"
  done
}

test_valid_project_data_dir() {
  HIVEPAAS_DATA_DIR=/var/lib/hivepaas
  local d
  for d in /var/lib/hivepaas/project_data /data/projects /var/lib/hive; do
    check_ok "project data dir $d" valid_project_data_dir "$d"
  done
  for d in /var/lib/hivepaas /var/lib/hivepaas/ /var/lib /etc/projects; do
    check_fails "project data dir '$d'" valid_project_data_dir "$d"
  done
}

test_valid_app_secret() {
  check_ok "32 characters" valid_app_secret 0123456789abcdef0123456789abcdef
  check_ok "64 hex" valid_app_secret "$(openssl rand -hex 32)"
  check_fails "31 characters" valid_app_secret 0123456789abcdef0123456789abcde
  check_fails "a space" valid_app_secret "0123456789abcdef 0123456789abcdef"
  check_fails "a double quote" valid_app_secret '0123456789abcdef"0123456789abcdef'
  check_fails "a single quote" valid_app_secret "0123456789abcdef'0123456789abcdef"
  check_fails "a backslash" valid_app_secret '0123456789abcdef\0123456789abcdef'
}

test_valid_timezone() {
  local z
  for z in UTC America/New_York Europe/Berlin; do
    check_ok "zone $z" valid_timezone "$z"
  done
  for z in '' Local localtime posixrules leapseconds zone.tab Mars/Olympus_Mons UTC-5 \
    '+07:00' '../etc/passwd' 'Asia/Ho Chi Minh' /UTC Asia/; do
    check_fails "zone '$z'" valid_timezone "$z"
  done
  ZONEINFO_DIR=$TMP/no-zoneinfo
  check_ok "without zone files, a name of the right shape" valid_timezone America/Argentina/Buenos_Aires
  check_fails "and not one of the wrong shape" valid_timezone 'Asia/Ho Chi Minh'
}

test_host_timezone() {
  check "nothing names one: UTC" UTC "$(host_timezone)"
  printf 'Europe/Berlin\n' >"$TIMEZONE_FILE"
  check "/etc/timezone" Europe/Berlin "$(host_timezone)"
  ln -s /usr/share/zoneinfo/posix/America/New_York "$LOCALTIME_LINK"
  check "the zone /etc/localtime links to, before /etc/timezone" America/New_York "$(host_timezone)"
  timedatectl_zone() { printf 'UTC'; }
  check "systemd's, before both" UTC "$(host_timezone)"
  timedatectl_zone() { printf 'Mars/Olympus_Mons'; }
  check "one this server does not know is passed over" America/New_York "$(host_timezone)"
}

test_valid_ipv4() {
  local ip
  for ip in 1.2.3.4 255.255.255.255 10.0.0.1 0.0.0.0; do
    check_ok "ip $ip" valid_ipv4 "$ip"
  done
  for ip in 256.1.1.1 1.2.3 1.2.3.4.5 01.2.3.4 a.b.c.d ""; do
    check_fails "ip '$ip'" valid_ipv4 "$ip"
  done
}

test_rand_alnum() {
  local a b
  a=$(rand_alnum 32)
  b=$(rand_alnum 32)
  check "length" 32 "${#a}"
  check_ok "letters and digits only" matches "$a" '^[A-Za-z0-9]+$'
  check_fails "two draws differ" test "$a" = "$b"
}

test_version_ge() {
  check_ok "equal after padding" version_ge 29.5.0 29.5
  check_fails "a patch below" version_ge 29.4.9 29.5
  check_ok "10 after 9" version_ge 29.10.0 29.9.1
  check_ok "API equal" version_ge 1.54 1.54
  check_fails "API below" version_ge 1.53 1.54
  check_ok "API above" version_ge 1.56 1.54
  check_ok "next major" version_ge 30.0.0 29.5
  check_ok "a suffix is ignored" version_ge 29.5.0-rc.1 29.5
  check_fails "a major below" version_ge 28.5.2 29.5
  check_ok "a leading zero" version_ge 29.08 29.5
}

test_lowercase() {
  check "lowercase" hivepaas.example.com "$(lowercase HivePaaS.Example.COM)"
}

# ----------------------------------------------------------- Settings files

test_kv_quote_round_trip() {
  local v
  for v in plain "it's" "a'b'c" "with space" "" '$x `y` $(z)' '"dq"' 'back\slash'; do
    check "round trip of $v" "$v" "$(kv_unquote "$(kv_quote "$v")")"
  done
}

test_kv_unquote() {
  check "single quotes" "a b" "$(kv_unquote "'a b'")"
  check "double quotes" "a b" "$(kv_unquote '"a b"')"
  check "bare" "a b" "$(kv_unquote 'a b')"
  check "an escaped quote" "it's" "$(kv_unquote "'it'\\''s'")"
  check "nothing runs" '$(touch x)' "$(kv_unquote '$(touch x)')"
}

collect() {
  COLLECTED="${COLLECTED}$1=$2|"
}

test_read_kv_file() {
  local f="$TMP/kv.conf" out
  printf '%s\n' '# a comment' '' '  HIVEPAAS_A=one' 'export HIVEPAAS_B="two words"' \
    "HIVEPAAS_C = 'it'\\''s'  " 'not a setting' >"$f"
  printf 'HIVEPAAS_D=crlf\r\nHIVEPAAS_E=no newline' >>"$f"
  COLLECTED=''
  out=$(read_kv_file "$f" collect 2>&1)
  read_kv_file "$f" collect 2>/dev/null
  check "lines read" "HIVEPAAS_A=one|HIVEPAAS_B=two words|HIVEPAAS_C=it's|HIVEPAAS_D=crlf|HIVEPAAS_E=no newline|" \
    "$COLLECTED"
  check_contains "a line that is not KEY=VALUE is reported" "$out" "line 6 is not KEY=VALUE"
}

# ------------------------------------------------------------------ Release

REPO=$(cd "$HERE/../.." && pwd)

# envelope FILE JSON: a release.signed.json around JSON, as releasesign writes one.
envelope() {
  local payload sum
  payload=$(printf '%s' "$2" | base64 | tr -d '\n')
  sum=$(printf '%s' "$2" | sha256_of)
  printf '{"payload":"%s","sha256":"%s","signatures":[]}' "$payload" "$sum" >"$1"
}

RELEASE_JSON='{"beta":{"appVersion":"v0.1.1-beta3","appImage":"hivepaas/hivepaas-dev:0.1.0","dbImage":"postgres:18.3-alpine","redisImage":"redis:8.6-alpine","traefikImage":"traefik:v3.7"},"stable":{"appImage":"hivepaas/hivepaas:1.0.0"}}'

test_release_payload() {
  envelope "$TMP/ok.json" "$RELEASE_JSON"
  check "payload" "$RELEASE_JSON" "$(release_payload "$TMP/ok.json")"
  jq '.sha256 = "0000"' "$TMP/ok.json" >"$TMP/tampered.json"
  release_payload "$TMP/tampered.json" >/dev/null
  check "a checksum mismatch returns 2" 2 "$?"
  printf 'not json' >"$TMP/junk.json"
  release_payload "$TMP/junk.json" >/dev/null
  check "not an envelope returns 1" 1 "$?"
}

test_release_payload_of_this_repo() {
  release_payload "$REPO/release.signed.json" >"$TMP/repo-release.json"
  check "release.signed.json verifies" 0 "$?"
  check_ok "its beta channel has an app image" test -n "$(release_field "$TMP/repo-release.json" beta appImage)"
}

# A stand-in for docker: records its arguments, and answers as DOCKER_EXIT says,
# writing DOCKER_OUT to stdout on success as the verifier writes release.json.
fake_docker() {
  docker() {
    printf '%s\n' "$*" >"$TMP/docker-args"
    cat >/dev/null
    if [ "${DOCKER_EXIT:-0}" = 0 ]; then printf '%s' "${DOCKER_OUT:-}"; fi
    return "${DOCKER_EXIT:-0}"
  }
}

test_verify_release_runs_the_pinned_verifier_shut_in() {
  fake_docker
  VERIFY_IMAGE=ghcr.io/hivepaas/release-verify@sha256:abc DOCKER_OUT="$RELEASE_JSON"
  envelope "$TMP/ok.json" "$RELEASE_JSON"
  verify_release "$TMP/ok.json" >"$TMP/out.json"
  check "verified" 0 "$?"
  check "the verifier's release.json is the result" "$RELEASE_JSON" "$(cat "$TMP/out.json")"
  local args
  args=$(cat "$TMP/docker-args")
  check_contains "the pinned image" "$args" "ghcr.io/hivepaas/release-verify@sha256:abc"
  check_contains "no network" "$args" "--network none"
  check_contains "not root" "$args" "--user 65534:65534"
  check_contains "read-only" "$args" "--read-only"
}

test_verify_release_refuses_what_does_not_verify() {
  fake_docker
  VERIFY_IMAGE=ghcr.io/hivepaas/release-verify@sha256:abc DOCKER_EXIT=1
  envelope "$TMP/ok.json" "$RELEASE_JSON"
  verify_release "$TMP/ok.json" >/dev/null
  check "a signature that does not verify returns 3" 3 "$?"
  DOCKER_EXIT=125
  verify_release "$TMP/ok.json" >/dev/null
  check "a verifier that cannot run returns 4" 4 "$?"
}

test_verify_release_without_a_pinned_verifier() {
  fake_docker
  rm -f "$TMP/docker-args"
  VERIFY_IMAGE=''
  envelope "$TMP/ok.json" "$RELEASE_JSON"
  check "falls back to the checksum" "$RELEASE_JSON" "$(verify_release "$TMP/ok.json" 2>/dev/null)"
  check_contains "and says so" "$(verify_release "$TMP/ok.json" 2>&1 >/dev/null)" "checksum only"
  check_fails "docker is not run" test -e "$TMP/docker-args"
}

test_release_field() {
  printf '%s' "$RELEASE_JSON" >"$TMP/release.json"
  check "app image" hivepaas/hivepaas-dev:0.1.0 "$(release_field "$TMP/release.json" beta appImage)"
  check "missing field" "" "$(release_field "$TMP/release.json" stable dbImage)"
  check "missing channel" "" "$(release_field "$TMP/release.json" nightly appImage)"
  check "channels" "beta, stable" "$(release_channels "$TMP/release.json")"
}

test_app_env_of_channel() {
  check "beta" beta "$(app_env_of_channel beta)"
  check "stable" production "$(app_env_of_channel stable)"
  check_fails "anything else" app_env_of_channel nightly
}

test_image_name_and_tag() {
  check "name" hivepaas/hivepaas-dev "$(image_name hivepaas/hivepaas-dev:0.1.0)"
  check "tag" 0.1.0 "$(image_tag hivepaas/hivepaas-dev:0.1.0)"
  check "name with a registry port" registry.example.com:5000/hivepaas/hivepaas \
    "$(image_name registry.example.com:5000/hivepaas/hivepaas:1.2)"
  check "tag with a registry port" 1.2 "$(image_tag registry.example.com:5000/hivepaas/hivepaas:1.2)"
  check "no tag" "" "$(image_tag registry.example.com:5000/hivepaas/hivepaas)"
  check "digest dropped" 18.3-alpine "$(image_tag postgres:18.3-alpine@sha256:abc)"
}

test_derive_agent_image() {
  check "dev" hivepaas/hivepaas-agent-dev:0.1.0 "$(derive_agent_image hivepaas/hivepaas-dev:0.1.0)"
  check "stable" hivepaas/hivepaas-agent:1.0.0 "$(derive_agent_image hivepaas/hivepaas:1.0.0)"
  check "registry and digest" registry.example.com:5000/hivepaas/hivepaas-agent-dev:0.1.0 \
    "$(derive_agent_image registry.example.com:5000/hivepaas/hivepaas-dev:0.1.0@sha256:abc)"
  check "no tag" hivepaas/hivepaas-agent-dev "$(derive_agent_image hivepaas/hivepaas-dev)"
  check_fails "not a HivePaaS image" derive_agent_image nginx:1
}

test_pg_major_of_image() {
  check "minor tag" 18 "$(pg_major_of_image postgres:18.3-alpine)"
  check "major tag" 17 "$(pg_major_of_image postgres:17)"
  check "with digest" 18 "$(pg_major_of_image postgres:18-alpine@sha256:abc)"
  check_fails "latest" pg_major_of_image postgres:latest
  check_fails "no tag" pg_major_of_image postgres
  check_fails "a registry port is no tag" pg_major_of_image registry:5000/postgres
}

test_docker_static_arch() {
  check "x86_64" x86_64 "$(docker_static_arch x86_64)"
  check "aarch64" aarch64 "$(docker_static_arch aarch64)"
  check "arm64" aarch64 "$(docker_static_arch arm64)"
  check "armv7l" armhf "$(docker_static_arch armv7l)"
  check_fails "riscv64" docker_static_arch riscv64
}

test_latest_docker_from_index() {
  local index='<a href="docker-28.5.2.tgz">docker-28.5.2.tgz</a>
<a href="docker-29.10.0.tgz">docker-29.10.0.tgz</a>
<a href="docker-29.9.1.tgz">docker-29.9.1.tgz</a>
<a href="docker-rootless-extras-30.0.0.tgz">docker-rootless-extras-30.0.0.tgz</a>'
  check "newest" 29.10.0 "$(printf '%s\n' "$index" | latest_docker_from_index)"
  check_fails "an empty page" latest_docker_from_index </dev/null
}

# ------------------------------------------------------------------ Network

test_route_src() {
  check "src" 172.31.5.10 "$(printf '1.1.1.1 via 172.31.0.1 dev eth0 src 172.31.5.10 uid 0\n' | route_src)"
  check "none" "" "$(printf 'unreachable 1.1.1.1\n' | route_src)"
}

test_cidr_overlaps() {
  check_ok "a smaller network inside" cidr_overlaps 10.11.0.0/16 10.11.5.0/24
  check_ok "a larger network around" cidr_overlaps 10.11.0.0/16 10.0.0.0/8
  check_ok "an address inside" cidr_overlaps 10.11.0.0/16 10.11.3.4
  check_ok "everything" cidr_overlaps 10.11.0.0/16 0.0.0.0/0
  check_fails "a neighbour" cidr_overlaps 10.11.0.0/16 10.12.0.0/16
  check_fails "docker0" cidr_overlaps 10.11.0.0/16 172.17.0.0/16
}

test_routes_overlap() {
  local routes='default via 172.31.0.1 dev eth0
172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1 linkdown
172.31.0.0/20 dev eth0 proto kernel scope link src 172.31.5.10'
  check_fails "a cloud VM" routes_overlap 10.11.0.0/16 <<<"$routes"
  check_ok "a VPN route over 10/8" routes_overlap 10.11.0.0/16 <<<"$routes
10.0.0.0/8 via 172.31.0.1 dev eth0"
  check_ok "a typed route" routes_overlap 10.11.0.0/16 <<<"$routes
unreachable 10.11.0.0/24"
}

test_ip_host_rule() {
  check "two addresses" 'Host(`1.2.3.4`) || Host(`10.0.0.5`)' "$(ip_host_rule 1.2.3.4 10.0.0.5)"
  check "the same twice" 'Host(`1.2.3.4`)' "$(ip_host_rule 1.2.3.4 1.2.3.4)"
  check "no public address" 'Host(`10.0.0.5`)' "$(ip_host_rule "" 10.0.0.5)"
  check "none at all" 'Host(`127.0.0.1`)' "$(ip_host_rule "" "")"
}

test_addresses_line() {
  HIVEPAAS_APP_DOMAIN=app.example.com PUBLIC_IP=1.2.3.4 HOST_IP=10.0.0.5
  check "all three" "https://app.example.com, https://1.2.3.4, https://10.0.0.5" "$(addresses_line)"
  HOST_IP=1.2.3.4
  check "an address once" "https://app.example.com, https://1.2.3.4" "$(addresses_line)"
  PUBLIC_IP='' HOST_IP=''
  check "the domain alone" "https://app.example.com" "$(addresses_line)"
}

# -------------------------------------------------------------------- Stack

# stack_env: what install.sh exports for docker stack deploy, with sample values.
stack_env() {
  export HIVEPAAS_APP_ENV=beta HIVEPAAS_ROOT_DOMAIN=mydomain.com HIVEPAAS_APP_DOMAIN=hivepaas.dev.mydomain.com \
    HIVEPAAS_JWT_SECRET=jwt HIVEPAAS_DATA_DIR=/var/lib/hivepaas \
    HIVEPAAS_PROJECT_DATA_DIR=/data/projects HIVEPAAS_DB_PASSWORD=dbpw HIVEPAAS_REDIS_PASSWORD=redispw \
    HIVEPAAS_AGENT_TOKEN=agenttok HIVEPAAS_IP_RULE='Host(`1.2.3.4`) || Host(`10.0.0.5`)' \
    HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD='p$ss "w0rd"' HP_DB_MAJOR=18 \
    HIVEPAAS_IMAGE_APP=hivepaas/hivepaas-dev:0.1.0 HIVEPAAS_IMAGE_WORKER=hivepaas/hivepaas-dev:0.1.0 \
    HIVEPAAS_IMAGE_UPDATER=hivepaas/hivepaas-dev:0.1.0 HIVEPAAS_IMAGE_AGENT=hivepaas/hivepaas-agent-dev:0.1.0 \
    HIVEPAAS_IMAGE_DB=postgres:18.3-alpine HIVEPAAS_IMAGE_REDIS=redis:8.6-alpine HIVEPAAS_IMAGE_TRAEFIK=traefik:v3.7
}

# app_replicas CONFIG: the app's replicas in a rendered stack.
app_replicas() {
  printf '%s\n' "$1" | awk '/^  app:/ {app = 1; next} /^  [a-z]+:/ {app = 0} app && /replicas:/ {print $2; exit}'
}

test_stack_renders() {
  local out status
  if ! command -v docker >/dev/null 2>&1; then
    printf 'skip test_stack_renders: no docker CLI\n'
    return 0
  fi
  stack_env
  out=$(cd "$HERE" && docker stack config -c hivepaas.yaml 2>&1)
  check "renders" 0 "$?"
  check_contains "the router by domain" "$out" 'traefik.http.routers.app-router.rule: Host(`hivepaas.dev.mydomain.com`)'
  check_contains "the router by address" "$out" \
    'traefik.http.routers.x-custom-router-ip.rule: Host(`1.2.3.4`) || Host(`10.0.0.5`)'
  check_contains "the Postgres major" "$out" 'PGDATA: /var/lib/postgresql/18/docker'
  check_contains "project data seen from the app" "$out" 'target: /host/data/projects'
  check "every HivePaaS process is given the timezone, UTC unless set" \
    "$(printf '%s\n' "$out" | grep -c 'HP_DB_HOST: db')" "$(printf '%s\n' "$out" | grep -c 'HP_TIMEZONE: UTC')"
  check "no service is given the app secret" 0 "$(printf '%s\n' "$out" | grep -c 'HP_APP_SECRET')"
  check "app, worker and updater get the JWT secret, the agent not" 3 \
    "$(printf '%s\n' "$out" | grep -c 'HP_SESSION_JWT_SECRET: jwt')"
  check_lacks "no service is given the admin's account" "$out" HP_USER_ADMIN
  check "the app runs once deployed" 1 "$(app_replicas "$out")"
  out=$(cd "$HERE" && docker stack config -c hivepaas.yaml -c hivepaas.first-boot.yaml 2>&1)
  check "renders with the first-boot file" 0 "$?"
  check "which holds the app back" 0 "$(app_replicas "$out")"
  check_lacks "and gives no service the admin's account" "$out" HP_USER_ADMIN
  unset HIVEPAAS_JWT_SECRET
  out=$(cd "$HERE" && docker stack config -c hivepaas.yaml 2>&1)
  status=$?
  check_fails "a missing setting fails" test "$status" -eq 0
  check_contains "and is named" "$out" HIVEPAAS_JWT_SECRET
}

# ---------------------------------------------------------------- Questions

# answers LINE...: a terminal that answers these, one line each.
answers() {
  printf '%s\n' "$@" >"$TMP/tty"
  HIVEPAAS_TTY=$TMP/tty
  open_tty
}

test_ask_questions_interactive() {
  answers not-an-email you@example.com short password123 password124 password123 password123 \
    HivePaaS.Dev.MyDomain.com '' /var/lib/hivepaas/ '' Mars/Olympus_Mons America/New_York ''
  ask_questions 2>/dev/null
  check "email, asked again" you@example.com "$HIVEPAAS_ADMIN_EMAIL"
  check "password, typed twice alike" password123 "$HIVEPAAS_ADMIN_PASSWORD"
  check "app domain, lowercased" hivepaas.dev.mydomain.com "$HIVEPAAS_APP_DOMAIN"
  check "root domain, derived" mydomain.com "$HIVEPAAS_ROOT_DOMAIN"
  check_ok "app secret, generated" matches "$HIVEPAAS_APP_SECRET" '^[0-9a-f]{64}$'
  check "data dir, normalized" /var/lib/hivepaas "$HIVEPAAS_DATA_DIR"
  check "project data dir, defaulted" /var/lib/hivepaas/project_data "$HIVEPAAS_PROJECT_DATA_DIR"
  check "timezone, asked again" America/New_York "$HIVEPAAS_TIMEZONE"
}

test_ask_questions_silent() {
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD=password123 HIVEPAAS_APP_DOMAIN=app.example.co.uk
  ask_questions
  check "root domain" example.co.uk "$HIVEPAAS_ROOT_DOMAIN"
  check "data dir" /var/lib/hivepaas "$HIVEPAAS_DATA_DIR"
  check "project data dir" /var/lib/hivepaas/project_data "$HIVEPAAS_PROJECT_DATA_DIR"
  check_ok "app secret" valid_app_secret "$HIVEPAAS_APP_SECRET"
  check "timezone, the server's" UTC "$HIVEPAAS_TIMEZONE"
}

test_ask_questions_silent_missing() {
  local out
  out=$( (ask_questions) 2>&1)
  check "stops" 1 "$?"
  check_contains "lists the missing settings" "$out" \
    "HIVEPAAS_ADMIN_EMAIL HIVEPAAS_ADMIN_PASSWORD HIVEPAAS_APP_DOMAIN"
}

test_ask_questions_given_invalid() {
  local out
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD=short HIVEPAAS_APP_DOMAIN=app.example.com
  out=$( (ask_questions) 2>&1)
  check "a short password stops" 1 "$?"
  check_contains "naming it" "$out" HIVEPAAS_ADMIN_PASSWORD
  check_lacks "without printing it" "$out" short
  HIVEPAAS_ADMIN_PASSWORD=password123 HIVEPAAS_DATA_DIR=/etc/hivepaas
  out=$( (ask_questions) 2>&1)
  check "a system directory stops" 1 "$?"
  HIVEPAAS_DATA_DIR=/data/hp HIVEPAAS_PROJECT_DATA_DIR=/data/hp
  out=$( (ask_questions) 2>&1)
  check "project data on app data stops" 1 "$?"
  check_contains "naming it" "$out" HIVEPAAS_PROJECT_DATA_DIR
  HIVEPAAS_PROJECT_DATA_DIR=/data/projects HIVEPAAS_TIMEZONE=GMT-5
  out=$( (ask_questions) 2>&1)
  check "a timezone that is no zone stops" 1 "$?"
  check_contains "naming it" "$out" HIVEPAAS_TIMEZONE
}

test_ask_questions_installed() {
  INSTALLED=1 HIVEPAAS_APP_DOMAIN=app.example.com HIVEPAAS_APP_SECRET=0123456789abcdef0123456789abcdef
  ask_questions
  check "no admin asked for once installed" "" "${HIVEPAAS_ADMIN_PASSWORD:-}"
  check "nor a timezone, which nothing would deploy" "" "${HIVEPAAS_TIMEZONE:-}"
  REDEPLOY=1
  ask_questions
  check "a redeploy gives one to an installation from before there was one" UTC "$HIVEPAAS_TIMEZONE"
}

test_load_settings_precedence() {
  printf '%s\n' HIVEPAAS_ADMIN_EMAIL=file@example.com HIVEPAAS_ADMIN_PASSWORD=file-password >"$TMP/conf"
  CONFIG_FILE=$TMP/conf HIVEPAAS_ADMIN_EMAIL=env@example.com
  load_settings "HP_USER_ADMIN_PASSWORD=installed-password
HP_STORAGE_HOST_DIR=/srv/hivepaas"
  check "the environment wins" env@example.com "$HIVEPAAS_ADMIN_EMAIL"
  check "the file wins over the installation" file-password "$HIVEPAAS_ADMIN_PASSWORD"
  check "the installation fills the rest" /srv/hivepaas "$HIVEPAAS_DATA_DIR"
  check "the channel defaults to beta" beta "$HIVEPAAS_CHANNEL"
}

test_load_settings_fixed() {
  local out installed='HP_ENV=production
HP_STORAGE_HOST_DIR=/srv/hivepaas
HP_DB_PASSWORD=db-password-1'
  out=$(HIVEPAAS_DB_PASSWORD=db-password-2; (load_settings "$installed") 2>&1)
  check "a different database password stops" 1 "$?"
  check_contains "naming it" "$out" HIVEPAAS_DB_PASSWORD
  check_lacks "without printing it" "$out" db-password
  out=$(HIVEPAAS_DATA_DIR=/srv//hivepaas/; (load_settings "$installed") 2>&1)
  check "the same values, written differently, go on" 0 "$?"
  out=$(HIVEPAAS_CHANNEL=beta; (load_settings "$installed") 2>&1)
  check "another channel stops" 1 "$?"
  load_settings "$installed"
  check "the installation's channel" stable "$HIVEPAAS_CHANNEL"
  out=$(HIVEPAAS_CHANNEL=nightly; (load_settings '') 2>&1)
  check "an unknown channel stops" 1 "$?"
}

test_take_installed_env() {
  take_installed_env 'HP_ENV=beta
HP_APP_DOMAIN=app.example.com
HP_ROOT_DOMAIN=example.com
HP_TIMEZONE=America/New_York
HP_STORAGE_HOST_DIR=/srv/hivepaas
HP_STORAGE_PROJECT_DATA_HOST_DIR=/data/projects
HP_SESSION_JWT_SECRET=jwt=with=equals
HP_DB_PASSWORD=db-password
HP_CACHE_URL=redis://default:redis-password@redis:6379/0
HP_AGENT_SECRET_TOKEN=agent-token
HP_RUN_MODE=app+worker'
  check "channel" beta "$HIVEPAAS_CHANNEL"
  check "app domain" app.example.com "$HIVEPAAS_APP_DOMAIN"
  check "root domain" example.com "$HIVEPAAS_ROOT_DOMAIN"
  check "timezone" America/New_York "$HIVEPAAS_TIMEZONE"
  check "data dir" /srv/hivepaas "$HIVEPAAS_DATA_DIR"
  check "project data dir" /data/projects "$HIVEPAAS_PROJECT_DATA_DIR"
  check "a value with =" jwt=with=equals "$HIVEPAAS_JWT_SECRET"
  check "database password" db-password "$HIVEPAAS_DB_PASSWORD"
  check "redis password, from the URL" redis-password "$HIVEPAAS_REDIS_PASSWORD"
  check "agent token" agent-token "$HIVEPAAS_AGENT_TOKEN"
  check "installed" 1 "$INSTALLED"
}

test_first_boot_env() {
  local file
  HIVEPAAS_DATA_DIR=$TMP/fb
  mkdir -p "$HIVEPAAS_DATA_DIR"
  file=$(first_boot_env_file)
  check "in the app data directory" "$TMP/fb/first-boot.env" "$file"
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD='p=ss "w0rd" $x \y'
  write_first_boot_env
  check "written" 0 "$?"
  check "readable by root alone" 600 "$(stat -c %a "$file" 2>/dev/null || stat -f %Lp "$file")"
  check "the admin's account, as the app reads it" \
    "HP_USER_ADMIN_USERNAME=admin|HP_USER_ADMIN_EMAIL=you@example.com|HP_USER_ADMIN_PASSWORD=p=ss \"w0rd\" \$x \\y|" \
    "$(grep -v '^#' "$file" | tr '\n' '|')"

  HIVEPAAS_ADMIN_EMAIL='' HIVEPAAS_ADMIN_PASSWORD=''
  take_installed_env "HP_STORAGE_HOST_DIR=$TMP/fb"
  check "the file there: not finished" 0 "$INSTALLED"
  check "the password read back as written" 'p=ss "w0rd" $x \y' "$HIVEPAAS_ADMIN_PASSWORD"
  check "the email read back" you@example.com "$HIVEPAAS_ADMIN_EMAIL"

  rm -f "$file"
  take_installed_env "HP_STORAGE_HOST_DIR=$TMP/fb"
  check "no file: installed" 1 "$INSTALLED"
}

test_finish_install_removes_the_first_boot_env() {
  HIVEPAAS_DATA_DIR=$TMP/fin
  mkdir -p "$HIVEPAAS_DATA_DIR"
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD=password123
  write_first_boot_env
  finish_install >/dev/null
  check_fails "gone" test -e "$(first_boot_env_file)"
  check "installed" 1 "$INSTALLED"
  check "the password is forgotten" "" "$HIVEPAAS_ADMIN_PASSWORD"
}

test_cert_wait_seconds() {
  check "20 by default" 20 "$(unset HIVEPAAS_CERT_WAIT_SECONDS; cert_wait_seconds)"
  check "as set" 5 "$(HIVEPAAS_CERT_WAIT_SECONDS=5 cert_wait_seconds)"
  check "0: not waited for" 0 "$(HIVEPAAS_CERT_WAIT_SECONDS=0 cert_wait_seconds)"
  check "not a number: the default" 20 "$(HIVEPAAS_CERT_WAIT_SECONDS=soon cert_wait_seconds 2>/dev/null)"
}

# fake_app_tasks BEFORE AFTER: a swarm whose app has the tasks BEFORE at the
# first look and AFTER at every one after, each an "ID State" line as docker
# service ps writes it, and whose logs are APP_LOG. The dashboard never
# answers, and time runs only as the wait sleeps.
fake_app_tasks() {
  printf '%s\n' "$1" >"$TMP/tasks-before"
  printf '%s\n' "$2" >"$TMP/tasks-after"
  rm -f "$TMP/tasks-seen" "$TMP/logs-args"
  docker() {
    case "$1 $2 $3" in
      "service ps ${STACK}_db")
        # The database, running unless DB_TASKS says otherwise.
        printf '%s\n' "${DB_TASKS-d1 Running 2 minutes ago}"
        return 0
        ;;
    esac
    case "$1 $2" in
      'service ps')
        if [ -e "$TMP/tasks-seen" ]; then cat "$TMP/tasks-after"; else
          : >"$TMP/tasks-seen"
          cat "$TMP/tasks-before"
        fi
        ;;
      'service logs')
        printf '%s\n' "$*" >"$TMP/logs-args"
        printf '%s\n' "${APP_LOG:-}"
        ;;
    esac
  }
  dashboard_answers() { return 1; }
  sleep() { SECONDS=$((SECONDS + 5)); }
}

# What the app says as it fails to start for a timezone that is no zone.
TIMEZONE_FAILURE='[Fx] ERROR		Failed to start: could not build arguments for function InitLogger
failed to build *config.Config:
received non-nil error from function "github.com/hivepaas/hivepaas/hivepaas_app/config".LoadConfig
timezone is not a zone name: HP_TIMEZONE "America/NewYork" - a name such as UTC or America/New_York'

test_app_last_words() {
  fake_app_tasks '' ''
  APP_LOG=$TIMEZONE_FAILURE
  check "a failed start: the cause, its last line" \
    'timezone is not a zone name: HP_TIMEZONE "America/NewYork" - a name such as UTC or America/New_York' \
    "$(app_last_words t1)"
  check_contains "of the task asked about, raw" "$(cat "$TMP/logs-args")" "service logs --raw --tail 40 t1"
  APP_LOG='panic: runtime error: invalid memory address or nil pointer dereference

goroutine 1 [running]:
main.main()
	/src/main.go:10 +0x1d'
  check "a panic: the panic" "panic: runtime error: invalid memory address or nil pointer dereference" \
    "$(app_last_words t1)"
  APP_LOG=''
  check "nothing said" "" "$(app_last_words t1)"
}

# The app stopping as it starts, again and again, ends the wait at once, with
# what it said last - not after the wait's five minutes.
test_wait_stops_when_the_app_keeps_failing() {
  local out
  APP_LOG=$TIMEZONE_FAILURE
  fake_app_tasks 'old Failed 2 hours ago' 't4 Starting 1 second ago
t3 Failed 4 seconds ago
t2 Failed 11 seconds ago
t1 Failed 18 seconds ago
old Failed 2 hours ago'
  out=$( (wait_for_dashboard) 2>&1)
  check "stops" 1 "$?"
  check_contains "saying how often" "$out" "HivePaaS stopped as it started, 3 times"
  check_contains "and why" "$out" 'timezone is not a zone name: HP_TIMEZONE "America/NewYork"'
  check_contains "and what to do" "$out" "run the installer again with --redeploy"
  check_contains "from the newest failed task" "$(cat "$TMP/logs-args")" "--tail 40 t3"
  unset -f docker dashboard_answers sleep
}

# Failures from before the wait, or one or two in it, wait on: the database
# may not have been answering yet.
test_wait_waits_on_a_failure_or_two() {
  local out
  HIVEPAAS_WAIT_SECONDS=20
  APP_LOG=$TIMEZONE_FAILURE
  fake_app_tasks 'o1 Failed 1 hour ago
o2 Failed 1 hour ago
o3 Failed 1 hour ago' 'n1 Failed 3 seconds ago
n2 Failed 10 seconds ago
o1 Failed 1 hour ago
o2 Failed 1 hour ago
o3 Failed 1 hour ago'
  out=$( (wait_for_dashboard) 2>&1)
  check "runs out of time" 1 "$?"
  check_lacks "rather than stopping" "$out" "stopped as it started"
  unset -f docker dashboard_answers sleep
}

# On a first install the app stops as it starts until the database answers -
# its image still pulling, its files still being made: those stops are the
# database's, and are not counted however many they are.
test_wait_does_not_count_stops_before_the_database_runs() {
  local out
  HIVEPAAS_WAIT_SECONDS=20
  APP_LOG='failed to use connection dial tcp 10.0.1.5:5432: connect: connection refused'
  DB_TASKS='d1 Starting 30 seconds ago'
  fake_app_tasks '' 't4 Starting 1 second ago
t3 Failed 6 seconds ago
t2 Failed 12 seconds ago
t1 Failed 18 seconds ago'
  out=$( (wait_for_dashboard) 2>&1)
  check "runs out of time" 1 "$?"
  check_lacks "rather than stopping" "$out" "stopped as it started"
  unset DB_TASKS
  unset -f docker dashboard_answers sleep
}

test_wait_for_trusted_cert() {
  HIVEPAAS_APP_DOMAIN=hivepaas.example.com
  sleep() { :; }
  # curl answers with a trusted certificate on its third try.
  curl() {
    TRIES=$((TRIES + 1))
    case " $* " in *" -k "* | *" -fsSk "*) return 0 ;; esac
    [ "$TRIES" -ge 3 ]
  }
  TRIES=0
  wait_for_trusted_cert 60
  check "trusted once it is" 1 "$CERT_TRUSTED"
  check "asked until then" 3 "$TRIES"
  TRIES=-100
  wait_for_trusted_cert 0
  check "a limit of 0 asks once" 0 "$CERT_TRUSTED"
  check "and only once" -99 "$TRIES"
  unset -f sleep curl
}

test_ensure_self_signed_cert() {
  local before after
  mkdir -p "$TMP/ss"
  ensure_self_signed_cert "$TMP/ss" mydomain.com hivepaas.mydomain.com >/dev/null
  before=$(openssl x509 -in "$TMP/ss/self-signed.crt" -noout -fingerprint)
  ensure_self_signed_cert "$TMP/ss" mydomain.com hivepaas.mydomain.com >/dev/null
  after=$(openssl x509 -in "$TMP/ss/self-signed.crt" -noout -fingerprint)
  check_fails "made anew on every run" test "$before" = "$after"
  check_contains "for the domains of this run" "$(openssl x509 -in "$TMP/ss/self-signed.crt" -noout -text)" \
    "DNS:mydomain.com, DNS:*.mydomain.com, DNS:hivepaas.mydomain.com"
}

test_toml_secret() {
  printf '%s\n' '# rotated' 'secret = "from-the-app"' '[security]' 'secret = "not-this"' >"$TMP/a.toml"
  check "a basic string" from-the-app "$(toml_secret "$TMP/a.toml")"
  printf '%s\n' "  secret='literal'  # a comment" >"$TMP/b.toml"
  check "a literal string" literal "$(toml_secret "$TMP/b.toml")"
  printf '%s\n' '[security]' 'allow_privileged_apps = true' >"$TMP/c.toml"
  check "none" "" "$(toml_secret "$TMP/c.toml")"
}

test_secret_file() {
  local out saved=0123456789abcdef0123456789abcdef
  HIVEPAAS_DATA_DIR=$TMP/data
  mkdir -p "$HIVEPAAS_DATA_DIR"
  write_secret_file "$(secret_file)" "$saved"
  check "written" 0 "$?"
  check "readable by root alone" 600 "$(stat -c %a "$(secret_file)" 2>/dev/null || stat -f %Lp "$(secret_file)")"
  check "the secret reads back" "$saved" "$(toml_secret "$(secret_file)")"
  check_contains "the security settings, explained" "$(cat "$(secret_file)")" "# allow_privileged_apps = false"
  check_contains "the refresh opt-out, explained" "$(cat "$(secret_file)")" "# refresh_disabled = false"
  load_secret_file
  check "it is the app secret" "$saved" "$HIVEPAAS_APP_SECRET"
  out=$(HIVEPAAS_APP_SECRET=${saved}X; (load_secret_file) 2>&1)
  check "another given secret stops" 1 "$?"
  check_lacks "without printing it" "$out" "$saved"
  printf '[security]\n' >"$(secret_file)"
  out=$( (load_secret_file) 2>&1)
  check "a file without a secret stops" 1 "$?"
}

test_load_settings_runs_nothing() {
  printf '%s\n' 'HIVEPAAS_X[$(touch '"$TMP"'/ran)]=1' 'PATH=/nowhere' 'HIVEPAAS_Y=$(touch '"$TMP"'/ran2)' >"$TMP/conf"
  CONFIG_FILE=$TMP/conf
  load_settings '' 2>/dev/null
  check_fails "a key is not evaluated" test -e "$TMP/ran"
  check_fails "a value is not evaluated" test -e "$TMP/ran2"
  check "a value is taken literally" '$(touch '"$TMP"'/ran2)' "$HIVEPAAS_Y"
  check_fails "only HIVEPAAS_ settings are taken" test "$PATH" = /nowhere
}



test_confirm_and_offer() {
  ASSUME_YES=1
  check_ok "--yes confirms" confirm "Go?"
  check_fails "--yes declines an offer" offer "Upgrade?"
  ASSUME_YES=0
  out=$( (confirm "Go?") 2>&1)
  check "no terminal and no --yes stops" 1 "$?"
  check_contains "saying how to go on" "$out" "--yes"
  check_fails "no terminal declines an offer" offer "Upgrade?"
  answers '' n y ''
  check_ok "Enter confirms" confirm "Go?"
  check_fails "n does not" confirm "Go?"
  check_ok "y takes an offer" offer "Upgrade?"
  check_fails "Enter declines it" offer "Upgrade?"
}

test_print_summary_hides_secrets() {
  local out
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD=password123 HIVEPAAS_APP_DOMAIN=app.example.com
  HIVEPAAS_ROOT_DOMAIN=example.com HIVEPAAS_APP_SECRET=0123456789abcdef0123456789abcdef
  HIVEPAAS_DATA_DIR=/var/lib/hivepaas HIVEPAAS_PROJECT_DATA_DIR=/var/lib/hivepaas/project_data PUBLIC_IP=1.2.3.4
  out=$(print_summary)
  check_lacks "no password" "$out" password123
  check_lacks "no secret" "$out" 0123456789abcdef0123456789abcdef
  check_contains "the secret's end, to recognize it" "$out" "****cdef"
  check_contains "the addresses" "$out" "https://app.example.com, https://1.2.3.4"
}

test_credentials_file() {
  local file text
  HIVEPAAS_DATA_DIR=$TMP/data HIVEPAAS_APP_SECRET=the-app-secret-0123456789abcdef01 HIVEPAAS_ADMIN_PASSWORD=admin-pass-1
  HIVEPAAS_DB_PASSWORD=db-pass HIVEPAAS_REDIS_PASSWORD=redis-pass HIVEPAAS_AGENT_TOKEN=agent-token
  HIVEPAAS_JWT_SECRET=jwt-secret
  mkdir -p "$HIVEPAAS_DATA_DIR"
  file=$(credentials_file)
  check "next to hivepaas.toml" "$TMP/data/credentials.txt" "$file"
  write_credentials "$file"
  check "written" 0 "$?"
  check "readable by root alone" 600 "$(stat -c %a "$file" 2>/dev/null || stat -f %Lp "$file")"
  text=$(cat "$file")
  check_contains "it says not to share it" "$text" "do not paste it"
  check_lacks "no app secret" "$text" the-app-secret
  check_lacks "no admin password" "$text" admin-pass-1
  unset HIVEPAAS_DB_PASSWORD HIVEPAAS_REDIS_PASSWORD HIVEPAAS_AGENT_TOKEN HIVEPAAS_JWT_SECRET
  printf '%s\n' 'HIVEPAAS_DATA_DIR=/elsewhere' 'PATH=/nowhere' >>"$file"
  read_kv_file "$file" take_credential 2>/dev/null
  check "the database password reads back" db-pass "$HIVEPAAS_DB_PASSWORD"
  check "the redis password" redis-pass "$HIVEPAAS_REDIS_PASSWORD"
  check "the agent token" agent-token "$HIVEPAAS_AGENT_TOKEN"
  check "the JWT secret" jwt-secret "$HIVEPAAS_JWT_SECRET"
  check "nothing else is taken" "$TMP/data" "$HIVEPAAS_DATA_DIR"
}

test_choose_existing_db() {
  local out
  HIVEPAAS_EXISTING_DB=reset
  choose_existing_db
  check "given: reset" reset "$EXISTING_DB"
  out=$(HIVEPAAS_EXISTING_DB=maybe; (choose_existing_db) 2>&1)
  check "given something else: stops" 1 "$?"
  unset HIVEPAAS_EXISTING_DB
  EXISTING_DB=''
  out=$( (choose_existing_db) 2>&1)
  check "no terminal and nothing given: stops" 1 "$?"
  check_contains "saying what to set" "$out" "HIVEPAAS_EXISTING_DB"
  ASSUME_YES=1
  answers '' yes keep
  choose_existing_db 2>/dev/null
  check "asked until keep or reset, --yes or not" keep "$EXISTING_DB"
}

test_take_kept_credentials() {
  local out
  HIVEPAAS_DATA_DIR=$TMP/kept
  mkdir -p "$HIVEPAAS_DATA_DIR"
  out=$( (take_kept_credentials) 2>&1)
  check "no password: stops" 1 "$?"
  check_contains "saying where one comes from" "$out" "credentials.txt"
  HIVEPAAS_DB_PASSWORD=db-pass HIVEPAAS_REDIS_PASSWORD=redis-pass HIVEPAAS_AGENT_TOKEN=agent-token
  HIVEPAAS_JWT_SECRET=jwt-secret
  write_credentials "$(credentials_file)"
  unset HIVEPAAS_DB_PASSWORD HIVEPAAS_REDIS_PASSWORD HIVEPAAS_AGENT_TOKEN HIVEPAAS_JWT_SECRET
  out=$( (take_kept_credentials) 2>&1)
  check "no hivepaas.toml: stops" 1 "$?"
  check_contains "naming it" "$out" "hivepaas.toml"
  write_secret_file "$(secret_file)" 0123456789abcdef0123456789abcdef
  take_kept_credentials
  check "the password from credentials.txt" db-pass "$HIVEPAAS_DB_PASSWORD"
  check "the JWT secret too, so sessions last" jwt-secret "$HIVEPAAS_JWT_SECRET"
  HIVEPAAS_DB_PASSWORD=given-pass
  take_kept_credentials
  check "a given password wins" given-pass "$HIVEPAAS_DB_PASSWORD"
}

# --------------------------------------------------------------------- Host

test_read_os_release() {
  printf '%s\n' 'PRETTY_NAME="Linux Mint 22.1"' 'NAME="Linux Mint"' 'ID=linuxmint' 'ID_LIKE="ubuntu debian"' \
    'VERSION_CODENAME=xia' 'UBUNTU_CODENAME=noble' >"$TMP/os-release"
  read_os_release "$TMP/os-release"
  check "id" linuxmint "$OS_ID"
  check "id like" "ubuntu debian" "$OS_ID_LIKE"
  check "name" "Linux Mint 22.1" "$OS_NAME"
  check "ubuntu codename" noble "$OS_UBUNTU_CODENAME"
  printf 'ID="opensuse-leap"\nID_LIKE="suse opensuse"\n' >"$TMP/os-release2"
  OS_NAME=''
  read_os_release "$TMP/os-release2"
  check "a name falls back to the id" opensuse-leap "$OS_NAME"
}

test_package_manager_of() {
  check "ubuntu" apt "$(package_manager_of ubuntu '')"
  check "mint" apt "$(package_manager_of linuxmint 'ubuntu debian')"
  check "kali" apt "$(package_manager_of kali debian)"
  check "rocky" dnf "$(package_manager_of rocky 'rhel centos fedora')"
  check "oracle" dnf "$(package_manager_of ol fedora)"
  check "amazon" dnf "$(package_manager_of amzn fedora)"
  check "leap" zypper "$(package_manager_of opensuse-leap 'suse opensuse')"
  check "sles" zypper "$(package_manager_of sles suse)"
  check "arch" pacman "$(package_manager_of arch '')"
  check "endeavour" pacman "$(package_manager_of endeavouros arch)"
  check "alpine" apk "$(package_manager_of alpine '')"
  check_fails "gentoo" package_manager_of gentoo ''
  check_fails "nixos" package_manager_of nixos ''
}

test_docker_install_method() {
  local id
  for id in ubuntu debian raspbian fedora centos rhel; do
    check "$id" getdocker "$(docker_install_method "$id" '')"
  done
  check "rocky" dnf-rhel "$(docker_install_method rocky 'rhel centos fedora')"
  check "alma" dnf-rhel "$(docker_install_method almalinux 'rhel centos fedora')"
  check "oracle" dnf-rhel "$(docker_install_method ol fedora)"
  check "amazon" dnf-rhel "$(docker_install_method amzn fedora)"
  check "mint" apt-repo "$(docker_install_method linuxmint 'ubuntu debian')"
  check "kali" apt-repo "$(docker_install_method kali debian)"
  check "tumbleweed" zypper "$(docker_install_method opensuse-tumbleweed 'opensuse suse')"
  check "sles" zypper "$(docker_install_method sles suse)"
  check "arch" pacman "$(docker_install_method arch '')"
  check "manjaro" pacman "$(docker_install_method manjaro arch)"
  check "alpine" apk "$(docker_install_method alpine '')"
  check_fails "gentoo" docker_install_method gentoo ''
}

test_daemon_json_without_selinux() {
  local f=$TMP/daemon.json
  printf '{"log-driver": "json-file", "selinux-enabled": true}\n' >"$f"
  check "its settings kept, SELinux off" '{"log-driver":"json-file","selinux-enabled":false}' \
    "$(daemon_json_without_selinux "$f" | jq -c .)"
  : >"$f"
  check "an empty file" '{"selinux-enabled":false}' "$(daemon_json_without_selinux "$f" | jq -c .)"
  check "no file" '{"selinux-enabled":false}' "$(daemon_json_without_selinux "$TMP/none.json" | jq -c .)"
  printf 'not json' >"$f"
  check_fails "a file that is no JSON" daemon_json_without_selinux "$f"
}

test_ensure_docker_selinux_off() {
  local labels=1 restarts=0 out
  DOCKER_DAEMON_JSON=$TMP/docker/daemon.json
  docker() {
    if [ "$labels" = 1 ]; then printf '["name=seccomp","name=selinux"]'; else printf '["name=seccomp"]'; fi
  }
  service_restart() {
    restarts=$((restarts + 1))
    labels=0
  }
  wait_for_docker() { :; }
  out=$(ensure_docker_selinux_off 2>&1)
  ensure_docker_selinux_off >/dev/null 2>&1
  check "turned off in daemon.json" '{"selinux-enabled":false}' "$(jq -c . "$DOCKER_DAEMON_JSON")"
  check "and Docker restarted" 1 "$restarts"
  check_contains "with a warning" "$out" "which HivePaaS's services cannot run in"
  restarts=0
  ensure_docker_selinux_off >/dev/null 2>&1
  check "nothing to do the next time" 0 "$restarts"
}

test_kernel_modules_gone() {
  local gone
  uname() { printf '6.17.1-arch1-1'; }
  MODULES_DIR=$TMP/modules
  mkdir -p "$MODULES_DIR/6.17.2-arch1-1"
  gone=no
  if kernel_modules_gone; then gone=yes; fi
  check "an upgrade took the running kernel's away" yes "$gone"
  mkdir -p "$MODULES_DIR/6.17.1-arch1-1"
  gone=no
  if kernel_modules_gone; then gone=yes; fi
  check "the running kernel's are there" no "$gone"
}

test_install_running_kernel_modules() {
  local calls=$TMP/kernel-modules-calls installed=0 dnf_status=0
  uname() { printf '6.12.0-211.16.1.el10_2.x86_64'; }
  rpm() { [ "$installed" = 1 ]; }
  dnf() {
    printf 'dnf %s\n' "$*" >>"$calls"
    return "$dnf_status"
  }
  : >"$calls"
  install_running_kernel_modules
  check "the running kernel's, when missing" \
    "dnf install -y -q kernel-modules-extra-6.12.0-211.16.1.el10_2.x86_64" "$(cat "$calls")"
  installed=1
  : >"$calls"
  install_running_kernel_modules
  check "nothing, when there" "" "$(cat "$calls")"
  installed=0 dnf_status=1
  check_ok "a distribution without the package goes on" install_running_kernel_modules
}

test_earlyoom_config() {
  local conf
  check "apt" /etc/default/earlyoom "$(earlyoom_config_file apt)"
  check "dnf" /etc/default/earlyoom "$(earlyoom_config_file dnf)"
  check "pacman" /etc/default/earlyoom "$(earlyoom_config_file pacman)"
  check "zypper" /etc/sysconfig/earlyoom "$(earlyoom_config_file zypper)"
  check "apk" /etc/conf.d/earlyoom "$(earlyoom_config_file apk)"
  check "systemd arguments" "EARLYOOM_ARGS=\"-m 5 -s 20 -r 3600 --avoid $EARLYOOM_AVOID\"" "$(earlyoom_config apt)"
  check_fails "the regex has no whitespace for systemd to split on" matches "$EARLYOOM_AVOID" '[[:space:]]'
  conf=$(earlyoom_config apk)
  check_contains "openrc memory" "$conf" "mem_min_percent=5"
  check_contains "openrc avoid" "$conf" "avoid_cmds='^(hivepaas|"
}

# ------------------------------------------------------------------- Deploy

test_write_self_signed_cert() {
  local text
  mkdir -p "$TMP/certs"
  write_self_signed_cert "$TMP/certs" mydomain.com hivepaas.dev.mydomain.com
  check "written" 0 "$?"
  text=$(openssl x509 -in "$TMP/certs/self-signed.crt" -noout -text)
  # The subject in one spelling: -text writes "CN = x" on OpenSSL 3.0 and
  # "CN=x" on later ones and LibreSSL.
  check_contains "common name" \
    "$(openssl x509 -in "$TMP/certs/self-signed.crt" -noout -subject -nameopt RFC2253)" "CN=mydomain.com"
  check_contains "names" "$text" "DNS:mydomain.com, DNS:*.mydomain.com, DNS:hivepaas.dev.mydomain.com"
  check_contains "an EC P-256 key" "$text" "prime256v1"
  check "the key is root's alone" 600 "$(stat -c %a "$TMP/certs/self-signed.key" 2>/dev/null ||
    stat -f %Lp "$TMP/certs/self-signed.key")"
  write_self_signed_cert "$TMP/certs" mydomain.com mydomain.com
  text=$(openssl x509 -in "$TMP/certs/self-signed.crt" -noout -text)
  check_contains "the app on the root domain is named once" "$text" "DNS:mydomain.com, DNS:*.mydomain.com"$'\n'
}

test_take_db_volume() {
  HP_DB_VOLUME='' HP_DB_MAJOR=''
  printf '%s\n' HP_DB_VOLUME=hivepaas_db_19 HP_DB_MAJOR=19 >"$TMP/db-volume.env"
  read_kv_file "$TMP/db-volume.env" take_db_volume
  check "volume" hivepaas_db_19 "$HP_DB_VOLUME"
  check "major" 19 "$HP_DB_MAJOR"
  HP_DB_VOLUME='' HP_DB_MAJOR=''
  printf '%s\n' 'HP_DB_VOLUME=x;rm -rf /' HP_DB_MAJOR=abc 'PATH=/nowhere' >"$TMP/db-volume.env"
  read_kv_file "$TMP/db-volume.env" take_db_volume
  check "a volume name that is not one is ignored" "" "$HP_DB_VOLUME"
  check "a major that is not a number is ignored" "" "$HP_DB_MAJOR"
  check_fails "nothing else is taken" test "$PATH" = /nowhere
}

# stack_variables: the ${VAR}s the stack files interpolate - not those in
# comments, nor the $${VAR}s escaped for the container's shell.
stack_variables() {
  cat "$HERE/hivepaas.yaml" "$HERE/hivepaas.first-boot.yaml" | grep -v '^[[:space:]]*#' |
    grep -oE '(^|[^$])\$\{[A-Z_]+' | sed 's/.*\${//' | sort -u
}

test_deploy_exports_every_stack_variable() {
  local var body
  body=$(declare -f deploy_stack)
  for var in $(stack_variables); do
    check_contains "deploy_stack exports $var" "$body" "$var"
  done
  check_ok "the stack files were read" test "$(stack_variables | wc -l)" -ge 18
}

test_port_taken() {
  local port pid
  check_fails "a closed port is free" port_taken 1
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'skip test_port_taken: no python3\n'
    return 0
  fi
  python3 -c 'import socket, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1)
print(s.getsockname()[1], flush=True); time.sleep(20)' >"$TMP/port" &
  pid=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -s "$TMP/port" ]; then break; fi
    sleep 0.2
  done
  port=$(cat "$TMP/port")
  check_ok "a port something listens on is taken" port_taken "$port"
  kill "$pid" 2>/dev/null
}

# --------------------------------------------------------------------- Main

test_parse_args() {
  parse_args --yes --config /tmp/a.conf --redeploy
  check "--yes" 1 "$ASSUME_YES"
  check "--config" /tmp/a.conf "$CONFIG_FILE"
  check "--redeploy" 1 "$REDEPLOY"
  parse_args --config=/tmp/b.conf -y
  check "--config=" /tmp/b.conf "$CONFIG_FILE"
  out=$( (parse_args --config) 2>&1)
  check "--config without a file stops" 1 "$?"
  out=$( (parse_args --nope) 2>&1)
  check "an unknown option stops" 1 "$?"
  check_contains "naming it" "$out" --nope
}

test_help() {
  local out key
  out=$(bash "$HERE/install.sh" --help)
  check "--help exits 0" 0 "$?"
  check_contains "usage" "$out" "Usage: install.sh"
  check_contains "the settings file to fill in" "$out" "deployment/release/install.env"
  # The settings file of the release the installer came with: the repository's
  # copy reads main, a release's installer its own tag.
  check_contains "the settings file of main, unbaked" "$out" "/hivepaas/main/deployment/release/install.env"
  out=$(HIVEPAAS_INSTALL_REF=v9.9.9 bash "$HERE/install.sh" --help)
  check_contains "the settings file of the installer's release" "$out" \
    "/hivepaas/v9.9.9/deployment/release/install.env"
  out=$(bash "$HERE/install.sh" --help)
  check_contains "the choice over an earlier database" "$out" "HIVEPAAS_EXISTING_DB"
  for key in ADMIN_EMAIL ADMIN_PASSWORD APP_DOMAIN ROOT_DOMAIN APP_SECRET DATA_DIR PROJECT_DATA_DIR CHANNEL \
    SWAP SWAP_SIZE_MB EARLYOOM UPGRADE_DOCKER AGENT_IMAGE RELEASE_BRANCH INSTALL_REF CERT_WAIT_SECONDS; do
    check_contains "--help lists HIVEPAAS_$key" "$out" "HIVEPAAS_$key"
  done
}

test_refuses_without_root() {
  local out
  if [ "$(id -u)" -eq 0 ]; then
    printf 'skip test_refuses_without_root: running as root\n'
    return 0
  fi
  out=$(HIVEPAAS_TTY=/dev/null bash "$HERE/install.sh" 2>&1)
  check "stops" 1 "$?"
  check_contains "saying why" "$out" "as root"
}

test_install_env_template() {
  local file="$HERE/install.env" out key
  COLLECTED=''
  out=$(read_kv_file "$file" collect 2>&1)
  check "it reads without a warning" "" "$out"
  read_kv_file "$file" collect
  check "the required settings, to fill in" "HIVEPAAS_ADMIN_EMAIL=|HIVEPAAS_ADMIN_PASSWORD=|HIVEPAAS_APP_DOMAIN=|" \
    "$COLLECTED"
  # The settings an install uses; those for trying a release are the help's alone.
  for key in $(usage | sed -n '/^Settings/,/^$/p' | grep -oE 'HIVEPAAS_[A-Z_]+' | sort -u); do
    check_contains "it explains $key" "$(cat "$file")" "$key"
  done
}

test_log_lines() {
  LOG_FILE=$TMP/run.log C_GREEN=$'\033[32m' C_RESET=$'\033[0m'
  info "an info" >/dev/null
  ok "an ok" >/dev/null
  warn "a warning" 2>/dev/null
  step "A step" >/dev/null
  check "plain lines" "  an info|  ok: an ok|  !: a warning|[1/9] A step|" "$(tr '\n' '|' <"$LOG_FILE")"
  LOG_FILE=''
  info "not logged" >/dev/null
  check "no log without a file" 4 "$(wc -l <"$TMP/run.log" | tr -d ' ')"
}

test_save_log() {
  LOG_FILE=$TMP/run.log
  printf '  a line\n' >"$LOG_FILE"
  HIVEPAAS_DATA_DIR=$TMP/nowhere
  save_log
  check_fails "no data directory, no log" test -e "$TMP/nowhere/install.log"
  HIVEPAAS_DATA_DIR=$TMP/data
  mkdir -p "$HIVEPAAS_DATA_DIR"
  save_log
  save_log
  check "appended once a run, under a header" 2 "$(grep -c '^=== install.sh, ' "$TMP/data/install.log")"
  check_contains "with the run's lines" "$(cat "$TMP/data/install.log")" "  a line"
  check "readable by root alone" 600 "$(stat -c %a "$TMP/data/install.log" 2>/dev/null ||
    stat -f %Lp "$TMP/data/install.log")"
}

test_install_ref() {
  check "a development copy reads main" main "$(install_ref)"
  HIVEPAAS_INSTALL_REF=v9.9.9
  check "the setting wins" v9.9.9 "$(install_ref)"
}

test_bake_install_ref() {
  local baked="$TMP/install.baked.sh"
  check_ok "a release tag is written in" \
    "$HERE/../../scripts/release/bake-install-ref.sh" "$HERE/install.sh" "$baked" v1.0.0-beta1
  check "the installer reads the tag" v1.0.0-beta1 \
    "$(HIVEPAAS_INSTALL_LIB=1 bash -c '. "$1"; install_ref' _ "$baked")"
  check_fails "not a release tag" \
    "$HERE/../../scripts/release/bake-install-ref.sh" "$HERE/install.sh" "$TMP/x.sh" 'main; rm -rf /'
  printf '#!/usr/bin/env bash\n' >"$TMP/no-default.sh"
  check_fails "an installer without the default line" \
    "$HERE/../../scripts/release/bake-install-ref.sh" "$TMP/no-default.sh" "$TMP/y.sh" v1.0.0
}

# A stand-in for `docker network inspect ingress`: the sandboxes it lists, or no
# ingress network at all when INGRESS_MISSING is set.
fake_ingress() {
  # shellcheck disable=SC2317,SC2329 # install.sh's ingress_ready calls it
  docker() {
    [ "$1 $2 $3" = "network inspect ingress" ] || return 1
    [ -z "${INGRESS_MISSING:-}" ] || return 1
    printf '%s' "${INGRESS_CONTAINERS:-}"
  }
}

test_ingress_ready_once_the_node_set_it_up() {
  fake_ingress
  INGRESS_CONTAINERS='ingress-sbox '
  check_ok "the node's ingress sandbox is there" ingress_ready 1
}

test_ingress_not_ready_when_the_node_could_not_set_it_up() {
  fake_ingress
  INGRESS_CONTAINERS=''
  check_fails "no ingress sandbox" ingress_ready 1
}

test_no_ingress_network_is_nothing_to_wait_for() {
  fake_ingress
  INGRESS_MISSING=1
  check_ok "a swarm whose ingress network was removed" ingress_ready 1
}

# A stand-in for the docker calls local_pool_clash makes: daemon.json's pools in
# LOCAL_POOLS, and the bridge networks in NETWORKS as id=subnet[,subnet].
fake_local_networks() {
  # shellcheck disable=SC2329 # install.sh's local_pool_clash calls it
  docker() {
    local net
    case "$1 $2" in
      "info --format") printf '%s' "${LOCAL_POOLS:-}" ;;
      "network ls")
        for net in ${NETWORKS:-}; do printf '%s\n' "${net%%=*}"; done
        ;;
      "network inspect")
        for net in ${NETWORKS:-}; do
          if [ "${net%%=*}" = "$3" ]; then printf '%s ' "$(printf '%s' "${net#*=}" | tr ',' ' ')"; fi
        done
        ;;
      *) return 1 ;;
    esac
  }
}

test_local_pools_inside_the_swarms_clash() {
  fake_local_networks
  LOCAL_POOLS='10.0.0.0/8 ' NETWORKS='b1=10.0.0.0/24'
  check "daemon.json's pool in 10.0.0.0/8" 10.0.0.0/8 "$(local_pool_clash 10.0.0.0/8)"
}

test_a_bridge_inside_the_swarms_pool_clashes() {
  fake_local_networks
  NETWORKS='b1=172.17.0.0/16 b2=10.0.5.0/24,fd00::/64'
  check "a bridge given 10.0.5.0/24" 10.0.5.0/24 "$(local_pool_clash 10.0.0.0/8)"
}

test_docker_defaults_do_not_clash() {
  fake_local_networks
  NETWORKS='b1=172.17.0.0/16 b2=172.18.0.0/16,fd00::/64'
  check_fails "172.17/16 and 172.18/16 beside 10.0.0.0/8" local_pool_clash 10.0.0.0/8
}

test_a_swarm_on_another_pool_does_not_clash() {
  fake_local_networks
  LOCAL_POOLS='10.0.0.0/8 ' NETWORKS='b1=10.0.0.0/24'
  check_fails "a swarm on 172.30.0.0/16" local_pool_clash 172.30.0.0/16
}

# fake_proc TTY TPGID PARENT VERSION [COMM]: process 100, of process group 100,
# on terminal TTY whose foreground group is TPGID; its parent, 99, runs the
# program PARENT, which answers --version with VERSION.
fake_proc() {
  PROC_DIR=$TMP/proc
  rm -rf "$PROC_DIR" "${TMP:?}/bin"
  mkdir -p "$PROC_DIR/100" "$PROC_DIR/99" "$TMP/bin"
  printf '100 (%s) S 99 100 100 %s %s 4194560 0 0\n' "${5:-bash}" "$1" "$2" >"$PROC_DIR/100/stat"
  printf '%s\n' "$4" >"$TMP/bin/version"
  printf '#!/bin/sh\ncat "%s"\n' "$TMP/bin/version" >"$TMP/bin/$3"
  chmod +x "$TMP/bin/$3"
  ln -s "$TMP/bin/$3" "$PROC_DIR/99/exe"
}

test_sudo_rs_stuck() {
  fake_proc 34823 262739 sudo 'sudo-rs 0.2.13-0ubuntu1.2'
  check "curl | sudo bash, Ubuntu 26.04's sudo-rs" 0.2.13-0ubuntu1.2 "$(sudo_rs_stuck 100)"
  fake_proc 34823 262739 sudo-rs 'sudo-rs 0.2.12'
  check "a sudo-rs installed as sudo-rs" 0.2.12 "$(sudo_rs_stuck 100)"
  fake_proc 34823 262739 sudo 'sudo-rs 0.2.13' 'ba) sh'
  check "a command's name with a parenthesis" 0.2.13 "$(sudo_rs_stuck 100)"
}

test_sudo_rs_not_stuck() {
  fake_proc 34823 100 sudo 'sudo-rs 0.2.13'
  check_fails "in the terminal's foreground: sudo bash install.sh" sudo_rs_stuck 100
  fake_proc 0 -1 sudo 'sudo-rs 0.2.13'
  check_fails "no terminal" sudo_rs_stuck 100
  fake_proc 34823 262739 sudo 'sudo-rs 0.2.14'
  check_fails "sudo-rs 0.2.14 continues the group" sudo_rs_stuck 100
  fake_proc 34823 262739 sudo 'Sudo version 1.9.17p2'
  check_fails "the sudo of sudo.ws" sudo_rs_stuck 100
  fake_proc 34823 262739 bash 'sudo-rs 0.2.13'
  check_fails "a parent that is not sudo" sudo_rs_stuck 100
  check_fails "a process that is gone" sudo_rs_stuck 101
}

test_service_update_tries_again_out_of_sequence() {
  local out
  sleep() { :; }
  # docker fails with UPDATE_ERROR until its UPDATE_OK-th call.
  docker() {
    local n
    n=$(($(cat "$TMP/update-calls") + 1))
    printf '%s' "$n" >"$TMP/update-calls"
    printf '%s\n' "$*" >"$TMP/update-args"
    if [ "$n" -lt "$UPDATE_OK" ]; then
      printf 'Error response from daemon: %s\n' "$UPDATE_ERROR" >&2
      return 1
    fi
  }
  printf '0' >"$TMP/update-calls"
  UPDATE_OK=3 UPDATE_ERROR='rpc error: code = Unknown desc = update out of sequence'
  check_ok "taken the third time" service_update hivepaas_db --detach --oom-score-adj -500
  check "after two out of sequence" 3 "$(cat "$TMP/update-calls")"
  check "the arguments, then the service" "service update --detach --oom-score-adj -500 hivepaas_db" \
    "$(cat "$TMP/update-args")"
  printf '0' >"$TMP/update-calls"
  HIVEPAAS_UPDATE_TRIES=2
  check_fails "not for ever" service_update hivepaas_db --detach
  printf '0' >"$TMP/update-calls"
  UPDATE_ERROR='no such service'
  if out=$(service_update hivepaas_db --detach 2>&1); then record fail; else record pass; fi
  check "another error is shown at once" "Error response from daemon: no such service" "$out"
  check "and not tried again" 1 "$(cat "$TMP/update-calls")"
}

# -------------------------------------------------------------------- Reset

# A stand-in for docker's listings: each `ls`/`ps` answers what DOCKER_LS_<kind>
# holds for the filter it is given, or every line when it has none.
fake_docker_listing() {
  docker() {
    local kind=$1 filter='' lines
    shift
    while [ $# -gt 0 ]; do
      if [ "$1" = --filter ]; then filter=$2; fi
      shift
    done
    case "$kind" in
      service) lines=${DOCKER_LS_service:-} ;;
      ps) lines=${DOCKER_LS_container:-} ;;
      config) lines=${DOCKER_LS_config:-} ;;
      secret) lines=${DOCKER_LS_secret:-} ;;
      network) lines=${DOCKER_LS_network:-} ;;
      volume) lines=${DOCKER_LS_volume:-} ;;
    esac
    if [ -n "$filter" ]; then lines=$(printf '%s' "$lines" | grep -F "[$filter]"); fi
    printf '%s\n' "$lines" | cut -d' ' -f1-3 | grep . || true
  }
}

test_reset_objects() {
  fake_docker_listing
  DOCKER_LS_service='service s1 shop_web [label=hivepaas.app.info]
service s2 hivepaas_app [label=hivepaas.app.info]
service s3 hivepaas-svc-ab12 [label=hivepaas.system.temp]
'
  DOCKER_LS_container='container c1 hivepaas-obi [label=hivepaas.component]
container c2 buildx_buildkit_hivepaas_builder0 [name=^buildx_buildkit_hivepaas_builder]
'
  DOCKER_LS_config='config g1 shop_mount_env_0_ab [label=hivepaas.settingMount.entry]
'
  DOCKER_LS_network='network n1 shop_prod_net [label=hivepaas.project.id]
network n2 hivepaas_net
network n3 hivepaas_netx
network n4 someone_else
'
  DOCKER_LS_volume='volume 01M49ULID 01M49ULID [label=hivepaas.volume.name]
volume hivepaas_db hivepaas_db
volume hivepaas_db_18 hivepaas_db_18
volume hivepaas_dbx hivepaas_dbx
volume buildx_buildkit_hivepaas_builder0_state buildx_buildkit_hivepaas_builder0_state
'
  check "every kind, services first, and only HivePaaS's by name" \
    "service s1 shop_web
service s2 hivepaas_app
service s3 hivepaas-svc-ab12
container c1 hivepaas-obi
container c2 buildx_buildkit_hivepaas_builder0
config g1 shop_mount_env_0_ab
network n1 shop_prod_net
network n2 hivepaas_net
volume 01M49ULID 01M49ULID
volume buildx_buildkit_hivepaas_builder0_state buildx_buildkit_hivepaas_builder0_state
volume hivepaas_db hivepaas_db
volume hivepaas_db_18 hivepaas_db_18" "$(reset_objects)"
}

test_reset_dirs() {
  local data=$TMP/reset-dirs/data
  service_env() { printf '%s' "${SERVICE_ENV:-}"; }
  # The tests' directories are under /tmp, which valid_data_dir refuses.
  valid_data_dir() { [ "$1" != / ] && [ "$1" != /etc ]; }
  mkdir -p "$data/project_data" "$TMP/reset-dirs/projects"
  check "nothing of HivePaaS's in it" "" "$(HIVEPAAS_DATA_DIR=$data reset_dirs)"
  : >"$data/hivepaas.toml"
  check "the projects' directory inside it goes with it" "$data" "$(HIVEPAAS_DATA_DIR=$data reset_dirs)"
  check "and one outside it, besides" "$data
$TMP/reset-dirs/projects" "$(HIVEPAAS_DATA_DIR=$data HIVEPAAS_PROJECT_DATA_DIR=$TMP/reset-dirs/projects/ reset_dirs)"
  check "as the app's service says" "$data
$TMP/reset-dirs/projects" "$(SERVICE_ENV="HP_ENV=beta
HP_STORAGE_HOST_DIR=$data
HP_STORAGE_PROJECT_DATA_HOST_DIR=$TMP/reset-dirs/projects" reset_dirs)"
  check "a projects' directory that is not there" "$data" \
    "$(HIVEPAAS_DATA_DIR=$data HIVEPAAS_PROJECT_DATA_DIR=$TMP/reset-dirs/none reset_dirs)"
}

test_reset_dirs_never_a_system_dir() {
  service_env() { :; }
  hivepaas_data_dir() { return 0; }
  check "not the root" "" "$(HIVEPAAS_DATA_DIR=/ reset_dirs)"
  check "not /etc" "" "$(HIVEPAAS_DATA_DIR=/etc reset_dirs)"
  check "not /var" "" "$(HIVEPAAS_DATA_DIR=/var/ reset_dirs)"
  check "not /home" "" "$(HIVEPAAS_DATA_DIR=/home reset_dirs)"
}

test_describe_reset() {
  local out
  out=$(describe_reset "service 1 a
service 2 b
service 3 c
service 4 d
service 5 e
service 6 f
service 7 g
volume v hivepaas_db" "/var/lib/hivepaas
/data/projects")
  check_contains "services, the first five" "$out" "services (7): a b c d e and 2 more"
  check_contains "volumes" "$out" "volumes (1): hivepaas_db"
  check_contains "the app data directory" "$out" "the directory /var/lib/hivepaas, and all in it"
  check_contains "the projects' directory" "$out" "the directory /data/projects, and all in it"
  check_lacks "no kind it has none of" "$out" "networks"
}

# reset_stubs: a reset that records what it was given, over a HivePaaS found.
reset_stubs() {
  docker_answers() { return 0; }
  reset_objects() { printf 'service s1 hivepaas_app\n'; }
  reset_dirs() { printf '/var/lib/hivepaas\n'; }
  reset_install() { printf '%s|%s\n' "$1" "$2" >"$TMP/reset-install"; }
  restart_installer() { printf 'restarted\n' >"$TMP/restart"; }
  rm -f "$TMP/reset-install" "$TMP/restart"
  # The test's own subshell is where the installer runs.
  RESET_SUBSHELL=$BASH_SUBSHELL RESET_OFFERED=0
}

test_offer_reset_typed() {
  reset_stubs
  answers y reset
  offer_reset >/dev/null 2>&1
  check "reset what was found" "service s1 hivepaas_app|/var/lib/hivepaas" "$(cat "$TMP/reset-install" 2>/dev/null)"
  check "then started again" restarted "$(cat "$TMP/restart" 2>/dev/null)"
}

test_offer_reset_not_typed() {
  reset_stubs
  answers y yes
  offer_reset >/dev/null 2>&1
  check_fails "a y is not the word" test -f "$TMP/reset-install"
  reset_stubs
  answers ''
  offer_reset >/dev/null 2>&1
  check_fails "no is the default" test -f "$TMP/reset-install"
}

test_offer_reset_not_offered() {
  reset_stubs
  answers y reset
  ASSUME_YES=1
  offer_reset >"$TMP/offer-out" 2>&1
  check "--yes never takes it" "" "$(cat "$TMP/offer-out")"
  reset_stubs
  ASSUME_YES=0 HAVE_TTY=0
  offer_reset >"$TMP/offer-out" 2>&1
  check "nor a run without a terminal" "" "$(cat "$TMP/offer-out")"
  reset_stubs
  answers y reset
  RESET_OFFERED=1
  offer_reset >/dev/null 2>&1
  check_fails "nor a second time" test -f "$TMP/reset-install"
  reset_stubs
  answers y reset
  reset_objects() { :; }
  reset_dirs() { :; }
  offer_reset >"$TMP/offer-out" 2>&1
  check "nor where nothing of HivePaaS is" "" "$(cat "$TMP/offer-out")"
  reset_stubs
  answers y reset
  docker_answers() { return 1; }
  offer_reset >/dev/null 2>&1
  check_fails "nor without Docker" test -f "$TMP/reset-install"
  reset_stubs
  answers y reset
  (offer_reset >/dev/null 2>&1)
  check_fails "nor in a subshell, whose caller offers it" test -f "$TMP/reset-install"
}

# ------------------------------------------------------- macOS and WSL

test_wsl_version() {
  check "WSL 2" 2 "$(wsl_version 6.6.87.2-microsoft-standard-WSL2)"
  check "WSL 2, an older kernel" 2 "$(wsl_version 5.15.167.4-microsoft-standard-WSL2)"
  check "WSL 2, a kernel of one's own" 2 "$(wsl_version 6.6.0-custom-WSL2)"
  check "WSL 1" 1 "$(wsl_version 4.4.0-19041-Microsoft)"
  check "Linux" "" "$(wsl_version 6.17.1-arch1-1)"
  check "nothing read" "" "$(wsl_version '')"
}

test_detect_platform() {
  PROC_DIR=$TMP/proc-platform
  mkdir -p "$PROC_DIR/sys/kernel"
  printf '6.6.87.2-microsoft-standard-WSL2\n' >"$PROC_DIR/sys/kernel/osrelease"
  uname() { printf 'Linux'; }
  detect_platform
  check "WSL 2: linux" linux "$HOST_OS"
  check "and WSL 2" 2 "$WSL"
  check_ok "a trial host" trial_host
  check "which defaults the app domain" hivepaas.localhost "$(default_app_domain)"
  check "and is installed with sudo" "sudo bash install.sh" "$(install_command)"
  printf '6.17.1-arch1-1\n' >"$PROC_DIR/sys/kernel/osrelease"
  detect_platform
  check "Linux: no WSL" "" "$WSL"
  check_fails "not a trial host" trial_host
  check "no default app domain" "" "$(default_app_domain)"
  uname() { printf 'Darwin'; }
  detect_platform
  check "macOS" macos "$HOST_OS"
  check "never WSL" "" "$WSL"
  check_ok "a trial host" trial_host
  check "installed as the user" "bash install.sh" "$(install_command)"
  uname() { printf 'FreeBSD'; }
  detect_platform
  check "another, named" FreeBSD "$HOST_OS"
}

test_preflight_refuses() {
  local out
  HOST_OS=FreeBSD
  out=$( (preflight) 2>&1)
  check "another OS stops" 1 "$?"
  check_contains "and says where it installs" "$out" "on macOS to try it out; this is FreeBSD"
  HOST_OS=linux WSL=1
  out=$( (preflight) 2>&1)
  check "WSL 1 stops" 1 "$?"
  check_contains "and says what to do" "$out" "wsl --set-version"
}

test_preflight_wsl() {
  local out
  WSL=2
  has_systemd() { return 1; }
  docker_answers() { return 1; }
  out=$( (preflight_wsl) 2>&1)
  check "no systemd and no Docker stops" 1 "$?"
  check_contains "and says how to turn it on" "$out" "systemd=true"
  docker_answers() { return 0; }
  out=$( (preflight_wsl) 2>&1)
  check "a Docker running without systemd goes on" 0 "$?"
  has_systemd() { return 0; }
  docker_answers() { return 1; }
  out=$( (preflight_wsl) 2>&1)
  check "systemd goes on" 0 "$?"
  check_contains "and says it is for trying out" "$out" "to try it out, not to serve apps"
  check_contains "and how others reach it" "$out" "networkingMode=mirrored"
}

test_preflight_macos() {
  local out
  HOST_OS=macos
  id() { printf '0'; }
  out=$( (preflight) 2>&1)
  check "macOS as root stops" 1 "$?"
  check_contains "and says to run it as oneself" "$out" "without sudo"
  id() { printf '501'; }
  sw_vers() { printf '26.1'; }
  out=$( (preflight) 2>&1)
  check "as the user goes on" 0 "$?"
  check_contains "naming macOS" "$out" "macOS 26.1"
}

test_refuse_docker_desktop_wsl() {
  local out
  docker() { printf 'Docker Desktop'; }
  WSL=''
  (refuse_docker_desktop_wsl)
  check "outside WSL: left alone" 0 "$?"
  WSL=2
  out=$( (refuse_docker_desktop_wsl) 2>&1)
  check "Docker Desktop's in WSL stops" 1 "$?"
  check_contains "and says what to turn off" "$out" "WSL integration"
  docker() { printf 'Ubuntu 24.04.3 LTS'; }
  (refuse_docker_desktop_wsl)
  check "Docker Engine in WSL goes on" 0 "$?"
}

test_docker_runtime() {
  check "Docker Desktop" "Docker Desktop" "$(docker_runtime 'Docker Desktop|docker-desktop')"
  check "OrbStack" OrbStack "$(docker_runtime 'OrbStack|orbstack')"
  check "OrbStack, by its VM's name" OrbStack "$(docker_runtime 'Ubuntu 24.04|orbstack')"
  check "Colima" Colima "$(docker_runtime 'Ubuntu 24.04.2 LTS|colima')"
  check "a Colima profile" Colima "$(docker_runtime 'Ubuntu 24.04.2 LTS|colima-work')"
  check "another" Docker "$(docker_runtime 'Ubuntu 24.04.2 LTS|builder')"
}

test_check_vm_resources() {
  local out
  DOCKER_RUNTIME='Docker Desktop'
  docker() { printf '2 4102029312\n'; }
  out=$(check_vm_resources 2>&1)
  check_contains "the VM's CPUs" "$out" "Docker's VM has 2 CPU(s); 4 or more are recommended."
  check_contains "the VM's memory" "$out" "Docker's VM has 3.8 GB of memory"
  check_contains "and where to give it more" "$out" "Docker Desktop's settings give it more."
  docker() { printf '8 16766976000\n'; }
  check "enough says nothing" "" "$(check_vm_resources 2>&1)"
  docker() { return 1; }
  check "unread says nothing" "" "$(check_vm_resources 2>&1)"
}

test_valid_data_dir_macos() {
  local d
  HOST_OS=macos
  for d in /Users/me/.hivepaas /Users/me/hivepaas/data /Volumes/Data/hivepaas; do
    check_ok "macOS data dir $d" valid_data_dir "$d"
  done
  for d in /var/lib/hivepaas /opt/hivepaas /Users /Users/me /Users/me/ /Volumes/Data /private/var/hp \
    "/Users/me/Application Support/hp"; do
    check_fails "macOS data dir '$d'" valid_data_dir "$d"
  done
  check_contains "and says where it goes" "$(data_dir_error)" "inside your home directory"
}

test_default_data_dir() {
  check "Linux" /var/lib/hivepaas "$(default_data_dir)"
  HOST_OS=macos HOME=/Users/me/
  check "macOS: in the home directory" /Users/me/.hivepaas "$(default_data_dir)"
}

test_ask_questions_silent_macos() {
  HOST_OS=macos HOME=/Users/me
  HIVEPAAS_ADMIN_EMAIL=you@example.com HIVEPAAS_ADMIN_PASSWORD=password123
  ask_questions
  check "app domain, under localhost" hivepaas.localhost "$HIVEPAAS_APP_DOMAIN"
  check "root domain" localhost "$HIVEPAAS_ROOT_DOMAIN"
  check "data dir, in the home directory" /Users/me/.hivepaas "$HIVEPAAS_DATA_DIR"
  check "project data dir" /Users/me/.hivepaas/project_data "$HIVEPAAS_PROJECT_DATA_DIR"
}

test_route_interface() {
  check "the default route's interface" en0 "$(route_interface <<'EOF'
   route to: one.one.one.one
destination: default
       mask: default
    gateway: 192.168.1.1
  interface: en0
      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
EOF
)"
}

test_host_ip_macos() {
  HOST_OS=macos
  route() { printf '  interface: en7\n'; }
  ipconfig() { [ "$2" = en7 ] && printf '192.168.1.23\n'; }
  check "the interface's address" 192.168.1.23 "$(host_ip)"
  ipconfig() { return 1; }
  check_fails "none without one" host_ip
}

test_ensure_swarm_macos_advertises_nothing() {
  : >"$TMP/swarm-init"
  docker() {
    case "$1 ${2:-}" in
      "info --format")
        case "$3" in
          *LocalNodeState*) printf 'inactive' ;;
          *NodeID*) printf 'n1' ;;
        esac
        ;;
      "swarm init") printf '%s\n' "$*" >>"$TMP/swarm-init" ;;
    esac
  }
  local_pool_clash() { return 1; }
  ingress_ready() { return 0; }
  HOST_OS=macos HOST_IP=192.168.1.23
  ensure_swarm >/dev/null
  check "macOS: swarm init in the VM, as it is" "swarm init" "$(cat "$TMP/swarm-init")"
  : >"$TMP/swarm-init"
  HOST_OS=linux
  ensure_swarm >/dev/null
  check "Linux: the default route's address" "swarm init --advertise-addr 192.168.1.23" "$(cat "$TMP/swarm-init")"
}

test_top_dirs() {
  check "each top directory once" "/Users
/Volumes" "$(top_dirs /Users/me/.hivepaas /Users/me/.hivepaas/project_data /Volumes/Data/projects)"
}

test_macos_overlay() {
  local out
  check "no links, no overlay" "" "$(macos_overlay '')"
  out=$(macos_overlay '/Users /host_mnt/Users')
  check_contains "the agent" "$out" "services:
  agent:
    volumes:
      - /Users:/host_mnt/Users"
  out=$(macos_overlay '/Users /mnt/mac/Users
/Volumes /mnt/mac/Volumes')
  check_contains "one bind a link" "$out" "      - /Users:/mnt/mac/Users
      - /Volumes:/mnt/mac/Volumes"
}

test_write_macos_overlay() {
  local file=$TMP/overlay.yaml out
  HIVEPAAS_DATA_DIR=/Users/me/.hivepaas HIVEPAAS_PROJECT_DATA_DIR=/Users/me/.hivepaas/project_data
  HIVEPAAS_IMAGE_AGENT=hivepaas/hivepaas-agent:1 DOCKER_RUNTIME=Colima
  : >"$TMP/docker-runs"
  docker() {
    printf '%s\n' "$*" >>"$TMP/docker-runs"
    case "$*" in
      *"-v /:/host:ro"*) printf '/Users /host_mnt/Users\n' ;;
    esac
  }
  rm -f "$file"
  write_macos_overlay "$file"
  check "written" 0 "$?"
  check_contains "with the link's bind" "$(cat "$file")" "- /Users:/host_mnt/Users"
  check_contains "the VM is asked about /Users alone" "$(cat "$TMP/docker-runs")" "sh /Users"
  check_contains "the data dirs checked first" "$(head -n 1 "$TMP/docker-runs")" \
    "-v /Users/me/.hivepaas:/hp/data:ro"
  : >"$TMP/docker-runs"
  write_macos_overlay "$file"
  check "a second deploy reads it again" "" "$(cat "$TMP/docker-runs")"
  docker() { :; }
  rm -f "$file"
  write_macos_overlay "$file"
  check "no links: nothing to add" 1 "$?"
  docker() { return 1; }
  rm -f "$file"
  out=$( (write_macos_overlay "$file") 2>&1)
  check "a VM that does not see the data stops" 1 "$?"
  check_contains "and says how to share it" "$out" "Colima: mounts in its colima.yaml"
}

test_deploy_stack_macos_overlay() {
  local status
  WORK_DIR=$TMP/deploy-macos
  mkdir -p "$WORK_DIR"
  HIVEPAAS_CHANNEL=beta
  : >"$TMP/stack-deploy"
  docker() { printf '%s\n' "$*" >>"$TMP/stack-deploy"; }
  write_macos_overlay() { printf 'services: {}\n' >"$1"; }
  HOST_OS=macos
  deploy_stack 0
  check_contains "macOS: the overlay deployed too" "$(cat "$TMP/stack-deploy")" \
    "-c $WORK_DIR/hivepaas.yaml -c $WORK_DIR/hivepaas.macos.yaml hivepaas"
  : >"$TMP/stack-deploy"
  HOST_OS=linux
  deploy_stack 0
  check_lacks "Linux: not" "$(cat "$TMP/stack-deploy")" "hivepaas.macos.yaml"
  : >"$TMP/stack-deploy"
  HOST_OS=macos
  write_macos_overlay() { return 1; }
  deploy_stack 1
  status=$?
  check "nothing to add: deployed all the same" 0 "$status"
  check_lacks "without it" "$(cat "$TMP/stack-deploy")" "hivepaas.macos.yaml"
}

test_die_offers_reset_halt_does_not() {
  offer_reset() { printf 'offered\n' >>"$TMP/offered"; }
  rm -f "$TMP/offered"
  (die "Cannot read the secret.") 2>/dev/null
  check "an error offers it" offered "$(cat "$TMP/offered" 2>/dev/null)"
  rm -f "$TMP/offered"
  (halt "Stopped; HivePaaS was not installed.") 2>/dev/null
  check_fails "a no does not" test -f "$TMP/offered"
}

test_remove_objects() {
  local out
  sleep() { :; }
  : >"$TMP/rm"
  docker() {
    case "$2" in
      rm) printf '%s %s\n' "$1" "$*" >>"$TMP/rm" ;;
      # The network n2 stays in use.
      inspect) [ "$3" = n2 ] ;;
    esac
  }
  HIVEPAAS_RESET_TRIES=3
  out=$(remove_objects network "service s1 a
network n1 one
network n2 two" 2>&1)
  check "each tried, the one in use again" "network network rm n1
network network rm n2
network network rm n2
network network rm n2" "$(cat "$TMP/rm")"
  check_contains "and what is left said" "$out" "Could not delete the networks n2"
  : >"$TMP/rm"
  remove_objects container "container c1 x" >/dev/null 2>&1
  check "containers by force" "container container rm -f c1" "$(cat "$TMP/rm")"
}

test_reset_install() {
  local out
  : >"$TMP/kinds"
  remove_objects() { printf '%s ' "$1" >>"$TMP/kinds"; }
  reset_objects() { :; }
  service_containers() { :; }
  mkdir -p "$TMP/reset/data/ssl" "$TMP/reset/projects/shop"
  out=$(reset_install "service s1 a" "$TMP/reset/data
$TMP/reset/projects" 2>&1)
  check "services first, the volumes last" "service container container config secret network volume " \
    "$(cat "$TMP/kinds")"
  check_fails "the app data directory deleted" test -e "$TMP/reset/data"
  check_fails "the projects' directory deleted" test -e "$TMP/reset/projects"
  check_contains "and said" "$out" "Deleted $TMP/reset/data."
}

test_parse_args_reset() {
  parse_args --reset --yes
  check "--reset" 1 "$RESET"
  check "with --yes" 1 "$ASSUME_YES"
}

# ------------------------------------------------------------------- Runner

for t in $(declare -F | awk '$3 ~ /^test_/ {print $3}'); do
  if ! ("$t"); then
    record fail
    printf 'FAIL %s: stopped early\n' "$t"
  fi
done
pass=$(grep -c '^pass$' "$RESULTS" 2>/dev/null) || pass=0
fail=$(grep -c '^fail$' "$RESULTS" 2>/dev/null) || fail=0
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
