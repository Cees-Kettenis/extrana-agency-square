# Verification and limits

The workspace uses the real clock and password sign-in. The full scheduler scenarios use a separate test build with a fixed clock and fictional people. No production accounts, external messages, payment transfers or public deployments were involved.

## Checks on 24 December 2026

- Created the new database with `MIX_ENV=test MIX_TEST_PARTITION=final1 mix ecto.create`. Under the same environment ran `mix ecto.migrate` through 250, `mix run priv/repo/seeds.exs` twice, then `mix test test/services test/appointments`. All 14 focused tests passed.
- Ran `MIX_TEST_PARTITION=integrated1 ERL_FLAGS="+S 4" mix precommit` against an empty test partition and reran it after the final changes. Both runs passed 252 tests. `mix format --check-formatted`, LAN `mix compile --warnings-as-errors` and `mix assets.build` passed. Automated cases include independent connection booking races, duplicate handling, contact and agency isolation, role changes, ledger corrections, calendar month-end, conversion rollback, settlement before and after escalation, permission withdrawal, signed access links, leave conflicts, upload restrictions, expiry, commissions and idempotent scheduling.
- The empty-workspace Chromium test covered first-manager setup, invitation, linking an owner, photo upload and publication, public enquiry, live Today update, creating and copying a shared shortlist, confirming a booking and signing out and back in. It used 375 × 812 and 1440 × 900.
- Replayed the original fixed-clock workflows at both widths. The additional browser run covered each new workspace entry point, the enquiry-to-viewing receipt, shared favourites appearing live for staff, booking changes and cancellation, simultaneous tenant, owner and staff repair approvals, revocation while viewing, recent history and offline recovery. Guest discovery passed at 320, 375 and 1440 pixels, including saved search opt-in, approximate travel, comparison, move-in estimate and brochure.
- Tested image and PDF term extraction with generated local files and offline English voice transcription with a local sample. These are workstation checks, separate from the portable suite. Panorama controls were also exercised using a local substitute image.
- Ran `bin/backup`, restored with `bin/restore-copy`, and applied all 13 pending migrations to the isolated recovery copy. Took a further manual snapshot immediately before updating the LAN app. Compared counts of agencies, staff, contacts, enquiries, listings and tenancies before and after the migration. Counts matched. Verified that the scheduler ran, restored the automatic daily snapshot into a separate database, compared those counts and checked the restored media against the snapshot.
- From the host, Chromium connected to the private IPv4 address at both widths. The public portfolio and login connected over LiveView, an unauthenticated Today visit redirected to login, and setup stayed closed. Fixture routes were absent. The authenticated workflow ran in the isolated test builds. Physical phones, another LAN computer, installed-app prompts, assistive technology, camera capture, third-party calendar import and a physical printer were not verified.

## Language and map update

- `MIX_TEST_PARTITION=i18n ERL_FLAGS="+S 5" mix precommit` passed 269 tests after the nationwide address lookup update. The PO checks cover 2,221 interface messages and 24 validation messages in each translation. Formatting and Gettext extraction checks passed.
- Chromium checked 42 routes in Malay and Simplified Chinese at 375 and 1440 pixels. Tests cover English fallback, switching back, a discarded edit warning, search, location filters, pin selection, returning from a property, editing and saving its area, and unavailable tiles. Automated map tests use replacement tiles. A separate live check confirmed that OpenStreetMap tiles rendered with origin-only referrers.
- The national extract matched its published checksum. A second build reproduced both lookup files byte for byte. The index contains 219,191 name and postcode rows including aliases. The separate postal directory covers 2,757 distinct codes. Lookup tests check an address in each state and federal territory, repeating street names, shared postcodes and conflicting state hints. Some addresses resolve only to a town or postcode. Coverage varies by location.
- Chromium changed a draft between Kuala Lumpur, Kota Kinabalu, Kuching and Penang. It saved an approved move to Sabah, filtered public listings by the new area and checked that the private unit stayed out of the public page. Entering latitude first on mobile or longitude first on desktop kept focus and both map panels open across autosave.
- Translations still need a native speaker’s review. Map labels come from the tile service. User content and stored messages remain in the language supplied.

## Enquiry update

`mix precommit` passed 273 tests. Formatting, Gettext extraction and PO checks passed with 2,235 interface messages per language. On the isolated server, Chromium checked unchanged saves, team notes, copying a reply, saving a draft, cancelling and confirming a manual reply, and opening marketing from a contact at 375 and 1440 pixels. The language checks and full rehearsal passed at both widths. No test sent a customer message.

## Reproduce the browser checks

Use a free loopback port 4000 and an isolated test database. In the project root, prepare the browser runner once.

```sh
bin/db start
npm install --prefix tmp/browser --no-audit --no-fund playwright-core@1.66.1
export MIX_ENV=test MIX_TEST_PARTITION=browser
mix ecto.create
mix ecto.migrate
mix assets.build
mix run --no-start --no-halt bin/browser_server.exs workspace
```

In another shell run the following command. Set `CHROMIUM` if the browser is outside `/usr/bin/chromium`. Each fresh server process in workspace mode uses its own empty agency in the browser test database.

```sh
NODE_PATH="$PWD/tmp/browser/node_modules" node test/browser/workspace.cjs --test-database
```

Stop the test server and restart it with `fixtures` in place of `workspace`. The fixed-date scenarios reset only the fixture agency in that database. Run the following command in the second shell.

```sh
export NODE_PATH="$PWD/tmp/browser/node_modules"
node test/browser/languages.cjs
node test/browser/form_layout.cjs 4000
node test/browser/enquiry.cjs --confirm-reset
node test/browser/listing_maps.cjs --confirm-reset
node test/browser/expansion.cjs --confirm-reset
node test/discovery/guest.cjs 4000
node test/browser/rehearsal.cjs --confirm-reset
```

## Limits before hosting

- The LAN server uses plain HTTP. Use HTTPS, managed secrets, durable storage and tested backups before collecting sensitive data. Add network rate limits, verified recovery, MFA, retention controls and monitoring. Keep browser setup disabled behind a proxy.
- Checks need an online server and an active manager. Backups are local and unencrypted. Production needs separate managed storage, recovery drills and failure alerts. There is one configured agency per application instance.
- WhatsApp runs locally. Staff may copy permission-checked marketing drafts and record their own sends. Saved search alerts appear in the same browser. Live providers, payment processing, automatic REN verification, DNS provisioning and e-signatures are outside the app.
- File links require a valid grant or staff session. Anyone with an active guest link can use it. File checks do not replace malware scanning. Private documents may remain on disk after deletion. Do not upload sensitive documents to the HTTP installation.
- Natural-language search recognises a limited set of English, Malay and Chinese phrases. The map uses approximate positions and straight-line estimates at 30 km/h. Check travel and access before confirming. Templates in three languages, labelled-field extraction and offline transcription require a person to review the results.
- CSV imports accept up to 250 rows. Listing imports use one owner and agent per file and create whole-property drafts without photos. Publishing requires a photo. Draft recovery covers text. Reattach any unsaved files.
- Rent is billed by full calendar month, with no proration or credit carry-forward. Statements group payments by rent month and subtract completed repair invoices. Key return does not end billing early. Renewal proposals require separate activation. Payouts and subscription invoices are manual records.
- Agency-level locking and in-memory filtering target small teams. Measure load and lock contention before expansion. The install prompt requires browser support and a secure origin. The offline page offers reconnection only.
