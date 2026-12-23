# Changelog

All notable changes to `journelly-denote` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/), and this project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.4.3] - 2026-12-23

### Changed
- **Web Links** to Reddit posts and WeChat articles (`mp.weixin.qq.com`) now get their real title: Reddit gets a link-preview bot request, and WeChat gets a request with the user agent of the WeChat app. A Reddit page that still returns only `Reddit` stays bare with a warning.

## [0.4.2] - 2026-12-23

### Changed
- `M-x journelly-denote-set-web-link-title` accepts a pasted `[[url][title]]` link and takes only its title.

## [0.4.1] - 2026-12-23

### Fixed
- A **Synced Entry** with both an explicit `[[url][label]]` link and a bare **Web Link** to the same URL now keeps the fetched title of the bare **Web Link** on update, and a hashless legacy entry no longer raises a false **Sync Conflict** when that title equals the label.

## [0.4.0] - 2026-12-23

### Added
- Interactive command `M-x journelly-denote-set-web-link-title` to set or replace the title of a bare **Web Link** or existing `[[url][title]]` Org link at point, with `http` or `https` in any letter case (with optional programmatic `title` argument), refusing `journelly-denote-source-file` and protected Org contexts and refreshing `:JOURNELLY_SYNCED_HASH:` on clean **Synced Entries** when converting a bare **Web Link** outside the plain-text `Location:` line with no conflicting title (examples in code blocks and verbatim spans do not count) so later syncs do not raise false **Sync Conflicts**.
- Clickable URLs via `goto-address-mode` in the sync, preview, and convert-existing-links report buffers.

### Changed
- Empty-title **Web Link** failure warnings now include the redirected `host/path` (with query strings and fragments stripped) when a redirect occurs, e.g., `no HTML title found; redirected to mp.weixin.qq.com/mp/wappoc_appmsgcaptcha`.

### Fixed
- `M-x journelly-denote-convert-existing-links` now keeps the old `:JOURNELLY_SYNCED_HASH:` when it adds a title on a plain-text `Location:` line, so a later source change raises a **Sync Conflict** instead of silently removing the title.

## [0.3.2] - 2026-12-20

### Fixed
- The `x.com` and `twitter.com` title rules now follow redirects: a short link to an X post gets its real title, and a page that X redirects to keeps its own title and gets the normal user agent. Only the exact host name counts as X.

## [0.3.1] - 2026-12-20

### Fixed
- **Web Links** to `x.com` and `twitter.com` posts now get the author and post text as their title instead of `X`, by requesting the page as a link-preview bot, with a limit of 80 characters; when X still returns only `X`, the URL stays bare with a warning.

## [0.3.0] - 2026-12-07

### Added
- Three-way update-on-edit support for **Synced Entries** using in-drawer `:JOURNELLY_SOURCE_HASH:` and `:JOURNELLY_SYNCED_HASH:` fingerprints, updating unmodified entries in place when `Journelly.org` changes while skipping locally edited entries as **Sync Conflicts** with warnings (`#1`).
- Configurable update settings `journelly-denote-update-existing` (default `t`) and `journelly-denote-update-lookback-days` (default `7`) so `journelly-denote-sync` re-checks recent entries without dropping older unsynced backlogs, while `journelly-denote-sync-all` checks all history.
- Legacy hashless **Synced Entry** handling that silently stamps baseline fingerprints on matching entries (reported separately from content updates as `# (stamp)`) and flags differing legacy entries as **Sync Conflicts**.
- Per-entry saved **Web Link** title preservation during updates, automatic `:JOURNELLY_SYNCED_HASH:` refresh on clean entries during `journelly-denote-convert-existing-links`, and ADR `docs/adr/0001-three-way-update-on-edit.md` plus **Synced Entry** / **Sync Conflict** glossary terms.

### Fixed
- Byte-exact in-place block splicing and chronological merge preserving untouched headers, separators, and trailing whitespace across **Denote Journal Files**, plus fallback chronological sorting for unsorted existing headings.
- TOCTOU destination re-validation before writing in both `journelly-denote-sync` and `journelly-denote-convert-existing-links`, duplicate `:JOURNELLY_ID:` ambiguity detection, `Journelly.org.assets/` path-traversal boundary enforcement, and opening-type matching for `#+begin_src`/`#+begin_example` blocks.

## [0.2.0] - 2026-12-06

### Changed
- Renamed package, files, and symbol prefix from `journelly-to-denote-journal` to `journelly-denote` (existing `:JOURNELLY_ID:` entries remain compatible).

### Added
- Automatic conversion of bare `http://` and `https://` Web Links (standalone and inline) into Org `[[url][title]]` links during sync and preview, fetching HTML `<title>` (with `og:title` fallback), decoding UTF-8 and GB18030/GBK charsets and HTML entities, sanitizing Org brackets, and skipping Asset Links, existing Org `[[...]]` links, `#+begin_src`/`#+begin_example` blocks, and Org verbatim spans.
- Per-run Web Link title caching and failure warnings in the sync and preview report buffers (`*Journelly -> Denote Journal Sync*` / `*Journelly -> Denote Journal Preview*`) while leaving failed URLs bare.
- Customization options `journelly-denote-convert-links` (default `t`) and `journelly-denote-link-title-timeout` (default `5` seconds).
- Org-link-aware same-day body deduplication so manually saved `[[url][title]]` entries deduplicate matching bare Web Links without fetching.
- Full-scan dry-run command `M-x journelly-denote-preview-all`, mirroring `journelly-denote-sync-all` without requiring `C-u`.
- Backfill commands `M-x journelly-denote-preview-existing-links` and `M-x journelly-denote-convert-existing-links` to preview and convert bare Web Links inside already-synced `:JOURNELLY_ID:` entries in existing Denote Journal files.
- Domain glossary in `GLOSSARY.md`, plus agent skill configuration in `AGENTS.md` and `docs/agents/`.

## [0.1.0] - 2026-12-06

### Added
- Read-only incremental sync from iCloud `Journelly.org` into daily `denote-journal` Org files via `M-x journelly-to-denote-journal-sync`, scanning newest-to-oldest and stopping at the first already-synced `:JOURNELLY_ID:`.
- Full-scan command `M-x journelly-to-denote-journal-sync-all` for catching older or backdated Journelly entries, plus dry-run preview via `M-x journelly-to-denote-journal-preview` (or `C-u` prefix on either sync command).
- Chronological `* HH:MM` entry merging delegated to `denote-journal-path-to-new-or-existing-entry`, preserving `#+begin_src`/`#+begin_example` blocks, narrowed open buffers, Org `:tags:`, and demoted inner `* ` headings.
- Deterministic `:JOURNELLY_ID:` deduplication plus exact parsed-entry body deduplication that still preserves entries carrying unimported photos.
- Configurable location and weather metadata rendering (`journelly-to-denote-journal-metadata-style`: `properties`, `plain-text`, or `omit`).
- Relative `attachments/` asset copying with automatic image resizing (`journelly-to-denote-journal-image-max-width`, default `700` px, no upscaling) via ImageMagick (`magick`/`convert` on non-Windows, `[0]` frame selector) or macOS `sips`, warning cleanly on missing local iCloud assets.
- ERT test suite (`journelly-to-denote-journal-test.el`) covering parsing, CRLF handling, metadata styles, deduplication, narrowed buffers, incremental stop, `sync-all`, and image resizing.
