# journelly-to-denote-journal

Incrementally sync entries from a [Journelly](https://journelly.com) (`Journelly.org`) file into daily [denote-journal](https://github.com/protesilaos/denote-journal) Org files.

## Features

- **Read-only on `Journelly.org`**: Reads `Journelly.org` via `insert-file-contents` and never edits or truncates it, preventing iCloud sync conflicts with the iOS app.
- **Native `denote-journal` integration**: Uses `denote-journal-path-to-new-or-existing-entry` so your `denote-journal-directory`, `denote-journal-keyword`, and `denote-journal-title-format` settings apply automatically.
- **Chronological merging**: Reverses Journelly's newest-first timeline and inserts `* HH:MM` entries in chronological order into each daily file.
- **Incremental deduplication**: Stamps each imported heading with `:JOURNELLY_ID:` in `:PROPERTIES:` (no external state file needed across Syncthing/machines), with an optional same-day body fallback that still preserves entries carrying unimported photos.
- **Automatic photo resizing**: Copies referenced `Journelly.org.assets/` files into `<denote-journal-directory>/attachments/` with relative `[[file:attachments/...]]` links, resizing large images down to `700` px max width by default using ImageMagick (`magick`/`convert`) or macOS `sips` (never upscaling).
- **Automatic Web Link conversion**: Converts bare `http://` and `https://` Web Links (standalone and inline) into Org `[[url][title]]` links using Emacs built-in HTTP (`<title>` with `og:title` fallback, UTF-8 and GB18030/GBK charset detection, per-run caching, and failure warnings in the report buffer), while skipping Asset Links, existing Org links, code/example blocks, and verbatim spans.
- **Dry-run preview**: Run `M-x journelly-to-denote-journal-preview` (or `C-u M-x journelly-to-denote-journal-sync`) to inspect every change, converted Web Link, and missing asset before writing.

## Requirements

- Emacs 29.1 or later
- `denote` and `denote-journal`
- Optional image resizer: ImageMagick (`magick` or `convert`) or macOS `sips`

## Installation

### From a release tarball (`v0.2.0`)

Download `journelly-to-denote-journal-0.2.0.tar` from the GitHub Releases page and install it in Emacs:

```elisp
M-x package-install-file RET /path/to/journelly-to-denote-journal-0.2.0.tar RET
```

### With `package-vc-install` (Emacs 29+)

```elisp
(package-vc-install
 '(journelly-to-denote-journal
   :url "https://github.com/marcuslannister/journelly-to-denote-journal.git"
   :rev "v0.2.0"))
```

### From a local checkout

```elisp
(use-package journelly-to-denote-journal
  :load-path "~/Projects/journelly-to-denote-journal"
  :commands (journelly-to-denote-journal-sync
             journelly-to-denote-journal-sync-all
             journelly-to-denote-journal-preview
             journelly-to-denote-journal-preview-all
             journelly-to-denote-journal-preview-existing-links
             journelly-to-denote-journal-convert-existing-links)
  :custom
  (journelly-to-denote-journal-source-file
   "~/Library/Mobile Documents/iCloud~com~xenodium~Journelly/Documents/Journelly.org")
  (journelly-to-denote-journal-image-max-width 700)
  (journelly-to-denote-journal-metadata-style 'properties)
  (journelly-to-denote-journal-convert-links t)
  (journelly-to-denote-journal-link-title-timeout 5))
```

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## Commands

- `M-x journelly-to-denote-journal-preview`: Show an incremental dry-run report without writing files (pass `C-u` for a full-scan preview).
- `M-x journelly-to-denote-journal-preview-all`: Show a full-scan dry-run report across all entries in `Journelly.org` without writing files.
- `M-x journelly-to-denote-journal-sync`: Incrementally import new entries from newest to oldest, stopping at the first already-synced `:JOURNELLY_ID:` (pass `C-u` for preview).
- `M-x journelly-to-denote-journal-sync-all`: Scan all entries in `Journelly.org` to catch any older or backdated entries (pass `C-u` for full-scan preview).
- `M-x journelly-to-denote-journal-preview-existing-links`: Preview converting bare Web Links in already-synced `:JOURNELLY_ID:` entries without writing files.
- `M-x journelly-to-denote-journal-convert-existing-links`: Backfill bare Web Links in already-synced `:JOURNELLY_ID:` entries across existing Denote Journal files.

## Testing

```bash
emacs -Q --batch -L . -L /path/to/denote -L /path/to/denote-journal \
  -l journelly-to-denote-journal-test.el -f ert-run-tests-batch-and-exit
```

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
