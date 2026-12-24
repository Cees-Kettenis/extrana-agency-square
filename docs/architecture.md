# How Agency Square works

One Phoenix 1.8 application serves server-rendered LiveViews over HTTP and WebSockets. Ecto is the persistence boundary. The shared layouts, form controls, Inter font, local styles and property photos require no third-party requests at runtime.

## Agency boundary

Staff access is scoped to one configured agency per application instance. Only the test build includes routes for selecting fixture identities. Password sign-in stores an opaque token in a signed cookie. PostgreSQL stores its digest with a 12-hour expiry. The staff hook resolves the active member and agency on mount, navigation, events and change broadcasts. Sign-out revokes the current token. Password, email and role changes and deactivation revoke all tokens for the affected user.

One-time codes have a 24-hour lifetime and only their digests are stored. Passwords use OTP PBKDF2-HMAC-SHA256 with random 16-byte salts and 600,000 iterations. Five bad sign-ins temporarily lock an account for 15 minutes. These times use UTC wall time even during clock simulation. Managers give setup codes to staff directly. Account actions appear in agency activity. Deactivation transfers work in one transaction. The viewing context checks conflicts and replaces obsolete notices. History retains prior authors.

 Scope carries the agency, actor ID and role. Query parameters never select an agency. Agents see assigned work, including contacts on their assigned enquiries. Only managers transfer work or change collection policy. A transferred rent review opens the specific unpaid charge and history. It gives no authority to record a payment on somebody else's tenancy.

Public listing lookups use the configured portfolio agency. Public pages receive a projection with no owner, exact address, access instructions, notes or tenancy data. The internal summary retains only the routing identifiers needed for intake. Every public submission rechecks eligibility inside the stock transaction. A possible duplicate remains provisional until staff review the normalised email or phone match.

The application uses PostgreSQL primary keys and agency-scoped foreign keys. Migration 90 adds deferred cross-context constraints after the owning tables exist. Later matching and renewal tables use composite references. Contexts take a transaction-level advisory lock keyed by agency before competing decisions. This serialises writes for a small agency. Booking exclusion constraints also reject overlapping UTC time ranges for one agent, contact or space. The slot service checks whole-property conflicts and proposes alternatives. Post-commit broadcasts refresh subscribed views. Other processes reload the committed state while the initiating view refreshes directly.

## Ownership and transitions

| Boundary | Decision |
| --- | --- |
| Inventory | Property and access data, spaces, safe adverts, publication state and whole versus room conflict sets. |
| CRM | Identity review, roles, preferences, prospect stages, next action, opportunity history and sale closure. A sale withdraws property stock without a tenancy. |
| Viewings | Customer availability, access, overlapping appointments and revision-specific reminders. A booking reserves time only. |
| Conversion | Re-read the won enquiry, agent, tenant, property owner and listing under lock. Validate selected existing co-tenants. Activate through Rentals, issue one first charge, withdraw conflicting rental stock, cancel affected viewings, flag enquiries and link the tenancy in one transaction. |
| Rentals | Inclusive occupancy dates, charge periods, sen ledger, allocation and reversal history, reminders, escalation and renewal proposals. |
| Communications | Purpose and channel permissions, reviewed templates and campaigns, local outbox state and outcome history. It asks Rentals or Viewings for a current decision at dispatch. |
| Dashboard, Tasks and Activity | Aggregate scoped work lists, maintain dated tasks and show audit history. Filters are carried in the URL. Statements read the same ledger for a single owner. |

## Money, dates and delivery

All stored values use integer sen. Decimal parsing rejects additional precision. Charges cover whole calendar months with no proration, including the first and last partial month. The due date is clamped to month end and the term. Subsequent charges open in the configured lead window when the scheduler runs. Deposits are recorded separately. The ledger derives outstanding amounts from charges less net allocations. Manual allocations must total the receipt and fit unpaid balances. Otherwise, the default applies oldest first. Reversals record a reason and linked negative allocations.

An owner's chosen period selects rent months. Received includes all net allocations against those months as of the current local date. Agents' statements show only their assigned tenancies. Use the manager role for the complete agency statement. No private notes, contact details or tenant names appear in the printable report.

