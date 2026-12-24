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

docker compose config --quiet
case "${1:-}" in
  --build) docker build -t "$SQUARE_IMAGE" . ;;
  --no-pull) ;;
  "")
    if ! docker compose pull --policy always app; then
      echo "Download failed. Existing containers are unchanged. Retry ./start.sh or use ./start.sh --build from a checkout." >&2
      exit 1
    fi
    ;;
esac

docker compose up -d --wait --wait-timeout 180 db
docker compose up -d --no-deps --force-recreate --pull never --wait --wait-timeout 180 app
docker compose exec -T app sh -c '
  if [ -n "$PHX_HOST" ]; then
    echo "Open https://$PHX_HOST/login"
  else
    echo "Open http://$SQUARE_HTTP_HOST:$SQUARE_PORT/login"
  fi'
