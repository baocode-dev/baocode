#!/bin/sh
# Self-contained Docker SSH E2E runner for local plugins operating on a remote
# SSH workspace via the desktop internal `remote` MCP server.
#
# Starts either a single lightweight Debian container with sshd (default) or,
# with --bastion, two containers: a jump host (bastion, separate user/key,
# ephemeral host port on 127.0.0.1) in front of an isolated target container
# (`inner`, separate key, no published port, attached only to an --internal
# Docker network). Cross-compiles `baocode-server` for the container
# architecture into the temp work dir (without touching build/remote/), and
# runs `test/remote/remote_plugin_mcp_e2e_test.dart`.
#
#   sh tool/remote_plugin_e2e.sh [--bastion]          start, run tests, clean up
#   sh tool/remote_plugin_e2e.sh [--bastion] --up     start & build server only
#   sh tool/remote_plugin_e2e.sh --down               stop & remove work dir
set -eu

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

mode=""
bastion="${BAOCODE_REMOTE_PLUGIN_E2E_BASTION:-0}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --up)
      if [ -n "$mode" ]; then
        echo "Cannot combine --up with --$mode" >&2
        exit 2
      fi
      mode="up"
      ;;
    --down)
      if [ -n "$mode" ]; then
        echo "Cannot combine --down with --$mode" >&2
        exit 2
      fi
      mode="down"
      ;;
    --bastion)
      bastion=1
      ;;
    -h|--help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Usage: $0 [--bastion] [--up|--down]" >&2
      exit 2
      ;;
  esac
  shift
done
mode="${mode:-run}"

tmp_base="${TMPDIR:-/tmp}"
tmp_base="${tmp_base%/}"
state_file="$tmp_base/baocode-remote-plugin-e2e.state"
image_name="baocode-remote-plugin-e2e:bookworm"

if [ "$mode" = "down" ]; then
  target_work="${BAOCODE_REMOTE_PLUGIN_E2E:-}"
  if [ -z "$target_work" ] && [ -f "$state_file" ]; then
    target_work="$(cat "$state_file" 2>/dev/null || true)"
  fi
  removed_any=0
  for file in container bastion_container; do
    if [ -n "$target_work" ] && [ -f "$target_work/$file" ]; then
      cname="$(cat "$target_work/$file")"
      docker rm -f "$cname" >/dev/null 2>&1 || true
      removed_any=1
    fi
  done
  if [ "$removed_any" = 0 ]; then
    ids="$(docker ps -aq --filter label=baocode.e2e=remote-plugin-up 2>/dev/null || true)"
    if [ -n "$ids" ]; then
      # shellcheck disable=SC2086
      docker rm -f $ids >/dev/null 2>&1 || true
    fi
  fi
  if [ -n "$target_work" ] && [ -f "$target_work/network" ]; then
    netname="$(cat "$target_work/network")"
    docker network rm "$netname" >/dev/null 2>&1 || true
  elif [ "$removed_any" = 0 ]; then
    nids="$(docker network ls -q --filter label=baocode.e2e=remote-plugin-up 2>/dev/null || true)"
    if [ -n "$nids" ]; then
      # shellcheck disable=SC2086
      docker network rm $nids >/dev/null 2>&1 || true
    fi
  fi
  if [ -n "$target_work" ] && [ -d "$target_work" ]; then
    rm -rf "$target_work"
  fi
  rm -f "$state_file"
  exit 0
fi

for cmd in docker ssh ssh-keygen dart flutter; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required tool: $cmd" >&2
    exit 1
  fi
done

docker_arch_raw="$(docker info --format '{{.Architecture}}')"
case "$docker_arch_raw" in
  aarch64|arm64) target_platform="linux-arm64" ;;
  x86_64|amd64) target_platform="linux-x64" ;;
  *)
    echo "Unsupported Docker architecture: $docker_arch_raw" >&2
    exit 1
    ;;
esac

owned_work=0
if [ -n "${BAOCODE_REMOTE_PLUGIN_E2E:-}" ]; then
  work="$BAOCODE_REMOTE_PLUGIN_E2E"
  mkdir -p "$work"
