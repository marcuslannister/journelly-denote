# Three-way update-on-edit with in-drawer fingerprints

Previously, `journelly-denote` skipped every **Journelly Entry** whose `:JOURNELLY_ID:` already existed in its **Denote Journal File**, so edits made in Journelly after the first sync never reached Denote Journal. We decided to support non-destructive, three-way update-on-edit (enabled via `journelly-denote-update-existing`) by storing two fingerprints in each **Synced Entry**'s `:PROPERTIES:` drawer—`:JOURNELLY_SOURCE_HASH:` covering all synced fields (body, tags, **Asset Links**, and location/weather metadata) and `:JOURNELLY_SYNCED_HASH:` covering the written Org entry—and by extending `journelly-denote-sync` with a configurable lookback window (`journelly-denote-update-lookback-days`, default 7 days) alongside full-history `journelly-denote-sync-all`.

## Considered Options

- **Blind overwrite (`Journelly.org` always wins)**: Simpler and needs no target fingerprint, but silently destroys manual edits made to a **Synced Entry** inside Emacs.
- **External state file for fingerprints**: Keeps `:PROPERTIES:` drawers shorter, but breaks the zero-external-state model across Syncthing and multiple machines.
- **Single hash or live rendered-text comparison**: Cannot distinguish a `Journelly.org` edit from a local Emacs edit without either re-fetching **Web Link** titles over HTTP on every unchanged entry or losing conflict detection.
- **Full scan on every `journelly-denote-sync` or updates in `sync-all` only**: Full scan reads every historical **Denote Journal File** on every run, while `sync-all`-only misses routine edits to recent entries once a newer **Journelly Entry** sits above them.

## Consequences

- **Non-destructive archive**: Sync adds new entries and updates unmodified **Synced Entries** in place, but never deletes **Synced Entries** removed from `Journelly.org` and never deletes old files in `attachments/` when an **Asset Link** is removed.
- **Manual Sync Conflict resolution**: When both `Journelly.org` and a **Synced Entry** changed—or when a legacy hashless **Synced Entry** already differs from `Journelly.org`—sync skips the entry and reports a **Sync Conflict** warning instead of overwriting. Legacy **Synced Entries** that still match `Journelly.org` have both fingerprints stamped once without counting as content updates.
- **Identity boundaries stay unchanged**: `:JOURNELLY_ID:` keeps its existing format, so in-place updates apply to unique-minute entries with unchanged timestamps; same-minute body edits (hash-suffixed IDs) and timestamp edits import as new entries.
- **Web Link continuity**: Updating a **Synced Entry** reuses already-converted `[[url][title]]` titles from the existing block before fetching HTTP, and `journelly-denote-convert-existing-links` refreshes `:JOURNELLY_SYNCED_HASH:` only on entries that matched their stored synced hash before conversion.
- **Incremental stop rule**: `journelly-denote-sync` stops only when an entry's `:JOURNELLY_ID:` already exists and its date is older than `today - journelly-denote-update-lookback-days`, so unsynced backlogs older than the lookback window are still imported.
