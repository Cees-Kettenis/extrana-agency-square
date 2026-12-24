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

## Maintain the installation

```sh
docker compose ps
docker compose logs --tail 80 app db
docker compose down
./start.sh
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

For registry updates, run `git pull --ff-only`, `docker compose pull app` and `./start.sh`. Pin a specific build with `SQUARE_IMAGE=ghcr.io/cees-kettenis/extrana-agency-square:sha-<full-commit>` in `.env`. For a source build, use `git pull --ff-only` and `./start.sh --build`. If the first download fails, the launcher builds from the checkout and records `SQUARE_IMAGE=agency-square:local`. Remove that line to switch back to GHCR.

## Publish and download images

Pushes to main trigger the [container workflow](https://github.com/Cees-Kettenis/extrana-agency-square/actions/workflows/container.yml). GitHub Actions builds the release, checks a clean startup and publishes the commit tag and `latest` to GHCR with its built-in token. No personal token goes in the repository, image or Compose file.

[GitHub controls package visibility separately](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility). The owner can open [package settings](https://github.com/users/Cees-Kettenis/packages/container/extrana-agency-square/settings) and choose **Change visibility → Public** to allow anonymous downloads. Public packages cannot be made private again. For a private image, sign in with an account that has access using `docker login ghcr.io -u YOUR_GITHUB_USERNAME` and enter a [GitHub classic token with read:packages](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry) at the password prompt.

Once the image is accessible, you only need `compose.yaml` and `start.sh` in the same folder. Run `sh start.sh`. GitHub hosts the source and image. The application and database run on your Docker host.