else
  work="$(mktemp -d "$tmp_base/baocode-remote-plugin-e2e.XXXXXX")"
  owned_work=1
fi
chmod 700 "$work"

base_name="bao-rpe2e-$(basename "$work" | tr -cs 'A-Za-z0-9_.-' '-' | tr '[:upper:]' '[:lower:]' | sed 's/^-//;s/-$//')"
bastion_container=""
bastion_port=""
bastion_user="ops"
network=""
if [ "$bastion" = 1 ]; then
  container="${base_name}-inner"
  bastion_container="${base_name}-bastion"
  network="${base_name}-net"
  printf '%s\n' "$bastion_container" > "$work/bastion_container"
  printf '%s\n' "$bastion_user" > "$work/bastion_user"
  printf '%s\n' "$network" > "$work/network"
else
  container="$base_name"
fi
echo "$container" > "$work/container"

keep_up=0
cleanup() {
  if [ "$keep_up" = 1 ]; then
    return 0
  fi
  docker rm -f "$container" >/dev/null 2>&1 || true
  if [ -n "$bastion_container" ]; then
    docker rm -f "$bastion_container" >/dev/null 2>&1 || true
  fi
  if [ -n "$network" ]; then
    docker network rm "$network" >/dev/null 2>&1 || true
  fi
  if [ "$owned_work" = 1 ]; then
    rm -rf "$work"
  else
    rm -f "$work/container" "$work/port" \
      "$work/bastion_container" "$work/bastion_port" "$work/bastion_user" \
      "$work/network"
  fi
}
on_signal() {
  code="$1"
  keep_up=0
  cleanup
  exit "$code"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

# Ephemeral ed25519 keys (no passphrase).
if [ ! -f "$work/testkey" ]; then
  ssh-keygen -q -t ed25519 -N '' -f "$work/testkey" -C baocode-remote-plugin-e2e
fi
chmod 600 "$work/testkey"
if [ "$bastion" = 1 ]; then
  if [ ! -f "$work/bastionkey" ]; then
    ssh-keygen -q -t ed25519 -N '' -f "$work/bastionkey" -C baocode-remote-plugin-e2e-bastion
  fi
  chmod 600 "$work/bastionkey"
fi

# Build the minimal sshd image from a clean context so Docker cache is reused.
ctx="$work/docker"
mkdir -p "$ctx"
cat > "$ctx/Dockerfile" <<'DOCKER'
FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      openssh-server \
      python3 \
      procps \
      poppler-utils \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /run/sshd \
 && rm -f /etc/ssh/ssh_host_*
COPY start.sh /start.sh
RUN chmod +x /start.sh
CMD ["/start.sh"]
DOCKER

cat > "$ctx/start.sh" <<'START'
#!/bin/sh
set -eu
ssh-keygen -A >/dev/null
ssh_user="${SSH_USER:-test}"
if ! id -u "$ssh_user" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$ssh_user"
fi
home_dir="/home/$ssh_user"
mkdir -p "$home_dir/.ssh"
printf '%s\n' "$SSH_KEY" > "$home_dir/.ssh/authorized_keys"
chown -R "$ssh_user:$ssh_user" "$home_dir/.ssh"
chmod 700 "$home_dir/.ssh"
chmod 600 "$home_dir/.ssh/authorized_keys"
if [ "${CREATE_PROJ:-1}" = 1 ]; then
  mkdir -p "$home_dir/proj"
  chown "$ssh_user:$ssh_user" "$home_dir/proj"
fi

cat > /etc/ssh/sshd_config.d/e2e.conf <<'CONF'
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowTcpForwarding yes
UseDNS no
MaxSessions 20
MaxStartups 20:30:60
CONF

exec /usr/sbin/sshd -D -e
START

echo "==> Building Docker image $image_name ($target_platform)"
docker build -q -t "$image_name" "$ctx" >/dev/null

# Cross-compile baocode-server for the container arch without touching build/remote/.
remote_dir="$work/remote"
mkdir -p "$remote_dir"
echo "==> Building baocode-server ($target_platform) into $remote_dir"
dart run tool/build_remote_server.dart --only "$target_platform" --out "$remote_dir"

# tool/build_remote_server.dart --only skips writing VERSION; compute it identically.
bin_path="$remote_dir/baocode-server-$target_platform"
pubspec_version="$(awk '/^version:[[:space:]]*/ { print $2; exit }' "$repo_root/pubspec.yaml")"
safe_version="$(printf '%s' "$pubspec_version" | sed 's/[^A-Za-z0-9._-]/./g')"
if command -v shasum >/dev/null 2>&1; then
  bin_hash="$(shasum -a 256 "$bin_path" | awk '{ print $1 }')"
else
  bin_hash="$(sha256sum "$bin_path" | awk '{ print $1 }')"
fi
short_hash="$(printf '%s' "$bin_hash" | cut -c1-12)"
printf '%s-%s\n' "$safe_version" "$short_hash" > "$remote_dir/VERSION"

label_val="remote-plugin-run"
if [ "$mode" = "up" ]; then
  label_val="remote-plugin-up"
fi
port=""
if [ "$bastion" = 1 ]; then
  echo "==> Starting bastion ($bastion_container) + isolated inner ($container) on --internal network ($network)"
  docker rm -f "$container" "$bastion_container" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  docker network create --internal --label "baocode.e2e=$label_val" "$network" >/dev/null

  docker run -d \
    --name "$bastion_container" \
    --label "baocode.e2e=$label_val" \
    -p 127.0.0.1:0:22 \
    -e "SSH_USER=$bastion_user" \
    -e "CREATE_PROJ=0" \
    -e "SSH_KEY=$(cat "$work/bastionkey.pub")" \
    "$image_name" >/dev/null
  docker network connect "$network" "$bastion_container"

  docker run -d \
    --name "$container" \
    --label "baocode.e2e=$label_val" \
    --network "$network" \
    --network-alias inner \
    -e "SSH_USER=test" \
    -e "CREATE_PROJ=1" \
    -e "SSH_KEY=$(cat "$work/testkey.pub")" \
    "$image_name" >/dev/null

  bastion_port="$(docker port "$bastion_container" 22/tcp | head -n 1 | awk -F: '{ print $NF }')"
  if [ -z "$bastion_port" ]; then
    echo "Failed to resolve mapped SSH port for $bastion_container" >&2
    docker logs "$bastion_container" >&2 || true
    exit 1
  fi
  printf '%s\n' "$bastion_port" > "$work/bastion_port"
  rm -f "$work/port"

  cat > "$work/ssh_config" <<EOF
Host e2e-bastion
  HostName 127.0.0.1
  Port $bastion_port
  User $bastion_user
  IdentityFile "$work/bastionkey"
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
  UserKnownHostsFile "$work/known_hosts"
  GlobalKnownHostsFile /dev/null

Host e2e-remote
  HostName inner
  User test
  ProxyJump e2e-bastion
  IdentityFile "$work/testkey"
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
  UserKnownHostsFile "$work/known_hosts"
  GlobalKnownHostsFile /dev/null
EOF
  chmod 600 "$work/ssh_config"

  ready=0
  i=0
  while [ "$i" -lt 60 ]; do
    if [ -n "$(ssh-keyscan -T 1 -p "$bastion_port" -t ed25519 127.0.0.1 2>/dev/null || true)" ] \
      && [ -n "$(docker exec "$bastion_container" ssh-keyscan -T 1 -t ed25519 inner 2>/dev/null || true)" ]; then
      ready=1
      break
    fi
    i=$((i + 1))
    sleep 0.25
  done
  if [ "$ready" != 1 ]; then
    echo "sshd did not become ready for bastion ($bastion_container) -> inner ($container)" >&2
    docker logs "$bastion_container" >&2 || true
    docker logs "$container" >&2 || true
    exit 1
  fi
  echo "==> bastion ready on 127.0.0.1:$bastion_port -> inner (no host port, container: $container)"
else
  echo "==> Starting container $container"
  docker rm -f "$container" >/dev/null 2>&1 || true
  docker run -d \
    --name "$container" \
    --label "baocode.e2e=$label_val" \
    -p 127.0.0.1:0:22 \
    -e "SSH_KEY=$(cat "$work/testkey.pub")" \
    "$image_name" >/dev/null

  port="$(docker port "$container" 22/tcp | head -n 1 | awk -F: '{ print $NF }')"
  if [ -z "$port" ]; then
    echo "Failed to resolve mapped SSH port for $container" >&2
    docker logs "$container" >&2 || true
    exit 1
  fi
  printf '%s\n' "$port" > "$work/port"

  cat > "$work/ssh_config" <<EOF
Host e2e-remote
  HostName 127.0.0.1
  Port $port
  User test
  IdentityFile "$work/testkey"
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
  UserKnownHostsFile "$work/known_hosts"
  GlobalKnownHostsFile /dev/null
EOF
  chmod 600 "$work/ssh_config"

  # Wait for sshd to accept connections.
  ready=0
  i=0
  while [ "$i" -lt 60 ]; do
    if [ -n "$(ssh-keyscan -T 1 -p "$port" -t ed25519 127.0.0.1 2>/dev/null || true)" ]; then
      ready=1
      break
    fi
    i=$((i + 1))
    sleep 0.25
  done
  if [ "$ready" != 1 ]; then
    echo "sshd in $container did not become ready on 127.0.0.1:$port" >&2
    docker logs "$container" >&2 || true
    exit 1
  fi
  echo "==> sshd ready on 127.0.0.1:$port (container: $container)"
fi

if [ "$mode" = "up" ]; then
  printf '%s\n' "$work" > "$state_file"
  keep_up=1
  echo "BAOCODE_REMOTE_PLUGIN_E2E=$work"
  echo "BAOCODE_REMOTE_SERVER_DIR=$remote_dir"
  echo "BAOCODE_REMOTE_PLUGIN_E2E_CONTAINER=$container"
  if [ "$bastion" = 1 ]; then
    echo "BAOCODE_REMOTE_PLUGIN_E2E_BASTION_PORT=$bastion_port"
    echo "BAOCODE_REMOTE_PLUGIN_E2E_BASTION_CONTAINER=$bastion_container"
    echo "BAOCODE_REMOTE_PLUGIN_E2E_BASTION_KEY=$work/bastionkey"
    echo "BAOCODE_REMOTE_PLUGIN_E2E_BASTION_USER=$bastion_user"
  else
    echo "BAOCODE_REMOTE_PLUGIN_E2E_PORT=$port"
  fi
  exit 0
fi

echo "==> Running remote plugin MCP E2E tests"
set +e
if [ "$bastion" = 1 ]; then
  BAOCODE_REMOTE_PLUGIN_E2E="$work" \
  BAOCODE_REMOTE_SERVER_DIR="$remote_dir" \
  BAOCODE_REMOTE_PLUGIN_E2E_CONTAINER="$container" \
  BAOCODE_REMOTE_PLUGIN_E2E_BASTION_PORT="$bastion_port" \
  BAOCODE_REMOTE_PLUGIN_E2E_BASTION_CONTAINER="$bastion_container" \
  BAOCODE_REMOTE_PLUGIN_E2E_BASTION_KEY="$work/bastionkey" \
  BAOCODE_REMOTE_PLUGIN_E2E_BASTION_USER="$bastion_user" \
    flutter test --no-pub test/remote/remote_plugin_mcp_e2e_test.dart \
      --run-skipped -t remote-plugin-e2e
else
  BAOCODE_REMOTE_PLUGIN_E2E="$work" \
  BAOCODE_REMOTE_SERVER_DIR="$remote_dir" \
  BAOCODE_REMOTE_PLUGIN_E2E_PORT="$port" \
  BAOCODE_REMOTE_PLUGIN_E2E_CONTAINER="$container" \
    flutter test --no-pub test/remote/remote_plugin_mcp_e2e_test.dart \
      --run-skipped -t remote-plugin-e2e
fi
status=$?
set -e
exit "$status"
