#!/usr/bin/env bash
# Deploy stacks from git to the swarm: ./scripts/deploy.sh <stack>...|all
#   stacks: system portainer monitoring homepage frigate   (all = that order)
#
# Run on a manager. Each stack is stacks/<name>/compose.yaml, deployed as stack <name>.
# Swarm configs can't change in place, so config names carry CONFIG_HASH (hash of every file in the
# stack folder except compose.yaml): edit a file, redeploy, and the service rolls onto the new config.
# Old, unused configs of the stack are removed afterwards. --prune drops services deleted from the file.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ALL=(system portainer monitoring homepage frigate)

[ $# -gt 0 ] || { echo "usage: $0 <stack>...|all   (${ALL[*]})"; exit 1; }
[ "$1" = all ] && set -- "${ALL[@]}"

latest_secret() {   # newest <prefix>_vN secret name, or fail
  local name
  name="$(docker secret ls --format '{{.Name}}' | grep -E "^$1_v[0-9]+$" | sort -V | tail -1 || true)"
  [ -n "$name" ] || { echo "no docker secret $1_vN: run ./scripts/frigate-camera-secret.sh" >&2; return 1; }
  echo "$name"
}

for STACK in "$@"; do
  DIR="$REPO_DIR/stacks/$STACK"
  [ -f "$DIR/compose.yaml" ] || { echo "no stacks/$STACK/compose.yaml"; exit 1; }

  CONFIG_HASH="$(cd "$DIR" && find . -type f ! -name compose.yaml -print0 | sort -z \
    | xargs -0 -r sha256sum | sha256sum | cut -c1-10)"
  export CONFIG_HASH
  if [ "$STACK" = frigate ]; then
    FRIGATE_RTSP_USER_SECRET="$(latest_secret frigate_rtsp_user)"
    FRIGATE_RTSP_PASSWORD_SECRET="$(latest_secret frigate_rtsp_password)"
    export FRIGATE_RTSP_USER_SECRET FRIGATE_RTSP_PASSWORD_SECRET
  fi

  echo "== $STACK (config $CONFIG_HASH)"
  docker stack deploy --prune --detach=false --with-registry-auth -c "$DIR/compose.yaml" "$STACK"

  # Remove this stack's configs from earlier deploys (in-use ones are refused by docker, which is fine).
  docker config ls --format '{{.Name}}' | grep "^${STACK}_" | grep -v "_${CONFIG_HASH}$" \
    | xargs -r docker config rm >/dev/null 2>&1 || true
  # And superseded camera secrets.
  if [ "$STACK" = frigate ]; then
    docker secret ls --format '{{.Name}}' | grep -E '^frigate_rtsp_(user|password)_v[0-9]+$' \
      | grep -vx -e "$FRIGATE_RTSP_USER_SECRET" -e "$FRIGATE_RTSP_PASSWORD_SECRET" \
      | xargs -r docker secret rm >/dev/null 2>&1 || true
  fi
done
docker service ls
