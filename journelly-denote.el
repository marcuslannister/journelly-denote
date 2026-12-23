;;; journelly-denote.el --- Sync Journelly to Denote Journal -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Version: 0.4.2
;; URL: https://github.com/marcuslannister/journelly-denote
;; Package-Requires: ((emacs "29.1") (denote "4.0.0") (denote-journal "0.2.0"))
;; Keywords: outlines, files, convenience

;; This file is NOT part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Incrementally sync entries from a Journelly (`Journelly.org') file into
;; daily `denote-journal' Org files.
;;
;; Design highlights:
;; - Strictly read-only on `Journelly.org' to avoid iCloud sync conflicts with
;;   the iOS app.
;; - Uses `denote-journal-path-to-new-or-existing-entry' so user settings such
;;   as `denote-journal-directory', `denote-journal-keyword', and
;;   `denote-journal-title-format' are respected.
;; - Scans newest-to-oldest within a configurable lookback window (default
;;   7 days) for in-place three-way updates using `:JOURNELLY_SOURCE_HASH:'
;;   and `:JOURNELLY_SYNCED_HASH:' fingerprints alongside `:JOURNELLY_ID:';
;;   skips and warns on Sync Conflicts when a Synced Entry was edited locally
;;   in Emacs, and provides `journelly-denote-sync-all' for full rescans.
;; - Copies referenced `Journelly.org.assets/' files into an `attachments/'
;;   subdirectory with relative Org links, automatically resizing large photos
;;   via ImageMagick (`magick'/`convert') or macOS `sips'.
;; - Converts bare `http://' and `https://' Web Links into Org `[[url][title]]'
;;   links by fetching each page's HTML title (with UTF-8 and GB18030/GBK
;;   charset detection and per-run caching).
;;
;; Interactive commands:
;; - `journelly-denote-preview' (incremental dry-run report buffer)
;; - `journelly-denote-preview-all' (full-scan dry-run report buffer)
;; - `journelly-denote-sync' (incremental sync; `C-u' runs preview)
;; - `journelly-denote-sync-all' (full scan sync; `C-u' runs preview)
;; - `journelly-denote-preview-existing-links' (dry-run preview of
;;   converting Web Links in already-synced `:JOURNELLY_ID:' entries)
;; - `journelly-denote-convert-existing-links' (backfill Web Links
;;   in already-synced `:JOURNELLY_ID:' entries; `C-u' runs preview)
;; - `journelly-denote-set-web-link-title' (set or fix the title of the
;;   Web Link at point)

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'mm-util)
(require 'mm-url)
(require 'ol)
(require 'org-element)
(require 'url)
(require 'denote)
(require 'denote-journal)

(defgroup journelly-denote nil
  "Sync Journelly.org entries into Denote Journal Org files."
  :group 'denote-journal
  :prefix "journelly-denote-")

(defcustom journelly-denote-source-file
  "~/Library/Mobile Documents/iCloud~com~xenodium~Journelly/Documents/Journelly.org"
  "Path to the `Journelly.org' file synced from the Journelly app.
This file is only ever read, never modified."
  :type 'file
  :group 'journelly-denote)

(defcustom journelly-denote-attachments-subdir "attachments"
  "Subdirectory under `denote-journal-directory' for copied Journelly assets.
Links in imported entries use relative paths like `file:attachments/NAME'."
  :type 'string
  :group 'journelly-denote)

(defcustom journelly-denote-metadata-style 'properties
  "How to store Journelly location and weather metadata in imported entries.
- `properties': keep in `:PROPERTIES:' alongside `:JOURNELLY_ID:' and
  fingerprint properties.
- `plain-text': render `Location:', `Coordinates:', and `Weather:' lines.
- `omit': drop location and weather fields (keep only `:JOURNELLY_ID:' and
  fingerprint properties)."
  :type '(choice (const :tag "Org :PROPERTIES: drawer" properties)
                 (const :tag "Plain text lines" plain-text)
                 (const :tag "Omit location and weather" omit))
  :group 'journelly-denote)

(defcustom journelly-denote-image-max-width 700
  "Maximum pixel width for copied image attachments.
Images narrower than or equal to this width are copied without upscaling.
Set to nil to disable automatic image resizing."
  :type '(choice (integer :tag "Max width in pixels")
                 (const :tag "Disable resizing" nil))
  :group 'journelly-denote)

(defcustom journelly-denote-image-quality 85
  "Quality (1-100) passed to ImageMagick when resizing JPEG/WebP images."
  :type 'integer
  :group 'journelly-denote)

(defcustom journelly-denote-image-resizer 'auto
  "Tool used to resize image attachments during sync.
- `auto': prefer ImageMagick (`magick' then `convert'), else macOS `sips'.
- `imagemagick': use `magick' or `convert'.
- `sips': use macOS `sips'.
- nil: never resize; copy original image files."
  :type '(choice (const :tag "Auto-detect (ImageMagick then sips)" auto)
                 (const :tag "ImageMagick (magick/convert)" imagemagick)
                 (const :tag "macOS sips" sips)
                 (const :tag "Copy originals without resizing" nil))
  :group 'journelly-denote)

