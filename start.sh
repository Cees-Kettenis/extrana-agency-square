#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077

case "${1:-}" in
  --build) export SQUARE_IMAGE=agency-square:local ;;
  "") ;;
  *) echo "Usage: ./start.sh [--build]" >&2; exit 2 ;;
esac

first=false
if [ ! -e .env ]; then
  first=true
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

docker compose config --quiet
if [ "${1:-}" = --build ]; then
  docker build -t "$SQUARE_IMAGE" .
elif ! docker compose pull --policy missing app; then
  if [ "$first" != true ] || [ ! -f Dockerfile ] || [ -n "${SQUARE_IMAGE:-}" ]; then exit 1; fi
  echo "Could not download the image. Building from this checkout."
  export SQUARE_IMAGE=agency-square:local
  docker build -t "$SQUARE_IMAGE" .
fi

if [ "$first" = true ] && [ "${SQUARE_IMAGE:-}" = agency-square:local ]; then
  echo 'SQUARE_IMAGE=agency-square:local' >>.env
fi

docker compose up -d --pull missing --wait --wait-timeout 180
docker compose exec -T app sh -c '
  if [ -n "$PHX_HOST" ]; then
    echo "Open https://$PHX_HOST/login"
  else
    echo "Open http://$SQUARE_HTTP_HOST:$SQUARE_PORT/login"
  fi'
