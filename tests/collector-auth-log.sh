#!/usr/bin/env bash
# People type passwords where a user name or a folder belongs, and the auth log
# keeps them. This runs the operators of templates/platform/otel/collector.yaml in
# the pinned image, because only the collector shows what they let through. Each
# line has the form that the source of sshd, sudo, pkexec, login or PAM gives it.
# Needs Docker, yq 4 and jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="$ROOT/templates/platform/otel/collector.yaml"
WORK="$(mktemp -d)"
id=""
cleanup() { [ -z "$id" ] || docker rm -f "$id" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

IMAGE="$(grep -m1 -oE 'otel/opentelemetry-collector-contrib:[^ ]+@sha256:[0-9a-f]{64}' "$ROOT/templates/platform/config/deploy.yml")"
mkdir "$WORK/log" "$WORK/out"
LOG="$WORK/log/auth.log"

iso='2026-12-30T10:00:00.123456+00:00 prod-1'
bsd='Dec  3 10:00:00 prod-1'
keeps() { echo "$1" >>"$LOG"; echo "$1" >>"$WORK/want"; }
cuts() { echo "$iso $1" >>"$LOG"; echo "$iso $2" >>"$WORK/want"; }
drops() { echo "$iso $1" >>"$LOG"; }

for at in "$iso" "$bsd"; do
  for sshd in 'sshd[1234]' 'sshd-session[1234]'; do
    keeps "$at $sshd: Accepted publickey for deploy from 203.0.113.5 port 54321 ssh2: ED25519 SHA256:abcDEF0123+/x"
    keeps "$at $sshd: Accepted none for deploy from 2001:db8::5 port 54321 ssh2"
    keeps "$at $sshd: Failed password for root from 203.0.113.5 port 54321 ssh2"
    keeps "$at $sshd: Connection closed by authenticating user root 203.0.113.5 port 54321 [preauth]"
  done
done
keeps "$iso sshd[1234]: message repeated 2 times: [ Failed password for root from 203.0.113.5 port 54321 ssh2]"
keeps "$iso sshd[1234]: Disconnecting authenticating user root 203.0.113.5 port 54321: Too many authentication failures [preauth]"
keeps "$iso sshd[1234]: User root from 203.0.113.5 not allowed because not listed in AllowUsers"
keeps "$iso sshd[1234]: Received disconnect from 203.0.113.5 port 54321:11: Bye Bye [preauth]"
keeps "$iso sshd[1234]: pam_unix(sshd:session): session opened for user deploy(uid=1000) by deploy(uid=0)"
keeps "$iso sshd[1234]: pam_unix(sshd:auth): check pass; user unknown"
keeps "$iso sshd[1234]: pam_unix(sshd:auth): authentication failure; logname= uid=0 euid=0 tty=ssh ruser= rhost=203.0.113.5  user=root"
keeps "$iso login[99]: pam_unix(login:session): session opened for user root(uid=0) by root(uid=0)"
keeps "$iso login[99]: ROOT LOGIN  on '/dev/tty1'"
keeps "$iso su[99]: (to root) deploy on pts/0"
keeps "$iso sudo: pam_unix(sudo:session): session opened for user root(uid=0) by deploy(uid=1000)"
keeps "$iso systemd-logind[7]: New session 4 of user deploy."

source='203.0.113.5 port 54321'
# shellcheck disable=SC2016 # The dollar sign is typed text.
for name in MARKER 'MARKER with spaces' 'MARKER from 198.51.100.9 port 1' 'MARKER [removed]' '-MARKER;$1'; do
  for address in "$source" '2001:db8::5 port 54321' 'fe80::1%eth0 port 54321' 'fe80::1%br-lan_0.10 port 54321'; do
    cuts "sshd[1]: Invalid user $name from $address" "sshd[1]: Invalid user [removed] from $address"
    cuts "sshd[1]: Failed password for invalid user $name from $address ssh2" "sshd[1]: Failed password for invalid user [removed] from $address"
    cuts "sshd[1]: Connection closed by invalid user $name $address [preauth]" "sshd[1]: Connection closed by invalid user [removed] from $address"
  done
  cuts "sshd[1]: message repeated 2 times: [ Failed password for invalid user $name from $source ssh2]" \
    "sshd[1]: message repeated 2 times: [ Failed password for invalid user [removed] from $source"
  cuts "sshd[1]: error: maximum authentication attempts exceeded for invalid user $name from $source ssh2 [preauth]" \
    "sshd[1]: error: maximum authentication attempts exceeded for invalid user [removed] from $source"
  cuts "sshd[1]: error: PAM: Authentication failure for illegal user $name from 203.0.113.5" \
    "sshd[1]: error: PAM: Authentication failure for illegal user [removed] from 203.0.113.5"
  for host in 2001:db8::5 'fe80::1%br-lan_0.10'; do
    cuts "sshd[1]: error: PAM: Authentication failure for illegal user $name from $host" \
      "sshd[1]: error: PAM: Authentication failure for illegal user [removed] from $host"
  done
  cuts "sshd[1]: message repeated 2 times: [ error: PAM: Authentication failure for illegal user $name from 203.0.113.5]" \
    "sshd[1]: message repeated 2 times: [ error: PAM: Authentication failure for illegal user [removed] from 203.0.113.5"
  # With UseDNS, a host name stands here, and nothing tells it from typed text.
  for host in MARKER.example.com UNKNOWN; do
    cuts "sshd[1]: error: PAM: Authentication failure for illegal user $name from $host" \
      "sshd[1]: error: PAM: Authentication failure for illegal user [removed]"
  done
  cuts "sshd[1]: Disconnecting invalid user $name $source: Change of username or service not allowed: ($name,ssh-connection) -> (deploy,ssh-connection) [preauth]" \
    "sshd[1]: Disconnecting [removed]"
  cuts "sshd[1]: Invalid user x 198.51.100.9 port 1: Change of username or service not allowed: $name from $source" \
    "sshd[1]: Invalid user [removed] from $source"
  cuts "sshd[1]: Disconnecting authenticating user root $source: Change of username or service not allowed: (root,ssh-connection) -> ($name,ssh-connection) [preauth]" \
    "sshd[1]: Disconnecting authenticating user root $source: Change of username or service not allowed: [removed]"
  cuts "login[1]: FAILED LOGIN (1) on '/dev/tty1' FOR '$name', Authentication failure" "login[1]: FAILED LOGIN (1) on '/dev/tty1' FOR [removed]"
done
cuts 'sshd[1]: input_userauth_request: invalid user MARKER [preauth]' 'sshd[1]: input_userauth_request: invalid user [removed]'
cuts 'sshd[1]: input_userauth_request: invalid user MARKER FOR MARKER from MARKER [preauth]' 'sshd[1]: input_userauth_request: invalid user [removed]'
# This message has no source address. One that a client types as its name must not become one.
cuts 'sshd[1]: input_userauth_request: invalid user x :%MARKER port 1 [preauth]' 'sshd[1]: input_userauth_request: invalid user [removed]'
cuts 'sshd[1]: input_userauth_request: invalid user x from 198.51.100.9 port 22 [preauth]' 'sshd[1]: input_userauth_request: invalid user [removed]'
cuts 'sshd[1]: Invalid user x ::%MARKER port 1 from 203.0.113.5 port 54321' 'sshd[1]: Invalid user [removed] from 203.0.113.5 port 54321'
cuts 'sshd[1]: fatal: INTERNAL ERROR: authenticated invalid user x 198.51.100.9 port 1' 'sshd[1]: fatal: INTERNAL ERROR: authenticated invalid user [removed]'
# The PAM message has no port. A name with an address and a port in it must not give the line one.
for name in 'invalid user x 198.51.100.9 port 1' 'invalid user x fe80::1%MARKER port 1'; do
  cuts "sshd[1]: error: PAM: Authentication failure for illegal user $name from 203.0.113.5" \
    'sshd[1]: error: PAM: Authentication failure for illegal user [removed] from 203.0.113.5'
  cuts "sshd[1]: message repeated 2 times: [ error: PAM: Authentication failure for illegal user $name from 203.0.113.5]" \
    'sshd[1]: message repeated 2 times: [ error: PAM: Authentication failure for illegal user [removed] from 203.0.113.5'
  for host in client.example.com UNKNOWN; do
    cuts "sshd[1]: error: PAM: Authentication failure for illegal user $name from $host" \
      'sshd[1]: error: PAM: Authentication failure for illegal user [removed]'
  done
done
# sshd may add a message that has no address. A colon with typed text behind it is no address.
cuts 'sshd[1]: some later message for invalid user x :%MARKER port 1' 'sshd[1]: some later message for invalid user [removed]'
cuts 'sshd[1]: some later message for invalid user x fe80::1%MARKERMARKERMARKER port 1' 'sshd[1]: some later message for invalid user [removed]'
cuts 'sshd[1]: some later message for invalid user x fe80:%MARKER port 1' 'sshd[1]: some later message for invalid user [removed]'
# The words of a PAM message in a name must not cut the address that sshd wrote.
for words in 'bad username [y' 'check pass; user (y'; do
  for typed in '198.51.100.9 port 1' 'fe80::1%MARKER port 1'; do
    cuts "sshd[1]: Invalid user x $typed $words from 203.0.113.5 port 54321" 'sshd[1]: Invalid user [removed] from 203.0.113.5 port 54321'
    cuts "sshd[1]: Connection closed by invalid user x $typed $words 203.0.113.5 port 54321 [preauth]" \
      'sshd[1]: Connection closed by invalid user [removed] from 203.0.113.5 port 54321'
  done
done
cuts 'sshd[1]: pam_unix(sshd:auth): bad username [-invalid user x 198.51.100.9 port 1]' 'sshd[1]: pam_unix(sshd:auth): bad username [removed]'
cuts 'sshd[1]: message repeated 2 times: [ pam_unix(sshd:auth): bad username [-MARKER]]' 'sshd[1]: message repeated 2 times: [ pam_unix(sshd:auth): bad username [removed]'
cuts 'sshd[1]: pam_unix(sshd:auth): bad username [-MARKER]' 'sshd[1]: pam_unix(sshd:auth): bad username [removed]'
cuts 'login[1]: pam_unix(login:auth): check pass; user (MARKER) unknown' 'login[1]: pam_unix(login:auth): check pass; user [removed]'
cuts "login[1]: TOO MANY LOGIN TRIES (5) on '/dev/tty1' FOR 'MARKER FOR MARKER'" "login[1]: TOO MANY LOGIN TRIES (5) on '/dev/tty1' FOR [removed]"
cuts 'login[1]: FAILED LOGIN 1 FROM tty1 FOR MARKER, Authentication failure' 'login[1]: FAILED LOGIN 1 FROM tty1 FOR [removed]'
cuts 'login[1]: FAILED LOGIN SESSION FROM tty1 FOR MARKER, Authentication failure' 'login[1]: FAILED LOGIN SESSION FROM tty1 FOR [removed]'
cuts 'login[1]: cannot find user MARKER' 'login[1]: cannot find user [removed]'
cuts "login[1]: invalid password for 'MARKER' on '/dev/tty1'" 'login[1]: invalid password for [removed]'

for dir in /srv/MARKER '/srv/MARKER ; USER=MARKER' '/srv/MARKER ; COMMAND=MARKER ; USER=MARKER' '/srv/a ; USER=MARKER ; COMMAND=x'; do
  case "$dir" in *USER=*) user='' ;; *) user=' ; USER=root' ;; esac
  cuts "sudo:   deploy : TTY=pts/0 ; PWD=$dir ; USER=root ; COMMAND=/bin/echo MARKER" "sudo:   deploy : TTY=pts/0 ; PWD=[removed]$user"
  cuts "sudo:   deploy : TTY=pts/0 ; CHROOT=$dir ; PWD=/MARKER ; USER=root ; COMMAND=/bin/ls" "sudo:   deploy : TTY=pts/0 ; CHROOT=[removed]$user"
