;;; journelly-to-denote-journal.el --- Sync Journelly to Denote Journal -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Version: 0.1.0
;; URL: https://github.com/marcuslannister/journelly-to-denote-journal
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
;; - Scans newest-to-oldest and stops at the first already-synced
;;   `:JOURNELLY_ID:' property; provides `journelly-to-denote-journal-sync-all'
;;   for full rescans of backdated entries.
;; - Copies referenced `Journelly.org.assets/' files into an `attachments/'
;;   subdirectory with relative Org links, automatically resizing large photos
;;   via ImageMagick (`magick'/`convert') or macOS `sips'.
;;
;; Interactive commands:
;; - `journelly-to-denote-journal-preview' (incremental dry-run report buffer)
;; - `journelly-to-denote-journal-sync' (incremental sync; `C-u' runs preview)
;; - `journelly-to-denote-journal-sync-all' (full scan sync; `C-u' runs preview)

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'denote)
(require 'denote-journal)

(defgroup journelly-to-denote-journal nil
  "Sync Journelly.org entries into Denote Journal Org files."
  :group 'denote-journal
  :prefix "journelly-to-denote-journal-")

(defcustom journelly-to-denote-journal-source-file
  "~/Library/Mobile Documents/iCloud~com~xenodium~Journelly/Documents/Journelly.org"
  "Path to the `Journelly.org' file synced from the Journelly app.
This file is only ever read, never modified."
  :type 'file
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-attachments-subdir "attachments"
  "Subdirectory under `denote-journal-directory' for copied Journelly assets.
Links in imported entries use relative paths like `file:attachments/NAME'."
  :type 'string
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-metadata-style 'properties
  "How to store Journelly location and weather metadata in imported entries.
- `properties': keep in `:PROPERTIES:' alongside `:JOURNELLY_ID:'.
- `plain-text': render `Location:', `Coordinates:', and `Weather:' lines.
- `omit': drop location and weather fields (keep only `:JOURNELLY_ID:')."
  :type '(choice (const :tag "Org :PROPERTIES: drawer" properties)
                 (const :tag "Plain text lines" plain-text)
                 (const :tag "Omit location and weather" omit))
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-image-max-width 700
  "Maximum pixel width for copied image attachments.
Images narrower than or equal to this width are copied without upscaling.
Set to nil to disable automatic image resizing."
  :type '(choice (integer :tag "Max width in pixels")
                 (const :tag "Disable resizing" nil))
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-image-quality 85
  "Quality (1-100) passed to ImageMagick when resizing JPEG/WebP images."
  :type 'integer
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-image-resizer 'auto
  "Tool used to resize image attachments during sync.
- `auto': prefer ImageMagick (`magick' then `convert'), else macOS `sips'.
- `imagemagick': use `magick' or `convert'.
- `sips': use macOS `sips'.
- nil: never resize; copy original image files."
  :type '(choice (const :tag "Auto-detect (ImageMagick then sips)" auto)
                 (const :tag "ImageMagick (magick/convert)" imagemagick)
                 (const :tag "macOS sips" sips)
                 (const :tag "Copy originals without resizing" nil))
  :group 'journelly-to-denote-journal)

