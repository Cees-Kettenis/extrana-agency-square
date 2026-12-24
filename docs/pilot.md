# Team access and operations

Anyone who can reach the LAN server can create the agency at `/setup`. The first person to finish becomes manager. Browser setup is disabled in production. Once the agency exists, setup redirects to sign-in.

Managers invite staff using **Team & roles**. An agent can handle assigned records. A manager can also change permissions, review agency activity and reassign work. Invite a second manager for account recovery. The current manager cannot remove their own role.

Changes to a staff email, password, role or active status revoke existing sessions. When deactivating an agent, choose the person who takes over. A calendar conflict cancels the whole transfer. Reinviting a former colleague restores access after a fresh password setup. Their reassigned work stays with the receiving colleague.

## Operator setup

For an empty installation with browser setup disabled, set `SQUARE_AGENCY_NAME`, `MANAGER_NAME` and `MANAGER_EMAIL` in the server environment. Use the same agency ID and database as the application. Run `mix run priv/repo/first_manager.exs` locally. Deliver the resulting one-time code privately. The manager opens `/activate` within 24 hours. If the code is lost, run `mix run priv/repo/first_manager.exs --reissue` before activation. This works only for the sole pending manager.

## Scheduled checks and recovery

While the server is running it checks rent, outreach, leave cover, saved searches and optional subscription records every five minutes. Review **Scheduled work** to see the latest result. Pausing stops the automatic checks for the agency. A manager can still run them manually. The local backup timer runs independently.

On this workstation, `bin/backup` takes a custom-format dump of the entire development database and copies media under the configured agency lock. The server checks hourly for a completed daily snapshot, starting shortly after launch. The default directory is `~/.local/share/agency-square/backups`. Set `SQUARE_BACKUP_DIR` outside `SQUARE_PHOTO_DIR` to change it. Daily directories expire after seven days. Manual copies remain until the operator removes them. The local copies contain private data and are unencrypted.

Run `bin/restore-copy /absolute/path/to/snapshot` only with a trusted snapshot. It verifies checksums, creates a new PostgreSQL database named `square_recovery_...` and copies the media to a separate directory under `tmp`. Check the records and files together. It leaves the running workspace untouched. Keep separate encrypted off-host backups, protect the signing key and plan a maintenance window for any actual switch. These workstation scripts expect the repository's local Postgres socket. Production needs independent backups and monitoring.

## Before handling real records

1. Use a dedicated deployment with HTTPS, managed secrets, isolated storage and development diagnostics disabled. Test account recovery, session expiry, inter-agency access and permissions. Add manager MFA, network rate limits and verified invitation delivery.
2. Set retention and access policies with the agency. Establish encrypted backups, rehearse a restore and agree on incident response and support ownership. Monitor errors and scheduled work. Alert an operator when scheduled checks or backups stop.
3. Agree on existing record import, export, opening balances, rent rules and photo retention. Reconcile a billing cycle with the agency before relying on the ledger. Keep delivery simulated until there is a reviewed consent process and a chosen provider.
4. Compare observed enquiry-to-confirmation time, duplicated entry, unresolved arrears and missed handovers against the team's previous process. Capture volumes separately from estimates. Ask which result would justify a paid subscription and how much. Record the decision in the [interview guide](interviews.md).

Review bearer-link handling and revocation with the agency. Treat automated drafts as material to check. Live delivery, bank integration, subscription collection and identity verification require separate provider work.
