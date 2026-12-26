#!/usr/bin/env bash
# Usage: tests/e2e/run.sh
#
# Runs the whole deploy kit once against a throwaway OrbStack machine:
# server, platform, database, deploy, rollback, backup, drill, restore and a
# second app. Read tests/e2e/README.md first. Needs orb, docker and tofu.
# It leaves the machine and the containers running and prints how to delete them.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/tests/e2e"
NAME=slipway-e2e
for tool in orb docker tofu ssh-keygen openssl; do
  command -v "$tool" >/dev/null || { echo "e2e: $tool is not installed." >&2; exit 2; }
done

cleanup_help() {
  echo "  orb delete $NAME"
  echo "  docker rm -fv $NAME-runner $NAME-registry $NAME-s3 $NAME-pings && docker network rm $NAME-net"
  echo "  docker rmi $NAME-runner:local $NAME-backup:local"
}
# This script deletes nothing that an earlier run made. The person decides.
machines="$(orb list -q)"
containers="$(docker ps -a --format '{{.Names}}')"
if grep -qx "$NAME" <<<"$machines" || grep -q "^$NAME-" <<<"$containers"; then
  echo "e2e: an earlier run is still here. Delete it first:" >&2
  cleanup_help >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/$NAME.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
chmod 0700 "$WORK"
mkdir "$WORK/pki" "$WORK/keys" "$WORK/render" "$WORK/log"
echo "Work folder, with throwaway keys and logs: $WORK"

# --- Throwaway keys, passwords and certificates.
ssh-keygen -q -t ed25519 -N '' -C e2e -f "$WORK/keys/id_ed25519"
openssl rand -hex 16 >"$WORK/pki/s3-secret"
(
  cd "$WORK/pki"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=e2e throwaway CA" \
    -keyout ca.key -out ca.crt -addext "basicConstraints=critical,CA:TRUE" 2>/dev/null
  for host in registry.e2e.test shop-api.e2e.test blog.e2e.test; do
    printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "$host" >"$host.ext"
    openssl req -newkey rsa:2048 -nodes -subj "/CN=$host" -keyout "$host.key" -out "$host.csr" 2>/dev/null
    openssl x509 -req -in "$host.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 \
      -extfile "$host.ext" -out "$host.crt" 2>/dev/null
  done
)

# --- The server's own cloud-init, rendered as OpenTofu renders it. The tailnet
# lines go, because there is no tailnet. openssh-server is in Hetzner's image, not here.
cat >"$WORK/render/main.tf" <<TF
output "ci" {
  value = templatefile("$ROOT/infra/modules/hetzner-server/cloud-init.yaml", {
    hostname     = "prod-1"
    ts_auth_key  = "none"
    operator_key = trimspace(file("$WORK/keys/id_ed25519.pub"))
  })
}
TF
(cd "$WORK/render" && tofu init >/dev/null && tofu apply -auto-approve >/dev/null && tofu output -raw ci) >"$WORK/cloud-init.full.yaml"
sed -e '/tailscale up --ssh/d' -e '/tailscale set --auto-update/d' \
  -e 's/^packages: \[/packages: [openssh-server, /' "$WORK/cloud-init.full.yaml" >"$WORK/cloud-init.yaml"
grep -q '^packages: \[openssh-server' "$WORK/cloud-init.yaml" || { echo "e2e: cloud-init.yaml has no packages line to extend." >&2; exit 1; }
echo '  - systemctl disable --now tailscaled' >>"$WORK/cloud-init.yaml"

# --- The machine and both images do not depend on each other. Isolated, so
# the collector's mount of / cannot show it the files of this Mac.
echo "Creating the machine and building the images"
orb create --isolated --memory 10G -u e2eadmin -c "$WORK/cloud-init.yaml" ubuntu:noble "$NAME" >"$WORK/log/machine.log" 2>&1 &
machine=$!
docker build -q -t "$NAME-runner:local" -f "$HERE/runner.Dockerfile" "$HERE" >"$WORK/log/runner-image.log" 2>&1 &
runner=$!
docker build -q -t "$NAME-backup:local" "$ROOT/images/backup" >"$WORK/log/backup-image.log" 2>&1 &
backup=$!
wait "$machine" || { tail -20 "$WORK/log/machine.log" >&2; exit 1; }
wait "$runner" || { tail -20 "$WORK/log/runner-image.log" >&2; exit 1; }
wait "$backup" || { tail -20 "$WORK/log/backup-image.log" >&2; exit 1; }