(defcustom journelly-denote-dedup-by-body t
  "When non-nil, skip entries whose exact trimmed body exists on that day.
Applies only when the entry has no unimported attachment links, so an entry
that adds a new photo is not silently dropped."
  :type 'boolean
  :group 'journelly-denote)

(defcustom journelly-denote-convert-links t
  "When non-nil, convert bare `http://' and `https://' Web Links to Org links.
Fetches each page's HTML title and formats it as `[[url][title]]'."
  :type 'boolean
  :group 'journelly-denote)

(defcustom journelly-denote-link-title-timeout 5
  "Timeout in seconds when fetching a Web Link's page title."
  :type 'number
  :group 'journelly-denote)

(defcustom journelly-denote-update-existing t
  "When non-nil, update unmodified Synced Entries when `Journelly.org' changes.
Uses `:JOURNELLY_SOURCE_HASH:' and `:JOURNELLY_SYNCED_HASH:' in `:PROPERTIES:'
for three-way conflict detection.  When nil, skip every already-synced
`:JOURNELLY_ID:' entry (strict append-only sync)."
  :type 'boolean
  :group 'journelly-denote)

(defcustom journelly-denote-update-lookback-days 7
  "Number of calendar days back `journelly-denote-sync' re-checks for edits.
When `journelly-denote-update-existing' is non-nil, incremental sync stops
only when an entry's `:JOURNELLY_ID:' already exists and its date is strictly
older than `today - journelly-denote-update-lookback-days'.  Set to 0 to
re-check only today's entries during incremental sync; use
`journelly-denote-sync-all' to check full history."
  :type 'integer
  :group 'journelly-denote)

;;;; Internal constants and data structures

(defconst journelly-denote--heading-regexp
  (concat "^\\* \\[\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)"
          "\\(?: [^]0-9]+\\)? "
          "\\([0-9]\\{2\\}:[0-9]\\{2\\}\\)\\]"
          "\\(?:[ \t]+@[ \t]*\\(.*?\\)\\)?"
          "\\(?:[ \t]+:\\([^ \t\r\n]+\\):\\)?[ \t]*\r?$")
  "Regexp matching a Journelly level-1 entry heading.")

(defconst journelly-denote--asset-link-regexp
  (concat "\\[\\[file:\\(\\(?:\\./\\)?Journelly\\.org\\.assets/[^]\n]+\\)\\]"
          "\\(?:\\[\\([^]\n]*\\)\\]\\)?\\]")
  "Regexp matching Org links pointing inside `Journelly.org.assets/'.")

(defconst journelly-denote--image-extensions
  '("jpg" "jpeg" "png" "webp" "heic" "tif" "tiff")
  "Lowercase file extensions treated as resizable images.")

(defconst journelly-denote--non-text-start-regexp
  (concat "^\\(?:"
          "[ \t]*\\(?:[-*+]\\|[0-9]+[.)]\\)[ \t]+"
          "\\|[ \t]*#\\+begin_"
          "\\|[ \t]*|"
          "\\|[ \t]*\\*"
          "\\|[ \t]*\\[\\[file:[^]\n]+\\]\\(?:\\[[^]\n]*\\]\\)?\\][ \t]*$"
          "\\)")
  "Regexp matching body start lines that should not become the heading title.")

(defconst journelly-denote--untimed-minutes 9999
  "Sort key for existing Org headings without a leading `HH:MM' timestamp.")

(defconst journelly-denote--hash-length 16
  "Number of hex characters kept for truncated SHA-1 entry fingerprints.")

(defconst journelly-denote--prop-id "JOURNELLY_ID"
  "Org property name storing the deterministic Journelly entry identifier.")

(defconst journelly-denote--prop-source-hash "JOURNELLY_SOURCE_HASH"
  "Org property name storing the Journelly Entry source fingerprint.")

(defconst journelly-denote--prop-synced-hash "JOURNELLY_SYNCED_HASH"
  "Org property name storing the rendered Synced Entry fingerprint.")

(cl-defstruct (journelly-denote-entry
               (:constructor journelly-denote--make-entry))
  "Parsed entry from `Journelly.org'."
  id
  date
  time
  timestamp
  location
  tags
  properties
  body
  assets)

(cl-defstruct (journelly-denote--web-link-state
               (:constructor journelly-denote--make-web-link-state))
  "Per-run cache and failure warning accumulator for Web Link title lookups."
  (cache (make-hash-table :test #'equal))
  warnings)

(cl-defstruct (journelly-denote-report
               (:constructor journelly-denote--make-report))
  "Result summary produced by preview or sync."
  dry-run
  full-scan
  source-file
  journal-dir
  total-entries
  checked-entries
  stopped-at-id
  days-planned
  added-count
  (updated-count 0)
  (conflict-count 0)
  (stamped-count 0)
  skipped-id-count
  skipped-body-count
  assets-copied
  assets-resized
  assets-existing
  assets-missing
  warnings)

;;;; Parsing Journelly.org

(defun journelly-denote--normalize-newlines (text)
  "Convert CRLF and CR line endings in TEXT to LF."
  (replace-regexp-in-string "\r\n?" "\n" text))

(defun journelly-denote--parse-properties (text)
  "Extract leading `:PROPERTIES:' drawer from LF-normalized TEXT.
Return (ALIST . REMAINING-TEXT)."
  (if (string-match
       "\\`[ \t]*:PROPERTIES:[ \t]*\n\\(\\(?:.\\|\n\\)*?\\)?[ \t]*:END:[ \t]*\n?"
       text)
      (let ((drawer (or (match-string 1 text) ""))
            (rest (substring text (match-end 0)))
            (props nil))
        (dolist (line (split-string drawer "\n" t))
          (when (string-match "^[ \t]*:\\([A-Za-z0-9_-]+\\):[ \t]*\\(.*\\)$" line)
            (push (cons (upcase (match-string 1 line))
                        (string-trim (match-string 2 line)))
                  props)))
        (cons (nreverse props) rest))
    (cons nil text)))

(defun journelly-denote--strip-outer-blank-lines (text)
  "Strip leading and trailing blank lines from TEXT, keeping line indentation."
  (let* ((no-lead (replace-regexp-in-string "\\`\\(?:[ \t]*\n\\)+" "" text))
         (no-trail (replace-regexp-in-string "\\(?:\n[ \t]*\\)+\\'" "" no-lead)))
    (if (string-blank-p no-trail) "" no-trail)))

(defun journelly-denote--normalize-body (text)
  "Strip outer blank lines and collapse 3+ consecutive newlines in TEXT."
  (let* ((stripped (journelly-denote--strip-outer-blank-lines text)))
    (replace-regexp-in-string "\n\\{3,\\}" "\n\n" stripped)))

(defun journelly-denote--extract-assets (text)
  "Return ordered unique relative asset paths referenced in TEXT."
  (let ((pos 0)
        (assets nil))
    (while (string-match journelly-denote--asset-link-regexp text pos)
      (let ((rel (string-remove-prefix "./" (match-string 1 text))))
        (unless (member rel assets)
          (push rel assets)))
      (setq pos (match-end 0)))
    (nreverse assets)))

(defun journelly-denote--entry-base-id (entry)
  "Return base timestamp identifier `YYYY-MM-DDTHH:MM' for ENTRY."
  (format "%sT%s"
          (journelly-denote-entry-date entry)
          (journelly-denote-entry-time entry)))

(defun journelly-denote--assign-ids (entries)
  "Assign deterministic unique IDs to ENTRIES."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (entry entries)
      (let ((base (journelly-denote--entry-base-id entry)))
        (puthash base (1+ (gethash base counts 0)) counts)))
    (dolist (entry entries)
      (let* ((base (journelly-denote--entry-base-id entry))
             (id (if (> (gethash base counts 0) 1)
                     (format "%s-%s"
                             base
                             (substring
                              (secure-hash 'sha1
                                           (concat base "\n"
                                                   (journelly-denote-entry-body entry)))
                              0 8))
                   base)))
        (setf (journelly-denote-entry-id entry) id))))
  entries)

(defun journelly-denote-parse-buffer ()
  "Parse Journelly entries from the current buffer.
Return a list of `journelly-denote-entry' structs in chronological
order (oldest first)."
  (save-excursion
    (goto-char (point-min))
    (let ((entries nil)
          (case-fold-search nil))
      (while (re-search-forward journelly-denote--heading-regexp nil t)
        (let* ((date (match-string-no-properties 1))
               (time (match-string-no-properties 2))
               (raw-loc (match-string-no-properties 3))
               (raw-tags (match-string-no-properties 4))
               (location (let ((trimmed (and raw-loc (string-trim raw-loc))))
                           (unless (or (null trimmed)
                                       (string-empty-p trimmed)
                                       (string= trimmed "-"))
                             trimmed)))
               (tags (when raw-tags (split-string raw-tags ":" t)))
               (body-start (min (1+ (line-end-position)) (point-max)))
               (body-end (save-excursion
                           (goto-char body-start)
                           (if (re-search-forward journelly-denote--heading-regexp
                                                  nil t)
                               (line-beginning-position)
                             (point-max))))
               (raw-section (journelly-denote--normalize-newlines
                             (buffer-substring-no-properties body-start body-end)))
               (parsed-props (journelly-denote--parse-properties raw-section))
               (props (car parsed-props))
               (body (journelly-denote--normalize-body (cdr parsed-props)))
               (assets (journelly-denote--extract-assets body)))
          (push (journelly-denote--make-entry
                 :date date
                 :time time
                 :timestamp (format "%s %s:00" date time)
                 :location location
                 :tags tags
                 :properties props
                 :body body
                 :assets assets)
                entries)))
      ;; `Journelly.org' is newest-first; `push' reverses it to oldest-first.
      (journelly-denote--assign-ids entries))))

(defun journelly-denote-parse-file (file)
  "Read FILE strictly read-only into a temp buffer and parse Journelly entries."
  (let ((expanded (expand-file-name file)))
    (unless (file-readable-p expanded)
      (user-error "Journelly file is not readable: %s" expanded))
    (with-temp-buffer
      (insert-file-contents expanded)
      (journelly-denote-parse-buffer))))

;;;; Asset handling and image resizing

(defun journelly-denote--image-file-p (path)
  "Return non-nil if PATH has a resizable image extension."
  (when-let* ((ext (file-name-extension path)))
    (member (downcase ext) journelly-denote--image-extensions)))

(defun journelly-denote--resolve-resizer ()
  "Return a cons (KIND . EXECUTABLE) for image resizing, or nil."
  (let* ((im-candidates (if (eq system-type 'windows-nt)
                            '((magick . "magick"))
                          '((magick . "magick") (convert . "convert"))))
         (candidates (pcase journelly-denote-image-resizer
                       ('nil nil)
                       ('imagemagick im-candidates)
                       ('sips '((sips . "sips")))
                       (_ (append im-candidates '((sips . "sips")))))))
    (cl-some (lambda (pair)
               (when-let* ((exe (executable-find (cdr pair))))
                 (cons (car pair) exe)))
             candidates)))

(defun journelly-denote--sips-image-width (sips-exe file)
  "Return pixel width of FILE using SIPS-EXE, or nil if unavailable."
  (with-temp-buffer
    (when (zerop (call-process sips-exe nil t nil "-g" "pixelWidth" file))
      (goto-char (point-min))
      (when (re-search-forward "pixelWidth:[ \t]*\\([0-9]+\\)" nil t)
        (string-to-number (match-string 1))))))

(defun journelly-denote--finish-resize (rc src dest tool-label)
  "Verify resize result RC for SRC -> DEST; fall back to copying with TOOL-LABEL."
  (if (and (zerop rc) (file-exists-p dest))
      (list :status 'resized :warning nil)
    (copy-file src dest t t)
    (list :status 'copied
          :warning (format "%s resize failed for %s; copied original"
                           tool-label (file-name-nondirectory src)))))

(defun journelly-denote--resize-or-copy-asset (src dest dry-run)
  "Copy (and resize if configured) asset SRC to DEST.
When DRY-RUN is non-nil, do not write files.
Return a plist (:status STATUS :warning STRING-OR-NIL) where STATUS is one of
`missing', `existing', `resized', or `copied'."
  (cond
   ((not (file-exists-p src))
    (list :status 'missing
          :warning (format "Missing local asset (not downloaded from iCloud?): %s" src)))
   ((file-exists-p dest)
    (list :status 'existing :warning nil))
   ((and journelly-denote-image-max-width
         journelly-denote-image-resizer
         (journelly-denote--image-file-p src))
    (let ((resizer (journelly-denote--resolve-resizer))
          (max-w journelly-denote-image-max-width))
      (if (null resizer)
          (progn
            (unless dry-run
              (make-directory (file-name-directory dest) t)
              (copy-file src dest t t))
            (list :status 'copied
                  :warning (format "No image resizer found; copied original %s"
                                   (file-name-nondirectory src))))
        (if dry-run
            (list :status 'resized :warning nil)
          (make-directory (file-name-directory dest) t)
          (pcase (car resizer)
            ((or 'magick 'convert)
             (let* ((exe (cdr resizer))
                    (args (list (concat src "[0]")
                                "-auto-orient"
                                "-resize" (format "%dx>" max-w)
                                "-strip"
                                "-quality" (number-to-string
                                            journelly-denote-image-quality)
                                dest))
                    (rc (apply #'call-process exe nil nil nil args)))
               (journelly-denote--finish-resize rc src dest "ImageMagick")))
            ('sips
             (let* ((exe (cdr resizer))
                    (width (journelly-denote--sips-image-width exe src)))
               (if (and width (> width max-w))
                   (let ((rc (call-process exe nil nil nil
                                           "--resampleWidth" (number-to-string max-w)
                                           src "--out" dest)))
                     (journelly-denote--finish-resize rc src dest "sips"))
                 (copy-file src dest t t)
                 (list :status 'copied :warning nil)))))))))
   (t
    (unless dry-run
      (make-directory (file-name-directory dest) t)
      (copy-file src dest t t))
    (list :status 'copied :warning nil))))

(defun journelly-denote--rewrite-asset-links (body available-assets)
  "Rewrite `Journelly.org.assets/' links in BODY for assets in AVAILABLE-ASSETS."
  (let ((subdir (string-trim-right journelly-denote-attachments-subdir "/")))
    (replace-regexp-in-string
     journelly-denote--asset-link-regexp
     (lambda (match)
       (let* ((rel (string-remove-prefix "./" (match-string 1 match)))
              (desc (match-string 2 match))
              (fname (file-name-nondirectory rel)))
         (if (member rel available-assets)
             (if (and desc (not (string-empty-p desc)))
                 (format "[[file:%s/%s][%s]]" subdir fname desc)
               (format "[[file:%s/%s]]" subdir fname))
           match)))
     body t t)))

;;;; Web Link conversion

(defvar journelly-denote--active-web-link-state nil
  "Per-run `journelly-denote--web-link-state' bound during sync/preview.")

(defvar journelly-denote--entry-web-link-titles nil
  "Per-entry hash table of saved `URL -> TITLE' pairs during in-place update.
Checked before `journelly-denote--active-web-link-state' so an updated Synced
Entry keeps its own saved Web Link titles even if another entry fetched the
same URL earlier in the run.")

(defconst journelly-denote--web-link-scan-regexp
  (concat "\\(?1:\\[\\[\\(?:\\\\[][]\\|[^][\n]\\)+\\]\\(?:\\[[^]\n]*\\]\\)?\\]\\)"
          "\\|\\(?2:[~=]\\)"
          "\\|\\(?3:https?://[^ \t\r\n<>\"'，。；！？、：（）【】《》「」『』“”‘’…—\u3000]+\\)")
  "Regexp matching Org links, verbatim delimiters, or bare Web Links.")

(defconst journelly-denote--verbatim-pre-chars
  '(?\s ?\t ?\( ?\[ ?\{ ?\" ?\' ?（ ?【 ?「 ?『 ?“ ?‘ ?\u3000)
  "Characters allowed immediately before an Org verbatim (`~' or `=') opener.")

(defconst journelly-denote--verbatim-post-chars
  '(?\s ?\t ?. ?, ?\; ?: ?! ?? ?\) ?\] ?\} ?\" ?\'
        ?， ?。 ?； ?！ ?？ ?、 ?： ?） ?】 ?》 ?」 ?』 ?” ?’ ?… ?— ?\u3000)
  "Characters allowed immediately after an Org verbatim (`~' or `=') closer.")

(defun journelly-denote--match-org-verbatim-end (line start)
  "Return end index (exclusive) of an Org verbatim span at START in LINE, or nil."
  (let ((len (length line))
        (delim (aref line start)))
    (when (and (or (= start 0)
                   (memq (aref line (1- start))
                         journelly-denote--verbatim-pre-chars))
               (< (1+ start) len)
               (not (memq (aref line (1+ start)) '(?\s ?\t))))
      (let ((i (+ start 2))
            (found nil))
        (while (and (not found) (< i len))
          (when (and (eq (aref line i) delim)
                     (not (memq (aref line (1- i)) '(?\s ?\t)))
                     (or (= (1+ i) len)
                         (memq (aref line (1+ i))
                               journelly-denote--verbatim-post-chars)))
            (setq found (1+ i)))
          (setq i (1+ i)))
        found))))

(defconst journelly-denote--closing-delimiters
  '((?\) . ?\() (?\] . ?\[) (?\} . ?\{))
  "Alist mapping closing delimiters to their matching opening delimiters.")

(defun journelly-denote--next-org-block-state (line block-type)
  "Update Org source/example BLOCK-TYPE (`src', `example', or nil) for LINE."
  (let ((low (downcase (string-trim line))))
    (cond
     ((null block-type)
      (cond
       ((string-prefix-p "#+begin_src" low) 'src)
       ((string-prefix-p "#+begin_example" low) 'example)
       (t nil)))
     ((and (eq block-type 'src) (string-prefix-p "#+end_src" low))
      nil)
     ((and (eq block-type 'example) (string-prefix-p "#+end_example" low))
      nil)
     (t block-type))))

(defun journelly-denote--map-lines-outside-blocks (text fn)
  "Apply FN to lines of TEXT outside `#+begin_src' and `#+begin_example' blocks."
  (let ((lines (split-string text "\n"))
        (block-type nil)
        (out nil))
    (dolist (line lines)
      (let ((next-type (journelly-denote--next-org-block-state line block-type)))
        (if (or block-type next-type)
            (push line out)
          (push (funcall fn line) out))
        (setq block-type next-type)))
    (mapconcat #'identity (nreverse out) "\n")))

(defun journelly-denote--split-url-trailing (raw-url)
  "Split RAW-URL into (CLEAN-URL . TRAILING-PUNCT).
Strips trailing sentence punctuation and unmatched closing brackets while
preserving balanced parentheses and brackets inside the URL."
  (let ((end (length raw-url))
        (continue t))
    (while (and continue (> end 0))
      (let* ((ch (aref raw-url (1- end)))
             (opener (cdr (assq ch journelly-denote--closing-delimiters))))
        (cond
         ((memq ch '(?. ?, ?\; ?: ?! ??))
          (setq end (1- end)))
         ((and opener
               (> (cl-count ch raw-url :end end)
                  (cl-count opener raw-url :end end)))
          (setq end (1- end)))
         (t
          (setq continue nil)))))
    (cons (substring raw-url 0 end) (substring raw-url end))))

(defun journelly-denote--charset-to-coding (charset)
  "Convert HTTP/HTML CHARSET name to an Emacs coding system, defaulting to `utf-8'."
  (let* ((norm (and charset (downcase (string-trim charset))))
         (cs (cond
              ((member norm '("gb2312" "gbk" "gb18030" "gb_2312-80" "x-gbk"))
               'gb18030)
              (norm (mm-charset-to-coding-system norm)))))
    (if (and cs (coding-system-p cs)) cs 'utf-8)))

(defun journelly-denote--detect-html-charset (headers raw-body)
  "Detect charset from HTTP HEADERS or leading RAW-BODY meta tags."
  (let ((case-fold-search t)
        (head-slice (substring raw-body 0 (min (length raw-body) 4096))))
    (or (and (string-match
              "^content-type:[^\r\n]*charset=[\"']?\\([^\"'; \t\r\n]+\\)"
              headers)
             (match-string 1 headers))
        (and (string-match
              "<meta[^>]+charset=[\"']?\\([^\"'; \t\r\n/>]+\\)"
              head-slice)
             (match-string 1 head-slice))
        (and (string-match
              "<meta[^>]+content=[\"'][^\"']*charset=\\([^\"'; \t\r\n]+\\)"
              head-slice)
             (match-string 1 head-slice)))))

(defun journelly-denote--decode-html-entities (text)
  "Decode HTML entities in TEXT, preserving unrecognized named entities."
  (replace-regexp-in-string
   "&\\(?:#[xX]\\([0-9a-fA-F]+\\)\\|#\\([0-9]+\\)\\|\\([A-Za-z][A-Za-z0-9]*\\)\\);"
   (lambda (match)
     (let ((hex (match-string 1 match))
           (dec (match-string 2 match))
           (name (match-string 3 match)))
       (cond
        ((or hex dec)
         (let ((cp (string-to-number (or hex dec) (if hex 16 10))))
           (if (characterp cp) (char-to-string cp) match)))
        ((equal (downcase name) "apos") "'")
        (t
         (let ((val (or (cdr (assq (intern name) mm-url-html-entities))
                        (cdr (assq (intern (downcase name)) mm-url-html-entities)))))
           (cond
            ((characterp val) (char-to-string val))
            ((stringp val) val)
            (t match)))))))
   text t t))

(defun journelly-denote--sanitize-web-link-title (raw)
  "Decode HTML entities, collapse whitespace, and sanitize Org brackets in RAW."
  (when raw
    (let* ((decoded (journelly-denote--decode-html-entities raw))
           (collapsed (string-trim
                       (replace-regexp-in-string "[ \t\r\n\u00a0]+" " " decoded)))
           (safe (replace-regexp-in-string
                  "\\[" "{"
                  (replace-regexp-in-string "\\]" "}" collapsed))))
      (unless (string-empty-p safe) safe))))

(defun journelly-denote--extract-og-title (html)
  "Extract sanitized `og:title' meta content from HTML, or return nil."
  (let ((pos 0)
        (case-fold-search t)
        (result nil))
    (while (and (null result)
                (string-match "<meta\\([^>]+\\)>" html pos))
      (setq pos (match-end 0))
      (let ((attrs (match-string 1 html)))
        (when (string-match-p "\\(?:property\\|name\\)=[\"']og:title[\"']" attrs)
          (when (or (string-match "content=\"\\([^\"]*\\)\"" attrs)
                    (string-match "content='\\([^']*\\)'" attrs))
            (setq result (journelly-denote--sanitize-web-link-title
                          (match-string 1 attrs)))))))
    result))

(defun journelly-denote--extract-html-title (html)
  "Extract sanitized `<title>' or `og:title' from HTML, or return nil."
  (let ((case-fold-search t))
    (or (when (string-match "<title[^>]*>\\(\\(?:.\\|\n\\)*?\\)</title>" html)
          (journelly-denote--sanitize-web-link-title (match-string 1 html)))
        (journelly-denote--extract-og-title html))))

(defun journelly-denote--format-org-web-link (url title)
  "Format URL and TITLE as an Org bracket link, escaping brackets in URL."
  (let ((escaped-url (replace-regexp-in-string "[][]" "\\\\\\&" url)))
    (format "[[%s][%s]]" escaped-url title)))

(defvar url-http-target-url)
(declare-function url-http-user-agent-string "url-http")

(defun journelly-denote--url-site (url)
  "Return `x', `reddit', `wechat', or nil for URL, a string or a parsed URL."
  (pcase (downcase (or (url-host (if (stringp url) (url-generic-parse-url url) url))
                       ""))
    ((or "x.com" "www.x.com" "mobile.x.com"
         "twitter.com" "www.twitter.com" "mobile.twitter.com")
     'x)
    ((or "reddit.com" "www.reddit.com" "old.reddit.com") 'reddit)
    ("mp.weixin.qq.com" 'wechat)))

(defun journelly-denote--user-agent-function (default)
  "Return a `url-user-agent' function that uses DEFAULT for most hosts.
X and Reddit send post titles to link-preview bots.  WeChat sends an article,
not a captcha page, to its own app.  url.el calls the function for each
request, so a redirect to or from these sites gets the correct user agent."
  (lambda ()
    (pcase (journelly-denote--url-site url-http-target-url)
      ((or 'x 'reddit) "Twitterbot/1.0")
      ('wechat (concat "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                       "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                       "Mobile/15E148 MicroMessenger/8.0.40"))
      (_ (let* ((url-user-agent default)
                (header (url-http-user-agent-string)))
           (unless (string-empty-p header)
             (string-remove-prefix "User-Agent: " header)))))))

(defun journelly-denote--fetch-web-link-title (url)
  "Fetch HTML title for URL via `url-retrieve-synchronously'.
Return a cons (TITLE . FAILURE-REASON) where TITLE is a non-empty string on
success, or nil with a human-readable FAILURE-REASON string on failure."
  (save-match-data
    (let* ((url-show-status nil)
           (url-user-agent (journelly-denote--user-agent-function url-user-agent))
           (err-msg nil)
           (buf (condition-case err
                    (url-retrieve-synchronously
                     url t t journelly-denote-link-title-timeout)
                  (error
                   (setq err-msg (error-message-string err))
                   nil))))
      (if (not (buffer-live-p buf))
          (cons nil (or err-msg "request failed or timed out"))
        (unwind-protect
            (with-current-buffer buf
              (goto-char (point-min))
              (if (not (re-search-forward "\r?\n\r?\n" nil t))
                  (cons nil "invalid HTTP response")
                (let* ((headers (buffer-substring-no-properties (point-min) (match-beginning 0)))
                       (body-bytes (buffer-substring-no-properties (point) (point-max)))
                       (case-fold-search t)
                       (status (when (string-match "^HTTP/[0-9.]+[ \t]+\\([0-9]\\{3\\}\\)" headers)
                                 (string-to-number (match-string 1 headers))))
                       (mime (when (string-match "^content-type:[ \t]*\\([^;\r\n]+\\)" headers)
                               (downcase (string-trim (match-string 1 headers))))))
                  (cond
                   ((not (and status (<= 200 status 299)))
                    (cons nil (if status (format "HTTP %d" status) "missing HTTP status")))
                   ((not (member mime '("text/html" "application/xhtml+xml")))
                    (cons nil (if mime
                                  (format "non-HTML content-type %s" mime)
                                "missing Content-Type header")))
                   (t
                    (let* ((charset (journelly-denote--detect-html-charset
                                     headers body-bytes))
                           (coding (journelly-denote--charset-to-coding charset))
                           (html (decode-coding-string body-bytes coding))
                           (title (journelly-denote--extract-html-title html))
                           ;; The parsed address after redirects.
                           (final (bound-and-true-p url-http-target-url))
                           (site (journelly-denote--url-site (or final url))))
                      (cond
                       ((null title)
                        (cons nil (concat
                                   "no HTML title found"
                                   ;; url.el encodes URL before the request, so
                                   ;; encode it here too.  Omit the query and
                                   ;; fragment: they can hold temporary tokens.
                                   (when (and final (url-host final)
                                              (not (equal (url-recreate-url final)
                                                          (url-recreate-url
                                                           (url-generic-parse-url
                                                            (url-encode-url url))))))
                                     (format "; redirected to %s%s" (url-host final)
                                             (or (car (url-path-and-query final)) ""))))))
                       ((and (eq site 'x) (string= title "X"))
                        (cons nil "X returned no post title"))
                       ((and (eq site 'reddit) (string= title "Reddit"))
                        (cons nil "Reddit returned no post title"))
                       ;; X puts the whole post in the title.
                       ((and (eq site 'x) (> (length title) 80))
                        (cons (concat (substring title 0 79) "…") nil))
                       (t (cons title nil)))))))))
          (kill-buffer buf))))))

(defun journelly-denote--resolve-web-link-title (url)
  "Resolve title for URL using per-entry saved titles, then per-run cache."
  (or (and journelly-denote--entry-web-link-titles
           (gethash url journelly-denote--entry-web-link-titles))
      (let* ((state journelly-denote--active-web-link-state)
             (cache (and state (journelly-denote--web-link-state-cache state)))
             (cached (and cache (gethash url cache :miss)))
             (res (if (and cache (not (eq cached :miss)))
                      cached
                    (let ((fetched (journelly-denote--fetch-web-link-title url)))
                      (when state
                        (puthash url fetched cache)
                        (when (null (car fetched))
                          (push (format "Failed to fetch title for %s (%s); kept bare URL"
                                        url (or (cdr fetched) "unknown error"))
                                (journelly-denote--web-link-state-warnings state))))
                      fetched))))
        (car res))))

(defun journelly-denote--rewrite-web-links-in-line (line)
  "Convert bare Web Links in LINE while skipping Org links and verbatim spans."
  (let ((pos 0)
        (len (length line))
        (out nil))
    (while (and (< pos len)
                (string-match journelly-denote--web-link-scan-regexp line pos))
      (let ((mstart (match-beginning 0))
            (mend (match-end 0))
            (delim-match (match-string 2 line))
            (raw-url (match-string 3 line)))
        (when (> mstart pos)
          (push (substring line pos mstart) out))
        (cond
         (raw-url
          (let* ((split (journelly-denote--split-url-trailing raw-url))
                 (url (car split))
                 (trail (cdr split))
                 (title (journelly-denote--resolve-web-link-title url)))
            (push (if title
                      (journelly-denote--format-org-web-link url title)
                    url)
                  out)
            (unless (string-empty-p trail)
              (push trail out)))
          (setq pos mend))
         (delim-match
          (let ((span-end (or (journelly-denote--match-org-verbatim-end
                               line mstart)
                              mend)))
            (push (substring line mstart span-end) out)
            (setq pos span-end)))
         (t
          (push (substring line mstart mend) out)
          (setq pos mend)))))
    (when (< pos len)
      (push (substring line pos) out))
    (apply #'concat (nreverse out))))

(defun journelly-denote--extract-bare-web-link-urls (text)
  "Return unique bare `http(s)://' Web Link URLs in TEXT outside code/verbatim."
  (let ((urls nil))
    (journelly-denote--map-lines-outside-blocks
     text
     (lambda (line)
       (let ((pos 0)
             (len (length line)))
         (while (and (< pos len)
                     (string-match journelly-denote--web-link-scan-regexp line pos))
           (let ((mstart (match-beginning 0))
                 (mend (match-end 0))
                 (delim-match (match-string 2 line))
                 (raw-url (match-string 3 line)))
             (cond
              (raw-url
               (let ((url (car (journelly-denote--split-url-trailing raw-url))))
                 (unless (member url urls)
                   (push url urls)))
               (setq pos mend))
              (delim-match
               (setq pos (or (journelly-denote--match-org-verbatim-end line mstart)
                             mend)))
              (t
               (setq pos mend))))))
       line))
    (nreverse urls)))

(defun journelly-denote--web-link-occurrences (text)
  "Return (URL . LINK) for each Web Link in TEXT outside blocks and verbatim.
LINK is the `[[...]]' text of an Org link, or nil for a bare Web Link."
  (let ((found nil))
    (journelly-denote--map-lines-outside-blocks
     text
     (lambda (line)
       (let ((pos 0))
         (while (string-match journelly-denote--web-link-scan-regexp line pos)
           (let ((start (match-beginning 0))
                 (end (match-end 0))
                 (link (match-string 1 line))
                 (raw-url (match-string 3 line)))
             (cond
              ((match-beginning 2)
               (setq end (or (journelly-denote--match-org-verbatim-end line start)
                             end)))
              (raw-url
               (push (list (car (journelly-denote--split-url-trailing raw-url)))
                     found))
              ((and link
                    (string-match
                     "\\`\\[\\[\\(https?://\\(?:\\\\[][]\\|[^][\n]\\)+\\)\\]\\(?:\\[[^]\n]*\\]\\)?\\]\\'"
                     link))
               (push (cons (replace-regexp-in-string
                            "\\\\\\([][]\\)" "\\1" (match-string 1 link))
                           link)
                     found)))
             (setq pos end))))
       line))
    (nreverse found)))

(defun journelly-denote--nth-link-of-url (url n occurrences)
  "Return the LINK of occurrence N of URL in OCCURRENCES, or nil if bare."
  (cdr (nth n (cl-remove url occurrences :key #'car :test-not #'equal))))

(defun journelly-denote--extract-block-web-link-titles (block &optional expected)
  "Return a hash table of `URL -> TITLE' from existing `[[url][title]]' in BLOCK.
Ignores `:PROPERTIES:' drawers, verbatim spans, and code/example blocks.

EXPECTED is the entry rendered from `Journelly.org' with no link conversion.
Links that it has as explicit Org links do not give a title.  When BLOCK and
EXPECTED hold a URL the same number of times, match them by position."
  (cl-flet ((occurrences (entry)
              (let ((parts (journelly-denote--block-drawer-parts entry)))
                (journelly-denote--web-link-occurrences
                 (if parts
                     (concat (plist-get parts :heading) "\n"
                             (plist-get parts :body))
                   entry)))))
    (let ((table (make-hash-table :test #'equal))
          (seen (make-hash-table :test #'equal))
          (found (occurrences block))
          (wanted (and expected (occurrences expected))))
      (pcase-dolist (`(,url . ,link) found)
        (let ((n (gethash url seen 0)))
          (puthash url (1+ n) seen)
          (when (and link
                     (string-match "\\]\\[\\([^]\n]+\\)\\]\\]\\'" link)
                     (not (gethash url table))
                     (not (if (= (cl-count url found :key #'car :test #'equal)
                                 (cl-count url wanted :key #'car :test #'equal))
                              (journelly-denote--nth-link-of-url url n wanted)
                            (member (cons url link) wanted))))
            (puthash url (match-string 1 link) table))))
      table)))

(defun journelly-denote--rewrite-web-links (body)
  "Convert bare Web Links in BODY into Org `[[url][title]]' links."
  (if (not journelly-denote-convert-links)
      body
    (journelly-denote--map-lines-outside-blocks
     body #'journelly-denote--rewrite-web-links-in-line)))

;;;; Formatting Org entries

(defun journelly-denote--demote-level1-headings (text)
  "Demote any level-1 Org headings in TEXT outside source/example blocks."
  (journelly-denote--map-lines-outside-blocks
   text (lambda (line)
          (if (string-prefix-p "* " line)
              (concat "** " (substring line 2))
            line))))

(defun journelly-denote--split-title-and-body (body)
  "Split BODY into (TITLE . REST) where TITLE goes on `* HH:MM TITLE'.
Return (nil . BODY) when the first non-empty line is a list, block, table,
heading, or attachment-only link."
  (let ((trimmed (journelly-denote--strip-outer-blank-lines body)))
    (if (string-empty-p trimmed)
        (cons nil "")
      (let* ((lines (split-string trimmed "\n"))
             (first (car lines))
             (rest (journelly-denote--strip-outer-blank-lines
                    (mapconcat #'identity (cdr lines) "\n"))))
        (if (string-match-p journelly-denote--non-text-start-regexp first)
            (cons nil trimmed)
          (cons (string-trim first) rest))))))

(defun journelly-denote--non-empty (value)
  "Return VALUE if it is a non-empty string, else nil."
  (when (and (stringp value) (not (string-empty-p value)))
    value))

(defun journelly-denote--format-metadata (entry)
  "Return (PROPERTIES-BLOCK . PLAIN-META-LINES) for ENTRY."
  (let* ((id (journelly-denote-entry-id entry))
         (loc (journelly-denote-entry-location entry))
         (props (journelly-denote-entry-properties entry))
         (drawer-items (list (cons journelly-denote--prop-id id)))
         (plain-lines nil))
    (pcase journelly-denote-metadata-style
      ('properties
       (when (and loc (not (assoc "LOCATION" props)))
         (setq drawer-items (append drawer-items (list (cons "LOCATION" loc)))))
       (setq drawer-items (append drawer-items props)))
      ('plain-text
       (when loc
         (push (format "Location: %s" loc) plain-lines))
       (let ((lat (journelly-denote--non-empty (cdr (assoc "LATITUDE" props))))
             (lon (journelly-denote--non-empty (cdr (assoc "LONGITUDE" props)))))
         (when (and lat lon)
           (push (format "Coordinates: %s, %s" lat lon) plain-lines)))
       (let* ((temp (journelly-denote--non-empty
                     (cdr (assoc "WEATHER_TEMPERATURE" props))))
              (cond-str (journelly-denote--non-empty
                         (cdr (assoc "WEATHER_CONDITION" props))))
              (sym (journelly-denote--non-empty
                    (cdr (assoc "WEATHER_SYMBOL" props))))
              (parts (delq nil (list temp cond-str (when sym (format "(%s)" sym))))))
         (when parts
           (push (format "Weather: %s" (string-join parts " ")) plain-lines)))
       (setq plain-lines (nreverse plain-lines)))
      ('omit nil))
    (let ((drawer (concat ":PROPERTIES:\n"
                          (mapconcat (lambda (kv)
                                       (format ":%s: %s" (car kv) (cdr kv)))
                                     drawer-items "\n")
                          "\n:END:")))
      (cons drawer (and plain-lines (string-join plain-lines "\n"))))))

(defun journelly-denote--hash-string (text)
  "Return a deterministic truncated SHA-1 hex digest of UTF-8 encoded TEXT."
  (substring (secure-hash 'sha1 (encode-coding-string text 'utf-8))
             0 journelly-denote--hash-length))

(defun journelly-denote--compute-source-hash (entry)
  "Compute `:JOURNELLY_SOURCE_HASH:' for parsed Journelly ENTRY.
Covers all synced fields (body including Asset Links, tags, location, and
entry properties), independent of display settings."
  (let* ((print-length nil)
         (print-level nil)
         (print-quoted nil)
         (print-circle nil)
         (payload (prin1-to-string
                   (list 'v1
                         (journelly-denote-entry-location entry)
                         (journelly-denote-entry-tags entry)
                         (journelly-denote-entry-properties entry)
                         (journelly-denote-entry-body entry)))))
    (journelly-denote--hash-string payload)))

(defun journelly-denote--block-drawer-parts (block)
  "Parse leading `:PROPERTIES:' drawer of Org entry BLOCK.
Return a plist of drawer components, or nil if no leading drawer exists."
  (let* ((norm (journelly-denote--normalize-newlines block))
         (nl (string-search "\n" norm)))
    (when nl
      (let ((heading (substring norm 0 nl))
            (rest (substring norm (1+ nl))))
        (when (string-match
               "\\`\\([ \t]*:PROPERTIES:[ \t]*\\)\n\\(\\(?:[^\n]*\n\\)*?\\)\\([ \t]*:END:[ \t]*\\)\\(\n\\|\\'\\)"
               rest)
          (let* ((open-line (match-string 1 rest))
                 (inner (match-string 2 rest))
                 (end-line (match-string 3 rest))
                 (sep (match-string 4 rest))
                 (body (substring rest (match-end 0)))
                 (inner-lines (if (string-empty-p inner)
                                  nil
                                (split-string (string-remove-suffix "\n" inner) "\n"))))
            (list :heading heading
                  :open-line open-line
                  :drawer-lines inner-lines
                  :end-line end-line
                  :sep sep
                  :body body)))))))

(defun journelly-denote--reassemble-block-parts (parts drawer-lines)
  "Reassemble an Org entry block from PARTS using DRAWER-LINES."
  (concat (plist-get parts :heading) "\n"
          (plist-get parts :open-line) "\n"
          (if drawer-lines
              (concat (string-join drawer-lines "\n") "\n")
            "")
          (plist-get parts :end-line)
          (plist-get parts :sep)
          (plist-get parts :body)))

(defun journelly-denote--block-property (block key)
  "Return trimmed value of property KEY in BLOCK's leading `:PROPERTIES:' drawer."
  (when-let* ((parts (journelly-denote--block-drawer-parts block))
              (target (upcase key)))
    (cl-some (lambda (line)
               (when (string-match "^[ \t]*:\\([A-Za-z0-9_-]+\\):[ \t]*\\(.*\\)$" line)
                 (when (string= (upcase (match-string 1 line)) target)
                   (string-trim (match-string 2 line)))))
             (plist-get parts :drawer-lines))))

(defun journelly-denote--strip-trailing-newlines (text)
  "Remove trailing newline characters from LF-normalized TEXT, preserving spaces."
  (replace-regexp-in-string "\n+\\'" "" text))

(defun journelly-denote--hash-property-line-p (line)
  "Return non-nil if drawer LINE is a Journelly fingerprint property."
  (let ((case-fold-search t))
    (string-match-p
     (format "^[ \t]*:\\(?:%s\\|%s\\):[ \t]*"
             journelly-denote--prop-source-hash
             journelly-denote--prop-synced-hash)
     line)))

(defun journelly-denote--transform-block-drawer (block fn)
  "Normalize BLOCK, apply FN to its leading drawer lines, and reassemble.
Strips only trailing newline separators, preserving user-editable trailing
spaces on content lines."
  (let ((norm (journelly-denote--strip-trailing-newlines
               (journelly-denote--normalize-newlines block))))
    (if-let* ((parts (journelly-denote--block-drawer-parts norm)))
        (journelly-denote--reassemble-block-parts
         parts (funcall fn (plist-get parts :drawer-lines)))
      norm)))

(defun journelly-denote--strip-block-hashes (block)
  "Return BLOCK with fingerprint lines removed from its leading drawer."
  (journelly-denote--transform-block-drawer
   block (lambda (lines)
           (cl-remove-if #'journelly-denote--hash-property-line-p lines))))

(defun journelly-denote--compute-synced-hash (block)
  "Compute `:JOURNELLY_SYNCED_HASH:' for rendered Org entry BLOCK."
  (journelly-denote--hash-string (journelly-denote--strip-block-hashes block)))

(defun journelly-denote--unwrap-bare-org-web-links (text bare-urls expected-text)
  "Unwrap Org `[[url][desc]]' links in TEXT only when URL is in BARE-URLS.
Preserves a link where EXPECTED-TEXT has an explicit Org link at the same
occurrence of URL, as well as code/example blocks and verbatim spans."
  (if (null bare-urls)
      text
    (let ((expected (and expected-text
                         (journelly-denote--web-link-occurrences expected-text)))
          (seen (make-hash-table :test #'equal)))
      (journelly-denote--map-lines-outside-blocks
     text
     (lambda (line)
       (let ((pos 0)
             (len (length line))
             (out nil))
         (while (and (< pos len)
                     (string-match journelly-denote--web-link-scan-regexp line pos))
           (let ((mstart (match-beginning 0))
                 (mend (match-end 0))
                 (link-match (match-string 1 line))
                 (delim-match (match-string 2 line)))
             (when (> mstart pos)
               (push (substring line pos mstart) out))
             (cond
              (delim-match
               (let ((span-end (or (journelly-denote--match-org-verbatim-end
                                    line mstart)
                                   mend)))
                 (push (substring line mstart span-end) out)
                 (setq pos span-end)))
              (link-match
               (if (and (string-match
                         "\\`\\[\\[\\(https?://\\(?:\\\\[][]\\|[^][\n]\\)+\\)\\]\\(?:\\[[^]\n]*\\]\\)?\\]\\'"
                         link-match)
                        (let ((url (replace-regexp-in-string
                                    "\\\\\\([][]\\)" "\\1"
                                    (match-string 1 link-match))))
                          (let ((n (gethash url seen 0)))
                            (puthash url (1+ n) seen)
                            (and (member url bare-urls)
                                 (not (journelly-denote--nth-link-of-url
                                       url n expected))))))
                   (push (replace-regexp-in-string
                          "\\\\\\([][]\\)" "\\1"
                          (match-string 1 link-match))
                         out)
                 (push link-match out))
               (setq pos mend))
              (t
               (when-let* ((raw-url (match-string 3 line))
                           (url (car (journelly-denote--split-url-trailing raw-url))))
                 (puthash url (1+ (gethash url seen 0)) seen))
               (push (substring line mstart mend) out)
               (setq pos mend)))))
         (when (< pos len)
           (push (substring line pos) out))
         (apply #'concat (nreverse out))))))))

(defun journelly-denote--normalize-legacy-block (block &optional bare-urls expected-text)
  "Normalize Org entry BLOCK for hashless legacy comparison without HTTP.
Unwraps Org Web Links only for URLs in BARE-URLS (preserving explicit Org links
present in EXPECTED-TEXT) and normalizes Org tag alignment on the heading line."
  (let* ((norm (journelly-denote--strip-trailing-newlines
                (journelly-denote--normalize-newlines block)))
         (unwrapped (journelly-denote--unwrap-bare-org-web-links
                     norm bare-urls expected-text))
         (nl (string-search "\n" unwrapped))
         (heading (if nl (substring unwrapped 0 nl) unwrapped))
         (rest (if nl (substring unwrapped nl) ""))
         (norm-heading
          (replace-regexp-in-string
           "[ \t]+\\(:[^ \t\n]+:\\)[ \t]*\\'" " \\1" heading)))
    (concat norm-heading rest)))

(defun journelly-denote--legacy-block-matches-entry-p (entry old-block)
  "Return non-nil if hashless legacy Synced Entry OLD-BLOCK matches ENTRY.
Performs zero HTTP requests, preserves explicit Org link descriptions from
ENTRY, and accepts any of the three `journelly-denote-metadata-style' formats."
  (let* ((subdir (string-trim-right journelly-denote-attachments-subdir "/"))
         (rewritten-assets
          (cl-remove-if-not
           (lambda (rel)
             (string-search (format "file:%s/%s" subdir (file-name-nondirectory rel))
                            old-block))
           (journelly-denote-entry-assets entry)))
         (bare-urls (journelly-denote--extract-bare-web-link-urls
                     (journelly-denote-entry-body entry))))
    (cl-some
     (lambda (style)
       (let* ((journelly-denote-metadata-style style)
              (journelly-denote-convert-links nil)
              (expected (journelly-denote--format-entry-base entry rewritten-assets)))
         (string= (journelly-denote--normalize-legacy-block
                   old-block bare-urls expected)
                  (journelly-denote--normalize-legacy-block expected))))
     '(properties plain-text omit))))

(defun journelly-denote--set-block-hashes (block source-hash synced-hash)
  "Return BLOCK with `:JOURNELLY_SOURCE_HASH:' and `:JOURNELLY_SYNCED_HASH:' set.
Places them right after `:JOURNELLY_ID:' in the leading `:PROPERTIES:' drawer."
  (journelly-denote--transform-block-drawer
   block
   (lambda (lines)
     (let ((cleaned (cl-remove-if #'journelly-denote--hash-property-line-p lines))
           (case-fold-search t)
           (id-re (format "^\\([ \t]*\\):%s:[ \t]+" journelly-denote--prop-id))
           (inserted nil)
           (out nil))
       (dolist (line cleaned)
         (push line out)
         (when (and (not inserted) (string-match id-re line))
           (let ((indent (match-string 1 line)))
             (when source-hash
               (push (format "%s:%s: %s" indent journelly-denote--prop-source-hash source-hash) out))
             (when synced-hash
               (push (format "%s:%s: %s" indent journelly-denote--prop-synced-hash synced-hash) out))
             (setq inserted t))))
       (unless inserted
         (when source-hash
           (push (format ":%s: %s" journelly-denote--prop-source-hash source-hash) out))
         (when synced-hash
           (push (format ":%s: %s" journelly-denote--prop-synced-hash synced-hash) out)))
       (nreverse out)))))

(defun journelly-denote--update-block-synced-hash (block synced-hash)
  "Replace existing `:JOURNELLY_SYNCED_HASH:' value in BLOCK with SYNCED-HASH."
  (journelly-denote--transform-block-drawer
   block
   (lambda (lines)
     (let ((case-fold-search t)
           (re (format "^\\([ \t]*\\):%s:[ \t]*.*$" journelly-denote--prop-synced-hash)))
       (mapcar (lambda (line)
                 (if (string-match re line)
                     (format "%s:%s: %s"
                             (match-string 1 line)
                             journelly-denote--prop-synced-hash
                             synced-hash)
                   line))
               lines)))))

(defun journelly-denote--refresh-synced-hash (old-block new-block)
  "Return NEW-BLOCK, an edit of OLD-BLOCK, with its synced hash refreshed.
Refresh `:JOURNELLY_SYNCED_HASH:' only when OLD-BLOCK is a Synced Entry with no
local edits and the text changed.  Otherwise return NEW-BLOCK as is, so that
local edits stay protected."
  (let ((stored (journelly-denote--block-property
                 old-block journelly-denote--prop-synced-hash)))
    (if (and stored
             (journelly-denote--block-property old-block journelly-denote--prop-id)
             (string= stored (journelly-denote--compute-synced-hash old-block))
             (not (string= old-block new-block)))
        (journelly-denote--update-block-synced-hash
         new-block (journelly-denote--compute-synced-hash new-block))
      new-block)))

(defun journelly-denote--format-entry-base (entry available-assets)
  "Format ENTRY as a level-1 Org entry string without fingerprint properties.
AVAILABLE-ASSETS is the list of relative asset paths that exist locally and
should be rewritten to `attachments/' links."
  (let* ((rewritten (journelly-denote--rewrite-web-links
                     (journelly-denote--rewrite-asset-links
                      (journelly-denote-entry-body entry)
                      available-assets)))
         (split (journelly-denote--split-title-and-body rewritten))
         (title (car split))
         (rest (journelly-denote--demote-level1-headings (cdr split)))
         (tags (journelly-denote-entry-tags entry))
         (heading (concat "* " (journelly-denote-entry-time entry)
                          (if (and title (not (string-empty-p title)))
                              (concat " " title)
                            "")
                          (if tags
                              (concat " :" (string-join tags ":") ":")
                            "")))
         (meta (journelly-denote--format-metadata entry))
         (drawer (car meta))
         (plain-meta (cdr meta))
         (parts (list heading drawer)))
    (when (and plain-meta (not (string-empty-p plain-meta)))
      (setq parts (append parts (list plain-meta))))
    (when (and rest (not (string-empty-p rest)))
      (if (and plain-meta (not (string-empty-p plain-meta)))
          (setq parts (append parts (list "" rest)))
        (setq parts (append parts (list rest)))))
    (string-join parts "\n")))

(defun journelly-denote-format-entry (entry available-assets)
  "Format ENTRY as a Denote Journal level-1 Org entry string.
AVAILABLE-ASSETS is the list of relative asset paths that exist locally and
should be rewritten to `attachments/' links."
  (let* ((base (journelly-denote--format-entry-base entry available-assets))
         (source-hash (journelly-denote--compute-source-hash entry))
         (synced-hash (journelly-denote--compute-synced-hash base)))
    (journelly-denote--set-block-hashes base source-hash synced-hash)))

;;;; Deduplication and chronological merge

(defun journelly-denote--time-to-minutes (hhmm)
  "Convert `HH:MM' string HHMM to integer minutes since midnight."
  (if (and hhmm (string-match "\\`\\([0-9]\\{2\\}\\):\\([0-9]\\{2\\}\\)\\'" hhmm))
      (+ (* 60 (string-to-number (match-string 1 hhmm)))
         (string-to-number (match-string 2 hhmm)))
    journelly-denote--untimed-minutes))

(defun journelly-denote--split-org-journal (text)
  "Split Denote Journal Org file TEXT into (HEADER . ENTRIES).
Each element of ENTRIES is (MINUTES . ENTRY-STRING).  Level-1 `* ' lines
inside `#+begin_src' or `#+begin_example' blocks stay attached to their entry."
  (let ((lines (split-string (journelly-denote--normalize-newlines text) "\n"))
        (header-lines nil)
        (blocks nil)
        (current nil)
        (block-type nil))
    (dolist (line lines)
      (let ((next-type (journelly-denote--next-org-block-state line block-type)))
        (cond
         ((or block-type next-type)
          (if current (push line current) (push line header-lines)))
         ((string-prefix-p "* " line)
          (when current
            (push (nreverse current) blocks))
          (setq current (list line)))
         (current
          (push line current))
         (t
          (push line header-lines)))
        (setq block-type next-type)))
    (when current
      (push (nreverse current) blocks))
    (let ((header (string-trim-right (mapconcat #'identity (nreverse header-lines) "\n")))
          (parsed-blocks
           (mapcar
            (lambda (blk-lines)
              (let* ((first (car blk-lines))
                     (mins (if (string-match "^\\* \\([0-9]\\{2\\}:[0-9]\\{2\\}\\)\\(?: \\|$\\)"
                                             first)
                               (journelly-denote--time-to-minutes
                                (match-string 1 first))
                             journelly-denote--untimed-minutes))
                     (body (string-trim-right (mapconcat #'identity blk-lines "\n"))))
                (cons mins body)))
            (nreverse blocks))))
      (cons header parsed-blocks))))

(defun journelly-denote--strip-asset-links (text)
  "Remove `Journelly.org.assets/' links from TEXT and trim outer whitespace."
  (string-trim
   (replace-regexp-in-string journelly-denote--asset-link-regexp "" text)))

(defun journelly-denote--unwrap-org-web-links (text)
  "Unwrap Org `[[http(s)://url][desc]]' links outside code blocks to raw URLs."
  (journelly-denote--map-lines-outside-blocks
   text
   (lambda (line)
     (replace-regexp-in-string
      "\\[\\[\\(https?://\\(?:\\\\[][]\\|[^][\n]\\)*\\)\\]\\(?:\\[[^]\n]*\\]\\)?\\]"
      (lambda (match)
        (let ((url (match-string 1 match)))
          (save-match-data
            (replace-regexp-in-string "\\\\\\([][]\\)" "\\1" url))))
      line t t))))

(defun journelly-denote--existing-entry-text (entry-block)
  "Extract comparable body text from an existing Org ENTRY-BLOCK."
  (let* ((lines (split-string entry-block "\n"))
         (heading (car lines))
         (title (when heading
                  (string-trim
                   (replace-regexp-in-string
                    "[ \t]+:[^ \t\n]+:[ \t]*\\'" ""
                    (replace-regexp-in-string
                     "\\`\\*[ \t]+\\(?:[0-9]\\{2\\}:[0-9]\\{2\\}[ \t]*\\)?" "" heading)))))
         (rest-raw (mapconcat #'identity (cdr lines) "\n"))
         (rest (string-trim (cdr (journelly-denote--parse-properties rest-raw)))))
    (journelly-denote--unwrap-org-web-links
     (string-trim
      (string-join (cl-remove-if #'string-empty-p (list (or title "") rest)) "\n")))))

(defun journelly-denote--scan-org-journal-blocks (text)
  "Scan Denote Journal Org TEXT into a plist of `:header-end' and `:blocks'.
Each item in `:blocks' is a plist with `:start', `:end', `:minutes', and
`:text', where `:start' and `:end' are exact character offsets in TEXT covering
the block without trailing block-separating newlines (preserving trailing spaces
on content lines).  Level-1 `* ' lines inside `#+begin_src' or `#+begin_example'
blocks stay attached to their enclosing block."
  (let ((len (length text))
        (pos 0)
        (block-type nil)
        (header-end (length text))
        (starts nil))
    (while (< pos len)
      (let* ((nl (string-search "\n" text pos))
             (line-end (or nl len))
             (next-pos (if nl (1+ nl) len))
             (raw-line (substring text pos line-end))
             (line (string-remove-suffix "\r" raw-line))
             (next-type (journelly-denote--next-org-block-state line block-type)))
        (when (and (null block-type) (null next-type)
                   (string-prefix-p "* " line))
          (unless starts (setq header-end pos))
          (push pos starts))
        (setq block-type next-type
              pos next-pos)))
    (setq starts (nreverse starts))
    (let ((blocks nil)
          (rest starts))
      (while rest
        (let* ((bstart (car rest))
               (raw-end (or (cadr rest) len))
               (bend raw-end))
          (while (and (> bend bstart)
                      (or (eq (aref text (1- bend)) ?\n)
                          (eq (aref text (1- bend)) ?\r)))
            (setq bend (1- bend)))
          (let* ((btext (substring text bstart bend))
                 (first-nl (string-search "\n" btext))
                 (first-line (string-remove-suffix
                              "\r" (if first-nl (substring btext 0 first-nl) btext)))
                 (mins (if (string-match "^\\* \\([0-9]\\{2\\}:[0-9]\\{2\\}\\)\\(?: \\|$\\)"
                                         first-line)
                           (journelly-denote--time-to-minutes (match-string 1 first-line))
                         journelly-denote--untimed-minutes)))
            (push (list :start bstart :end bend :minutes mins :text btext) blocks)))
        (setq rest (cdr rest)))
      (list :header-end header-end :blocks (nreverse blocks)))))

(defun journelly-denote--replace-block-ranges (text range-replacements)
  "Apply RANGE-REPLACEMENTS to TEXT without disturbing untouched regions.
RANGE-REPLACEMENTS is a list of (START END NEW-TEXT) non-overlapping ranges."
  (let ((sorted (sort (copy-sequence range-replacements)
                      (lambda (a b) (> (car a) (car b)))))
        (out text))
    (dolist (item sorted)
      (let ((start (nth 0 item))
            (end (nth 1 item))
            (repl (nth 2 item)))
        (setq out (concat (substring out 0 start)
                          repl
                          (substring out end)))))
    out))

(defun journelly-denote--scan-displaced-ids (text)
  "Scan non-code lines of TEXT for `:JOURNELLY_ID:' occurrences.
Return a list of plists with `:kind' `displaced', `:id', `:source-hash',
and `:synced-hash'."
  (let ((lines (split-string (journelly-denote--normalize-newlines text) "\n"))
        (block-type nil)
        (in-drawer nil)
        (drawer-props nil)
        (results nil)
        (case-fold-search t)
        (id-re (format "^[ \t]*:%s:[ \t]+\\(.+\\)$" journelly-denote--prop-id)))
    (cl-flet ((flush-drawer ()
                (when-let* ((id (cdr (assoc journelly-denote--prop-id drawer-props))))
                  (push (list :kind 'displaced
                              :id id
                              :source-hash (cdr (assoc journelly-denote--prop-source-hash
                                                       drawer-props))
                              :synced-hash (cdr (assoc journelly-denote--prop-synced-hash
                                                       drawer-props)))
                        results))
                (setq drawer-props nil
                      in-drawer nil)))
      (dolist (line lines)
        (let ((next-type (journelly-denote--next-org-block-state line block-type)))
          (cond
           ((and (null block-type) next-type)
            (when in-drawer (flush-drawer)))
           ((or block-type next-type)
            nil)
           ((string-match-p "^[ \t]*:PROPERTIES:[ \t]*$" line)
            (when in-drawer (flush-drawer))
            (setq in-drawer t
                  drawer-props nil))
           ((and in-drawer (string-match-p "^[ \t]*:END:[ \t]*$" line))
            (flush-drawer))
           (in-drawer
            (when (string-match "^[ \t]*:\\([A-Za-z0-9_-]+\\):[ \t]*\\(.*\\)$" line)
              (push (cons (upcase (match-string 1 line))
                          (string-trim (match-string 2 line)))
                    drawer-props)))
           ((string-match id-re line)
            (push (list :kind 'displaced
                        :id (string-trim (match-string 1 line))
                        :source-hash nil
                        :synced-hash nil)
                  results)))
          (setq block-type next-type)))
      (when in-drawer (flush-drawer)))
    (nreverse results)))

(defun journelly-denote--index-journal-ids (existing-text)
  "Index all non-code `:JOURNELLY_ID:' occurrences in EXISTING-TEXT.
Return a hash table mapping each ID to a list of match plists (ordered as in
EXISTING-TEXT).  Each match plist has `:kind' (`leading' or `displaced') plus
`:block' (for `leading') or `:source-hash' and `:synced-hash' (for `displaced')."
  (let ((table (make-hash-table :test #'equal)))
    (when (and existing-text (not (string-empty-p existing-text)))
      (let* ((scanned (journelly-denote--scan-org-journal-blocks existing-text))
             (header-end (plist-get scanned :header-end))
             (header (substring existing-text 0 header-end)))
        (cl-flet ((record (id rec)
                    (puthash id (nconc (gethash id table) (list rec)) table)))
          (dolist (rec (journelly-denote--scan-displaced-ids header))
            (record (plist-get rec :id) rec))
          (dolist (blk (plist-get scanned :blocks))
            (let* ((btext (plist-get blk :text))
                   (parts (journelly-denote--block-drawer-parts btext)))
              (if parts
                  (progn
                    (when-let* ((id (journelly-denote--block-property
                                     btext journelly-denote--prop-id)))
                      (record id (list :kind 'leading :id id :block blk)))
                    (let ((body (plist-get parts :body)))
                      (unless (string-empty-p body)
                        (dolist (rec (journelly-denote--scan-displaced-ids body))
                          (record (plist-get rec :id) rec)))))
                (dolist (rec (journelly-denote--scan-displaced-ids btext))
                  (record (plist-get rec :id) rec))))))))
    table))

(defun journelly-denote--entry-duplicate-reason (entry existing-text &optional id-index)
  "Return `id', `body', or nil if ENTRY is already in EXISTING-TEXT.
Uses structural Org block parsing (ignoring `#+begin_src'/`#+begin_example'
blocks) via optional precomputed ID-INDEX."
  (when (and existing-text (not (string-empty-p existing-text)))
    (let ((id (journelly-denote-entry-id entry))
          (index (or id-index (journelly-denote--index-journal-ids existing-text))))
      (cond
       ((gethash id index)
        'id)
       ((and journelly-denote-dedup-by-body
             (let* ((assets (journelly-denote-entry-assets entry))
                    (has-new-asset
                     (cl-some (lambda (rel)
                                (not (string-search (file-name-nondirectory rel) existing-text)))
                              assets))
                    (text-only (journelly-denote--unwrap-org-web-links
                                (journelly-denote--strip-asset-links
                                 (journelly-denote-entry-body entry)))))
               (and (not has-new-asset)
                    (not (string-empty-p text-only))
                    (let ((blocks (cdr (journelly-denote--split-org-journal
                                        existing-text))))
                      (cl-some (lambda (blk)
                                 (string= text-only
                                          (journelly-denote--existing-entry-text
                                           (cdr blk))))
                               blocks)))))
        'body)
       (t nil)))))

(defun journelly-denote--blocks-sorted-p (blocks)
  "Return non-nil if BLOCKS are in non-decreasing chronological order."
  (let ((prev -1)
        (sorted t))
    (dolist (blk blocks)
      (let ((m (plist-get blk :minutes)))
        (when (< m prev)
          (setq sorted nil))
        (setq prev m)))
    sorted))

(defun journelly-denote-merge-org-text (existing-text new-items)
  "Insert NEW-ITEMS chronologically into Denote Journal Org EXISTING-TEXT.
NEW-ITEMS is a list of (HHMM . FORMATTED-ENTRY-STRING).  When existing headings
are already sorted, inserts at exact byte offsets to preserve the header,
separators, and every untouched block verbatim.  When existing headings are
unsorted, sorts all entries chronologically while keeping the verbatim header
prefix and each existing block's raw text (including trailing spaces) intact."
  (if (null new-items)
      existing-text
    (let* ((scanned (journelly-denote--scan-org-journal-blocks existing-text))
           (blocks (plist-get scanned :blocks))
           (indexed nil)
           (idx 0))
      (dolist (item new-items)
        (push (list (journelly-denote--time-to-minutes (car item)) idx (cdr item))
              indexed)
        (setq idx (1+ idx)))
      (setq indexed
            (sort indexed
                  (lambda (a b)
                    (if (/= (nth 0 a) (nth 0 b))
                        (< (nth 0 a) (nth 0 b))
                      (< (nth 1 a) (nth 1 b))))))
      (cond
       ((null blocks)
        (let ((body (mapconcat (lambda (x) (nth 2 x)) indexed "\n")))
          (cond
           ((string-empty-p existing-text)
            (concat body "\n"))
           ((string-suffix-p "\n\n" existing-text)
            (concat existing-text body "\n"))
           ((string-suffix-p "\n" existing-text)
            (concat existing-text "\n" body "\n"))
           (t
            (concat existing-text "\n\n" body "\n")))))
       ((journelly-denote--blocks-sorted-p blocks)
        (let ((groups (make-hash-table :test #'eql))
              (len (length existing-text))
              (replacements nil))
          (dolist (item indexed)
            (let* ((mins (nth 0 item))
                   (text (nth 2 item))
                   (before (cl-find-if (lambda (blk)
                                         (> (plist-get blk :minutes) mins))
                                       blocks))
                   (pos (if before (plist-get before :start) len)))
              (puthash pos (nconc (gethash pos groups) (list text)) groups)))
          (maphash
           (lambda (pos texts)
             (let* ((joined (mapconcat #'identity texts "\n"))
                    (insert-str
                     (if (= pos len)
                         (concat (if (string-suffix-p "\n" existing-text) "" "\n")
                                 joined "\n")
                       (concat joined "\n"))))
               (push (list pos pos insert-str) replacements)))
           groups)
          (journelly-denote--replace-block-ranges existing-text replacements)))
       (t
        (let ((header-prefix (substring existing-text 0 (plist-get scanned :header-end)))
              (combined nil)
              (eidx 0))
          (dolist (blk blocks)
            (push (list (plist-get blk :minutes) 0 eidx (plist-get blk :text))
                  combined)
            (setq eidx (1+ eidx)))
          (dolist (item indexed)
            (push (list (nth 0 item) 1 (nth 1 item) (nth 2 item)) combined))
          (setq combined
                (sort combined
                      (lambda (a b)
                        (cond
                         ((/= (nth 0 a) (nth 0 b)) (< (nth 0 a) (nth 0 b)))
                         ((/= (nth 1 a) (nth 1 b)) (< (nth 1 a) (nth 1 b)))
                         (t (< (nth 2 a) (nth 2 b)))))))
          (concat header-prefix
                  (mapconcat (lambda (x) (nth 3 x)) combined "\n")
                  "\n")))))))

;;;; Denote Journal lookup and writing

(defun journelly-denote--journal-directory ()
  "Return the expanded Denote Journal directory without creating it."
  (let ((dir (cond
              ((stringp denote-journal-directory) denote-journal-directory)
              ((stringp denote-directory) denote-directory)
              ((and (listp denote-directory) (stringp (car denote-directory)))
               (car denote-directory)))))
    (when dir
      (file-name-as-directory (expand-file-name dir)))))

(defun journelly-denote--find-existing-day-file (date-str)
  "Return existing Denote Journal file path for DATE-STR (`YYYY-MM-DD'), or nil.
Does not create any directory or file."
  (let ((dir (journelly-denote--journal-directory)))
    (when (and dir (file-directory-p dir))
      (let* ((internal (denote-valid-date-p (concat date-str " 00:00:00")))
             (denote-directory dir)
             (regexp (denote-journal--filename-regexp internal 'daily))
             (files (denote-directory-files regexp)))
        (car files)))))

(defun journelly-denote--ensure-day-file (timestamp)
  "Return existing or newly created Denote Journal Org file for TIMESTAMP."
  (let* ((denote-file-type 'org)
         (existing-bufs (buffer-list))
         (path (denote-journal-path-to-new-or-existing-entry timestamp 'daily)))
    (when-let* ((buf (get-file-buffer path)))
      (unless (memq buf existing-bufs)
        (with-current-buffer buf
          (when (buffer-modified-p) (save-buffer)))
        (kill-buffer buf)))
    path))

(defun journelly-denote--read-file-text (path)
  "Read full text of PATH, widening safely if PATH is already visited."
  (if-let* ((buf (get-file-buffer path)))
      (with-current-buffer buf
        (save-excursion
          (save-restriction
            (widen)
            (buffer-substring-no-properties (point-min) (point-max)))))
    (with-temp-buffer
      (insert-file-contents path)
      (buffer-string))))

(defun journelly-denote--read-day-cached (date cache)
  "Return plist `(:path :text :id-index)' for DATE, memoized in CACHE."
  (or (gethash date cache)
      (let* ((path (journelly-denote--find-existing-day-file date))
             (text (when path
                     (journelly-denote--read-file-text path)))
             (id-index (journelly-denote--index-journal-ids text))
             (val (list :path path :text text :id-index id-index)))
        (puthash date val cache)
        val)))

(defun journelly-denote--write-file (path content)
  "Write CONTENT to PATH, preserving widening/point if PATH is visited."
  (if-let* ((buf (get-file-buffer path)))
      (with-current-buffer buf
        (save-excursion
          (save-restriction
            (widen)
            (let ((inhibit-read-only t))
              (replace-region-contents (point-min) (point-max) (lambda () content))
              (save-buffer)))))
    (let ((coding-system-for-write 'utf-8))
      (with-temp-file path
        (insert content)))))

;;;; Core sync engine

(defun journelly-denote--group-by-date (entries)
  "Group ENTRIES into an ordered alist of (DATE . ENTRIES-LIST)."
  (let ((groups nil))
    (dolist (entry entries)
      (let* ((date (journelly-denote-entry-date entry))
             (cell (assoc date groups)))
        (if cell
            (setcdr cell (append (cdr cell) (list entry)))
          (setq groups (append groups (list (cons date (list entry))))))))
    (sort groups (lambda (a b) (string< (car a) (car b))))))

(defun journelly-denote--lookback-cutoff-date ()
  "Return `YYYY-MM-DD' cutoff date for incremental update lookback."
  (let* ((now (decode-time (current-time)))
         (days (max 0 (or journelly-denote-update-lookback-days 0)))
         (cutoff (encode-time
                  (list 0 0 12
                        (- (decoded-time-day now) days)
                        (decoded-time-month now)
                        (decoded-time-year now)
                        nil -1 nil))))
    (format-time-string "%Y-%m-%d" cutoff)))

(defun journelly-denote--select-entries (entries full-scan day-cache cutoff-date)
  "Select ENTRIES to inspect, stopping early unless FULL-SCAN is non-nil.
Uses DAY-CACHE to memoize daily file reads.  When
`journelly-denote-update-existing' is non-nil, incremental scan stops only when
an entry's `:JOURNELLY_ID:' already exists and its date is strictly older than
CUTOFF-DATE.  Return a plist with keys `:selected', `:checked', and
`:stopped-at-id'."
  (if full-scan
      (list :selected entries :checked (length entries) :stopped-at-id nil)
    (let ((checked 0)
          (stopped-at-id nil)
          (selected nil))
      (catch 'journelly-stop
        (dolist (entry (reverse entries))
          (setq checked (1+ checked))
          (let* ((date (journelly-denote-entry-date entry))
                 (day-info (journelly-denote--read-day-cached date day-cache))
                 (dup (journelly-denote--entry-duplicate-reason
                       entry
                       (plist-get day-info :text)
                       (plist-get day-info :id-index))))
            (push entry selected)
            (when (and (eq dup 'id)
                       (or (not journelly-denote-update-existing)
                           (and cutoff-date (string< date cutoff-date))))
              (setq stopped-at-id (journelly-denote-entry-id entry))
              (throw 'journelly-stop nil)))))
      (list :selected selected :checked checked :stopped-at-id stopped-at-id))))

(defun journelly-denote--asset-within-root-p (src assets-root)
  "Return non-nil if resolved SRC stays inside resolved ASSETS-ROOT."
  (let* ((root (file-name-as-directory (file-truename assets-root)))
         (real-src (file-truename src)))
    (and (string-prefix-p root real-src)
         (> (length real-src) (length root))
         (not (file-directory-p real-src)))))

(defun journelly-denote--process-entry-assets (entry source-dir attach-dir dry-run)
  "Process attachments for ENTRY between SOURCE-DIR and ATTACH-DIR.
Rejects any asset whose resolved path escapes `Journelly.org.assets/' under
SOURCE-DIR.  Return a plist of `:available', `:statuses', `:counts', and
`:warnings'."
  (let ((assets-root (expand-file-name "Journelly.org.assets" source-dir))
        (available nil)
        (statuses nil)
        (warnings nil)
        (copied 0)
        (resized 0)
        (existing 0)
        (missing 0))
    (dolist (rel (journelly-denote-entry-assets entry))
      (let* ((src (expand-file-name rel source-dir))
             (dest (expand-file-name (file-name-nondirectory rel) attach-dir))
             (res (if (journelly-denote--asset-within-root-p src assets-root)
                      (journelly-denote--resize-or-copy-asset src dest dry-run)
                    (list :status 'missing
                          :warning (format "Rejected asset outside Journelly.org.assets/: %s"
                                           rel))))
             (st (plist-get res :status))
             (warn (plist-get res :warning)))
        (when warn (push warn warnings))
        (pcase st
          ('missing (setq missing (1+ missing)))
          ('existing (setq existing (1+ existing)) (push rel available))
          ('resized (setq resized (1+ resized)) (push rel available))
          ('copied (setq copied (1+ copied)) (push rel available)))
        (push (cons (file-name-nondirectory rel) st) statuses)))
    (list :available (nreverse available)
          :statuses (nreverse statuses)
          :warnings (nreverse warnings)
          :copied copied
          :resized resized
          :existing existing
          :missing missing)))

(defun journelly-denote--duplicate-matches-unchanged-p (matches current-source)
  "Return non-nil if every entry in MATCHES is clean and matches CURRENT-SOURCE."
  (cl-every
   (lambda (m)
     (when (eq (plist-get m :kind) 'leading)
       (let* ((old-block (plist-get (plist-get m :block) :text))
              (stored-source (journelly-denote--block-property
                              old-block journelly-denote--prop-source-hash))
              (stored-synced (journelly-denote--block-property
                              old-block journelly-denote--prop-synced-hash)))
         (and stored-source stored-synced
              (string= stored-source current-source)))))
   matches))

(defun journelly-denote--run (dry-run &optional full-scan)
  "Execute sync (or dry-run when DRY-RUN is non-nil) and return a report struct.
Unless FULL-SCAN is non-nil, scan `Journelly.org' from newest to oldest.
When `journelly-denote-update-existing' is non-nil, incremental scan re-checks
entries on or after `today - journelly-denote-update-lookback-days' and stops
at the first already-synced `:JOURNELLY_ID:' strictly older than that cutoff."
  (let* ((source-file (expand-file-name journelly-denote-source-file))
         (source-dir (file-name-directory source-file))
         (journal-dir (journelly-denote--journal-directory))
         (attach-dir (expand-file-name journelly-denote-attachments-subdir journal-dir))
         (entries (journelly-denote-parse-file source-file))
         (day-cache (make-hash-table :test #'equal))
         (cutoff-date (when (and (not full-scan) journelly-denote-update-existing)
                        (journelly-denote--lookback-cutoff-date)))
         (selection (journelly-denote--select-entries
                     entries full-scan day-cache cutoff-date))
         (grouped (journelly-denote--group-by-date (plist-get selection :selected)))
         (added-count 0)
         (updated-count 0)
         (conflict-count 0)
         (stamped-count 0)
         (skipped-id-count 0)
         (skipped-body-count 0)
         (assets-copied 0)
         (assets-resized 0)
         (assets-existing 0)
         (assets-missing 0)
         (warnings nil)
         (days-planned nil)
         (journelly-denote--active-web-link-state
          (journelly-denote--make-web-link-state)))
    (dolist (group grouped)
      (let* ((date (car group))
             (day-entries (cdr group))
             (day-info (journelly-denote--read-day-cached date day-cache))
             (existing-path (plist-get day-info :path))
             (existing-text (plist-get day-info :text))
             (id-index (plist-get day-info :id-index))
             (replaced-ids (make-hash-table :test #'equal))
             (range-replacements nil)
             (to-add nil)
             (day-log nil)
             (day-added 0)
             (day-updated 0)
             (day-stamped 0))
        (cl-flet ((record-conflict (entry id reason)
                    (setq conflict-count (1+ conflict-count)
                          warnings (nconc warnings
                                          (list (format "Sync Conflict in %s for :%s: %s (%s); skipped"
                                                        (file-name-nondirectory existing-path)
                                                        journelly-denote--prop-id
                                                        id reason))))
                    (push (list :action 'conflict :entry entry) day-log)))
          (dolist (entry day-entries)
            (let ((dup (journelly-denote--entry-duplicate-reason
                        entry existing-text id-index)))
              (pcase dup
                ('id
                 (let* ((id (journelly-denote-entry-id entry))
                        (matches (gethash id id-index))
                        (outside-window (and cutoff-date (string< date cutoff-date))))
                   (if (or (not journelly-denote-update-existing)
                           outside-window
                           (null matches))
                       (progn
                         (setq skipped-id-count (1+ skipped-id-count))
                         (push (list :action 'skip-id :entry entry) day-log))
                     (let ((current-source (journelly-denote--compute-source-hash entry)))
                       (cond
                        ((or (> (length matches) 1) (gethash id replaced-ids))
                         (if (and (not (gethash id replaced-ids))
                                  (journelly-denote--duplicate-matches-unchanged-p
                                   matches current-source))
                             (progn
                               (setq skipped-id-count (1+ skipped-id-count))
                               (push (list :action 'skip-id :entry entry) day-log))
                           (record-conflict entry id "ambiguous duplicate :JOURNELLY_ID:")))
                        ((eq (plist-get (car matches) :kind) 'displaced)
                         (let ((stored-source (plist-get (car matches) :source-hash))
                               (stored-synced (plist-get (car matches) :synced-hash)))
                           (if (and stored-source stored-synced
                                    (string= stored-source current-source))
                               (progn
                                 (setq skipped-id-count (1+ skipped-id-count))
                                 (push (list :action 'skip-id :entry entry) day-log))
                             (record-conflict
                              entry id "Synced Entry drawer is displaced from leading position"))))
                        (t
                         (let* ((blk (plist-get (car matches) :block))
                                (old-block (plist-get blk :text))
                                (bstart (plist-get blk :start))
                                (bend (plist-get blk :end))
                                (stored-source (journelly-denote--block-property
                                                old-block journelly-denote--prop-source-hash))
                                (stored-synced (journelly-denote--block-property
                                                old-block journelly-denote--prop-synced-hash)))
                           (cond
                            ((and stored-source stored-synced
                                  (string= stored-source current-source))
                             (setq skipped-id-count (1+ skipped-id-count))
                             (push (list :action 'skip-id :entry entry) day-log))
                            ((and stored-source stored-synced
                                  (string= stored-synced
                                           (journelly-denote--compute-synced-hash old-block)))
                             (let* ((ares (journelly-denote--process-entry-assets
                                           entry source-dir attach-dir dry-run))
                                    (journelly-denote--entry-web-link-titles
                                     (journelly-denote--extract-block-web-link-titles
                                      old-block
                                      (let ((journelly-denote-convert-links nil))
                                        (journelly-denote--format-entry-base
                                         entry (plist-get ares :available)))))
                                    (formatted (journelly-denote-format-entry
                                                entry (plist-get ares :available))))
                               (setq assets-copied (+ assets-copied (plist-get ares :copied))
                                     assets-resized (+ assets-resized (plist-get ares :resized))
                                     assets-existing (+ assets-existing (plist-get ares :existing))
                                     assets-missing (+ assets-missing (plist-get ares :missing))
                                     warnings (nconc warnings (plist-get ares :warnings)))
                               (puthash id t replaced-ids)
                               (push (list bstart bend formatted) range-replacements)
                               (setq day-updated (1+ day-updated))
                               (push (list :action 'update
                                           :entry entry
                                           :formatted formatted
                                           :assets (plist-get ares :statuses))
                                     day-log)))
                            ((or stored-source stored-synced)
                             (record-conflict entry id "both Journelly.org and Synced Entry changed"))
                            ((journelly-denote--legacy-block-matches-entry-p entry old-block)
                             (let* ((synced-hash (journelly-denote--compute-synced-hash old-block))
                                    (stamped (journelly-denote--set-block-hashes
                                              old-block current-source synced-hash)))
                               (puthash id t replaced-ids)
                               (push (list bstart bend stamped) range-replacements)
                               (setq day-stamped (1+ day-stamped))
                               (push (list :action 'stamp :entry entry) day-log)))
                            (t
                             (record-conflict entry id "legacy Synced Entry differs from Journelly.org"))))))))))
                ('body
                 (setq skipped-body-count (1+ skipped-body-count))
                 (push (list :action 'skip-body :entry entry) day-log))
                (_
                 (let* ((ares (journelly-denote--process-entry-assets
                               entry source-dir attach-dir dry-run))
                        (formatted (journelly-denote-format-entry
                                    entry (plist-get ares :available))))
                   (setq assets-copied (+ assets-copied (plist-get ares :copied))
                         assets-resized (+ assets-resized (plist-get ares :resized))
                         assets-existing (+ assets-existing (plist-get ares :existing))
                         assets-missing (+ assets-missing (plist-get ares :missing))
                         warnings (nconc warnings (plist-get ares :warnings)))
                   (push (cons (journelly-denote-entry-time entry) formatted) to-add)
                   (setq day-added (1+ day-added))
                   (push (list :action 'add
                               :entry entry
                               :formatted formatted
                               :assets (plist-get ares :statuses))
                         day-log)))))))
        (setq to-add (nreverse to-add))
        (let ((target-path existing-path)
              (has-replacements (not (null range-replacements)))
              (write-aborted nil))
          (when (and (not dry-run) (or has-replacements to-add))
            (cond
             (existing-path
              (let ((live-text (when (or (get-file-buffer existing-path)
                                         (file-exists-p existing-path))
                                 (journelly-denote--read-file-text existing-path))))
                (if (not (equal live-text existing-text))
                    (setq write-aborted t
                          warnings (nconc warnings
                                          (list (format "Skipped writing %s (%s): file changed during sync; re-run sync to apply changes"
                                                        (file-name-nondirectory existing-path)
                                                        date))))
                  (let* ((after-repl (if has-replacements
                                         (journelly-denote--replace-block-ranges
                                          existing-text range-replacements)
                                       existing-text))
                         (final-text (if to-add
                                         (journelly-denote-merge-org-text after-repl to-add)
                                       after-repl)))
                    (journelly-denote--write-file existing-path final-text)))))
             (t
              (if-let* ((appeared (journelly-denote--find-existing-day-file date)))
                  (setq write-aborted t
                        warnings (nconc warnings
                                        (list (format "Skipped writing %s (%s): file appeared during sync; re-run sync to apply changes"
                                                      (file-name-nondirectory appeared)
                                                      date))))
                (setq target-path (journelly-denote--ensure-day-file
                                   (journelly-denote-entry-timestamp
                                    (car day-entries))))
                (let* ((base-text (journelly-denote--read-file-text target-path))
                       (final-text (journelly-denote-merge-org-text base-text to-add)))
                  (journelly-denote--write-file target-path final-text))))))
          (if write-aborted
              (setq day-log
                    (mapcar (lambda (item)
                              (if (memq (plist-get item :action) '(add update stamp))
                                  (plist-put (copy-sequence item) :action 'aborted)
                                item))
                            day-log))
            (setq added-count (+ added-count day-added)
                  updated-count (+ updated-count day-updated)
                  stamped-count (+ stamped-count day-stamped)))
          (push (list :date date
                      :existing (and existing-path t)
                      :path target-path
                      :items (nreverse day-log))
                days-planned))))
    (journelly-denote--make-report
     :dry-run dry-run
     :full-scan (and full-scan t)
     :source-file source-file
     :journal-dir journal-dir
     :total-entries (length entries)
     :checked-entries (plist-get selection :checked)
     :stopped-at-id (plist-get selection :stopped-at-id)
     :days-planned (nreverse days-planned)
     :added-count added-count
     :updated-count updated-count
     :conflict-count conflict-count
     :stamped-count stamped-count
     :skipped-id-count skipped-id-count
     :skipped-body-count skipped-body-count
     :assets-copied assets-copied
     :assets-resized assets-resized
     :assets-existing assets-existing
     :assets-missing assets-missing
     :warnings (nconc warnings
                      (nreverse (journelly-denote--web-link-state-warnings
                                 journelly-denote--active-web-link-state))))))

;;;; Report formatting and interactive commands

(defun journelly-denote-format-report (report)
  "Render REPORT as a human-readable text summary."
  (let ((dry-run (journelly-denote-report-dry-run report))
        (full-scan (journelly-denote-report-full-scan report))
        (stopped (journelly-denote-report-stopped-at-id report))
        (lines nil))
    (push (format "=== Journelly -> Denote Journal (%s) ==="
                  (if dry-run "PREVIEW / DRY-RUN" "SYNCED"))
          lines)
    (push (format "Scan mode:       %s"
                  (cond
                   (full-scan "full scan")
                   (stopped (format "incremental (stopped at %s)" stopped))
                   (t "incremental (reached oldest entry)")))
          lines)
    (push (format "Source:          %s" (journelly-denote-report-source-file report))
          lines)
    (push (format "Journal dir:     %s" (journelly-denote-report-journal-dir report))
          lines)
    (push (format "Entries checked: %d / %d"
                  (journelly-denote-report-checked-entries report)
                  (journelly-denote-report-total-entries report))
          lines)
    (push (format "Entries %s:  %d"
                  (if dry-run "to add" "added ")
                  (journelly-denote-report-added-count report))
          lines)
    (push (format "Entries %s: %d"
                  (if dry-run "to update" "updated  ")
                  (journelly-denote-report-updated-count report))
          lines)
    (push (format "Sync conflicts:    %d"
                  (journelly-denote-report-conflict-count report))
          lines)
    (push (format "Legacy %s:  %d"
                  (if dry-run "to stamp" "stamped ")
                  (journelly-denote-report-stamped-count report))
          lines)
    (push (format "Skipped (ID):      %d"
                  (journelly-denote-report-skipped-id-count report))
          lines)
    (push (format "Skipped (body):    %d"
                  (journelly-denote-report-skipped-body-count report))
          lines)
    (push (format "Assets:            %d resized, %d copied, %d existing, %d missing"
                  (journelly-denote-report-assets-resized report)
                  (journelly-denote-report-assets-copied report)
                  (journelly-denote-report-assets-existing report)
                  (journelly-denote-report-assets-missing report))
          lines)
    (when-let* ((warns (journelly-denote-report-warnings report)))
      (push "" lines)
      (push "Warnings:" lines)
      (dolist (w warns)
        (push (format "  ! %s" w) lines)))
    (push "" lines)
    (push "Per-day details:" lines)
    (dolist (day (journelly-denote-report-days-planned report))
      (let ((date (plist-get day :date))
            (existing (plist-get day :existing))
            (path (plist-get day :path))
            (items (plist-get day :items)))
        (push (format "\n%s [%s]%s"
                      date
                      (if existing "existing" "new day")
                      (if path (format " %s" (file-name-nondirectory path)) ""))
              lines)
        (dolist (item items)
          (let* ((action (plist-get item :action))
                 (entry (plist-get item :entry))
                 (first-line (car (split-string
                                   (or (plist-get item :formatted)
                                       (journelly-denote-entry-body entry))
                                   "\n")))
                 (preview (truncate-string-to-width (or first-line "") 88 nil nil "...")))
            (pcase action
              ('add
               (push (format "  + %s" preview) lines)
               (dolist (asset (plist-get item :assets))
                 (push (format "      asset [%s]: %s" (cdr asset) (car asset)) lines)))
              ('update
               (push (format "  ~ %s" preview) lines)
               (dolist (asset (plist-get item :assets))
                 (push (format "      asset [%s]: %s" (cdr asset) (car asset)) lines)))
              ('conflict
               (push (format "  ! (conflict) %s %s"
                             (journelly-denote-entry-time entry) preview)
                     lines))
              ('aborted
               (push (format "  ! (aborted)  %s %s"
                             (journelly-denote-entry-time entry) preview)
                     lines))
              ('stamp
               (push (format "  # (stamp)    %s %s"
                             (journelly-denote-entry-time entry) preview)
                     lines))
              ('skip-id
               (push (format "  = (id)       %s %s"
                             (journelly-denote-entry-time entry) preview)
                     lines))
              ('skip-body
               (push (format "  = (body)     %s %s"
                             (journelly-denote-entry-time entry) preview)
                     lines)))))))
    (string-join (nreverse lines) "\n")))

(defun journelly-denote--show-report-buffer (report buffer-name)
  "Display REPORT in BUFFER-NAME using `special-mode'."
  (let ((buf (get-buffer-create buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (journelly-denote-format-report report))
        (insert "\n")
        (goto-char (point-min)))
      (special-mode)
      (goto-address-mode))
    (display-buffer buf)))

;;;###autoload
(defun journelly-denote-preview (&optional full-scan)
  "Preview what syncing `Journelly.org' would change without writing.
When `journelly-denote-update-existing' is non-nil, scans incrementally from
newest to oldest and stops at the first already-synced `:JOURNELLY_ID:'
strictly older than `today - journelly-denote-update-lookback-days'.  When nil,
stops at the first already-synced `:JOURNELLY_ID:'.  Use
`journelly-denote-preview-all' (or pass prefix argument FULL-SCAN) to inspect
all entries."
  (interactive "P")
  (let ((report (journelly-denote--run t full-scan)))
    (journelly-denote--show-report-buffer
     report "*Journelly -> Denote Journal Preview*")
    report))

;;;###autoload
(defun journelly-denote-preview-all ()
  "Preview all entries in `Journelly.org' without writing any files.
Full-scan counterpart to `journelly-denote-preview', mirroring
`journelly-denote-sync-all'."
  (interactive)
  (journelly-denote-preview t))

(defun journelly-denote--emit-sync-summary (report)
  "Display warnings buffer if needed and echo a summary for REPORT."
  (when (journelly-denote-report-warnings report)
    (journelly-denote--show-report-buffer
     report "*Journelly -> Denote Journal Sync*"))
  (message (concat "Journelly sync (%s, %d/%d checked): "
                   "+%d added, ~%d updated, !%d conflicts, %d legacy stamped "
                   "(%d skipped, %d resized, %d copied, %d missing)")
           (if (journelly-denote-report-full-scan report) "full" "incremental")
           (journelly-denote-report-checked-entries report)
           (journelly-denote-report-total-entries report)
           (journelly-denote-report-added-count report)
           (journelly-denote-report-updated-count report)
           (journelly-denote-report-conflict-count report)
           (journelly-denote-report-stamped-count report)
           (+ (journelly-denote-report-skipped-id-count report)
              (journelly-denote-report-skipped-body-count report))
           (journelly-denote-report-assets-resized report)
           (journelly-denote-report-assets-copied report)
           (journelly-denote-report-assets-missing report)))

;;;###autoload
(defun journelly-denote-sync (&optional dry-run)
  "Incrementally sync entries from `Journelly.org' into `denote-journal'.
Scans from newest to oldest.  When `journelly-denote-update-existing' is
non-nil, re-checks entries within `journelly-denote-update-lookback-days' for
in-place three-way updates and stops only at an already-synced `:JOURNELLY_ID:'
strictly older than that cutoff.  Use `journelly-denote-sync-all' to scan all
historical and backdated entries.  With prefix argument DRY-RUN, open a
preview buffer."
  (interactive "P")
  (if dry-run
      (journelly-denote-preview nil)
    (let ((report (journelly-denote--run nil nil)))
      (journelly-denote--emit-sync-summary report)
      report)))

;;;###autoload
(defun journelly-denote-sync-all (&optional dry-run)
  "Scan all entries in `Journelly.org' and sync them to `denote-journal'.
Use this to import older backdated entries or apply edits older than
`journelly-denote-update-lookback-days'.  With prefix argument DRY-RUN, open a
full-scan preview buffer."
  (interactive "P")
  (if dry-run
      (journelly-denote-preview t)
    (let ((report (journelly-denote--run nil t)))
      (journelly-denote--emit-sync-summary report)
      report)))

(defun journelly-denote--convert-existing-entry-block (block)
  "Rewrite bare Web Links in Org entry BLOCK if its drawer has `:JOURNELLY_ID:'.
Leaves `:PROPERTIES:' drawers, Org links, code/example blocks, and verbatim
spans untouched.  When BLOCK matched its stored `:JOURNELLY_SYNCED_HASH:'
before conversion and changed, recompute and update `:JOURNELLY_SYNCED_HASH:'."
  (if-let* ((parts (journelly-denote--block-drawer-parts block))
            (_ (journelly-denote--block-property block journelly-denote--prop-id)))
      (let* ((new-heading (journelly-denote--rewrite-web-links-in-line
                           (plist-get parts :heading)))
             (body (plist-get parts :body))
             (new-body (if (string-empty-p body)
                           body
                         (journelly-denote--rewrite-web-links body)))
             (new-parts (plist-put (plist-put (copy-sequence parts)
                                              :heading new-heading)
                                   :body new-body)))
        (let ((new-block (journelly-denote--reassemble-block-parts
                          new-parts (plist-get parts :drawer-lines))))
          ;; Sync renders the generated `Location:' line again, without titles.
          ;; Keep the old hash, so that it reports a Sync Conflict.
          (if (and (string-match "\\`Location: .*" body)
                   (not (string-prefix-p (match-string 0 body) new-body)))
              new-block
            (journelly-denote--refresh-synced-hash block new-block))))
    block))

(defun journelly-denote--format-backfill-report (res)
  "Format backfill result plist RES as a human-readable report string."
  (let ((dry-run (plist-get res :dry-run))
        (lines nil))
    (push (format "=== Journelly Convert Existing Web Links (%s) ==="
                  (if dry-run "PREVIEW / DRY-RUN" "UPDATED"))
          lines)
    (push (format "Journal dir:     %s" (or (plist-get res :journal-dir) "")) lines)
    (push (format "Files scanned:   %d" (plist-get res :files-scanned)) lines)
    (push (format "Files %s:  %d"
                  (if dry-run "to update" "updated ")
                  (plist-get res :files-updated))
          lines)
    (push (format "Entries %s:%d"
                  (if dry-run "to update " "updated  ")
                  (plist-get res :entries-updated))
          lines)
    (when-let* ((warns (plist-get res :warnings)))
      (push "" lines)
      (push "Warnings:" lines)
      (dolist (w warns)
        (push (format "  ! %s" w) lines)))
    (when-let* ((changes (plist-get res :changes)))
      (push "" lines)
      (push "Updated entries:" lines)
      (dolist (file-change changes)
        (push (format "\n%s" (file-name-nondirectory (car file-change))) lines)
        (dolist (heading (cdr file-change))
          (push (format "  ~ %s" (truncate-string-to-width heading 88 nil nil "..."))
                lines))))
    (string-join (nreverse lines) "\n")))

;;;###autoload
(defun journelly-denote-preview-existing-links ()
  "Preview converting bare Web Links in already-synced `:JOURNELLY_ID:' entries.
Dry-run counterpart to `journelly-denote-convert-existing-links'."
  (interactive)
  (journelly-denote-convert-existing-links t))

;;;###autoload
(defun journelly-denote-convert-existing-links (&optional dry-run)
  "Convert bare Web Links in already-synced `:JOURNELLY_ID:' entries.
Scans existing Denote Journal Org files under `denote-journal-directory' and
rewrites bare `http://' and `https://' Web Links only inside entries whose
`:PROPERTIES:' drawer contains `:JOURNELLY_ID:'.  When a Synced Entry matched
its stored `:JOURNELLY_SYNCED_HASH:' before conversion, refreshes that hash so
later updates do not trigger false Sync Conflicts.  Keep the old hash when a
link on the generated `Location:' line changed, so that sync does not silently
remove its title.  With prefix argument
DRY-RUN, preview changes without writing files."
  (interactive "P")
  (let* ((dir (journelly-denote--journal-directory))
         (files (when (and dir (file-directory-p dir))
                  (let ((denote-directory dir))
                    (sort (cl-remove-if-not
                           (lambda (f)
                             (and (string-suffix-p ".org" f)
                                  (denote-journal-file-is-journal-p f)))
                           (denote-directory-files))
                          #'string<))))
         (journelly-denote-convert-links t)
         (journelly-denote--active-web-link-state
          (journelly-denote--make-web-link-state))
         (files-updated 0)
         (entries-updated 0)
         (changes nil)
         (toctou-warnings nil))
    (dolist (path files)
      (let* ((orig (journelly-denote--read-file-text path))
             (scanned (journelly-denote--scan-org-journal-blocks orig))
             (range-replacements nil)
             (updated-headings nil)
             (file-entries-updated 0))
        (dolist (blk (plist-get scanned :blocks))
          (let* ((old-text (plist-get blk :text))
                 (new-text (journelly-denote--convert-existing-entry-block old-text)))
            (unless (string= old-text new-text)
              (setq file-entries-updated (1+ file-entries-updated))
              (push (car (split-string new-text "\n")) updated-headings)
              (push (list (plist-get blk :start) (plist-get blk :end) new-text)
                    range-replacements))))
        (when range-replacements
          (if dry-run
              (progn
                (setq files-updated (1+ files-updated)
                      entries-updated (+ entries-updated file-entries-updated))
                (push (cons path (nreverse updated-headings)) changes))
            (let ((live (when (or (get-file-buffer path)
                                  (file-exists-p path))
                          (journelly-denote--read-file-text path))))
              (if (not (equal live orig))
                  (push (format "Skipped writing %s: file changed during Web Link conversion; re-run to apply changes"
                                (file-name-nondirectory path))
                        toctou-warnings)
                (journelly-denote--write-file
                 path (journelly-denote--replace-block-ranges orig range-replacements))
                (setq files-updated (1+ files-updated)
                      entries-updated (+ entries-updated file-entries-updated))
                (push (cons path (nreverse updated-headings)) changes)))))))
    (let* ((warnings (nconc (nreverse (journelly-denote--web-link-state-warnings
                                       journelly-denote--active-web-link-state))
                            (nreverse toctou-warnings)))
           (res (list :dry-run (and dry-run t)
                      :journal-dir dir
                      :files-scanned (length files)
                      :files-updated files-updated
                      :entries-updated entries-updated
                      :warnings warnings
                      :changes (nreverse changes))))
      (when (or dry-run warnings)
        (let ((buf (get-buffer-create "*Journelly -> Denote Journal Convert Links*")))
          (with-current-buffer buf
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert (journelly-denote--format-backfill-report res))
              (insert "\n")
              (goto-char (point-min)))
            (special-mode)
            (goto-address-mode))
          (display-buffer buf)))
      (unless dry-run
        (message "Journelly convert existing links: %d entries across %d/%d files (%d warnings)"
                 entries-updated files-updated (length files) (length warnings)))
      res)))

(defun journelly-denote--source-buffer-p ()
  "Return non-nil if this buffer visits `journelly-denote-source-file'.
Indirect buffers, symlinks, and other names of the same file count."
  (when-let* ((file (buffer-file-name (or (buffer-base-buffer) (current-buffer)))))
    (or (file-equal-p file journelly-denote-source-file)
        (equal (file-truename file)
               (file-truename journelly-denote-source-file)))))

(defun journelly-denote--org-protected-p (pos)
  "Return non-nil if Org syntax forbids a new or changed link at POS.
Protected are properties, literal and code text, link descriptions, and links
that are not `http(s)'.  Always nil outside Org mode."
  (and (derived-mode-p 'org-mode)
       (save-excursion
         (goto-char pos)
         (cl-some
          (lambda (element)
            (pcase (org-element-type element)
              ((or 'node-property 'property-drawer 'src-block 'example-block
                   'fixed-width 'export-block 'inline-src-block 'verbatim 'code)
               t)
              ('link
               (let ((description (org-element-property :contents-begin element)))
                 (or (not (member (downcase (org-element-property :type element))
                                  '("http" "https")))
                     (and description (<= description pos)))))))
          (org-element-lineage (org-element-context) nil t)))))

(defun journelly-denote--web-link-at-point ()
  "Return (BEG END URL TITLE) for the `http(s)' link at point, or nil.
TITLE is nil for a bare Web Link and for `[[url]]'.  A URL in a code/example
block, a verbatim span, a property, or another link does not count."
  (let* ((case-fold-search t)
         (bol (line-beginning-position))
         (line (buffer-substring-no-properties bol (line-end-position)))
         (col (- (point) bol))
         ;; Stop at every `[[': the scan regexp misses a link with `]' in its title.
         (regexp (concat "\\(?4:\\[\\[\\)\\|" journelly-denote--web-link-scan-regexp))
         (pos 0)
         (found nil))
    (unless (or (string-match-p "\\`[ \t]*:[^ \t\n]+:\\(?:[ \t]\\|\\'\\)" line)
                (cl-reduce (lambda (state text)
                             (journelly-denote--next-org-block-state text state))
                           (split-string (buffer-substring-no-properties
                                          (point-min) (line-end-position))
                                         "\n")
                           :initial-value nil))
      ;; No early exit: a link that starts at point beats one that ends there.
      (while (string-match regexp line pos)
        (let ((start (match-beginning 0))
              (end (match-end 0))
              (delim (match-string 2 line))
              (raw-url (match-string 3 line))
              (url nil)
              (title nil))
          (cond
           (delim
            (setq end (or (journelly-denote--match-org-verbatim-end line start)
                          end)))
           (raw-url
            ;; After `[[', the link does not close on this line.
            (unless (string-suffix-p "[[" (substring line 0 start))
              (setq url (car (journelly-denote--split-url-trailing raw-url))
                    end (+ start (length url)))))
           ((eq (string-match org-link-bracket-re line start) start)
            (setq end (match-end 0)
                  title (match-string 2 line)
                  url (replace-regexp-in-string
                       "\\\\\\([][]\\)" "\\1" (match-string 1 line)))))
          (when (and url (<= start col end) (string-match-p "\\`https?://" url))
            (setq found (list (+ bol start) (+ bol end) url title)))
          (setq pos end))))
    ;; The line scan cannot see syntax that starts on an earlier line.
    (unless (and found (journelly-denote--org-protected-p (car found)))
      found)))

(defun journelly-denote--location-line-p (pos)
  "Return non-nil if POS is on a generated plain-text `Location:' line."
  (save-excursion
    (goto-char pos)
    (forward-line 0)
    (and (looking-at-p "Location: ")
         (zerop (forward-line -1))
         (looking-at-p "[ \t]*:END:"))))

(defun journelly-denote--eligible-block-text (block)
  "Return the lines of Org entry BLOCK where a Web Link counts.
Drops the `:PROPERTIES:' drawer, code/example blocks, and verbatim spans."
  (let ((parts (journelly-denote--block-drawer-parts block))
        (lines nil))
    (journelly-denote--map-lines-outside-blocks
     (if parts
         (concat (plist-get parts :heading) "\n" (plist-get parts :body))
       block)
     (lambda (line)
       (let ((pos 0)
             (kept 0)
             (chunks nil))
         (while (string-match journelly-denote--web-link-scan-regexp line pos)
           (let ((start (match-beginning 0))
                 (end (match-end 0)))
             (when (match-beginning 2)
               (setq end (or (journelly-denote--match-org-verbatim-end line start)
                             end))
               (push (substring line kept start) chunks)
               (setq kept end))
             (setq pos end)))
         (push (substring line kept) chunks)
         (push (string-join (nreverse chunks) " ") lines))
       line))
    (string-join (nreverse lines) "\n")))

(defun journelly-denote--sync-keeps-title-p (block url title)
  "Return non-nil if a later sync of Synced Entry BLOCK gives URL TITLE again.
Sync reuses saved titles only when it converts links, and it keeps one title
for each URL, so BLOCK must hold no other title for URL.  Links in protected
text do not count."
  (let ((text (journelly-denote--eligible-block-text block))
        (open (string-remove-suffix
               "]]" (journelly-denote--format-org-web-link url "")))
        (link (journelly-denote--format-org-web-link url title)))
    (and journelly-denote-convert-links
         (equal (gethash url (journelly-denote--extract-block-web-link-titles block))
                title)
         (let ((case-fold-search nil))
           (= (length (split-string text (regexp-quote open)))
              (length (split-string text (regexp-quote link))))))))

;;;###autoload
(defun journelly-denote-set-web-link-title (&optional title)
  "Set or replace the title of the Web Link at point.
Works on a bare `http://' or `https://' Web Link and on an `[[url][title]]' or
`[[url]]' link to such a URL.  Prompt for TITLE when it is nil, so that a Lisp
caller can supply one.  A TITLE that is a whole `[[url][title]]' link gives
only its title.  Refuse to edit `journelly-denote-source-file'.

In a Synced Entry with no local edits, refresh `:JOURNELLY_SYNCED_HASH:' only
if a later sync gives the same title again: the link at point is a bare Web
Link outside the generated `Location:' line, the entry has no other title for
that URL, and `journelly-denote-convert-links' is non-nil.
Otherwise keep the old hash, so that a later change in `Journelly.org'
gives a Sync Conflict and keeps the title."
  (interactive "*")
  (when (journelly-denote--source-buffer-p)
    (user-error "Will not edit the Journelly source file"))
  (pcase-let* ((`(,beg ,end ,url ,old-title)
                (or (save-restriction
                      (widen)
                      (journelly-denote--web-link-at-point))
                    (user-error "No http(s) Web Link at point")))
               (input (string-trim
                       (or title
                           (read-string (format "Title for %s: " url) old-title))))
               (new-title
                (or (journelly-denote--sanitize-web-link-title
                     ;; A browser's "copy as Org link" gives the whole link.
                     (if (and (eq (string-match org-link-bracket-re input) 0)
                              (= (match-end 0) (length input))
                              (match-string 2 input))
                         (match-string 2 input)
                       input))
                    (user-error "Web Link title is empty"))))
    (save-excursion
      (save-restriction
        (widen)
        (let ((entry (cl-find-if
                      (lambda (blk)
                        (<= (plist-get blk :start) (1- beg) (plist-get blk :end)))
                      (plist-get (journelly-denote--scan-org-journal-blocks
                                  (buffer-substring-no-properties
                                   (point-min) (point-max)))
                                 :blocks)))
              ;; Sync keeps an existing `[[url]...]' from `Journelly.org' as it
              ;; is and renders `Location:' again, so only a title on a bare
              ;; link elsewhere is sure to survive.
              (bare (not (or (eq (char-after beg) ?\[)
                             (journelly-denote--location-line-p beg)))))
          (goto-char beg)
          (delete-region beg end)
          (insert (journelly-denote--format-org-web-link url new-title))
          (when entry
            (let* ((entry-beg (1+ (plist-get entry :start)))
                   (entry-end (+ 1 (plist-get entry :end) (- (point) end)))
                   (edited (buffer-substring-no-properties entry-beg entry-end)))
              (when (and bare (journelly-denote--sync-keeps-title-p
                               edited url new-title))
                (replace-region-contents
                 entry-beg entry-end
                 (lambda ()
                   (journelly-denote--refresh-synced-hash
                    (plist-get entry :text) edited)))))))))))

(provide 'journelly-denote)
;;; journelly-denote.el ends here
