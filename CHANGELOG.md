# Changelog

All notable changes to `journelly-denote` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/), and this project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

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