done
cuts 'sudo:   deploy : 3 incorrect password attempts ; TTY=pts/0 ; PWD=/MARKER ; USER=root ; GROUP=adm ; TSID=000001 ; ENV=A=MARKER ; COMMAND=/bin/ls' \
  'sudo:   deploy : 3 incorrect password attempts ; TTY=pts/0 ; PWD=[removed] ; USER=root ; GROUP=adm ; TSID=000001'
cuts 'sudo:   deploy : unknown user MARKER ; TTY=pts/0 ; PWD=/ ; USER=root ; COMMAND=MARKER' 'sudo:   deploy : unknown user [removed]'
cuts 'sudo:   deploy : unknown group MARKER ; TTY=pts/0' 'sudo:   deploy : unknown group [removed]'
cuts 'sudo:   deploy : user not allowed to change root directory to /MARKER ; TTY=pts/0' 'sudo:   deploy : user not allowed to change root directory to [removed]'
cuts 'sudo:   deploy : user not allowed to change directory to /MARKER ; TTY=pts/0' 'sudo:   deploy : user not allowed to change directory to [removed]'
cuts 'sudo:   deploy : (command continued) MARKER' 'sudo:   deploy : (command continued) [removed]'
cuts 'pkexec[1]: deploy: Executing command [USER=root] [TTY=/dev/pts/0] [CWD=/MARKER] [COMMAND=/bin/echo MARKER]' \
  'pkexec[1]: deploy: Executing command [USER=root] [TTY=/dev/pts/0]'