The workspace reads UTC wall time. Only tests use a stored clock. Calendar dates use UTC+08:00. Defaults in `config/config.exs` cover market, portfolio brand, currency display, time-zone label and offset. The fictional fixtures are Penang-specific. The [interface languages](translations.md) share RM field units and MYT scheduling. Supporting other currencies or daylight-saving regions needs localisation and a zone database.

At each run Rentals creates due periods and human reviews before Communications processes due entries. Notifications use stable keys and source revisions. Later steps supersede stale steps. A promised date moves review to the following day. Settlement cancels remaining notices for the charge and resolves its task. A manager can pause a tenancy, and a reviewer can release a charge after recording a reason.

WhatsApp activity stays in the local database. Marketing requires affirmative permission for the current number. Rent and viewing messages need a current source, usable contact and no service-purpose withdrawal. Approval and dispatch both check current eligibility. A reply cancels scheduled outreach to that recipient and creates a task. Staff can check permission, manually copy a campaign message and log their own send. The automated result remains explicitly simulated. A supervised timer runs due work every five minutes on server builds and chooses the first active manager of the configured agency. The activity entry identifies automatic work. An idle run updates only the last result. Leave cover, saved searches and invoices use separate transactions so a rejected change cannot roll back rent processing.

### Enquiry replies and notes

Drafts belong to the writer. Copying text and saving a draft leave the enquiry untouched. After a manual send, `CRM.record_reply/2` rechecks access and the New stage inside the agency transaction. It records the agent's confirmation and moves the enquiry to Contacted. It never queues WhatsApp delivery. The app cannot verify delivery.

Internal edits log the changes to the record. A new note uses the same 1,500-character thread and request ID checks as the Inbox. The note and the edit commit together. The activity feed stores a note reference. Enquiry history resolves its content through the current thread permissions. Earlier free-text updates stay in History.

## Extensions

Matching uses the requested transaction first, then the count of satisfied preferences. The original enquiry breaks ties. Flexible criteria are neutral. Weekly and annual rents compare against a monthly budget on a 52-week or 12-month basis. A shortlist persists, and the preview rechecks public eligibility.

Renewal flags use 90, 60 and 30 days before expiry. The next term starts the day after expiry. A proposal preserves existing terms and creates no reservation or charge. The application records one proposal per tenancy. A signed proposal can be activated with fresh availability checks and a new term. Physical key return and manual deposit refunds have their own history.

Staff uploads are stored per agency outside the static tree. The photo controller verifies current publication eligibility or staff assignment on each request. The original filename is discarded. Back up the directory with the database. Test photo sources are recorded in [the local catalogue](../priv/static/images/homes/sources.txt). The [Inter licence](../priv/static/fonts/inter-LICENSE.txt) accompanies the local font.

## Private links and guest identity

Anonymous visitors keep a signed browser identifier for up to 180 days. Saved searches and favourites use its digest and the configured agency. Search alerts are in-app. The optional post-enquiry viewing step uses a 30-minute encrypted receipt bound to the submitting browser. The request must still match the open, unbooked enquiry, customer, listing and assignment. A potential contact match still needs a staff decision.

Anyone holding a valid customer link can exercise its permitted actions. Shared shortlists last 14 days, owner and tenant access lasts seven days, appointment management lasts 60 days and busy-only calendar feeds last 90 days. Replacing a shortlist or portal link invalidates the older one. Explicit revocation is permanent. Lost access by the portal issuer pauses use while the assignment is invalid. Account credential and role changes revoke calendar subscriptions. Do not share links in public channels. Use HTTPS, suppress access logging of credentials and redact proxy logs before external use. The service worker handles network failure with a reconnect page. It never caches records or queued writes.

## Local processing

The assistant uses editable templates in English, Malay and Chinese. Handovers select relevant lines from supplied text. Labelled terms can be reviewed before conversion. It does not autonomously negotiate, sign agreements or contact guests. Verify dates, money and legal wording. Plain text works independently of media tools. This workstation has Linux timeout and prlimit, pdftotext, Tesseract with English data and uv with cached Python 3.12, faster-whisper 1.2.1 and Systran tiny.en. Transcription is offline, English only. The server does not download models on demand. ImageMagick 7 and qrencode handle images and listing QR codes.

