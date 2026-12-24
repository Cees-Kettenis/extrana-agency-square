#!/bin/sh
set -eu
cd "$(dirname "$0")"

if [ "$#" -ne 0 ]; then
  echo "Usage: ./stop.sh" >&2
  exit 2
fi

docker compose stop --timeout 60 app db
echo "Agency Square and PostgreSQL are stopped. Your data and uploads are saved."
echo "Run ./start.sh to start again."