drops 'polkitd[1]: Operator of unix-session:1 executed [MARKER]'
drops 'dbus-daemon[1]: MARKER'
drops 'myapp[1]: sshd[1]: MARKER'
last="$iso sshd[9999]: Accepted none for last from 203.0.113.5 port 1 ssh2"
keeps "$last"

# Only the start position differs from the template. The collector would skip a
# file that is there before it starts.
yq '{"receivers": {"file_log/auth": .receivers["file_log/auth"] * {"start_at": "beginning"}},
  "exporters": {"file": {"path": "/out/logs.json"}},
  "service": {"telemetry": {"metrics": {"level": "none"}},
    "pipelines": {"logs": {"receivers": ["file_log/auth"], "exporters": ["file"]}}}}' "$CONFIG" >"$WORK/config.yaml"
# This user, so the next lines can read what the collector writes.
id="$(docker run -d --rm --network none --user "$(id -u):$(id -g)" \
  -v "$WORK/config.yaml:/etc/otelcol-contrib/config.yaml:ro" -v "$WORK/log:/hostfs/var/log:ro" -v "$WORK/out:/out" \
  "$IMAGE" --config=/etc/otelcol-contrib/config.yaml)"
bodies() { [ ! -s "$WORK/out/logs.json" ] || jq -r '.resourceLogs[].scopeLogs[].logRecords[].body.stringValue' "$WORK/out/logs.json" 2>/dev/null || true; }
for _ in $(seq 1 60); do
  bodies >"$WORK/got"
  if grep -qxF -- "$last" "$WORK/got"; then break; fi
  sleep 0.5
done
docker logs "$id" >"$WORK/collector-log" 2>&1 || fail "the collector stopped"
grep -qxF -- "$last" "$WORK/got" || { cat "$WORK/collector-log" >&2; fail "the last line did not arrive"; }

# The log of the collector itself goes to the backend too.
if grep -hF MARKER "$WORK/out/logs.json" "$WORK/collector-log" "$WORK/got" >"$WORK/leaks"; then
  grep -F MARKER "$WORK/got" >&2 || true
  fail "typed text leaves the server"
fi
echo "ok - no typed text leaves the server"
diff "$WORK/want" "$WORK/got" >&2 || fail "a line is lost or altered"
echo "ok - every login line keeps its user, source address and port"
echo "all collector-auth-log tests passed"