A single configured agency serves the portfolio. Domain fields record the intended host. DNS, certificates and new hosting instances remain operator work. The optional trial and monthly invoices track subscriptions locally. Commission payouts, deposit returns and agency payments are manually recorded amounts. The app does not move money.

## Listing maps

The map hook adapts the Pogomeetups Leaflet implementation. Leaflet 1.9.4 and its licence live in `priv/static/vendor/leaflet`. Opening a visible map loads those assets locally. The browser requests only the displayed tiles and sends the site origin as referrer. The tile service can see the visitor’s IP and viewed region. Address matching runs locally. The browser never requests device location permission.

`Square.Stock.Details` rounds each coordinate to two decimal places on save. `Square.Discovery.Filter` rounds again for map output and groups coincident listings. A public listing ID in the URL restores the selected group after navigation. It must still match the current published results. The detail map shows an 800 m circle around the rounded point. Choose a nearby landmark when recording an area. Approximation alone cannot guarantee anonymity.

An empty map starts at the public area if recognised, otherwise it shows Malaysia using `map_bounds` from `config/config.exs`. `MAP_TILE_URL` accepts an HTTPS XYZ template with `{z}`, `{x}` and `{y}` placeholders. The default is the community OpenStreetMap service. Follow the [OSM tile policy](https://operations.osmfoundation.org/policies/tiles/) and arrange suitable capacity for higher traffic. Adjust the visible attribution if your provider requires it. There is no bulk or offline tile download.

### Local address matching

`Square.Stock.LocationIndex` loads the nationwide name index into shared memory at application startup. `Square.Stock.Geocoder` recognises common street abbreviations, local aliases, state names and Malaysian postcodes, including leading zeroes. A postcode can span more than one state. The matcher narrows candidates using the town, state, postcode and public area. Where possible, a named building or housing estate takes priority over a street. A match always uses one of the rounded locations in the data. A postcode or town gives a general area only. Check the matched name, state and map before saving.

A clear match fills an empty pin. Changing the address updates or clears automatic coordinates. Moving a saved or manually placed pin requires a click. If a name is missing or ambiguous, add the town or postcode, tap the map or enter coordinates. No agency records are used to build this index and the server keeps address queries local.

#### Data and updates

The [downloadable map data](../priv/static/maps/malaysia.tsv.gz) comes from [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) via [Geofabrik’s regional extract](https://download.geofabrik.de/asia/malaysia-singapore-brunei.html) dated 23 December 2026. It is distributed under [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) at `/maps/malaysia.tsv.gz`. The builder uses Malaysian administrative boundaries to exclude neighbouring countries. Each tab-separated row holds a category, a public name and a space-separated list of cells. Each cell contains the numeric MY region code, latitude and longitude in hundredths of a degree, separated by commas.

The separate [postcode table](../priv/maps/postcodes.tsv) uses [GeoNames Malaysian postal codes](https://download.geonames.org/export/zip/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The conversion keeps distinct postcode, state and town combinations and drops the coordinates. Town fallback locations come from OpenStreetMap.

The app ships with both files. Only a data refresh needs Python 3, protoc and the matching Python protobuf runtime. From the project root, save the sorted Geofabrik extract as `tmp/maps/region.osm.pbf` and [GeoNames MY.zip](https://download.geonames.org/export/zip/MY.zip) as `tmp/maps/MY.zip`. Check the published extract checksum. Place [fileformat.proto](https://github.com/openstreetmap/OSM-binary/blob/master/osmpbf/fileformat.proto) and [osmformat.proto](https://github.com/openstreetmap/OSM-binary/blob/master/osmpbf/osmformat.proto) in the same directory. Rebuild both tables, check the per-region counts and run the lookup tests before restarting the app.

```sh
set -e
protoc -Itmp/maps --python_out=tmp/maps tmp/maps/fileformat.proto tmp/maps/osmformat.proto
PYTHONPATH=tmp/maps python3 bin/maps/build.py tmp/maps/region.osm.pbf tmp/maps/malaysia.tsv.gz
python3 bin/maps/postcodes.py tmp/maps/MY.zip >tmp/maps/postcodes.tsv
mv tmp/maps/malaysia.tsv.gz priv/static/maps/
mv tmp/maps/postcodes.tsv priv/maps/
mix test test/stock/geocoder_test.exs
```
