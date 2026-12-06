;;; journelly-to-denote-journal-test.el --- Tests for package -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs -Q --batch -L . -L <denote-dir> -L <denote-journal-dir> \
;;     -l journelly-to-denote-journal-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'journelly-to-denote-journal)

(ert-deftest journelly-to-denote-journal-test-parse-buffer ()
  "Parse reverse-chronological headings, properties, tags, inner `* ', and CRLF."
  (let ((sample
         (concat
          "#+TITLE: My Journal\r\n"
          "* [2026-12-06 Sun 13:13] @ 22° 31' 6\" N 113° 56' 22\" E :outing:\r\n"
          ":PROPERTIES:\r\n"
          ":LATITUDE: 22.518\r\n"
          ":WEATHER_TEMPERATURE: 28.3°C\r\n"
          ":WEATHER_CONDITION: Cloudy\r\n"
          ":END:\r\n"
          "Visited Snoopy shop.\r\n\r\n"
          "* Inner heading line\r\n"
          "Line after inner heading.\r\n\r\n\r\n"
          "[[file:Journelly.org.assets/images/IMG1.jpeg]]\r\n"
          "* [2026-12-06 Sun 07:36] @ -\r\n\r\n\r\n"
          "https://example.com/post\r\n")))
    (with-temp-buffer
      (insert sample)
      (let ((entries (journelly-to-denote-journal-parse-buffer)))
        (should (= (length entries) 2))
        (let ((first (nth 0 entries))
              (second (nth 1 entries)))
          (should (equal (journelly-to-denote-journal-entry-date first) "2026-12-06"))
          (should (equal (journelly-to-denote-journal-entry-time first) "07:36"))
          (should (null (journelly-to-denote-journal-entry-location first)))
          (should (equal (journelly-to-denote-journal-entry-body first)
                         "https://example.com/post"))
          (should (equal (journelly-to-denote-journal-entry-id first) "2026-12-06T07:36"))

          (should (equal (journelly-to-denote-journal-entry-time second) "13:13"))
          (should (equal (journelly-to-denote-journal-entry-tags second) '("outing")))
          (should (equal (journelly-to-denote-journal-entry-location second)
                         "22° 31' 6\" N 113° 56' 22\" E"))
          (should (equal (cdr (assoc "LATITUDE"
                                     (journelly-to-denote-journal-entry-properties second)))
                         "22.518"))
          (should (equal (journelly-to-denote-journal-entry-assets second)
                         '("Journelly.org.assets/images/IMG1.jpeg")))
          ;; Inner `* ' heading stays intact during parsing and demotes when formatted.
          (let ((formatted (journelly-to-denote-journal-format-entry
                            second '("Journelly.org.assets/images/IMG1.jpeg"))))
            (should (string-search "\n** Inner heading line\nLine after inner heading."
                                   formatted))
            (should (string-search "[[file:attachments/IMG1.jpeg]]" formatted))))))))

(ert-deftest journelly-to-denote-journal-test-same-minute-ids ()
  "Two entries sharing the same minute get distinct deterministic hashed IDs."
  (with-temp-buffer
    (insert "* [2026-12-06 Sun 10:00] @ -\nSecond note\n"
            "* [2026-12-06 Sun 10:00] @ -\nFirst note\n")
    (let ((entries (journelly-to-denote-journal-parse-buffer)))
      (should (= (length entries) 2))
      (should-not (equal (journelly-to-denote-journal-entry-id (nth 0 entries))
                         (journelly-to-denote-journal-entry-id (nth 1 entries))))
      (should (string-prefix-p "2026-12-06T10:00-"
                               (journelly-to-denote-journal-entry-id (nth 0 entries)))))))

(ert-deftest journelly-to-denote-journal-test-format-metadata-styles ()
  "Formatting respects properties, plain-text, and omit metadata styles."
  (let ((entry (journelly-to-denote-journal--make-entry
                :id "2026-12-06T12:41"
                :date "2026-12-06"
                :time "12:41"
                :timestamp "2026-12-06 12:41:00"
                :location "Tokyo"
                :tags '("food")
                :properties '(("LATITUDE" . "35.68")
                              ("LONGITUDE" . "139.76")
                              ("WEATHER_TEMPERATURE" . "")
                              ("WEATHER_CONDITION" . "Cloudy")
                              ("WEATHER_SYMBOL" . "cloud"))
                :body "Had dumplings.\n\n* Inner heading"
                :assets nil)))
    (let ((journelly-to-denote-journal-metadata-style 'properties))
      (let ((out (journelly-to-denote-journal-format-entry entry nil)))
        (should (string-prefix-p "* 12:41 Had dumplings. :food:\n:PROPERTIES:\n" out))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should (string-search ":LOCATION: Tokyo" out))
        (should (string-search ":WEATHER_CONDITION: Cloudy" out))
        (should (string-search "\n** Inner heading" out))))
    (let ((journelly-to-denote-journal-metadata-style 'plain-text))
      (let ((out (journelly-to-denote-journal-format-entry entry nil)))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should-not (string-search ":LOCATION:" out))
        (should (string-search "Location: Tokyo\nCoordinates: 35.68, 139.76" out))
        (should (string-search "Weather: Cloudy (cloud)" out))
        (should-not (string-search "Weather:  Cloudy" out))))
    (let ((journelly-to-denote-journal-metadata-style 'omit))
      (let ((out (journelly-to-denote-journal-format-entry entry nil)))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should-not (string-search "Tokyo" out))
        (should-not (string-search "Cloudy" out))))))

(ert-deftest journelly-to-denote-journal-test-non-text-heading-fallback ()
  "Image-only (with or without description) and list entries get bare `* HH:MM'."
  (let ((img-entry (journelly-to-denote-journal--make-entry
                    :id "2026-12-06T09:00"
                    :date "2026-12-06"
                    :time "09:00"
                    :body "[[file:Journelly.org.assets/images/A.jpeg][beach]]"
                    :assets '("Journelly.org.assets/images/A.jpeg")))
        (list-entry (journelly-to-denote-journal--make-entry
                     :id "2026-12-06T09:05"
                     :date "2026-12-06"
                     :time "09:05"
                     :body "  - item one\n  - item two"
                     :assets nil)))
    (let ((out1 (journelly-to-denote-journal-format-entry
                 img-entry '("Journelly.org.assets/images/A.jpeg")))
          (out2 (journelly-to-denote-journal-format-entry list-entry nil)))
      (should (string-prefix-p "* 09:00\n:PROPERTIES:\n" out1))
      (should (string-search "[[file:attachments/A.jpeg][beach]]" out1))
      (should (string-prefix-p "* 09:05\n:PROPERTIES:\n" out2))
      (should (string-search "  - item one\n  - item two" out2)))))

(ert-deftest journelly-to-denote-journal-test-dedup-exact-and-photo-preservation ()
  "Exact body matches skip, short substrings do not, and new photos are kept."
  (let* ((existing (concat "#+title:\n"
                           "#+filetags:   :journal:\n\n"
                           "* 11:00 Paddleboarding at the beach.\n"))
         (exact-dup (journelly-to-denote-journal--make-entry
                     :id "2026-12-05T12:45"
                     :date "2026-12-05"
                     :time "12:45"
                     :body "Paddleboarding at the beach."
                     :assets nil))
         (short-sub (journelly-to-denote-journal--make-entry
                     :id "2026-12-05T13:00"
                     :date "2026-12-05"
                     :time "13:00"
                     :body "journal"
                     :assets nil))
         (word-sub (journelly-to-denote-journal--make-entry
                    :id "2026-12-05T13:05"
                    :date "2026-12-05"
                    :time "13:05"
                    :body "beach"
                    :assets nil))
         (with-photo (journelly-to-denote-journal--make-entry
                      :id "2026-12-05T12:45"
                      :date "2026-12-05"
                      :time "12:45"
                      :body (concat "Paddleboarding at the beach.\n\n"
                                    "[[file:Journelly.org.assets/images/NEW.jpeg]]")
                      :assets '("Journelly.org.assets/images/NEW.jpeg"))))
    (should (eq (journelly-to-denote-journal--entry-duplicate-reason exact-dup existing) 'body))
    (should (null (journelly-to-denote-journal--entry-duplicate-reason short-sub existing)))
    (should (null (journelly-to-denote-journal--entry-duplicate-reason word-sub existing)))
    (should (null (journelly-to-denote-journal--entry-duplicate-reason with-photo existing)))))

(ert-deftest journelly-to-denote-journal-test-merge-preserves-src-block-stars ()
  "Merging does not split `* ' lines inside existing `#+begin_src' blocks."
  (let* ((existing (concat "#+title:\n\n"
                           "* 10:00 Code note\n"
                           "#+begin_src org\n"
                           "* Not a top-level entry\n"
                           "#+end_src\n"
                           "* 15:00 Afternoon note\n"))
         (merged (journelly-to-denote-journal-merge-org-text
                  existing '(("12:00" . "* 12:00 Noon note")))))
    (should (string-search
             (concat "* 10:00 Code note\n"
                     "#+begin_src org\n"
                     "* Not a top-level entry\n"
                     "#+end_src\n"
                     "* 12:00 Noon note\n"
                     "* 15:00 Afternoon note")
             merged))))

(ert-deftest journelly-to-denote-journal-test-narrowed-buffer-safety ()
  "Reading and writing an open narrowed journal buffer does not lose content."
  (let* ((tmp (make-temp-file "journelly-narrow-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (buf nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n\n"
                    "* 09:00 First\n:PROPERTIES:\n:JOURNELLY_ID: 2026-12-06T09:00\n:END:\n"
                    "* 11:00 Second\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 12:00] @ -\nThird\n"
                    "* [2026-12-06 Sun 09:00] @ -\nFirst\n"))
          (setq buf (find-file-noselect day-file))
          (with-current-buffer buf
            (goto-char (point-min))
            (search-forward "* 11:00 Second")
            (narrow-to-region (line-beginning-position) (point-max)))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (let ((rep (journelly-to-denote-journal--run nil nil)))
              (should (= (journelly-to-denote-journal-report-added-count rep) 1))
              (should (equal (journelly-to-denote-journal-report-stopped-at-id rep)
                             "2026-12-06T09:00")))
            (let ((disk (with-temp-buffer
                          (insert-file-contents day-file)
                          (buffer-string))))
              (should (string-search "* 09:00 First" disk))
              (should (string-search "* 11:00 Second" disk))
              (should (string-search "* 12:00 Third" disk)))))
      (when (buffer-live-p buf) (kill-buffer buf))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-resizer-nil-copies-without-warning ()
  "Setting image-resizer to nil copies images quietly with no warning."
  (let* ((tmp (make-temp-file "journelly-noresize-" t))
         (src (expand-file-name "a.jpeg" tmp))
         (dest (expand-file-name "out/a.jpeg" tmp)))
    (unwind-protect
        (progn
          (with-temp-file src (insert "FAKEJPEG"))
          (let ((journelly-to-denote-journal-image-max-width 700)
                (journelly-to-denote-journal-image-resizer nil))
            (let ((res (journelly-to-denote-journal--resize-or-copy-asset src dest nil)))
              (should (eq (plist-get res :status) 'copied))
              (should (null (plist-get res :warning)))
              (should (file-exists-p dest)))))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-end-to-end-preview-sync-and-resync ()
  "End-to-end preview, sync, asset handling, chronological merge, and re-sync."
  (let* ((tmp (make-temp-file "journelly-test-" t))
         (src-dir (expand-file-name "src/" tmp))
         (assets-dir (expand-file-name "Journelly.org.assets/images/" src-dir))
         (src-file (expand-file-name "Journelly.org" src-dir))
         (journal-dir (expand-file-name "journal/" tmp))
         (existing-day (expand-file-name "20261204T102528__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory assets-dir t)
          (make-directory journal-dir t)
          (with-temp-file existing-day
            (insert "#+title:      \n"
                    "#+date:       [2026-12-04 Fri 10:25]\n"
                    "#+filetags:   :journal:\n"
                    "#+identifier: 20261204T102528\n\n"
                    "* 10:25 Existing morning note\n"
                    "* 22:40 Manually copied note\n"))
          (with-temp-file (expand-file-name "OK.txt" assets-dir)
            (insert "payload"))
          (with-temp-file src-file
            (insert "* [2026-12-05 Sat 09:00] @ -\n"
                    "New day note with attachment\n\n"
                    "[[file:Journelly.org.assets/images/OK.txt]]\n"
                    "[[file:Journelly.org.assets/images/MISSING.jpeg]]\n"
                    "* [2026-12-04 Fri 22:42] @ -\n"
                    "Manually copied note\n"
                    "* [2026-12-04 Fri 08:15] @ -\n"
                    "Earlier note on existing day\n"))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (let ((dry (journelly-to-denote-journal--run t)))
              (should (= (journelly-to-denote-journal-report-added-count dry) 2))
              (should (= (journelly-to-denote-journal-report-skipped-body-count dry) 1))
              (should (= (journelly-to-denote-journal-report-assets-copied dry) 1))
              (should (= (journelly-to-denote-journal-report-assets-missing dry) 1))
              (should-not (file-exists-p (expand-file-name "attachments/OK.txt" journal-dir)))
              (should (= (length (directory-files journal-dir nil "__journal\\.org\\'")) 1)))

            (let ((applied (journelly-to-denote-journal--run nil)))
              (should (= (journelly-to-denote-journal-report-added-count applied) 2))
              (should (= (journelly-to-denote-journal-report-skipped-body-count applied) 1))
              (should (= (journelly-to-denote-journal-report-assets-copied applied) 1))
              (should (= (journelly-to-denote-journal-report-assets-missing applied) 1))
              (should (file-exists-p (expand-file-name "attachments/OK.txt" journal-dir)))

              (let ((merged (with-temp-buffer
                              (insert-file-contents existing-day)
                              (buffer-string))))
                (should (< (string-search "* 08:15 Earlier note on existing day" merged)
                           (string-search "* 10:25 Existing morning note" merged)))
                (should (= (with-temp-buffer
                             (insert merged)
                             (how-many "Manually copied note" (point-min) (point-max)))
                           1)))

              (let* ((new-files (directory-files journal-dir t "^20261205T.*__journal\\.org\\'"))
                     (new-text (progn
                                 (should (= (length new-files) 1))
                                 (with-temp-buffer
                                   (insert-file-contents (car new-files))
                                   (buffer-string)))))
                (should (string-search "* 09:00 New day note with attachment" new-text))
                (should (string-search ":JOURNELLY_ID: 2026-12-05T09:00" new-text))
                (should (string-search "[[file:attachments/OK.txt]]" new-text))
                (should (string-search "[[file:Journelly.org.assets/images/MISSING.jpeg]]"
                                       new-text))))

            (let ((again (journelly-to-denote-journal--run nil nil)))
              (should (= (journelly-to-denote-journal-report-added-count again) 0))
              (should (= (journelly-to-denote-journal-report-checked-entries again) 1))
              (should (equal (journelly-to-denote-journal-report-stopped-at-id again)
                             "2026-12-05T09:00"))
              (should (= (journelly-to-denote-journal-report-skipped-id-count again) 1)))

            (let ((full (journelly-to-denote-journal--run nil t)))
              (should (= (journelly-to-denote-journal-report-added-count full) 0))
              (should (= (journelly-to-denote-journal-report-checked-entries full) 3))
              (should (= (journelly-to-denote-journal-report-skipped-id-count full) 2))
              (should (= (journelly-to-denote-journal-report-skipped-body-count full) 1)))))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-image-resize-and-no-upscale ()
  "Resize images wider than max-width and avoid upscaling smaller images."
  (let ((magick (or (executable-find "magick")
                    (and (not (eq system-type 'windows-nt))
                         (executable-find "convert")))))
    (unless magick
      (ert-skip "ImageMagick not installed"))
    (let* ((tmp (make-temp-file "journelly-img-" t))
           (big-src (expand-file-name "big.png" tmp))
           (big-dst (expand-file-name "big-out.png" tmp))
           (small-src (expand-file-name "small.png" tmp))
           (small-dst (expand-file-name "small-out.png" tmp))
           (identify (executable-find "identify")))
      (unwind-protect
          (progn
            (should (zerop (call-process magick nil nil nil
                                         "-size" "1200x800" "xc:blue" big-src)))
            (should (zerop (call-process magick nil nil nil
                                         "-size" "400x300" "xc:red" small-src)))
            (let ((journelly-to-denote-journal-image-max-width 700)
                  (journelly-to-denote-journal-image-resizer 'auto))
              (let ((res-big (journelly-to-denote-journal--resize-or-copy-asset
                              big-src big-dst nil))
                    (res-small (journelly-to-denote-journal--resize-or-copy-asset
                                small-src small-dst nil)))
                (should (eq (plist-get res-big :status) 'resized))
                (should (eq (plist-get res-small :status) 'resized))
                (should (file-exists-p big-dst))
                (should (file-exists-p small-dst))
                (when identify
                  (let ((w-big (string-to-number
                                (with-temp-buffer
                                  (call-process identify nil t nil "-format" "%w" big-dst)
                                  (buffer-string))))
                        (w-small (string-to-number
                                  (with-temp-buffer
                                    (call-process identify nil t nil "-format" "%w" small-dst)
                                    (buffer-string)))))
                    (should (= w-big 700))
                    (should (= w-small 400)))))))
        (delete-directory tmp t)))))

(ert-deftest journelly-to-denote-journal-test-incremental-stop-and-sync-all ()
  "Incremental sync skips reading older days; sync-all catches backdated entries."
  (let* ((tmp (make-temp-file "journelly-inc-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nDay six entry\n"
                    "* [2026-12-05 Sat 10:00] @ -\nDay five entry\n"))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (let ((first (journelly-to-denote-journal--run nil nil)))
              (should (= (journelly-to-denote-journal-report-added-count first) 2)))

            (with-temp-file src-file
              (insert "* [2026-12-07 Mon 09:00] @ -\nBrand new day seven\n"
                      "* [2026-12-06 Sun 10:00] @ -\nDay six entry\n"
                      "* [2026-12-05 Sat 10:00] @ -\nDay five entry\n"
                      "* [2026-12-04 Fri 10:00] @ -\nBackdated day four\n"))

            (let ((queried-dates nil)
                  (orig (symbol-function 'journelly-to-denote-journal--find-existing-day-file)))
              (cl-letf (((symbol-function 'journelly-to-denote-journal--find-existing-day-file)
                         (lambda (date-str)
                           (push date-str queried-dates)
                           (funcall orig date-str))))
                (let ((inc (journelly-to-denote-journal--run nil nil)))
                  (should (= (journelly-to-denote-journal-report-added-count inc) 1))
                  (should (= (journelly-to-denote-journal-report-checked-entries inc) 2))
                  (should (equal (journelly-to-denote-journal-report-stopped-at-id inc)
                                 "2026-12-06T10:00"))
                  (should (equal (sort (delete-dups queried-dates) #'string<)
                                 '("2026-12-06" "2026-12-07"))))))

            (let ((full (journelly-to-denote-journal--run nil t)))
              (should (= (journelly-to-denote-journal-report-added-count full) 1))
              (should (= (journelly-to-denote-journal-report-checked-entries full) 4))
              (should (= (length (directory-files journal-dir nil
                                                  "^20261204T.*__journal\\.org\\'"))
                         1)))))
      (delete-directory tmp t))))

(defun journelly-to-denote-journal-test--http-buffer (status content-type raw-body)
  "Create an unibyte buffer mimicking `url-retrieve-synchronously' output.
When CONTENT-TYPE is nil, omit the `Content-Type' header."
  (let ((buf (generate-new-buffer " *test-http*")))
    (with-current-buffer buf
      (set-buffer-multibyte nil)
      (insert (format "HTTP/1.1 %s\r\n" status))
      (when content-type
        (insert (format "Content-Type: %s\r\n" content-type)))
      (insert "\r\n")
      (insert raw-body))
    buf))

(ert-deftest journelly-to-denote-journal-test-format-standalone-web-link ()
  "Standalone Web Link becomes `[[url][title]]' on heading, and toggle disables it."
  (let* ((url "https://example.com/page")
         (html (encode-coding-string
                "<!DOCTYPE html><head><title>示例中文标题</title></head>"
                'utf-8))
         (entry (journelly-to-denote-journal--make-entry
                 :id "2026-12-06T07:36"
                 :date "2026-12-06"
                 :time "07:36"
                 :body url
                 :assets nil)))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (when (equal req-url url)
                   (journelly-to-denote-journal-test--http-buffer
                    "200 OK" "text/html;charset=utf-8" html)))))
      (let ((journelly-to-denote-journal-convert-links t))
        (let ((out (journelly-to-denote-journal-format-entry entry nil)))
          (should (string-prefix-p
                   (concat "* 07:36 [[" url "][示例中文标题]]\n:PROPERTIES:\n")
                   out))))
      (let ((journelly-to-denote-journal-convert-links nil))
        (let ((out (journelly-to-denote-journal-format-entry entry nil)))
          (should (string-prefix-p (concat "* 07:36 " url "\n:PROPERTIES:\n") out)))))))

(ert-deftest journelly-to-denote-journal-test-format-inline-and-protected-web-links ()
  "Convert inline Web Links with clean boundaries; skip Org links, blocks, verbatim."
  (let* ((fetched nil)
         (titles '(("https://example.com/a" . "Alpha")
                   ("https://example.com/b" . "Beta")
                   ("https://example.com/c" . "Gamma")
                   ("https://example.com/d" . "Delta")
                   ("https://en.wikipedia.org/wiki/Foo_(bar)" . "Foo (bar)")))
         (body (concat
                "See https://example.com/a.\n"
                "看这里 https://example.com/b，很有意思\n"
                "引用“https://example.com/c”：说明\n"
                "参考 https://example.com/d——说明\n"
                "Ref (https://en.wikipedia.org/wiki/Foo_(bar))\n"
                "Already [[https://example.com/org][Keep]], [[https://example.com/org2]], and [[https://example.com/esc\\[1\\]][Escaped]]\n"
                "Code ~https://example.com/tilde~ and =https://example.com/eq=\n"
                "Run =KEY=val https://example.com/in-eq= and ~a~b https://example.com/in-tilde~ now\n"
                "#+begin_src text\n"
                "https://example.com/in-src\n"
                "#+end_src\n"
                "#+begin_example\n"
                "https://example.com/in-example\n"
                "#+end_example\n"
                "[[file:Journelly.org.assets/images/A.jpeg]]"))
         (entry (journelly-to-denote-journal--make-entry
                 :id "2026-12-06T08:00"
                 :date "2026-12-06"
                 :time "08:00"
                 :body body
                 :assets '("Journelly.org.assets/images/A.jpeg"))))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (push req-url fetched)
                 (when-let* ((title (cdr (assoc req-url titles))))
                   (journelly-to-denote-journal-test--http-buffer
                    "200 OK" "text/html; charset=utf-8"
                    (encode-coding-string (format "<title>%s</title>" title) 'utf-8))))))
      (let ((out (journelly-to-denote-journal-format-entry
                  entry '("Journelly.org.assets/images/A.jpeg"))))
        (should (string-search "* 08:00 See [[https://example.com/a][Alpha]].\n" out))
        (should (string-search "看这里 [[https://example.com/b][Beta]]，很有意思\n" out))
        (should (string-search "引用“[[https://example.com/c][Gamma]]”：说明\n" out))
        (should (string-search "参考 [[https://example.com/d][Delta]]——说明\n" out))
        (should (string-search "Ref ([[https://en.wikipedia.org/wiki/Foo_(bar)][Foo (bar)]])\n" out))
        (should (string-search "Already [[https://example.com/org][Keep]], [[https://example.com/org2]], and [[https://example.com/esc\\[1\\]][Escaped]]\n" out))
        (should (string-search "Code ~https://example.com/tilde~ and =https://example.com/eq=\n" out))
        (should (string-search "Run =KEY=val https://example.com/in-eq= and ~a~b https://example.com/in-tilde~ now\n" out))
        (should (string-search "#+begin_src text\nhttps://example.com/in-src\n#+end_src\n" out))
        (should (string-search "#+begin_example\nhttps://example.com/in-example\n#+end_example\n" out))
        (should (string-search "[[file:attachments/A.jpeg]]" out))
        (should (equal (sort (copy-sequence fetched) #'string<)
                       '("https://en.wikipedia.org/wiki/Foo_(bar)"
                         "https://example.com/a"
                         "https://example.com/b"
                         "https://example.com/c"
                         "https://example.com/d")))))))

(ert-deftest journelly-to-denote-journal-test-format-html-charset-og-entities-and-validation ()
  "Decode GB18030 meta charset, og:title fallback, entities, brackets; reject 404/non-HTML."
  (let* ((gbk-url "https://example.com/gbk")
         (og-url "https://example.com/og")
         (err-url "https://example.com/missing")
         (pdf-url "https://example.com/file.pdf")
         (noct-url "https://example.com/no-content-type")
         (gbk-bytes (encode-coding-string
                     "<html><head><meta charset=\"gbk\"><title>中文编码测试</title></head></html>"
                     'chinese-gb18030))
         (og-bytes (encode-coding-string
                    (concat "<html><head><title>   </title>"
                            "<meta property=\"og:title\" content=\"It&apos;s &Eacute; &amp; &Ouml; &#x2014; &unknown; [Draft]\n  v2\">"
                            "</head></html>")
                    'utf-8))
         (entry (journelly-to-denote-journal--make-entry
                 :id "2026-12-06T08:30"
                 :date "2026-12-06"
                 :time "08:30"
                 :body (string-join (list gbk-url og-url err-url pdf-url noct-url) "\n")
                 :assets nil)))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (pcase req-url
                   ((pred (equal gbk-url))
                    (journelly-to-denote-journal-test--http-buffer
                     "200 OK" "text/html" gbk-bytes))
                   ((pred (equal og-url))
                    (journelly-to-denote-journal-test--http-buffer
                     "200 OK" "text/html; charset=utf-8" og-bytes))
                   ((pred (equal err-url))
                    (journelly-to-denote-journal-test--http-buffer
                     "404 Not Found" "text/html; charset=utf-8"
                     (encode-coding-string "<title>404 Not Found</title>" 'utf-8)))
                   ((pred (equal pdf-url))
                    (journelly-to-denote-journal-test--http-buffer
                     "200 OK" "application/pdf"
                     (encode-coding-string "%PDF-1.4 <title>Fake</title>" 'utf-8)))
                   ((pred (equal noct-url))
                    (journelly-to-denote-journal-test--http-buffer
                     "200 OK" nil
                     (encode-coding-string "<title>No Header</title>" 'utf-8)))))))
      (let ((out (journelly-to-denote-journal-format-entry entry nil)))
        (should (string-search (format "[[%s][中文编码测试]]" gbk-url) out))
        (should (string-search (format "[[%s][It's É & Ö — &unknown; {Draft} v2]]" og-url) out))
        (should (string-search (concat "\n" err-url "\n") out))
        (should (string-search (concat "\n" pdf-url "\n") out))
        (should (string-search (concat "\n" noct-url) out))
        (should-not (string-search "404 Not Found" out))
        (should-not (string-search "Fake" out))
        (should-not (string-search "No Header" out))))))

(ert-deftest journelly-to-denote-journal-test-sync-and-preview-web-links-cache-and-warnings ()
  "Preview and sync convert Web Links, cache per run, warn on failure, and skip on resync."
  (let* ((tmp (make-temp-file "journelly-links-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (ok-url "https://example.com/ok")
         (fail-url "https://example.com/fail")
         (fetch-counts (make-hash-table :test #'equal))
         (shown-buffers nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert (format "* [2026-12-06 Sun 10:00] @ -\n%s\n" fail-url)
                    (format "* [2026-12-06 Sun 09:30] @ -\nAgain %s\n" ok-url)
                    (format "* [2026-12-06 Sun 09:00] @ -\n%s\n" ok-url)))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (journelly-to-denote-journal-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (req-url &rest _)
                         (puthash req-url (1+ (gethash req-url fetch-counts 0)) fetch-counts)
                         (if (equal req-url ok-url)
                             (journelly-to-denote-journal-test--http-buffer
                              "200 OK" "text/html; charset=utf-8"
                              (encode-coding-string "<title>Good Page</title>" 'utf-8))
                           nil)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown-buffers)
                         nil)))
              ;; Preview fetches once per unique URL, formats Web Link, and records failure warning.
              (let ((prev (journelly-to-denote-journal-preview)))
                (should (= (gethash ok-url fetch-counts 0) 1))
                (should (= (gethash fail-url fetch-counts 0) 1))
                (should (= (length (journelly-to-denote-journal-report-warnings prev)) 1))
                (should (string-search fail-url
                                       (car (journelly-to-denote-journal-report-warnings prev))))
                (with-current-buffer "*Journelly -> Denote Journal Preview*"
                  (should (string-search (format "[[%s][Good Page]]" ok-url) (buffer-string)))
                  (should (string-search "Warnings:" (buffer-string)))))

              ;; Sync converts, caches per run, writes files, and opens sync warning buffer.
              (clrhash fetch-counts)
              (setq shown-buffers nil)
              (let ((synced (journelly-to-denote-journal-sync)))
                (should (= (journelly-to-denote-journal-report-added-count synced) 3))
                (should (= (gethash ok-url fetch-counts 0) 1))
                (should (= (gethash fail-url fetch-counts 0) 1))
                (should (= (length (journelly-to-denote-journal-report-warnings synced)) 1))
                (should (member "*Journelly -> Denote Journal Sync*" shown-buffers))
                (let* ((files (directory-files journal-dir t "^20261206T.*__journal\\.org\\'"))
                       (disk (with-temp-buffer
                               (insert-file-contents (car files))
                               (buffer-string))))
                  (should (string-search (format "* 09:00 [[%s][Good Page]]\n" ok-url) disk))
                  (should (string-search (format "* 09:30 Again [[%s][Good Page]]\n" ok-url) disk))
                  (should (string-search (format "* 10:00 %s\n" fail-url) disk))))

              ;; Re-sync skips already-synced entries with zero network fetches.
              (clrhash fetch-counts)
              (let ((again (journelly-to-denote-journal-sync)))
                (should (= (journelly-to-denote-journal-report-added-count again) 0))
                (should (= (hash-table-count fetch-counts) 0))))))
      (dolist (name '("*Journelly -> Denote Journal Preview*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-sync-body-dedup-unwraps-org-web-links ()
  "Existing Org `[[url][title]]' entries deduplicate bare Web Links without fetching."
  (let* ((tmp (make-temp-file "journelly-dedup-link-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (fetched 0))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 09:00 [[https://example.com/saved][Manually Saved Title]]\n"
                    "* 10:00 Read [[https://example.com/post][Some Post]] today.\n"
                    "* 11:00 [[https://example.com/org][Keep]]\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 11:05] @ -\n[[https://example.com/org][Keep]]\n"
                    "* [2026-12-06 Sun 10:05] @ -\nRead https://example.com/post today.\n"
                    "* [2026-12-06 Sun 09:05] @ -\nhttps://example.com/saved\n"))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (journelly-to-denote-journal-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (&rest _)
                         (setq fetched (1+ fetched))
                         nil)))
              (let ((rep (journelly-to-denote-journal-sync)))
                (should (= (journelly-to-denote-journal-report-added-count rep) 0))
                (should (= (journelly-to-denote-journal-report-skipped-body-count rep) 3))
                (should (= fetched 0))))))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-preview-all-scans-past-synced-id ()
  "Preview-all inspects entries older than the first synced ID without writing."
  (let* ((tmp (make-temp-file "journelly-prevall-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day6 (expand-file-name "20261206T100000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day6
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 10:00 Already synced\n"
                    ":PROPERTIES:\n:JOURNELLY_ID: 2026-12-06T10:00\n:END:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nAlready synced\n"
                    "* [2026-12-04 Fri 09:00] @ -\nBackdated entry\n"))
          (let ((journelly-to-denote-journal-source-file src-file)
                (journelly-to-denote-journal-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((rep (journelly-to-denote-journal-preview-all)))
                (should (journelly-to-denote-journal-report-dry-run rep))
                (should (journelly-to-denote-journal-report-full-scan rep))
                (should (= (journelly-to-denote-journal-report-checked-entries rep) 2))
                (should (= (journelly-to-denote-journal-report-added-count rep) 1))
                (should (= (length (directory-files journal-dir nil "__journal\\.org\\'")) 1))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Preview*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-to-denote-journal-test-convert-existing-links ()
  "Backfill bare Web Links only in `:JOURNELLY_ID:' entries; support dry-run and warnings."
  (let* ((tmp (make-temp-file "journelly-backfill-" t))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (ok-url "https://example.com/ok")
         (body-url "https://example.com/body")
         (fail-url "https://example.com/fail")
         (manual-url "https://example.com/manual")
         (fetched nil)
         (shown nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    (format "* 08:00 %s\n" manual-url)
                    (format "* 09:00 %s :reading:\n:PROPERTIES:\n:JOURNELLY_ID: 2026-12-06T09:00\n:SOURCE_URL: https://example.com/in-prop\n:END:\nSee %s.\n#+begin_src text\nhttps://example.com/in-src\n#+end_src\n"
                            ok-url body-url)
                    (format "* 10:00 %s\n:PROPERTIES:\n:JOURNELLY_ID: 2026-12-06T10:00\n:END:\n"
                            fail-url)))
          (let ((denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-file-type 'org)
                (journelly-to-denote-journal-convert-links nil))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (req-url &rest _)
                         (push req-url fetched)
                         (pcase req-url
                           ((pred (equal ok-url))
                            (journelly-to-denote-journal-test--http-buffer
                             "200 OK" "text/html; charset=utf-8"
                             (encode-coding-string "<title>Heading Link</title>" 'utf-8)))
                           ((pred (equal body-url))
                            (journelly-to-denote-journal-test--http-buffer
                             "200 OK" "text/html; charset=utf-8"
                             (encode-coding-string "<title>Body Link</title>" 'utf-8)))
                           (_ nil))))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown)
                         nil)))
              ;; Dry-run previews updates without modifying disk or fetching manual/prop/src URLs.
              (let ((dry (journelly-to-denote-journal-preview-existing-links)))
                (should (= (plist-get dry :files-updated) 1))
                (should (= (plist-get dry :entries-updated) 1))
                (should (= (length (plist-get dry :warnings)) 1))
                (should (member "*Journelly -> Denote Journal Convert Links*" shown))
                (should (equal (sort (copy-sequence fetched) #'string<)
                               (list body-url fail-url ok-url)))
                (let ((disk (with-temp-buffer
                              (insert-file-contents day-file)
                              (buffer-string))))
                  (should (string-search (format "* 09:00 %s :reading:\n" ok-url) disk))))

              ;; Real run rewrites only `:JOURNELLY_ID:' entry and opens warning buffer.
              (setq fetched nil shown nil)
              (let ((res (journelly-to-denote-journal-convert-existing-links nil)))
                (should (= (plist-get res :files-updated) 1))
                (should (= (plist-get res :entries-updated) 1))
                (should (= (length (plist-get res :warnings)) 1))
                (should (member "*Journelly -> Denote Journal Convert Links*" shown))
                (let ((disk (with-temp-buffer
                              (insert-file-contents day-file)
                              (buffer-string))))
                  (should (string-search (format "* 08:00 %s\n" manual-url) disk))
                  (should (string-search (format "* 09:00 [[%s][Heading Link]] :reading:\n" ok-url) disk))
                  (should (string-search ":SOURCE_URL: https://example.com/in-prop\n" disk))
                  (should (string-search (format "See [[%s][Body Link]].\n" body-url) disk))
                  (should (string-search "#+begin_src text\nhttps://example.com/in-src\n#+end_src\n" disk))
                  (should (string-search (format "* 10:00 %s\n" fail-url) disk)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Convert Links*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(provide 'journelly-to-denote-journal-test)
;;; journelly-to-denote-journal-test.el ends here