on_server() { orb -m "$NAME" -u root "$@"; }
on_server cloud-init status --wait --long >"$WORK/log/cloud-init.log" || true
grep -q '^status: done' "$WORK/log/cloud-init.log" || { cat "$WORK/log/cloud-init.log" >&2; exit 1; }
# cloud-init ignores a runcmd line that fails in the middle, so its status is not enough.
on_server cat /var/log/cloud-init-output.log >"$WORK/log/cloud-init-output.log"
if grep -q 'Missing privilege separation directory' "$WORK/log/cloud-init-output.log"; then
  echo "NOTE: 'sshd -t' failed in cloud-init, so its reload never ran. The socket starts sshd later with the right config."
fi
server_ip="$(on_server ip -4 -o addr show eth0 | awk '{sub("/.*","",$4); print $4; exit}')"
host_ip="$(on_server getent ahostsv4 host.docker.internal | awk '{print $1; exit}')"
[ -n "$server_ip" ] && [ -n "$host_ip" ] || { echo "e2e: cannot read the addresses of the machine and this Mac." >&2; exit 1; }

# --- Stand-ins for GHCR, R2, Healthchecks.io and the GitHub runner.
docker run --rm "$NAME-runner:local" htpasswd -Bbn e2e e2epassword >"$WORK/pki/htpasswd"
docker network create "$NAME-net" >/dev/null
docker run -d --name "$NAME-registry" --network "$NAME-net" --network-alias registry.e2e.test \
  -p 127.0.0.1:5500:5500 -v "$WORK/pki:/pki:ro" -e REGISTRY_HTTP_ADDR=:5500 \
  -e REGISTRY_AUTH=htpasswd -e REGISTRY_AUTH_HTPASSWD_REALM=e2e -e REGISTRY_AUTH_HTPASSWD_PATH=/pki/htpasswd \
  -e REGISTRY_HTTP_TLS_CERTIFICATE=/pki/registry.e2e.test.crt -e REGISTRY_HTTP_TLS_KEY=/pki/registry.e2e.test.key \
  registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373 >/dev/null
docker run -d --name "$NAME-s3" -p 127.0.0.1:9000:9000 -v "$WORK/pki:/pki:ro" --user 0 --entrypoint sh "$NAME-backup:local" -c \
  'mkdir -p /s3/e2e-prod-backups-shop-api /s3/e2e-prod-backups-blog && exec rclone serve s3 --addr :9000 --auth-key "e2ekey,$(cat /pki/s3-secret)" /s3' >/dev/null
docker run -d --name "$NAME-pings" -p 127.0.0.1:9100:9100 -v "$HERE:/e2e:ro" "$NAME-runner:local" ruby /e2e/pings.rb >/dev/null
for app in shop-api blog; do
  docker run --rm --entrypoint age-keygen "$NAME-backup:local" >"$WORK/keys/$app-age.txt" 2>/dev/null
done
on_server sh -c "mkdir -p /etc/docker/certs.d/registry.e2e.test:5500 && cat >/etc/docker/certs.d/registry.e2e.test:5500/ca.crt && echo '$host_ip registry.e2e.test' >>/etc/hosts" <"$WORK/pki/ca.crt"
docker run -d --privileged --name "$NAME-runner" --hostname runner --network "$NAME-net" \
  --add-host "prod-1:$server_ip" --add-host "shop-api.e2e.test:$server_ip" --add-host "blog.e2e.test:$server_ip" \
  -e HOST_IP="$host_ip" -v /var/lib/docker -v "$ROOT:/slipway:ro" -v "$WORK:/w" "$NAME-runner:local" dockerd >/dev/null
docker save "$NAME-backup:local" >"$WORK/backup-image.tar"

rc=0
docker exec "$NAME-runner" bash /slipway/tests/e2e/pass.sh || rc=$?
rm -f "$WORK/backup-image.tar"
echo
echo "Logs: $WORK/log. Look around with: docker exec -it $NAME-runner bash"
echo "Delete everything with:"
cleanup_help
echo "  rm -rf $WORK"
exit "$rc"
