# Run Agency Square with Docker

Use Docker with a recent Compose v2 or newer, a POSIX shell and OpenSSL. On Windows, run these commands in WSL with Docker Desktop integration. The published image targets Linux on x86-64. For other architectures, use the local build.

```sh
git clone https://github.com/Cees-Kettenis/extrana-agency-square.git
cd extrana-agency-square
./start.sh
```

Open [Staff sign-in](http://127.0.0.1:4000/login). A fresh installation asks you to create the first manager. Invite colleagues from **Team & roles**. There are no default accounts. Each installation gets its own empty database and media volume. It does not import the workstation database.

On first use the launcher creates a private `.env`. Keep it with the installation. Docker starts PostgreSQL on an internal network and [waits for a successful query](https://docs.docker.com/compose/how-tos/startup-order/) before starting the app. The entrypoint applies any pending migrations before it starts Phoenix. Readiness at `/healthz` checks the database too.

## Choose where it runs

- **This computer** uses `127.0.0.1:4000`. If the port is occupied, set `SQUARE_PORT=4001` in `.env` and rerun `./start.sh`.
- **Trusted LAN**. Set `SQUARE_BIND=192.168.1.20` in `.env`, replacing the example with this computer's private IPv4 address. Rerun `./start.sh` and use the address it prints. Anyone with access can claim the first manager until setup finishes. Complete setup locally first if you want to reserve that role. HTTP is unencrypted.
- **HTTPS**. Complete local setup first. Keep the local bind and set `PHX_HOST=agency.example.com` in `.env` using your real domain. Rerun `./start.sh`. Terminate TLS with a trusted reverse proxy on the same host, preserve Host, overwrite X-Forwarded-Proto with https and forward WebSocket upgrades. This mode disables browser setup. Do not expose PostgreSQL or the HTTP backend to the internet.

## Stop and start again

Run `./stop.sh` to stop Agency Square and PostgreSQL. This keeps the containers, database, uploads and `.env` in place. You can run it again safely.

Run `./start.sh` to check for updates and start again. To resume the same containers without checking the registry, run `docker compose start`.

## Update the app

Run `./start.sh` in the installation directory. The launcher compares the registry digest with the local image and skips the pull when they match. If Docker Buildx cannot check the digest, Docker checks for updates through a normal pull. A failed pull leaves running containers alone.

Once PostgreSQL is ready, Compose leaves an unchanged app running or starts its stopped container. A new image or a change to the app configuration, such as a new port, causes a brief interruption while Compose replaces the app container. The launcher prints the sign-in URL when the app is ready.

- **Existing installs** need the scripts once. Run `git pull --ff-only` in a clone or copy `start.sh`, `stop.sh` and `compose.yaml` into the installation directory. Keep your existing `.env`. The old automatic `agency-square:local` fallback no longer prevents updates.
- **Pinned versions** use `SQUARE_IMAGE=ghcr.io/cees-kettenis/extrana-agency-square:sha-<full-commit>` in `.env`. The launcher pulls that tag until you remove the line. Check database compatibility before reverting to an older release.
- **Local builds** use `./start.sh --build` from a source checkout. This applies to one run. Use `./start.sh --no-pull` to use the locally cached app image without checking the registry. Both modes still need the PostgreSQL image.

## Maintain the installation

```sh
docker compose ps
docker compose logs --tail 80 app db
```

Use the same directory for subsequent runs. Compose derives volume names from the project name. Avoid `down -v`, which deletes data. Protect `.env` and backups. Changing the password in that file alone cannot reset an existing database. Avoid sharing the output of `docker compose config` because it includes secrets.

Before an upgrade, save a consistent copy of both volumes. These commands briefly stop the app, keep PostgreSQL running and write to a new private directory outside the checkout. The workstation backup script does not run in Docker.

```sh
umask 077
backup=$(mktemp -d "$HOME/agency-square-backup.XXXXXXXX")
docker compose stop app
docker compose exec -T db pg_dump -U square -Fc square > "$backup/square.dump"
docker compose cp app:/data/photos "$backup/photos"
cp .env "$backup/"
docker compose start app
echo "$backup"
```

Check that each command succeeded. Keep an encrypted copy off the host.

## Publish and download images

[GitHub Actions](https://github.com/Cees-Kettenis/extrana-agency-square/actions/workflows/container.yml) checks formatting, compilation, translation catalogs and the Elixir test suite with PostgreSQL on pushes and pull requests. Pull requests stop there.

After the checks pass on a push, GitHub builds the release and tests it on a temporary runner. It checks migrations, readiness, uninterrupted repeat starts and data persistence after a stop and restart. It publishes that image as `sha-<full-commit>` to GHCR. Only the current head of `main` updates `latest`. Manual workflow runs follow the same publishing rules. No workflow connects to an installation or restarts a customer's app.

Run the same test job locally with Docker.

```sh
docker build --target test -t square-test:ci .
docker run --rm square-test:ci
```

GitHub Actions uses its built-in token. The public image needs no login. For a minimal install, put `compose.yaml`, `start.sh` and `stop.sh` in the same directory. Use `sh start.sh` and `sh stop.sh` if the downloaded scripts lack execute permissions.
