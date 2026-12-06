# Changelog

All notable changes to `journelly-to-denote-journal` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/), and this project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Agent skill configuration in `AGENTS.md` and `docs/agents/`: GitHub issue tracker, default triage labels, and single-context domain docs.

## [0.1.0] - 2026-12-06

### Added
- Read-only incremental sync from iCloud `Journelly.org` into daily `denote-journal` Org files via `M-x journelly-to-denote-journal-sync`, scanning newest-to-oldest and stopping at the first already-synced `:JOURNELLY_ID:`.
- Full-scan command `M-x journelly-to-denote-journal-sync-all` for catching older or backdated Journelly entries, plus dry-run preview via `M-x journelly-to-denote-journal-preview` (or `C-u` prefix on either sync command).
- Chronological `* HH:MM` entry merging delegated to `denote-journal-path-to-new-or-existing-entry`, preserving `#+begin_src`/`#+begin_example` blocks, narrowed open buffers, Org `:tags:`, and demoted inner `* ` headings.
- Deterministic `:JOURNELLY_ID:` deduplication plus exact parsed-entry body deduplication that still preserves entries carrying unimported photos.
- Configurable location and weather metadata rendering (`journelly-to-denote-journal-metadata-style`: `properties`, `plain-text`, or `omit`).
- Relative `attachments/` asset copying with automatic image resizing (`journelly-to-denote-journal-image-max-width`, default `700` px, no upscaling) via ImageMagick (`magick`/`convert` on non-Windows, `[0]` frame selector) or macOS `sips`, warning cleanly on missing local iCloud assets.
- ERT test suite (`journelly-to-denote-journal-test.el`) covering parsing, CRLF handling, metadata styles, deduplication, narrowed buffers, incremental stop, `sync-all`, and image resizing.