(defcustom journelly-to-denote-journal-dedup-by-body t
  "When non-nil, skip entries whose exact trimmed body exists on that day.
Applies only when the entry has no unimported attachment links, so an entry
that adds a new photo is not silently dropped."
  :type 'boolean
  :group 'journelly-to-denote-journal)

;;;; Internal constants and data structures

(defconst journelly-to-denote-journal--heading-regexp
  (concat "^\\* \\[\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)"
          "\\(?: [^]0-9]+\\)? "
          "\\([0-9]\\{2\\}:[0-9]\\{2\\}\\)\\]"
          "\\(?:[ \t]+@[ \t]*\\(.*?\\)\\)?"
          "\\(?:[ \t]+:\\([^ \t\r\n]+\\):\\)?[ \t]*\r?$")
  "Regexp matching a Journelly level-1 entry heading.")

(defconst journelly-to-denote-journal--asset-link-regexp
  (concat "\\[\\[file:\\(\\(?:\\./\\)?Journelly\\.org\\.assets/[^]\n]+\\)\\]"
          "\\(?:\\[\\([^]\n]*\\)\\]\\)?\\]")
  "Regexp matching Org links pointing inside `Journelly.org.assets/'.")

(defconst journelly-to-denote-journal--image-extensions
  '("jpg" "jpeg" "png" "webp" "heic" "tif" "tiff")
  "Lowercase file extensions treated as resizable images.")

(defconst journelly-to-denote-journal--non-text-start-regexp
  (concat "^\\(?:"
          "[ \t]*\\(?:[-*+]\\|[0-9]+[.)]\\)[ \t]+"
          "\\|[ \t]*#\\+begin_"
          "\\|[ \t]*|"
          "\\|[ \t]*\\*"
          "\\|[ \t]*\\[\\[file:[^]\n]+\\]\\(?:\\[[^]\n]*\\]\\)?\\][ \t]*$"
          "\\)")
  "Regexp matching body start lines that should not become the heading title.")

(defconst journelly-to-denote-journal--untimed-minutes 9999
  "Sort key for existing Org headings without a leading `HH:MM' timestamp.")

(cl-defstruct (journelly-to-denote-journal-entry
               (:constructor journelly-to-denote-journal--make-entry))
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

(cl-defstruct (journelly-to-denote-journal--merge-item
               (:constructor journelly-to-denote-journal--make-merge-item))
  "Sortable entry block used while merging into an existing Org daily file."
  minutes
  origin
  index
  text)

(cl-defstruct (journelly-to-denote-journal-report
               (:constructor journelly-to-denote-journal--make-report))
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
  skipped-id-count
  skipped-body-count
  assets-copied
  assets-resized
  assets-existing
  assets-missing
  warnings)

;;;; Parsing Journelly.org

(defun journelly-to-denote-journal--normalize-newlines (text)
  "Convert CRLF and CR line endings in TEXT to LF."
  (replace-regexp-in-string "\r\n?" "\n" text))

(defun journelly-to-denote-journal--parse-properties (text)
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

(defun journelly-to-denote-journal--strip-outer-blank-lines (text)
  "Strip leading and trailing blank lines from TEXT, keeping line indentation."
  (let* ((no-lead (replace-regexp-in-string "\\`\\(?:[ \t]*\n\\)+" "" text))
         (no-trail (replace-regexp-in-string "\\(?:\n[ \t]*\\)+\\'" "" no-lead)))
    (if (string-blank-p no-trail) "" no-trail)))

(defun journelly-to-denote-journal--normalize-body (text)
  "Strip outer blank lines and collapse 3+ consecutive newlines in TEXT."
  (let* ((stripped (journelly-to-denote-journal--strip-outer-blank-lines text)))
    (replace-regexp-in-string "\n\\{3,\\}" "\n\n" stripped)))

(defun journelly-to-denote-journal--extract-assets (text)
  "Return ordered unique relative asset paths referenced in TEXT."
  (let ((pos 0)
        (assets nil))
    (while (string-match journelly-to-denote-journal--asset-link-regexp text pos)
      (let ((rel (string-remove-prefix "./" (match-string 1 text))))
        (unless (member rel assets)
          (push rel assets)))
      (setq pos (match-end 0)))
    (nreverse assets)))

(defun journelly-to-denote-journal--entry-base-id (entry)
  "Return base timestamp identifier `YYYY-MM-DDTHH:MM' for ENTRY."
  (format "%sT%s"
          (journelly-to-denote-journal-entry-date entry)
          (journelly-to-denote-journal-entry-time entry)))

(defun journelly-to-denote-journal--assign-ids (entries)
  "Assign deterministic unique IDs to ENTRIES."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (entry entries)
      (let ((base (journelly-to-denote-journal--entry-base-id entry)))
        (puthash base (1+ (gethash base counts 0)) counts)))
    (dolist (entry entries)
      (let* ((base (journelly-to-denote-journal--entry-base-id entry))
             (id (if (> (gethash base counts 0) 1)
                     (format "%s-%s"
                             base
                             (substring
                              (secure-hash 'sha1
                                           (concat base "\n"
                                                   (journelly-to-denote-journal-entry-body entry)))
                              0 8))
                   base)))
        (setf (journelly-to-denote-journal-entry-id entry) id))))
  entries)

(defun journelly-to-denote-journal-parse-buffer ()
  "Parse Journelly entries from the current buffer.
Return a list of `journelly-to-denote-journal-entry' structs in chronological
order (oldest first)."
  (save-excursion
    (goto-char (point-min))
    (let ((entries nil)
          (case-fold-search nil))
      (while (re-search-forward journelly-to-denote-journal--heading-regexp nil t)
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
                           (if (re-search-forward journelly-to-denote-journal--heading-regexp
                                                  nil t)
                               (line-beginning-position)
                             (point-max))))
               (raw-section (journelly-to-denote-journal--normalize-newlines
                             (buffer-substring-no-properties body-start body-end)))
               (parsed-props (journelly-to-denote-journal--parse-properties raw-section))
               (props (car parsed-props))
               (body (journelly-to-denote-journal--normalize-body (cdr parsed-props)))
               (assets (journelly-to-denote-journal--extract-assets body)))
          (push (journelly-to-denote-journal--make-entry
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
      (journelly-to-denote-journal--assign-ids entries))))

(defun journelly-to-denote-journal-parse-file (file)
  "Read FILE strictly read-only into a temp buffer and parse Journelly entries."
  (let ((expanded (expand-file-name file)))
    (unless (file-readable-p expanded)
      (user-error "Journelly file is not readable: %s" expanded))
    (with-temp-buffer
      (insert-file-contents expanded)
      (journelly-to-denote-journal-parse-buffer))))

;;;; Asset handling and image resizing

(defun journelly-to-denote-journal--image-file-p (path)
  "Return non-nil if PATH has a resizable image extension."
  (when-let* ((ext (file-name-extension path)))
    (member (downcase ext) journelly-to-denote-journal--image-extensions)))

(defun journelly-to-denote-journal--resolve-resizer ()
  "Return a cons (KIND . EXECUTABLE) for image resizing, or nil."
  (let* ((im-candidates (if (eq system-type 'windows-nt)
                            '((magick . "magick"))
                          '((magick . "magick") (convert . "convert"))))
         (candidates (pcase journelly-to-denote-journal-image-resizer
                       ('nil nil)
                       ('imagemagick im-candidates)
                       ('sips '((sips . "sips")))
                       (_ (append im-candidates '((sips . "sips")))))))
    (cl-some (lambda (pair)
               (when-let* ((exe (executable-find (cdr pair))))
                 (cons (car pair) exe)))
             candidates)))

(defun journelly-to-denote-journal--sips-image-width (sips-exe file)
  "Return pixel width of FILE using SIPS-EXE, or nil if unavailable."
  (with-temp-buffer
    (when (zerop (call-process sips-exe nil t nil "-g" "pixelWidth" file))
      (goto-char (point-min))
      (when (re-search-forward "pixelWidth:[ \t]*\\([0-9]+\\)" nil t)
        (string-to-number (match-string 1))))))

(defun journelly-to-denote-journal--finish-resize (rc src dest tool-label)
  "Verify resize result RC for SRC -> DEST; fall back to copying with TOOL-LABEL."
  (if (and (zerop rc) (file-exists-p dest))
      (list :status 'resized :warning nil)
    (copy-file src dest t t)
    (list :status 'copied
          :warning (format "%s resize failed for %s; copied original"
                           tool-label (file-name-nondirectory src)))))

(defun journelly-to-denote-journal--resize-or-copy-asset (src dest dry-run)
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
   ((and journelly-to-denote-journal-image-max-width
         journelly-to-denote-journal-image-resizer
         (journelly-to-denote-journal--image-file-p src))
    (let ((resizer (journelly-to-denote-journal--resolve-resizer))
          (max-w journelly-to-denote-journal-image-max-width))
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
                                            journelly-to-denote-journal-image-quality)
                                dest))
                    (rc (apply #'call-process exe nil nil nil args)))
               (journelly-to-denote-journal--finish-resize rc src dest "ImageMagick")))
            ('sips
             (let* ((exe (cdr resizer))
                    (width (journelly-to-denote-journal--sips-image-width exe src)))
               (if (and width (> width max-w))
                   (let ((rc (call-process exe nil nil nil
                                           "--resampleWidth" (number-to-string max-w)
                                           src "--out" dest)))
                     (journelly-to-denote-journal--finish-resize rc src dest "sips"))
                 (copy-file src dest t t)
                 (list :status 'copied :warning nil)))))))))
   (t
    (unless dry-run
      (make-directory (file-name-directory dest) t)
      (copy-file src dest t t))
    (list :status 'copied :warning nil))))

(defun journelly-to-denote-journal--rewrite-asset-links (body available-assets)
  "Rewrite `Journelly.org.assets/' links in BODY for assets in AVAILABLE-ASSETS."
  (let ((subdir (string-trim-right journelly-to-denote-journal-attachments-subdir "/")))
    (replace-regexp-in-string
     journelly-to-denote-journal--asset-link-regexp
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

;;;; Formatting Org entries

(defun journelly-to-denote-journal--demote-level1-headings (text)
  "Demote any level-1 Org headings in TEXT outside source/example blocks."
  (let ((lines (split-string text "\n"))
        (in-block nil)
        (out nil))
    (dolist (line lines)
      (let ((low (downcase (string-trim line))))
        (cond
         ((or (string-prefix-p "#+begin_src" low)
              (string-prefix-p "#+begin_example" low))
          (setq in-block t)
          (push line out))
         ((or (string-prefix-p "#+end_src" low)
              (string-prefix-p "#+end_example" low))
          (setq in-block nil)
          (push line out))
         ((and (not in-block) (string-prefix-p "* " line))
          (push (concat "** " (substring line 2)) out))
         (t
          (push line out)))))
    (mapconcat #'identity (nreverse out) "\n")))

(defun journelly-to-denote-journal--split-title-and-body (body)
  "Split BODY into (TITLE . REST) where TITLE goes on `* HH:MM TITLE'.
Return (nil . BODY) when the first non-empty line is a list, block, table,
heading, or attachment-only link."
  (let ((trimmed (journelly-to-denote-journal--strip-outer-blank-lines body)))
    (if (string-empty-p trimmed)
        (cons nil "")
      (let* ((lines (split-string trimmed "\n"))
             (first (car lines))
             (rest (journelly-to-denote-journal--strip-outer-blank-lines
                    (mapconcat #'identity (cdr lines) "\n"))))
        (if (string-match-p journelly-to-denote-journal--non-text-start-regexp first)
            (cons nil trimmed)
          (cons (string-trim first) rest))))))

(defun journelly-to-denote-journal--non-empty (value)
  "Return VALUE if it is a non-empty string, else nil."
  (when (and (stringp value) (not (string-empty-p value)))
    value))

(defun journelly-to-denote-journal--format-metadata (entry)
  "Return (PROPERTIES-BLOCK . PLAIN-META-LINES) for ENTRY."
  (let* ((id (journelly-to-denote-journal-entry-id entry))
         (loc (journelly-to-denote-journal-entry-location entry))
         (props (journelly-to-denote-journal-entry-properties entry))
         (drawer-items (list (cons "JOURNELLY_ID" id)))
         (plain-lines nil))
    (pcase journelly-to-denote-journal-metadata-style
      ('properties
       (when (and loc (not (assoc "LOCATION" props)))
         (setq drawer-items (append drawer-items (list (cons "LOCATION" loc)))))
       (setq drawer-items (append drawer-items props)))
      ('plain-text
       (when loc
         (push (format "Location: %s" loc) plain-lines))
       (let ((lat (journelly-to-denote-journal--non-empty (cdr (assoc "LATITUDE" props))))
             (lon (journelly-to-denote-journal--non-empty (cdr (assoc "LONGITUDE" props)))))
         (when (and lat lon)
           (push (format "Coordinates: %s, %s" lat lon) plain-lines)))
       (let* ((temp (journelly-to-denote-journal--non-empty
                     (cdr (assoc "WEATHER_TEMPERATURE" props))))
              (cond-str (journelly-to-denote-journal--non-empty
                         (cdr (assoc "WEATHER_CONDITION" props))))
              (sym (journelly-to-denote-journal--non-empty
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

(defun journelly-to-denote-journal-format-entry (entry available-assets)
  "Format ENTRY as a Denote Journal level-1 Org entry string.
AVAILABLE-ASSETS is the list of relative asset paths that exist locally and
should be rewritten to `attachments/' links."
  (let* ((rewritten (journelly-to-denote-journal--rewrite-asset-links
                     (journelly-to-denote-journal-entry-body entry)
                     available-assets))
         (split (journelly-to-denote-journal--split-title-and-body rewritten))
         (title (car split))
         (rest (journelly-to-denote-journal--demote-level1-headings (cdr split)))
         (tags (journelly-to-denote-journal-entry-tags entry))
         (heading (concat "* " (journelly-to-denote-journal-entry-time entry)
                          (if (and title (not (string-empty-p title)))
                              (concat " " title)
                            "")
                          (if tags
                              (concat " :" (string-join tags ":") ":")
                            "")))
         (meta (journelly-to-denote-journal--format-metadata entry))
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

;;;; Deduplication and chronological merge

(defun journelly-to-denote-journal--time-to-minutes (hhmm)
  "Convert `HH:MM' string HHMM to integer minutes since midnight."
  (if (and hhmm (string-match "\\`\\([0-9]\\{2\\}\\):\\([0-9]\\{2\\}\\)\\'" hhmm))
      (+ (* 60 (string-to-number (match-string 1 hhmm)))
         (string-to-number (match-string 2 hhmm)))
    journelly-to-denote-journal--untimed-minutes))

(defun journelly-to-denote-journal--split-org-journal (text)
  "Split Denote Journal Org file TEXT into (HEADER . ENTRIES).
Each element of ENTRIES is (MINUTES . ENTRY-STRING).  Level-1 `* ' lines
inside `#+begin_src' or `#+begin_example' blocks stay attached to their entry."
  (let ((lines (split-string (journelly-to-denote-journal--normalize-newlines text) "\n"))
        (header-lines nil)
        (blocks nil)
        (current nil)
        (in-block nil))
    (dolist (line lines)
      (let ((low (downcase (string-trim line))))
        (cond
         ((or (string-prefix-p "#+begin_src" low)
              (string-prefix-p "#+begin_example" low))
          (setq in-block t)
          (if current (push line current) (push line header-lines)))
         ((or (string-prefix-p "#+end_src" low)
              (string-prefix-p "#+end_example" low))
          (setq in-block nil)
          (if current (push line current) (push line header-lines)))
         ((and (not in-block) (string-prefix-p "* " line))
          (when current
            (push (nreverse current) blocks))
          (setq current (list line)))
         (current
          (push line current))
         (t
          (push line header-lines)))))
    (when current
      (push (nreverse current) blocks))
    (let ((header (string-trim-right (mapconcat #'identity (nreverse header-lines) "\n")))
          (parsed-blocks
           (mapcar
            (lambda (blk-lines)
              (let* ((first (car blk-lines))
                     (mins (if (string-match "^\\* \\([0-9]\\{2\\}:[0-9]\\{2\\}\\)\\(?: \\|$\\)"
                                             first)
                               (journelly-to-denote-journal--time-to-minutes
                                (match-string 1 first))
                             journelly-to-denote-journal--untimed-minutes))
                     (body (string-trim-right (mapconcat #'identity blk-lines "\n"))))
                (cons mins body)))
            (nreverse blocks))))
      (cons header parsed-blocks))))

(defun journelly-to-denote-journal--strip-asset-links (text)
  "Remove `Journelly.org.assets/' links from TEXT and trim outer whitespace."
  (string-trim
   (replace-regexp-in-string journelly-to-denote-journal--asset-link-regexp "" text)))

(defun journelly-to-denote-journal--existing-entry-text (entry-block)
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
         (rest (string-trim (cdr (journelly-to-denote-journal--parse-properties rest-raw)))))
    (string-trim
     (string-join (cl-remove-if #'string-empty-p (list (or title "") rest)) "\n"))))

(defun journelly-to-denote-journal--entry-duplicate-reason (entry existing-text)
  "Return `id', `body', or nil if ENTRY is already in EXISTING-TEXT."
  (when (and existing-text (not (string-empty-p existing-text)))
    (let ((id (journelly-to-denote-journal-entry-id entry)))
      (cond
       ((string-match-p
         (format "^[ \t]*:JOURNELLY_ID:[ \t]+%s[ \t]*$" (regexp-quote id))
         existing-text)
        'id)
       ((and journelly-to-denote-journal-dedup-by-body
             (let* ((assets (journelly-to-denote-journal-entry-assets entry))
                    (has-new-asset
                     (cl-some (lambda (rel)
                                (not (string-search (file-name-nondirectory rel) existing-text)))
                              assets))
                    (text-only (journelly-to-denote-journal--strip-asset-links
                                (journelly-to-denote-journal-entry-body entry))))
               (and (not has-new-asset)
                    (not (string-empty-p text-only))
                    (let ((blocks (cdr (journelly-to-denote-journal--split-org-journal
                                        existing-text))))
                      (cl-some (lambda (blk)
                                 (string= text-only
                                          (journelly-to-denote-journal--existing-entry-text
                                           (cdr blk))))
                               blocks)))))
        'body)
       (t nil)))))

(defun journelly-to-denote-journal-merge-org-text (existing-text new-items)
  "Merge NEW-ITEMS chronologically into Denote Journal Org EXISTING-TEXT.
NEW-ITEMS is a list of (HHMM . FORMATTED-ENTRY-STRING)."
  (let* ((split (journelly-to-denote-journal--split-org-journal existing-text))
         (header (car split))
         (combined nil)
         (idx 0))
    (dolist (item (cdr split))
      (push (journelly-to-denote-journal--make-merge-item
             :minutes (car item) :origin 0 :index idx :text (cdr item))
            combined)
      (setq idx (1+ idx)))
    (setq idx 0)
    (dolist (item new-items)
      (push (journelly-to-denote-journal--make-merge-item
             :minutes (journelly-to-denote-journal--time-to-minutes (car item))
             :origin 1 :index idx :text (cdr item))
            combined)
      (setq idx (1+ idx)))
    (setq combined
          (sort combined
                (lambda (a b)
                  (let ((ma (journelly-to-denote-journal--merge-item-minutes a))
                        (mb (journelly-to-denote-journal--merge-item-minutes b))
                        (oa (journelly-to-denote-journal--merge-item-origin a))
                        (ob (journelly-to-denote-journal--merge-item-origin b)))
                    (cond
                     ((/= ma mb) (< ma mb))
                     ((/= oa ob) (< oa ob))
                     (t (< (journelly-to-denote-journal--merge-item-index a)
                           (journelly-to-denote-journal--merge-item-index b))))))))
    (let ((body (mapconcat #'journelly-to-denote-journal--merge-item-text combined "\n")))
      (if (string-empty-p body)
          (concat header "\n")
        (concat header "\n\n" body "\n")))))

;;;; Denote Journal lookup and writing

(defun journelly-to-denote-journal--journal-directory ()
  "Return the expanded Denote Journal directory without creating it."
  (let ((dir (cond
              ((stringp denote-journal-directory) denote-journal-directory)
              ((stringp denote-directory) denote-directory)
              ((and (listp denote-directory) (stringp (car denote-directory)))
               (car denote-directory)))))
    (when dir
      (file-name-as-directory (expand-file-name dir)))))

(defun journelly-to-denote-journal--find-existing-day-file (date-str)
  "Return existing Denote Journal file path for DATE-STR (`YYYY-MM-DD'), or nil.
Does not create any directory or file."
  (let ((dir (journelly-to-denote-journal--journal-directory)))
    (when (and dir (file-directory-p dir))
      (let* ((internal (denote-valid-date-p (concat date-str " 00:00:00")))
             (denote-directory dir)
             (regexp (denote-journal--filename-regexp internal 'daily))
             (files (denote-directory-files regexp)))
        (car files)))))

(defun journelly-to-denote-journal--ensure-day-file (timestamp)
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

(defun journelly-to-denote-journal--read-day-cached (date cache)
  "Return (PATH . TEXT) for DATE (`YYYY-MM-DD'), memoized in CACHE."
  (or (gethash date cache)
      (let* ((path (journelly-to-denote-journal--find-existing-day-file date))
             (text (when path
                     (if-let* ((buf (get-file-buffer path)))
                         (with-current-buffer buf
                           (save-excursion
                             (save-restriction
                               (widen)
                               (buffer-substring-no-properties (point-min) (point-max)))))
                       (with-temp-buffer
                         (insert-file-contents path)
                         (buffer-string)))))
             (val (cons path text)))
        (puthash date val cache)
        val)))

(defun journelly-to-denote-journal--write-file (path content)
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

(defun journelly-to-denote-journal--group-by-date (entries)
  "Group ENTRIES into an ordered alist of (DATE . ENTRIES-LIST)."
  (let ((groups nil))
    (dolist (entry entries)
      (let* ((date (journelly-to-denote-journal-entry-date entry))
             (cell (assoc date groups)))
        (if cell
            (setcdr cell (append (cdr cell) (list entry)))
          (setq groups (append groups (list (cons date (list entry))))))))
    (sort groups (lambda (a b) (string< (car a) (car b))))))

(defun journelly-to-denote-journal--select-entries (entries full-scan day-cache)
  "Select ENTRIES to inspect, stopping early unless FULL-SCAN is non-nil.
Uses DAY-CACHE to memoize daily file reads.  Return a plist with keys
`:selected', `:checked', and `:stopped-at-id'."
  (if full-scan
      (list :selected entries :checked (length entries) :stopped-at-id nil)
    (let ((checked 0)
          (stopped-at-id nil)
          (selected nil))
      (catch 'journelly-stop
        (dolist (entry (reverse entries))
          (setq checked (1+ checked))
          (let* ((date (journelly-to-denote-journal-entry-date entry))
                 (day-info (journelly-to-denote-journal--read-day-cached date day-cache))
                 (dup (journelly-to-denote-journal--entry-duplicate-reason
                       entry (cdr day-info))))
            (push entry selected)
            (when (eq dup 'id)
              (setq stopped-at-id (journelly-to-denote-journal-entry-id entry))
              (throw 'journelly-stop nil)))))
      (list :selected selected :checked checked :stopped-at-id stopped-at-id))))

(defun journelly-to-denote-journal--process-entry-assets (entry source-dir attach-dir dry-run)
  "Process attachments for ENTRY between SOURCE-DIR and ATTACH-DIR.
Return a plist of `:available', `:statuses', `:counts', and `:warnings'."
  (let ((available nil)
        (statuses nil)
        (warnings nil)
        (copied 0)
        (resized 0)
        (existing 0)
        (missing 0))
    (dolist (rel (journelly-to-denote-journal-entry-assets entry))
      (let* ((src (expand-file-name rel source-dir))
             (dest (expand-file-name (file-name-nondirectory rel) attach-dir))
             (res (journelly-to-denote-journal--resize-or-copy-asset src dest dry-run))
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

(defun journelly-to-denote-journal--run (dry-run &optional full-scan)
  "Execute sync (or dry-run when DRY-RUN is non-nil) and return a report struct.
Unless FULL-SCAN is non-nil, scan `Journelly.org' from newest to oldest and
stop as soon as an entry whose `:JOURNELLY_ID:' is already present in its
daily Denote Journal file is reached."
  (let* ((source-file (expand-file-name journelly-to-denote-journal-source-file))
         (source-dir (file-name-directory source-file))
         (journal-dir (journelly-to-denote-journal--journal-directory))
         (attach-dir (expand-file-name journelly-to-denote-journal-attachments-subdir journal-dir))
         (entries (journelly-to-denote-journal-parse-file source-file))
         (day-cache (make-hash-table :test #'equal))
         (selection (journelly-to-denote-journal--select-entries entries full-scan day-cache))
         (grouped (journelly-to-denote-journal--group-by-date (plist-get selection :selected)))
         (added-count 0)
         (skipped-id-count 0)
         (skipped-body-count 0)
         (assets-copied 0)
         (assets-resized 0)
         (assets-existing 0)
         (assets-missing 0)
         (warnings nil)
         (days-planned nil))
    (dolist (group grouped)
      (let* ((date (car group))
             (day-entries (cdr group))
             (day-info (journelly-to-denote-journal--read-day-cached date day-cache))
             (existing-path (car day-info))
             (existing-text (cdr day-info))
             (to-add nil)
             (day-log nil))
        (dolist (entry day-entries)
          (let ((dup (journelly-to-denote-journal--entry-duplicate-reason entry existing-text)))
            (pcase dup
              ('id
               (setq skipped-id-count (1+ skipped-id-count))
               (push (list :action 'skip-id :entry entry) day-log))
              ('body
               (setq skipped-body-count (1+ skipped-body-count))
               (push (list :action 'skip-body :entry entry) day-log))
              (_
               (let* ((ares (journelly-to-denote-journal--process-entry-assets
                             entry source-dir attach-dir dry-run))
                      (formatted (journelly-to-denote-journal-format-entry
                                  entry (plist-get ares :available))))
                 (setq assets-copied (+ assets-copied (plist-get ares :copied))
                       assets-resized (+ assets-resized (plist-get ares :resized))
                       assets-existing (+ assets-existing (plist-get ares :existing))
                       assets-missing (+ assets-missing (plist-get ares :missing))
                       warnings (nconc warnings (plist-get ares :warnings)))
                 (push (cons (journelly-to-denote-journal-entry-time entry) formatted) to-add)
                 (setq added-count (1+ added-count))
                 (push (list :action 'add
                             :entry entry
                             :formatted formatted
                             :assets (plist-get ares :statuses))
                       day-log))))))
        (setq to-add (nreverse to-add))
        (let ((target-path existing-path))
          (when (and (not dry-run) to-add)
            (setq target-path (or existing-path
                                  (journelly-to-denote-journal--ensure-day-file
                                   (journelly-to-denote-journal-entry-timestamp
                                    (car day-entries)))))
            (let* ((base-text (or existing-text
                                  (with-temp-buffer
                                    (insert-file-contents target-path)
                                    (buffer-string))))
                   (merged (journelly-to-denote-journal-merge-org-text base-text to-add)))
              (journelly-to-denote-journal--write-file target-path merged)))
          (push (list :date date
                      :existing (and existing-path t)
                      :path target-path
                      :items (nreverse day-log))
                days-planned))))
    (journelly-to-denote-journal--make-report
     :dry-run dry-run
     :full-scan (and full-scan t)
     :source-file source-file
     :journal-dir journal-dir
     :total-entries (length entries)
     :checked-entries (plist-get selection :checked)
     :stopped-at-id (plist-get selection :stopped-at-id)
     :days-planned (nreverse days-planned)
     :added-count added-count
     :skipped-id-count skipped-id-count
     :skipped-body-count skipped-body-count
     :assets-copied assets-copied
     :assets-resized assets-resized
     :assets-existing assets-existing
     :assets-missing assets-missing
     :warnings warnings)))

;;;; Report formatting and interactive commands

(defun journelly-to-denote-journal-format-report (report)
  "Render REPORT as a human-readable text summary."
  (let ((dry-run (journelly-to-denote-journal-report-dry-run report))
        (full-scan (journelly-to-denote-journal-report-full-scan report))
        (stopped (journelly-to-denote-journal-report-stopped-at-id report))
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
    (push (format "Source:          %s" (journelly-to-denote-journal-report-source-file report))
          lines)
    (push (format "Journal dir:     %s" (journelly-to-denote-journal-report-journal-dir report))
          lines)
    (push (format "Entries checked: %d / %d"
                  (journelly-to-denote-journal-report-checked-entries report)
                  (journelly-to-denote-journal-report-total-entries report))
          lines)
    (push (format "Entries %s:  %d"
                  (if dry-run "to add" "added ")
                  (journelly-to-denote-journal-report-added-count report))
          lines)
    (push (format "Skipped (ID):    %d"
                  (journelly-to-denote-journal-report-skipped-id-count report))
          lines)
    (push (format "Skipped (body):  %d"
                  (journelly-to-denote-journal-report-skipped-body-count report))
          lines)
    (push (format "Assets:          %d resized, %d copied, %d existing, %d missing"
                  (journelly-to-denote-journal-report-assets-resized report)
                  (journelly-to-denote-journal-report-assets-copied report)
                  (journelly-to-denote-journal-report-assets-existing report)
                  (journelly-to-denote-journal-report-assets-missing report))
          lines)
    (when-let* ((warns (journelly-to-denote-journal-report-warnings report)))
      (push "" lines)
      (push "Warnings:" lines)
      (dolist (w warns)
        (push (format "  ! %s" w) lines)))
    (push "" lines)
    (push "Per-day details:" lines)
    (dolist (day (journelly-to-denote-journal-report-days-planned report))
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
                                       (journelly-to-denote-journal-entry-body entry))
                                   "\n")))
                 (preview (truncate-string-to-width (or first-line "") 88 nil nil "...")))
            (pcase action
              ('add
               (push (format "  + %s" preview) lines)
               (dolist (asset (plist-get item :assets))
                 (push (format "      asset [%s]: %s" (cdr asset) (car asset)) lines)))
              ('skip-id
               (push (format "  = (id)   %s %s"
                             (journelly-to-denote-journal-entry-time entry) preview)
                     lines))
              ('skip-body
               (push (format "  = (body) %s %s"
                             (journelly-to-denote-journal-entry-time entry) preview)
                     lines)))))))
    (string-join (nreverse lines) "\n")))

(defun journelly-to-denote-journal--show-report-buffer (report buffer-name)
  "Display REPORT in BUFFER-NAME using `special-mode'."
  (let ((buf (get-buffer-create buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (journelly-to-denote-journal-format-report report))
        (insert "\n")
        (goto-char (point-min)))
      (special-mode))
    (display-buffer buf)))

;;;###autoload
(defun journelly-to-denote-journal-preview (&optional full-scan)
  "Preview what syncing `Journelly.org' would change without writing.
Runs incrementally from newest to oldest and stops at the first already-synced
`:JOURNELLY_ID:'.  With prefix argument FULL-SCAN, inspect all entries."
  (interactive "P")
  (let ((report (journelly-to-denote-journal--run t full-scan)))
    (journelly-to-denote-journal--show-report-buffer
     report "*Journelly -> Denote Journal Preview*")
    report))

(defun journelly-to-denote-journal--emit-sync-summary (report)
  "Display warnings buffer if needed and echo a summary for REPORT."
  (when (journelly-to-denote-journal-report-warnings report)
    (journelly-to-denote-journal--show-report-buffer
     report "*Journelly -> Denote Journal Sync*"))
  (message (concat "Journelly sync (%s, %d/%d checked): "
                   "+%d entries (%d skipped, %d resized, %d copied, %d missing)")
           (if (journelly-to-denote-journal-report-full-scan report) "full" "incremental")
           (journelly-to-denote-journal-report-checked-entries report)
           (journelly-to-denote-journal-report-total-entries report)
           (journelly-to-denote-journal-report-added-count report)
           (+ (journelly-to-denote-journal-report-skipped-id-count report)
              (journelly-to-denote-journal-report-skipped-body-count report))
           (journelly-to-denote-journal-report-assets-resized report)
           (journelly-to-denote-journal-report-assets-copied report)
           (journelly-to-denote-journal-report-assets-missing report)))

;;;###autoload
(defun journelly-to-denote-journal-sync (&optional dry-run)
  "Incrementally sync new entries from `Journelly.org' into `denote-journal'.
Scans from newest to oldest and stops at the first already-synced
`:JOURNELLY_ID:'.  Use `journelly-to-denote-journal-sync-all' to scan older
backdated entries.  With prefix argument DRY-RUN, open a preview buffer."
  (interactive "P")
  (if dry-run
      (journelly-to-denote-journal-preview nil)
    (let ((report (journelly-to-denote-journal--run nil nil)))
      (journelly-to-denote-journal--emit-sync-summary report)
      report)))

;;;###autoload
(defun journelly-to-denote-journal-sync-all (&optional dry-run)
  "Scan all entries in `Journelly.org' and sync missing ones to `denote-journal'.
Use this if you backdated or edited an entry below already-synced entries.
With prefix argument DRY-RUN, open a full-scan preview buffer."
  (interactive "P")
  (if dry-run
      (journelly-to-denote-journal-preview t)
    (let ((report (journelly-to-denote-journal--run nil t)))
      (journelly-to-denote-journal--emit-sync-summary report)
      report)))

(provide 'journelly-to-denote-journal)
;;; journelly-to-denote-journal.el ends here
