#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077

case "${1:-}" in
  --build) export SQUARE_IMAGE=agency-square:local ;;
  --no-pull|"") ;;
  *) echo "Usage: ./start.sh [--build | --no-pull]" >&2; exit 2 ;;
esac

if [ ! -e .env ]; then
  password=$(openssl rand -hex 32)
  key=$(openssl rand -hex 64)
  (set -C; cat >.env <<ENV
SQUARE_DB_PASSWORD=$password
SQUARE_SECRET_KEY_BASE=$key
SQUARE_BIND=127.0.0.1
SQUARE_PORT=4000
ENV
  )
fi

# Older launchers saved this fallback permanently. Resume registry updates
# on normal starts without rewriting credentials or overriding a pinned tag.
if [ -z "${1:-}" ] && [ -z "${SQUARE_IMAGE:-}" ] && grep -qx 'SQUARE_IMAGE=agency-square:local' .env; then
  export SQUARE_IMAGE=''
fi

image_is_current() {
  # Compose may include the database dependency in the app's image list.
  db_image=$(docker compose config --images db) || return 1
  image=$(docker compose config --images app | grep -Fxv "$db_image") || return 1
  digests=$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image" 2>/dev/null) || return 1
  [ -n "$digests" ] || return 1

  # Fall back to Docker's normal pull check if Buildx is unavailable.
  remote=$(docker buildx imagetools inspect --format '{{.Manifest.Digest}}' "$image" 2>/dev/null) || return 1
  [ -n "$remote" ] && printf '%s\n' "$digests" | cut -d@ -f2 | grep -Fxq "$remote"
}

docker compose config --quiet
case "${1:-}" in
  --build) docker build -t "$SQUARE_IMAGE" . ;;
  --no-pull) ;;
  "")
    if image_is_current; then
      echo "Agency Square image is up to date."
    elif ! docker compose pull --policy always app; then
      echo "Download failed. Existing containers are unchanged. Retry ./start.sh or use ./start.sh --build from a checkout." >&2
      exit 1
    fi
    ;;
esac

docker compose up -d --wait --wait-timeout 180 db
docker compose up -d --no-deps --pull never --wait --wait-timeout 180 app
docker compose exec -T app sh -c '
  if [ -n "$PHX_HOST" ]; then
    echo "Open https://$PHX_HOST/login"
  else
    echo "Open http://$SQUARE_HTTP_HOST:$SQUARE_PORT/login"
  fi'
