# Agency Square

Agency Square connects public listings to a private workspace for enquiries, viewings and rent collection. One Phoenix application serves one configured agency. PostgreSQL stores business records. Listing photos live outside the public web directory.

## Start with Docker

Install Docker with Compose v2 and OpenSSL. In a terminal run

```sh
git clone https://github.com/Cees-Kettenis/extrana-agency-square.git
cd extrana-agency-square
./start.sh
```

Open [Agency Square](http://127.0.0.1:4000/login) to create the first manager. Run `./start.sh` again to check for updates. If the image and settings are unchanged, the app keeps running or resumes where it stopped. New releases apply pending migrations before accepting connections.

Run `./stop.sh` to stop Agency Square and PostgreSQL. It keeps your database, uploads and `.env`. Run `./start.sh` to start again. See [Docker setup](docs/docker.md) for LAN access, backups, updates and publishing.

## Start locally without Docker

Use a non-root account with Bash, Elixir 1.20, Erlang/OTP, Hex, Rebar3 and PostgreSQL server tools on PATH. The local build was checked with Elixir 1.20.5, OTP 29 and PostgreSQL 18.6.

```sh
mix setup
mix phx.server
```

On this computer open [Set up your agency](http://localhost:4000/setup). Choose the public agency name, your name, work email and a new password. Setup signs you in as manager and closes. There is no default password. On later visits use [Staff sign in](http://localhost:4000/login).

1. On **Today**, add the property owner. Continue to the listing, upload photos and save a draft. Preview it before publishing.
2. Open **Public site**. Visitors can search, filter, copy a listing link and submit an enquiry. Today updates when a guest submits the form.
3. Open the enquiry and choose **Draft reply** below the customer request. Copy it into your email or messaging app and send it there. For a new enquiry, choose **Mark as replied** after sending to move it to Contacted. You can also book a viewing or find similar properties.
4. Under **Team & roles**, invite colleagues. Give each person their single-use code privately. They set their own password at `/activate`. Codes expire in 24 hours.
5. **Scheduled work** runs every five minutes while the server is online. A manager can pause checks or process work immediately. WhatsApp delivery stays local. Recording payments, payouts or invoices moves no money.

**Save internal update** changes the team's record without messaging the customer. A new team note appears in both History and Team notes. Open **Team notes** to mention a colleague. For a promotional message, use **Messages → Marketing** or **Create marketing message** on the contact.

## Find the next action

- **Guests** can type “2 bed condo under RM3,000”, compare saved homes, estimate move-in costs and request a time. They can also add a viewing immediately after an enquiry without filling out another contact form. The agent confirms the appointment.
- **Agents** open **Today** for due work, then **Inbox** for opportunities and mentions. On an enquiry, use **Find matches** to share a shortlist. Guest feedback goes back to that enquiry. **Calendar** includes day planning and calendar export. Use the writing assistant on the relevant record to prepare a reply, handover or agreement.
- **Property teams** open **Properties** for inspections, documents and history. Use **Contacts** to issue an owner or tenant link. A tenant can report a repair, staff collect a quote, the owner approves it and staff record the actual cost. The statement deducts completed invoices.
- **Managers** use **Team & roles** for invitations, leave cover and CSV transfers. **Agency profile** controls branding, public profiles and optional subscription records. Review commissions on won deals.
- Press `/` to search for a person, property or action. Click the magnifier with the search field empty to return to recent records. Install from **My account** when the browser supports installation on localhost or HTTPS. The app needs a live network connection.

Choose **English**, **Bahasa Melayu** or **简体中文** beside the theme picker. English is the default. The browser remembers your selection. [Translation guide](docs/translations.md).

Enter a Malaysian address such as **Jalan Perak, 50450 Kuala Lumpur**. The editor searches a local map covering all 13 states and three federal territories. Check the suggested area and state. If several places share the same name, add the town or postcode. Some roads and buildings are missing from the map. When a pin already exists, use **Move pin** to accept the suggested change. Open **Map and neighbourhood** to check the area, tap to adjust it or enter coordinates. Save the listing. Visitors can select **Map & travel** on the search page or **View area map** on a home. Properties without coordinates still appear in list results. Map tiles need an internet connection.

The header theme picker follows the system by default. Light and dark overrides stay in the browser and sync across tabs. Dates use Kuala Lumpur time. Prices use RM.

## Local network

To serve the app on one private network interface, replace the address below with this computer's private IPv4 address. Stop any other Phoenix process using that address and port first.

```sh
bin/db start
SQUARE_LAN_IP=192.168.1.20 mix phx.server
```

Anyone who can reach this LAN address can open `/setup`. The first person to complete setup becomes manager. After that, the manager invites colleagues through **Team & roles**. The LAN signing key is created once in `~/.local/share/agency-square/lan.key`. Protect it and keep it out of source control. This is plain HTTP for a trusted private network. Keep it away from the public internet, reverse proxies and sensitive records. Use a dedicated HTTPS deployment before live use.

## Storage and maintenance

- `mix setup` starts the local PostgreSQL cluster, creates the database, applies migrations and builds assets. Repeating setup preserves the workspace. After a restart use `bin/db start`. Stop Phoenix before `bin/db stop`.
- The database lives under `tmp/pg` with a Unix socket under `tmp/pgsock` on port 55438. Keep the checkout path short. Do not discard this directory when cleaning temporary files.
- Run `mix ecto.migrate` after schema changes and `mix assets.build` after JavaScript changes. Use `mix precommit` for compilation, formatting and tests.
- The local server saves a daily copy of PostgreSQL and the media directory, retaining seven days. Run `bin/backup` for a separate manual snapshot. Pass its printed directory to `bin/restore-copy` to check a recovery in a new database. See [backup details](docs/pilot.md). The default photo path is `~/.local/share/agency-square/photos`. Override it with `SQUARE_PHOTO_DIR` before starting the server.
- The application defaults to agency 2. Keep `SQUARE_AGENCY_ID` stable. Agency 1 is reserved for test fixtures and excluded from the workspace. Reset and role shortcuts are available only to the test build.

Optional workstation tools include ImageMagick 7 for logos and photo processing, `qrencode` for brochures, `pdftotext` and Tesseract English for extracting labelled terms, and an offline English Whisper model for voice notes. See [local processing](docs/architecture.md).

See [team access and operations](docs/pilot.md), [architecture](docs/architecture.md), [interfaces](docs/contracts.md), [verification and limitations](docs/verification.md), [the ten-minute test walkthrough](docs/presenter.md) and [customer interviews](docs/interviews.md).
