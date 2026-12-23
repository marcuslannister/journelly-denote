;;; journelly-denote-test.el --- Tests for package -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs -Q --batch -L . -L <denote-dir> -L <denote-journal-dir> \
;;     -l journelly-denote-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'journelly-denote)

(defun journelly-denote-test--time (year month day &optional hour minute)
  "Return an Emacs time value for YEAR-MONTH-DAY HOUR:MINUTE."
  (encode-time (list 0 (or minute 0) (or hour 12) day month year nil -1 nil)))

(ert-deftest journelly-denote-test-parse-buffer ()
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
      (let ((entries (journelly-denote-parse-buffer)))
        (should (= (length entries) 2))
        (let ((first (nth 0 entries))
              (second (nth 1 entries)))
          (should (equal (journelly-denote-entry-date first) "2026-12-06"))
          (should (equal (journelly-denote-entry-time first) "07:36"))
          (should (null (journelly-denote-entry-location first)))
          (should (equal (journelly-denote-entry-body first)
                         "https://example.com/post"))
          (should (equal (journelly-denote-entry-id first) "2026-12-06T07:36"))

          (should (equal (journelly-denote-entry-time second) "13:13"))
          (should (equal (journelly-denote-entry-tags second) '("outing")))
          (should (equal (journelly-denote-entry-location second)
                         "22° 31' 6\" N 113° 56' 22\" E"))
          (should (equal (cdr (assoc "LATITUDE"
                                     (journelly-denote-entry-properties second)))
                         "22.518"))
          (should (equal (journelly-denote-entry-assets second)
                         '("Journelly.org.assets/images/IMG1.jpeg")))
          ;; Inner `* ' heading stays intact during parsing and demotes when formatted.
          (let ((formatted (journelly-denote-format-entry
                            second '("Journelly.org.assets/images/IMG1.jpeg"))))
            (should (string-search "\n** Inner heading line\nLine after inner heading."
                                   formatted))
            (should (string-search "[[file:attachments/IMG1.jpeg]]" formatted))))))))

(ert-deftest journelly-denote-test-same-minute-ids ()
  "Two entries sharing the same minute get distinct deterministic hashed IDs."
  (with-temp-buffer
    (insert "* [2026-12-06 Sun 10:00] @ -\nSecond note\n"
            "* [2026-12-06 Sun 10:00] @ -\nFirst note\n")
    (let ((entries (journelly-denote-parse-buffer)))
      (should (= (length entries) 2))
      (should-not (equal (journelly-denote-entry-id (nth 0 entries))
                         (journelly-denote-entry-id (nth 1 entries))))
      (should (string-prefix-p "2026-12-06T10:00-"
                               (journelly-denote-entry-id (nth 0 entries)))))))

(ert-deftest journelly-denote-test-format-metadata-styles ()
  "Formatting respects properties, plain-text, and omit metadata styles."
  (let ((entry (journelly-denote--make-entry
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
    (let ((journelly-denote-metadata-style 'properties))
      (let ((out (journelly-denote-format-entry entry nil)))
        (should (string-prefix-p "* 12:41 Had dumplings. :food:\n:PROPERTIES:\n" out))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should (string-search ":LOCATION: Tokyo" out))
        (should (string-search ":WEATHER_CONDITION: Cloudy" out))
        (should (string-search "\n** Inner heading" out))))
    (let ((journelly-denote-metadata-style 'plain-text))
      (let ((out (journelly-denote-format-entry entry nil)))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should-not (string-search ":LOCATION:" out))
        (should (string-search "Location: Tokyo\nCoordinates: 35.68, 139.76" out))
        (should (string-search "Weather: Cloudy (cloud)" out))
        (should-not (string-search "Weather:  Cloudy" out))))
    (let ((journelly-denote-metadata-style 'omit))
      (let ((out (journelly-denote-format-entry entry nil)))
        (should (string-search ":JOURNELLY_ID: 2026-12-06T12:41" out))
        (should-not (string-search "Tokyo" out))
        (should-not (string-search "Cloudy" out))))))

(ert-deftest journelly-denote-test-non-text-heading-fallback ()
  "Image-only (with or without description) and list entries get bare `* HH:MM'."
  (let ((img-entry (journelly-denote--make-entry
                    :id "2026-12-06T09:00"
                    :date "2026-12-06"
                    :time "09:00"
                    :body "[[file:Journelly.org.assets/images/A.jpeg][beach]]"
                    :assets '("Journelly.org.assets/images/A.jpeg")))
        (list-entry (journelly-denote--make-entry
                     :id "2026-12-06T09:05"
                     :date "2026-12-06"
                     :time "09:05"
                     :body "  - item one\n  - item two"
                     :assets nil)))
    (let ((out1 (journelly-denote-format-entry
                 img-entry '("Journelly.org.assets/images/A.jpeg")))
          (out2 (journelly-denote-format-entry list-entry nil)))
      (should (string-prefix-p "* 09:00\n:PROPERTIES:\n" out1))
      (should (string-search "[[file:attachments/A.jpeg][beach]]" out1))
      (should (string-prefix-p "* 09:05\n:PROPERTIES:\n" out2))
      (should (string-search "  - item one\n  - item two" out2)))))

(ert-deftest journelly-denote-test-dedup-exact-and-photo-preservation ()
  "Exact body matches skip, short substrings do not, and new photos are kept."
  (let* ((existing (concat "#+title:\n"
                           "#+filetags:   :journal:\n\n"
                           "* 11:00 Paddleboarding at the beach.\n"))
         (exact-dup (journelly-denote--make-entry
                     :id "2026-12-05T12:45"
                     :date "2026-12-05"
                     :time "12:45"
                     :body "Paddleboarding at the beach."
                     :assets nil))
         (short-sub (journelly-denote--make-entry
                     :id "2026-12-05T13:00"
                     :date "2026-12-05"
                     :time "13:00"
                     :body "journal"
                     :assets nil))
         (word-sub (journelly-denote--make-entry
                    :id "2026-12-05T13:05"
                    :date "2026-12-05"
                    :time "13:05"
                    :body "beach"
                    :assets nil))
         (with-photo (journelly-denote--make-entry
                      :id "2026-12-05T12:45"
                      :date "2026-12-05"
                      :time "12:45"
                      :body (concat "Paddleboarding at the beach.\n\n"
                                    "[[file:Journelly.org.assets/images/NEW.jpeg]]")
                      :assets '("Journelly.org.assets/images/NEW.jpeg"))))
    (should (eq (journelly-denote--entry-duplicate-reason exact-dup existing) 'body))
    (should (null (journelly-denote--entry-duplicate-reason short-sub existing)))
    (should (null (journelly-denote--entry-duplicate-reason word-sub existing)))
    (should (null (journelly-denote--entry-duplicate-reason with-photo existing)))))

(ert-deftest journelly-denote-test-merge-preserves-src-block-stars ()
  "Merging does not split `* ' lines inside existing `#+begin_src' blocks."
  (let* ((existing (concat "#+title:\n\n"
                           "* 10:00 Code note\n"
                           "#+begin_src org\n"
                           "* Not a top-level entry\n"
                           "#+end_src\n"
                           "* 15:00 Afternoon note\n"))
         (merged (journelly-denote-merge-org-text
                  existing '(("12:00" . "* 12:00 Noon note")))))
    (should (string-search
             (concat "* 10:00 Code note\n"
                     "#+begin_src org\n"
                     "* Not a top-level entry\n"
                     "#+end_src\n"
                     "* 12:00 Noon note\n"
                     "* 15:00 Afternoon note")
             merged))))

(ert-deftest journelly-denote-test-narrowed-buffer-safety ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 20))))
              (let ((rep (journelly-denote--run nil nil)))
                (should (= (journelly-denote-report-added-count rep) 1))
                (should (equal (journelly-denote-report-stopped-at-id rep)
                               "2026-12-06T09:00")))
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (should (string-search "* 09:00 First" disk))
                (should (string-search "* 11:00 Second" disk))
                (should (string-search "* 12:00 Third" disk))))))
      (when (buffer-live-p buf) (kill-buffer buf))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-resizer-nil-copies-without-warning ()
  "Setting image-resizer to nil copies images quietly with no warning."
  (let* ((tmp (make-temp-file "journelly-noresize-" t))
         (src (expand-file-name "a.jpeg" tmp))
         (dest (expand-file-name "out/a.jpeg" tmp)))
    (unwind-protect
        (progn
          (with-temp-file src (insert "FAKEJPEG"))
          (let ((journelly-denote-image-max-width 700)
                (journelly-denote-image-resizer nil))
            (let ((res (journelly-denote--resize-or-copy-asset src dest nil)))
              (should (eq (plist-get res :status) 'copied))
              (should (null (plist-get res :warning)))
              (should (file-exists-p dest)))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-end-to-end-preview-sync-and-resync ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (let ((dry (journelly-denote--run t)))
              (should (= (journelly-denote-report-added-count dry) 2))
              (should (= (journelly-denote-report-skipped-body-count dry) 1))
              (should (= (journelly-denote-report-assets-copied dry) 1))
              (should (= (journelly-denote-report-assets-missing dry) 1))
              (should-not (file-exists-p (expand-file-name "attachments/OK.txt" journal-dir)))
              (should (= (length (directory-files journal-dir nil "__journal\\.org\\'")) 1)))

            (let ((applied (journelly-denote--run nil)))
              (should (= (journelly-denote-report-added-count applied) 2))
              (should (= (journelly-denote-report-skipped-body-count applied) 1))
              (should (= (journelly-denote-report-assets-copied applied) 1))
              (should (= (journelly-denote-report-assets-missing applied) 1))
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

            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 20))))
              (let ((again (journelly-denote--run nil nil)))
                (should (= (journelly-denote-report-added-count again) 0))
                (should (= (journelly-denote-report-checked-entries again) 1))
                (should (equal (journelly-denote-report-stopped-at-id again)
                               "2026-12-05T09:00"))
                (should (= (journelly-denote-report-skipped-id-count again) 1))))

            (let ((full (journelly-denote--run nil t)))
              (should (= (journelly-denote-report-added-count full) 0))
              (should (= (journelly-denote-report-checked-entries full) 3))
              (should (= (journelly-denote-report-skipped-id-count full) 2))
              (should (= (journelly-denote-report-skipped-body-count full) 1)))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-image-resize-and-no-upscale ()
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
            (let ((journelly-denote-image-max-width 700)
                  (journelly-denote-image-resizer 'auto))
              (let ((res-big (journelly-denote--resize-or-copy-asset
                              big-src big-dst nil))
                    (res-small (journelly-denote--resize-or-copy-asset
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

(ert-deftest journelly-denote-test-incremental-stop-and-sync-all ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (let ((first (journelly-denote--run nil nil)))
              (should (= (journelly-denote-report-added-count first) 2)))

            (with-temp-file src-file
              (insert "* [2026-12-07 Mon 09:00] @ -\nBrand new day seven\n"
                      "* [2026-12-06 Sun 10:00] @ -\nDay six entry\n"
                      "* [2026-12-05 Sat 10:00] @ -\nDay five entry\n"
                      "* [2026-12-04 Fri 10:00] @ -\nBackdated day four\n"))

            (let ((queried-dates nil)
                  (orig (symbol-function 'journelly-denote--find-existing-day-file)))
              (cl-letf (((symbol-function 'current-time)
                         (lambda () (journelly-denote-test--time 2026 12 20)))
                        ((symbol-function 'journelly-denote--find-existing-day-file)
                         (lambda (date-str)
                           (push date-str queried-dates)
                           (funcall orig date-str))))
                (let ((inc (journelly-denote--run nil nil)))
                  (should (= (journelly-denote-report-added-count inc) 1))
                  (should (= (journelly-denote-report-checked-entries inc) 2))
                  (should (equal (journelly-denote-report-stopped-at-id inc)
                                 "2026-12-06T10:00"))
                  (should (equal (sort (delete-dups queried-dates) #'string<)
                                 '("2026-12-06" "2026-12-07"))))))

            (let ((full (journelly-denote--run nil t)))
              (should (= (journelly-denote-report-added-count full) 1))
              (should (= (journelly-denote-report-checked-entries full) 4))
              (should (= (length (directory-files journal-dir nil
                                                  "^20261204T.*__journal\\.org\\'"))
                         1)))))
      (delete-directory tmp t))))

(defun journelly-denote-test--http-buffer (status content-type raw-body)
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

(ert-deftest journelly-denote-test-format-standalone-web-link ()
  "Standalone Web Link becomes `[[url][title]]' on heading, and toggle disables it."
  (let* ((url "https://example.com/page")
         (html (encode-coding-string
                "<!DOCTYPE html><head><title>示例中文标题</title></head>"
                'utf-8))
         (entry (journelly-denote--make-entry
                 :id "2026-12-06T07:36"
                 :date "2026-12-06"
                 :time "07:36"
                 :body url
                 :assets nil)))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (when (equal req-url url)
                   (journelly-denote-test--http-buffer
                    "200 OK" "text/html;charset=utf-8" html)))))
      (let ((journelly-denote-convert-links t))
        (let ((out (journelly-denote-format-entry entry nil)))
          (should (string-prefix-p
                   (concat "* 07:36 [[" url "][示例中文标题]]\n:PROPERTIES:\n")
                   out))))
      (let ((journelly-denote-convert-links nil))
        (let ((out (journelly-denote-format-entry entry nil)))
          (should (string-prefix-p (concat "* 07:36 " url "\n:PROPERTIES:\n") out)))))))

(ert-deftest journelly-denote-test-format-inline-and-protected-web-links ()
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
         (entry (journelly-denote--make-entry
                 :id "2026-12-06T08:00"
                 :date "2026-12-06"
                 :time "08:00"
                 :body body
                 :assets '("Journelly.org.assets/images/A.jpeg"))))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (push req-url fetched)
                 (when-let* ((title (cdr (assoc req-url titles))))
                   (journelly-denote-test--http-buffer
                    "200 OK" "text/html; charset=utf-8"
                    (encode-coding-string (format "<title>%s</title>" title) 'utf-8))))))
      (let ((out (journelly-denote-format-entry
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

(defun journelly-denote-test--fetch-via-proxy (url title &optional target)
  "Fetch the title of URL through a local HTTP proxy that serves TITLE.
When TARGET is non-nil, the proxy first redirects URL to TARGET.
Return (RESULT . AGENTS), where AGENTS has the user agent of each request."
  (url-do-setup)
  (let* ((agents nil)
         (server
          (make-network-process
           :name "test-proxy" :server t :host "127.0.0.1" :service t :noquery t
           :coding 'binary
           :filter
           (lambda (proc chunk)
             (let ((request (concat (process-get proc 'request) chunk))
                   (case-fold-search t))
               (process-put proc 'request request)
               (when (string-search "\r\n\r\n" request)
                 (push (and (string-match "^User-Agent: \\([^\r\n]*\\)" request)
                            (match-string 1 request))
                       agents)
                 (process-send-string
                  proc
                  (if (and target (null (cdr agents)))
                      (format "HTTP/1.1 302 Found\r\nLocation: %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                              target)
                    (let ((body (format "<title>%s</title>" title)))
                      (format "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                              (length body) body))))
                 (process-send-eof proc))))))
         (url-proxy-services
          `(("http" . ,(format "127.0.0.1:%d" (process-contact server :service))))))
    (unwind-protect
        (let ((result (journelly-denote--fetch-web-link-title url)))
          (cons result (nreverse agents)))
      (delete-process server))))

(ert-deftest journelly-denote-test-fetch-x-title-as-link-preview-bot ()
  "For X only: use the bot user agent, reject the title \"X\", and limit the length."
  (let ((url-user-agent "default-agent")
        (bot "Twitterbot/1.0")
        (no-title '(nil . "X returned no post title"))
        (long (make-string 81 ?a)))
    (dolist (url '("http://x.com/a/status/1?s=12" "http://X.com/a" "http://x.com:80/a"
                   "http://www.x.com/a" "http://mobile.twitter.com/a/status/1"))
      (should (equal (journelly-denote-test--fetch-via-proxy url "X")
                     (list no-title bot))))
    (dolist (url '("http://netflix.com/a" "http://x.com.example.org/a"
                   "http://example.com/?u=http://x.com/a" "http://x.com:443@example.org/a"))
      (should (equal (journelly-denote-test--fetch-via-proxy url "X")
                     '(("X") "default-agent"))))
    (should (equal (car (journelly-denote-test--fetch-via-proxy
                         "http://x.com/a" (substring long 1)))
                   (list (substring long 1))))
    (should (equal (car (journelly-denote-test--fetch-via-proxy "http://x.com/a" long))
                   (list (concat (substring long 2) "…"))))
    (should (equal (car (journelly-denote-test--fetch-via-proxy "http://example.com/a" long))
                   (list long)))))

(ert-deftest journelly-denote-test-fetch-title-follows-redirects-to-and-from-x ()
  "The user agent fits each request, and the title rules fit the final address."
  (let ((url-user-agent "default-agent"))
    (should (equal (journelly-denote-test--fetch-via-proxy
                    "http://example.org/a" "X" "http://x.com/a")
                   '((nil . "X returned no post title") "default-agent" "Twitterbot/1.0")))
    (should (equal (journelly-denote-test--fetch-via-proxy
                    "http://x.com/a" "X" "http://example.org/a")
                   '(("X") "Twitterbot/1.0" "default-agent")))))

(ert-deftest journelly-denote-test-fetch-title-reddit-and-wechat ()
  "Reddit and WeChat articles get their own user agent; bare \"Reddit\" is no title."
  (let ((url-user-agent "default-agent")
        (bot "Twitterbot/1.0"))
    (dolist (url '("http://reddit.com/r/a" "http://www.Reddit.com/r/a"
                   "http://old.reddit.com/r/a"))
      (should (equal (journelly-denote-test--fetch-via-proxy url "A post : r/a")
                     (list '("A post : r/a") bot)))
      (should (equal (journelly-denote-test--fetch-via-proxy url "Reddit")
                     (list '(nil . "Reddit returned no post title") bot))))
    (let ((result (journelly-denote-test--fetch-via-proxy
                   "http://mp.weixin.qq.com/s/a" "Article")))
      (should (equal (car result) '("Article")))
      (should (string-search "MicroMessenger/" (cadr result))))
    (dolist (url '("http://notreddit.com/a" "http://weixin.qq.com/a"))
      (should (equal (journelly-denote-test--fetch-via-proxy url "Reddit")
                     '(("Reddit") "default-agent"))))))

(ert-deftest journelly-denote-test-fetch-title-keeps-the-user-agent-setting ()
  "Each kind of `url-user-agent' value still works for sites other than X."
  (dolist (case `((nil) ("" . "") (,(lambda () "from-function") . "from-function")
                  (default . ,(let ((url-user-agent 'default))
                                (require 'url-http)
                                (string-remove-prefix
                                 "User-Agent: "
                                 (string-trim (url-http-user-agent-string)))))))
    (let ((url-user-agent (car case)))
      (should (equal (journelly-denote-test--fetch-via-proxy "http://example.org/a" "T")
                     (list '("T") (cdr case)))))))

(ert-deftest journelly-denote-test-format-html-charset-og-entities-and-validation ()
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
         (entry (journelly-denote--make-entry
                 :id "2026-12-06T08:30"
                 :date "2026-12-06"
                 :time "08:30"
                 :body (string-join (list gbk-url og-url err-url pdf-url noct-url) "\n")
                 :assets nil)))
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (req-url &rest _)
                 (pcase req-url
                   ((pred (equal gbk-url))
                    (journelly-denote-test--http-buffer
                     "200 OK" "text/html" gbk-bytes))
                   ((pred (equal og-url))
                    (journelly-denote-test--http-buffer
                     "200 OK" "text/html; charset=utf-8" og-bytes))
                   ((pred (equal err-url))
                    (journelly-denote-test--http-buffer
                     "404 Not Found" "text/html; charset=utf-8"
                     (encode-coding-string "<title>404 Not Found</title>" 'utf-8)))
                   ((pred (equal pdf-url))
                    (journelly-denote-test--http-buffer
                     "200 OK" "application/pdf"
                     (encode-coding-string "%PDF-1.4 <title>Fake</title>" 'utf-8)))
                   ((pred (equal noct-url))
                    (journelly-denote-test--http-buffer
                     "200 OK" nil
                     (encode-coding-string "<title>No Header</title>" 'utf-8)))))))
      (let ((out (journelly-denote-format-entry entry nil)))
        (should (string-search (format "[[%s][中文编码测试]]" gbk-url) out))
        (should (string-search (format "[[%s][It's É & Ö — &unknown; {Draft} v2]]" og-url) out))
        (should (string-search (concat "\n" err-url "\n") out))
        (should (string-search (concat "\n" pdf-url "\n") out))
        (should (string-search (concat "\n" noct-url) out))
        (should-not (string-search "404 Not Found" out))
        (should-not (string-search "Fake" out))
        (should-not (string-search "No Header" out))))))

(ert-deftest journelly-denote-test-sync-and-preview-web-links-cache-and-warnings ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (req-url &rest _)
                         (puthash req-url (1+ (gethash req-url fetch-counts 0)) fetch-counts)
                         (if (equal req-url ok-url)
                             (journelly-denote-test--http-buffer
                              "200 OK" "text/html; charset=utf-8"
                              (encode-coding-string "<title>Good Page</title>" 'utf-8))
                           nil)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown-buffers)
                         nil)))
              ;; Preview fetches once per unique URL, formats Web Link, and records failure warning.
              (let ((prev (journelly-denote-preview)))
                (should (= (gethash ok-url fetch-counts 0) 1))
                (should (= (gethash fail-url fetch-counts 0) 1))
                (should (= (length (journelly-denote-report-warnings prev)) 1))
                (should (string-search fail-url
                                       (car (journelly-denote-report-warnings prev))))
                (with-current-buffer "*Journelly -> Denote Journal Preview*"
                  (should (buffer-local-value 'goto-address-mode (current-buffer)))
                  (should (string-search (format "[[%s][Good Page]]" ok-url) (buffer-string)))
                  (should (string-search "Warnings:" (buffer-string)))))

              ;; Sync converts, caches per run, writes files, and opens sync warning buffer.
              (clrhash fetch-counts)
              (setq shown-buffers nil)
              (let ((synced (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count synced) 3))
                (should (= (gethash ok-url fetch-counts 0) 1))
                (should (= (gethash fail-url fetch-counts 0) 1))
                (should (= (length (journelly-denote-report-warnings synced)) 1))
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
              (let ((again (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count again) 0))
                (should (= (hash-table-count fetch-counts) 0))))))
      (dolist (name '("*Journelly -> Denote Journal Preview*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-sync-body-dedup-unwraps-org-web-links ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (&rest _)
                         (setq fetched (1+ fetched))
                         nil)))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count rep) 0))
                (should (= (journelly-denote-report-skipped-body-count rep) 3))
                (should (= fetched 0))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-preview-all-scans-past-synced-id ()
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
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((rep (journelly-denote-preview-all)))
                (should (journelly-denote-report-dry-run rep))
                (should (journelly-denote-report-full-scan rep))
                (should (= (journelly-denote-report-checked-entries rep) 2))
                (should (= (journelly-denote-report-added-count rep) 1))
                (should (= (length (directory-files journal-dir nil "__journal\\.org\\'")) 1))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Preview*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-convert-existing-links ()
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
                (journelly-denote-convert-links nil))
            (cl-letf (((symbol-function 'url-retrieve-synchronously)
                       (lambda (req-url &rest _)
                         (push req-url fetched)
                         (pcase req-url
                           ((pred (equal ok-url))
                            (journelly-denote-test--http-buffer
                             "200 OK" "text/html; charset=utf-8"
                             (encode-coding-string "<title>Heading Link</title>" 'utf-8)))
                           ((pred (equal body-url))
                            (journelly-denote-test--http-buffer
                             "200 OK" "text/html; charset=utf-8"
                             (encode-coding-string "<title>Body Link</title>" 'utf-8)))
                           (_ nil))))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown)
                         nil)))
              ;; Dry-run previews updates without modifying disk or fetching manual/prop/src URLs.
              (let ((dry (journelly-denote-preview-existing-links)))
                (should (= (plist-get dry :files-updated) 1))
                (should (= (plist-get dry :entries-updated) 1))
                (should (= (length (plist-get dry :warnings)) 1))
                (should (member "*Journelly -> Denote Journal Convert Links*" shown))
                (should (buffer-local-value
                         'goto-address-mode
                         (get-buffer "*Journelly -> Denote Journal Convert Links*")))
                (should (equal (sort (copy-sequence fetched) #'string<)
                               (list body-url fail-url ok-url)))
                (let ((disk (with-temp-buffer
                              (insert-file-contents day-file)
                              (buffer-string))))
                  (should (string-search (format "* 09:00 %s :reading:\n" ok-url) disk))))

              ;; Real run rewrites only `:JOURNELLY_ID:' entry and opens warning buffer.
              (setq fetched nil shown nil)
              (let ((res (journelly-denote-convert-existing-links nil)))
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

(ert-deftest journelly-denote-test-update-on-edit-clean-fields-and-non-deletion ()
  "Clean Synced Entries update in place for body, tags, Asset Links, and metadata.
Deleted Journelly Entries and removed attachments stay intact on disk."
  (let* ((tmp (make-temp-file "journelly-uoe-clean-" t))
         (src-dir (expand-file-name "src/" tmp))
         (assets-dir (expand-file-name "Journelly.org.assets/images/" src-dir))
         (src-file (expand-file-name "Journelly.org" src-dir))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory assets-dir t)
          (make-directory journal-dir t)
          (with-temp-file (expand-file-name "OLD.txt" assets-dir)
            (insert "old-asset"))
          (with-temp-file (expand-file-name "NEW.txt" assets-dir)
            (insert "new-asset"))
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 10:00 Manual note\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 11:00] @ -\nKeep me even if deleted later\n"
                    "* [2026-12-06 Sun 09:00] @ Tokyo :work:\n"
                    ":PROPERTIES:\n"
                    ":WEATHER_CONDITION: Cloudy\n"
                    ":END:\n"
                    "Original body text.\n\n"
                    "[[file:Journelly.org.assets/images/OLD.txt]]\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (journelly-denote-metadata-style 'properties)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              ;; Initial sync adds both entries with source and synced hashes.
              (let ((init (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count init) 2))
                (should (= (journelly-denote-report-updated-count init) 0))
                (should (= (journelly-denote-report-conflict-count init) 0))
                (should (= (journelly-denote-report-stamped-count init) 0)))
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (should (string-search ":JOURNELLY_ID: 2026-12-06T09:00" disk))
                (should (string-search ":JOURNELLY_SOURCE_HASH: " disk))
                (should (string-search ":JOURNELLY_SYNCED_HASH: " disk))
                (should (file-exists-p (expand-file-name "attachments/OLD.txt" journal-dir))))

              ;; Edit 09:00 entry (body, tags, Asset Link, metadata) and delete 11:00 from source.
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 09:00] @ Osaka :work:updated:\n"
                        ":PROPERTIES:\n"
                        ":WEATHER_CONDITION: Sunny\n"
                        ":END:\n"
                        "Edited body text.\n\n"
                        "Added second paragraph.\n\n"
                        "[[file:Journelly.org.assets/images/NEW.txt]]\n"))

              ;; Dry-run preview reports update with `~' marker without touching disk.
              (let ((prev (journelly-denote-preview)))
                (should (= (journelly-denote-report-added-count prev) 0))
                (should (= (journelly-denote-report-updated-count prev) 1))
                (should (= (journelly-denote-report-conflict-count prev) 0))
                (should (= (journelly-denote-report-stamped-count prev) 0))
                (should-not (file-exists-p (expand-file-name "attachments/NEW.txt" journal-dir)))
                (with-current-buffer "*Journelly -> Denote Journal Preview*"
                  (let ((text (buffer-string)))
                    (should (string-search "  ~ * 09:00 Edited body text. :work:updated:" text)))))

              ;; Sync updates 09:00 in place, keeps manual 10:00, keeps deleted 11:00, keeps OLD.txt.
              (let ((upd (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count upd) 0))
                (should (= (journelly-denote-report-updated-count upd) 1))
                (should (= (journelly-denote-report-conflict-count upd) 0))
                (should (= (journelly-denote-report-stamped-count upd) 0))
                (should (= (journelly-denote-report-assets-copied upd) 1)))
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (should (string-search "* 09:00 Edited body text. :work:updated:" disk))
                (should (string-search "Added second paragraph." disk))
                (should (string-search ":LOCATION: Osaka" disk))
                (should (string-search ":WEATHER_CONDITION: Sunny" disk))
                (should (string-search "[[file:attachments/NEW.txt]]" disk))
                (should-not (string-search "Original body text." disk))
                (should-not (string-search ":LOCATION: Tokyo" disk))
                (should (string-search "* 10:00 Manual note" disk))
                (should (string-search "* 11:00 Keep me even if deleted later" disk))
                (should (< (string-search "* 09:00 Edited body text." disk)
                           (string-search "* 10:00 Manual note" disk)))
                (should (< (string-search "* 10:00 Manual note" disk)
                           (string-search "* 11:00 Keep me even if deleted later" disk)))
                (should (file-exists-p (expand-file-name "attachments/NEW.txt" journal-dir)))
                (should (file-exists-p (expand-file-name "attachments/OLD.txt" journal-dir))))

              ;; Subsequent sync skips unchanged entry with zero updates.
              (let ((again (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count again) 0))
                (should (= (journelly-denote-report-updated-count again) 0))
                (should (= (journelly-denote-report-skipped-id-count again) 1))))))
      (dolist (name '("*Journelly -> Denote Journal Preview*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-update-on-edit-sync-conflict-preserves-local-edits ()
  "Locally edited Synced Entry triggers a Sync Conflict warning and is never overwritten."
  (let* ((tmp (make-temp-file "journelly-uoe-conflict-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (shown nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nClean note v1\n"
                    "* [2026-12-06 Sun 09:00] @ -\nShared note v1\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown)
                         nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 2))

              ;; User manually edits 09:00 inside Emacs (appends annotation to its body).
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (with-temp-file day-file
                  (insert (string-replace "* 09:00 Shared note v1"
                                          "* 09:00 Shared note v1 (edited in Emacs)"
                                          disk))))

              ;; Both 09:00 and 10:00 are edited in Journelly.org.
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 10:00] @ -\nClean note v2\n"
                        "* [2026-12-06 Sun 09:00] @ -\nShared note v2 from phone\n"))

              ;; Preview flags conflict and update without writing disk.
              (setq shown nil)
              (let ((prev (journelly-denote-preview)))
                (should (= (journelly-denote-report-updated-count prev) 1))
                (should (= (journelly-denote-report-conflict-count prev) 1))
                (should (= (length (journelly-denote-report-warnings prev)) 1))
                (let ((warn (car (journelly-denote-report-warnings prev))))
                  (should (string-search (file-name-nondirectory day-file) warn))
                  (should (string-search "2026-12-06T09:00" warn)))
                (with-current-buffer "*Journelly -> Denote Journal Preview*"
                  (let ((text (buffer-string)))
                    (should (string-search "Sync conflicts:    1" text))
                    (should (string-search "  ! (conflict) 09:00" text))
                    (should (string-search "  ~ * 10:00 Clean note v2" text))
                    (should (string-search "Warnings:" text)))))

              ;; Sync updates clean 10:00, skips conflicting 09:00, and pops open Sync buffer.
              (setq shown nil)
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-updated-count rep) 1))
                (should (= (journelly-denote-report-conflict-count rep) 1))
                (should (= (length (journelly-denote-report-warnings rep)) 1))
                (should (member "*Journelly -> Denote Journal Sync*" shown)))
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (should (string-search "* 09:00 Shared note v1 (edited in Emacs)" disk))
                (should-not (string-search "Shared note v2 from phone" disk))
                (should (string-search "* 10:00 Clean note v2" disk))
                (should-not (string-search "Clean note v1" disk))))))
      (dolist (name '("*Journelly -> Denote Journal Preview*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-update-on-edit-narrowed-buffer-and-metadata-style ()
  "In-place update stays safe on narrowed buffers; metadata style change keeps unchanged entries."
  (let* ((tmp (make-temp-file "journelly-uoe-narrow-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (buf nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 11:00 Manual entry\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ Tokyo\n"
                    "Initial note\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (journelly-denote-metadata-style 'properties)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7))))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))

              ;; Changing metadata style alone does NOT rewrite unchanged Synced Entry.
              (let ((journelly-denote-metadata-style 'plain-text))
                (let ((rep (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count rep) 0))
                  (should (= (journelly-denote-report-conflict-count rep) 0))
                  (should (= (journelly-denote-report-skipped-id-count rep) 1)))
                (let ((disk (with-temp-buffer
                              (insert-file-contents day-file)
                              (buffer-string))))
                  (should (string-search ":LOCATION: Tokyo" disk))
                  (should-not (string-search "Location: Tokyo" disk))))

              ;; Open buffer narrowed to manual entry, edit 09:00 in Journelly.org, and sync.
              (setq buf (find-file-noselect day-file))
              (with-current-buffer buf
                (goto-char (point-min))
                (search-forward "* 11:00 Manual entry")
                (narrow-to-region (line-beginning-position) (point-max)))
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 09:00] @ Tokyo\n"
                        "Updated note while buffer narrowed\n"))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-updated-count rep) 1))
                (should (= (journelly-denote-report-conflict-count rep) 0)))
              (let ((disk (with-temp-buffer
                            (insert-file-contents day-file)
                            (buffer-string))))
                (should (string-search "#+filetags:   :journal:" disk))
                (should (string-search "* 09:00 Updated note while buffer narrowed" disk))
                (should (string-search "* 11:00 Manual entry" disk))))))
      (when (buffer-live-p buf) (kill-buffer buf))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-lookback-window-backlog-and-sync-all ()
  "Incremental lookback re-checks within 7 days, imports older unsynced backlog, and stops at older synced ID."
  (let* ((tmp (make-temp-file "journelly-uoe-lookback-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-07 Mon 09:00] @ -\nToday v1\n"
                    "* [2026-12-06 Sun 09:00] @ -\nYesterday v1\n"
                    "* [2026-11-30 Mon 09:00] @ -\nBoundary day v1\n"
                    "* [2026-11-28 Sat 09:00] @ -\nOlder synced v1\n"
                    "* [2026-11-20 Fri 09:00] @ -\nAncient synced v1\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (journelly-denote-update-existing t)
                (journelly-denote-update-lookback-days 7)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync-all)) 5))

              ;; Leave today unchanged, edit yesterday & boundary day, add unsynced backlog on Nov 29,
              ;; and edit Nov 28 & Nov 20 (both strictly older than cutoff 2026-11-30).
              (with-temp-file src-file
                (insert "* [2026-12-07 Mon 09:00] @ -\nToday v1\n"
                        "* [2026-12-06 Sun 09:00] @ -\nYesterday v2\n"
                        "* [2026-11-30 Mon 09:00] @ -\nBoundary day v2\n"
                        "* [2026-11-29 Sun 09:00] @ -\nUnsynced backlog entry\n"
                        "* [2026-11-28 Sat 09:00] @ -\nOlder synced v2\n"
                        "* [2026-11-20 Fri 09:00] @ -\nAncient synced v2\n"))

              ;; Incremental sync updates inside lookback, imports Nov 29 backlog, stops at Nov 28.
              (let ((inc (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count inc) 1))
                (should (= (journelly-denote-report-updated-count inc) 2))
                (should (= (journelly-denote-report-checked-entries inc) 5))
                (should (equal (journelly-denote-report-stopped-at-id inc)
                               "2026-11-28T09:00")))
              (let ((nov29 (car (directory-files journal-dir t "^20261129T.*__journal\\.org\\'")))
                    (nov28 (car (directory-files journal-dir t "^20261128T.*__journal\\.org\\'")))
                    (nov20 (car (directory-files journal-dir t "^20261120T.*__journal\\.org\\'"))))
                (should nov29)
                (should (string-search "Unsynced backlog entry"
                                       (with-temp-buffer (insert-file-contents nov29) (buffer-string))))
                (should (string-search "Older synced v1"
                                       (with-temp-buffer (insert-file-contents nov28) (buffer-string))))
                (should (string-search "Ancient synced v1"
                                       (with-temp-buffer (insert-file-contents nov20) (buffer-string)))))

              ;; Preview-all detects both older edits without writing.
              (let ((prev (journelly-denote-preview-all)))
                (should (= (journelly-denote-report-checked-entries prev) 6))
                (should (= (journelly-denote-report-updated-count prev) 2))
                (should (= (journelly-denote-report-added-count prev) 0)))
              (let ((nov28 (car (directory-files journal-dir t "^20261128T.*__journal\\.org\\'"))))
                (should (string-search "Older synced v1"
                                       (with-temp-buffer (insert-file-contents nov28) (buffer-string)))))

              ;; Sync-all updates both older historical entries.
              (let ((full (journelly-denote-sync-all)))
                (should (= (journelly-denote-report-checked-entries full) 6))
                (should (= (journelly-denote-report-updated-count full) 2))
                (should (= (journelly-denote-report-added-count full) 0)))
              (let ((nov28 (car (directory-files journal-dir t "^20261128T.*__journal\\.org\\'")))
                    (nov20 (car (directory-files journal-dir t "^20261120T.*__journal\\.org\\'"))))
                (should (string-search "Older synced v2"
                                       (with-temp-buffer (insert-file-contents nov28) (buffer-string))))
                (should (string-search "Ancient synced v2"
                                       (with-temp-buffer (insert-file-contents nov20) (buffer-string))))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Preview*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-lookback-zero-and-update-existing-disabled ()
  "Lookback 0 re-checks today only; `journelly-denote-update-existing' nil restores append-only."
  (let* ((tmp (make-temp-file "journelly-uoe-opts-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-07 Mon 10:00] @ -\nToday v1\n"
                    "* [2026-12-06 Sun 10:00] @ -\nYesterday v1\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7))))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 2))

              ;; Edit both today and yesterday.
              (with-temp-file src-file
                (insert "* [2026-12-07 Mon 10:00] @ -\nToday v2\n"
                        "* [2026-12-06 Sun 10:00] @ -\nYesterday v2\n"))

              ;; With update-existing nil, both incremental sync and sync-all stay append-only.
              (let ((journelly-denote-update-existing nil))
                (let ((inc (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count inc) 0))
                  (should (= (journelly-denote-report-checked-entries inc) 1))
                  (should (equal (journelly-denote-report-stopped-at-id inc)
                                 "2026-12-07T10:00")))
                (let ((full (journelly-denote-sync-all)))
                  (should (= (journelly-denote-report-updated-count full) 0))
                  (should (= (journelly-denote-report-checked-entries full) 2))
                  (should (= (journelly-denote-report-skipped-id-count full) 2))))

              ;; With lookback-days 0, incremental sync updates today only and stops at yesterday.
              (let ((journelly-denote-update-existing t)
                    (journelly-denote-update-lookback-days 0))
                (let ((inc (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count inc) 1))
                  (should (= (journelly-denote-report-skipped-id-count inc) 1))
                  (should (equal (journelly-denote-report-stopped-at-id inc)
                                 "2026-12-06T10:00")))
                (let ((dec7 (car (directory-files journal-dir t "^20261207T.*__journal\\.org\\'")))
                      (dec6 (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'"))))
                  (should (string-search "Today v2"
                                         (with-temp-buffer (insert-file-contents dec7) (buffer-string))))
                  (should (string-search "Yesterday v1"
                                         (with-temp-buffer (insert-file-contents dec6) (buffer-string)))))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-legacy-hashless-entries-stamp-and-conflict ()
  "Legacy hashless Synced Entries stamp silently on match and warn as conflicts on mismatch, with zero HTTP."
  (let* ((tmp (make-temp-file "journelly-uoe-legacy-" t))
         (src-dir (expand-file-name "src/" tmp))
         (assets-dir (expand-file-name "Journelly.org.assets/images/" src-dir))
         (src-file (expand-file-name "Journelly.org" src-dir))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (http-calls 0)
         (shown nil))
    (unwind-protect
        (progn
          (make-directory assets-dir t)
          (make-directory (expand-file-name "attachments/" journal-dir) t)
          (with-temp-file (expand-file-name "PIC.txt" assets-dir)
            (insert "img"))
          (with-temp-file (expand-file-name "attachments/PIC.txt" journal-dir)
            (insert "img"))
          ;; Legacy Denote Journal File: :JOURNELLY_ID: present, NO hash properties.
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 09:00 Read [[https://example.com/post][Saved Title]] :reading:\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T09:00\n"
                    ":LOCATION: Tokyo\n"
                    ":END:\n"
                    "[[file:attachments/PIC.txt]]\n"
                    "* 10:00 Diverged entry with manual edit\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T10:00\n"
                    ":END:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\n"
                    "Original diverged entry\n"
                    "* [2026-12-06 Sun 09:00] @ Tokyo :reading:\n"
                    "Read https://example.com/post\n\n"
                    "[[file:Journelly.org.assets/images/PIC.txt]]\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (journelly-denote-metadata-style 'properties)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'journelly-denote--fetch-web-link-title)
                       (lambda (_url)
                         (setq http-calls (1+ http-calls))
                         (cons "Fetched Title" nil)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _)
                         (push (buffer-name buf) shown)
                         nil)))
              ;; Preview counts legacy stamp separately from updates and flags mismatch as conflict.
              (let ((prev (journelly-denote-preview)))
                (should (= (journelly-denote-report-stamped-count prev) 1))
                (should (= (journelly-denote-report-updated-count prev) 0))
                (should (= (journelly-denote-report-conflict-count prev) 1))
                (should (= (journelly-denote-report-added-count prev) 0))
                (should (= http-calls 0))
                (with-current-buffer "*Journelly -> Denote Journal Preview*"
                  (let ((text (buffer-string)))
                    (should (string-search "Legacy to stamp:  1" text))
                    (should (string-search "Entries to update: 0" text))
                    (should (string-search "Sync conflicts:    1" text))
                    (should (string-search "  # (stamp)" text))
                    (should (string-search "  ! (conflict) 10:00" text))))
                ;; Disk remains untouched after dry-run preview.
                (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should-not (string-search ":JOURNELLY_SOURCE_HASH:" disk))))

              ;; Sync stamps matching legacy entry without HTTP and skips diverged legacy entry.
              (setq shown nil)
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-stamped-count rep) 1))
                (should (= (journelly-denote-report-updated-count rep) 0))
                (should (= (journelly-denote-report-conflict-count rep) 1))
                (should (= http-calls 0))
                (should (member "*Journelly -> Denote Journal Sync*" shown))
                (let ((warn (car (journelly-denote-report-warnings rep))))
                  (should (string-search (file-name-nondirectory day-file) warn))
                  (should (string-search "2026-12-06T10:00" warn))))
              (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search ":JOURNELLY_SOURCE_HASH: " disk))
                (should (string-search ":JOURNELLY_SYNCED_HASH: " disk))
                (should (string-search "[[https://example.com/post][Saved Title]]" disk))
                (should (string-search "* 10:00 Diverged entry with manual edit" disk)))

              ;; Subsequent edit to the newly stamped entry in Journelly.org now auto-updates cleanly.
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 10:00] @ -\n"
                        "Original diverged entry\n"
                        "* [2026-12-06 Sun 09:00] @ Tokyo :reading:\n"
                        "Read https://example.com/post with new note\n\n"
                        "[[file:Journelly.org.assets/images/PIC.txt]]\n"))
              (let ((upd (journelly-denote-sync)))
                (should (= (journelly-denote-report-updated-count upd) 1))
                (should (= (journelly-denote-report-stamped-count upd) 0))
                (should (= (journelly-denote-report-conflict-count upd) 1)))
              (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search "with new note" disk))
                (should (string-search "* 10:00 Diverged entry with manual edit" disk))))))
      (dolist (name '("*Journelly -> Denote Journal Preview*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-web-link-continuity-and-zero-http-on-unchanged ()
  "Unchanged entries skip HTTP; edited entries reuse old `[[url][title]]' before calling HTTP."
  (let* ((tmp (make-temp-file "journelly-uoe-weblink-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (fetched nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nRead https://example.com/unchanged\n"
                    "* [2026-12-06 Sun 09:00] @ -\nCheck https://example.com/a\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'journelly-denote--fetch-web-link-title)
                       (lambda (url)
                         (push url fetched)
                         (pcase url
                           ("https://example.com/a" (cons "Original Title A" nil))
                           ("https://example.com/unchanged" (cons "Unchanged Title" nil))
                           (_ (cons nil "unexpected"))))))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 2))
              (should (= (length fetched) 2))

              ;; Re-sync inside lookback window with no changes makes zero HTTP calls.
              (setq fetched nil)
              (let ((noop (journelly-denote-sync)))
                (should (= (journelly-denote-report-updated-count noop) 0))
                (should (= (journelly-denote-report-skipped-id-count noop) 2))
                (should (null fetched))))

            ;; Edit 09:00 prose next to /a and add new URL /b; simulate /a being offline!
            (with-temp-file src-file
              (insert "* [2026-12-06 Sun 10:00] @ -\nRead https://example.com/unchanged\n"
                      "* [2026-12-06 Sun 09:00] @ -\nCheck https://example.com/a and https://example.com/b\n"))
            (setq fetched nil)
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'journelly-denote--fetch-web-link-title)
                       (lambda (url)
                         (push url fetched)
                         (pcase url
                           ("https://example.com/b" (cons "Title B" nil))
                           (_ (cons nil "offline"))))))
              (let ((upd (journelly-denote-sync)))
                (should (= (journelly-denote-report-updated-count upd) 1))
                (should (= (journelly-denote-report-skipped-id-count upd) 1))
                (should (null (journelly-denote-report-warnings upd)))
                ;; Only the brand-new URL /b was fetched; /a reused its saved title!
                (should (equal fetched '("https://example.com/b"))))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search "[[https://example.com/a][Original Title A]]" disk))
                (should (string-search "[[https://example.com/b][Title B]]" disk))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-convert-existing-links-refreshes-clean-synced-hash-only ()
  "Backfill Web Link conversion refreshes `:JOURNELLY_SYNCED_HASH:' only on clean entries."
  (let* ((tmp (make-temp-file "journelly-uoe-backfill-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T080000__journal.org" journal-dir))
         (fetched nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          ;; Pre-seed a legacy hashless entry at 08:00.
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 08:00 Legacy https://example.com/legacy\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T08:00\n"
                    ":END:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nDirty https://example.com/dirty\n"
                    "* [2026-12-06 Sun 09:00] @ -\nClean https://example.com/clean\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              ;; Sync 09:00 and 10:00 with convert-links nil.
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 2))

              ;; Manually edit 10:00 in Emacs; leave 09:00 clean.
              (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (with-temp-file day-file
                  (insert (string-replace "Dirty https://example.com/dirty"
                                          "Dirty https://example.com/dirty (manual edit)"
                                          disk))))

              ;; Run convert-existing-links across all three entries.
              (cl-letf (((symbol-function 'journelly-denote--fetch-web-link-title)
                         (lambda (url)
                           (pcase url
                             ("https://example.com/legacy" (cons "Legacy Title" nil))
                             ("https://example.com/clean" (cons "Clean Title" nil))
                             ("https://example.com/dirty" (cons "Dirty Title" nil))
                             (_ (cons nil "unexpected"))))))
                (let ((res (journelly-denote-convert-existing-links nil)))
                  (should (= (plist-get res :entries-updated) 3))))

              ;; Verify 08:00 still has NO fabricated hash properties.
              (let* ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string)))
                     (legacy-pos (string-search ":JOURNELLY_ID: 2026-12-06T08:00" disk))
                     (legacy-end (string-search ":END:" disk legacy-pos))
                     (legacy-drawer (substring disk legacy-pos legacy-end)))
                (should-not (string-search "JOURNELLY_SYNCED_HASH" legacy-drawer))
                (should (string-search "[[https://example.com/clean][Clean Title]]" disk))
                (should (string-search "[[https://example.com/dirty][Dirty Title]] (manual edit)" disk)))

              ;; Now edit both 09:00 and 10:00 in Journelly.org and sync with convert-links t.
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 10:00] @ -\nDirty https://example.com/dirty updated on phone\n"
                        "* [2026-12-06 Sun 09:00] @ -\nClean https://example.com/clean updated on phone\n"))
              (let ((journelly-denote-convert-links t))
                (cl-letf (((symbol-function 'journelly-denote--fetch-web-link-title)
                           (lambda (url)
                             (push url fetched)
                             (cons nil "offline"))))
                  (let ((rep (journelly-denote-sync)))
                    (should (= (journelly-denote-report-updated-count rep) 1))
                    (should (= (journelly-denote-report-conflict-count rep) 1))
                    ;; Clean entry reused [[https://example.com/clean][Clean Title]] with zero HTTP!
                    (should (null fetched)))
                  (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                    (should (string-search "Clean [[https://example.com/clean][Clean Title]] updated on phone" disk))
                    (should (string-search "[[https://example.com/dirty][Dirty Title]] (manual edit)" disk))
                    (should-not (string-search "Dirty https://example.com/dirty updated on phone" disk))))))))
      (dolist (name '("*Journelly -> Denote Journal Convert Links*"
                      "*Journelly -> Denote Journal Sync*"))
        (when-let* ((b (get-buffer name))) (kill-buffer b)))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-identity-boundaries-same-minute-and-timestamp-edit ()
  "Same-minute body edits and timestamp edits import as new entries without deleting old ones."
  (let* ((tmp (make-temp-file "journelly-uoe-id-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 11:00] @ -\nLunch\n"
                    "* [2026-12-06 Sun 10:00] @ -\nSecond same-minute note\n"
                    "* [2026-12-06 Sun 10:00] @ -\nFirst same-minute note\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 3))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (before-disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                ;; Edit timestamp on 11:00 -> 11:15 AND edit body of one same-minute 10:00 entry.
                (with-temp-file src-file
                  (insert "* [2026-12-06 Sun 11:15] @ -\nLunch moved\n"
                          "* [2026-12-06 Sun 10:00] @ -\nSecond same-minute note edited\n"
                          "* [2026-12-06 Sun 10:00] @ -\nFirst same-minute note\n"))

                ;; Preview leaves disk completely untouched.
                (let ((prev (journelly-denote-preview)))
                  (should (= (journelly-denote-report-added-count prev) 2))
                  (should (= (journelly-denote-report-updated-count prev) 0))
                  (should (equal before-disk
                                 (with-temp-buffer (insert-file-contents day-file) (buffer-string)))))

                ;; Sync imports both as new entries while keeping old Synced Entries intact.
                (let ((rep (journelly-denote-sync)))
                  (should (= (journelly-denote-report-added-count rep) 2))
                  (should (= (journelly-denote-report-updated-count rep) 0))
                  (should (= (journelly-denote-report-conflict-count rep) 0)))
                (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "* 10:00 First same-minute note" disk))
                  (should (string-search "* 10:00 Second same-minute note\n" disk))
                  (should (string-search "* 10:00 Second same-minute note edited\n" disk))
                  (should (string-search "* 11:00 Lunch\n" disk))
                  (should (string-search "* 11:15 Lunch moved\n" disk)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Preview*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-duplicate-id-triggers-sync-conflict ()
  "Duplicate `:JOURNELLY_ID:' blocks in a Denote Journal File trigger a Sync Conflict and preserve all copies."
  (let* ((tmp (make-temp-file "journelly-uoe-dupid-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (shown nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ -\nOriginal note\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _) (push (buffer-name buf) shown) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents day-file) (buffer-string)))
                     (entry-start (string-search "* 09:00 Original note" disk))
                     (entry-copy (string-replace "* 09:00 Original note"
                                                 "* 09:00 Local annotated copy"
                                                 (substring disk entry-start))))
                ;; Duplicate the Synced Entry inside the file with a distinct local heading.
                (with-temp-file day-file
                  (insert disk entry-copy))
                ;; Edit Journelly.org; sync must refuse to overwrite either copy.
                (with-temp-file src-file
                  (insert "* [2026-12-06 Sun 09:00] @ -\nEdited on phone\n"))
                (let ((rep (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count rep) 0))
                  (should (= (journelly-denote-report-conflict-count rep) 1))
                  (should (= (length (journelly-denote-report-warnings rep)) 1))
                  (should (string-search "2026-12-06T09:00"
                                         (car (journelly-denote-report-warnings rep)))))
                (let ((after (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "* 09:00 Original note" after))
                  (should (string-search "* 09:00 Local annotated copy" after))
                  (should-not (string-search "Edited on phone" after)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-toctou-skips-write-when-file-changes-during-sync ()
  "If a Denote Journal File changes during sync, skip writing it and emit a warning."
  (let* ((tmp (make-temp-file "journelly-uoe-toctou-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (shown nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ -\nInitial note\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _) (push (buffer-name buf) shown) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))
              (let ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'"))))
                (with-temp-file src-file
                  (insert "* [2026-12-06 Sun 09:00] @ -\nUpdated with https://example.com/slow\n"))
                ;; Simulate a concurrent edit to the Denote Journal File during HTTP title fetch.
                (cl-letf (((symbol-function 'journelly-denote--fetch-web-link-title)
                           (lambda (_url)
                             (let ((existing (with-temp-buffer
                                               (insert-file-contents day-file)
                                               (buffer-string))))
                               (with-temp-file day-file
                                 (insert existing "* 15:00 Concurrent manual note\n")))
                             (cons "Slow Page" nil))))
                  (let ((rep (journelly-denote-sync)))
                    (should (= (journelly-denote-report-updated-count rep) 0))
                    (should (= (length (journelly-denote-report-warnings rep)) 1))
                    (let ((warn (car (journelly-denote-report-warnings rep))))
                      (should (string-search (file-name-nondirectory day-file) warn))
                      (should (string-search "2026-12-06" warn)))
                    (should (member "*Journelly -> Denote Journal Sync*" shown))
                    ;; Per-day report must mark the aborted update as aborted, not `~'.
                    (with-current-buffer "*Journelly -> Denote Journal Sync*"
                      (let ((text (buffer-string)))
                        (should (string-search "  ! (aborted)  09:00" text))
                        (should-not (string-search "  ~ * 09:00" text))))))
                ;; Concurrent edit must survive intact; stale write was skipped.
                (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "* 15:00 Concurrent manual note" disk))
                  (should (string-search "* 09:00 Initial note" disk))
                  (should-not (string-search "Slow Page" disk)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-legacy-explicit-org-link-edit-triggers-conflict ()
  "Legacy comparison unwraps only bare source Web Links and detects edits to explicit Org links."
  (let* ((tmp (make-temp-file "journelly-uoe-leglink-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 09:00 See [[https://example.com/doc][Author Title]] and [[https://example.com/bare][Fetched]]\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T09:00\n"
                    ":END:\n"
                    "* 10:00 See [[https://example.com/doc][Local Renamed Title]]\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T10:00\n"
                    ":END:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\n"
                    "See [[https://example.com/doc][Author Title]]\n"
                    "* [2026-12-06 Sun 09:00] @ -\n"
                    "See [[https://example.com/doc][Author Title]] and https://example.com/bare\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((rep (journelly-denote-sync)))
                ;; 09:00 matches (explicit link intact, bare URL converted) -> stamped.
                ;; 10:00 edited explicit Org link description -> Sync Conflict.
                (should (= (journelly-denote-report-stamped-count rep) 1))
                (should (= (journelly-denote-report-conflict-count rep) 1))
                (should (= (journelly-denote-report-updated-count rep) 0)))
              (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search "[[https://example.com/doc][Local Renamed Title]]" disk))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-asset-path-traversal-and-symlink-rejected ()
  "Asset Links escaping `Journelly.org.assets/' via `..' or symlinks are rejected."
  (let* ((tmp (make-temp-file "journelly-uoe-assetsec-" t))
         (src-dir (expand-file-name "src/" tmp))
         (assets-dir (expand-file-name "Journelly.org.assets/images/" src-dir))
         (src-file (expand-file-name "Journelly.org" src-dir))
         (journal-dir (expand-file-name "journal/" tmp))
         (secret-file (expand-file-name "secret.txt" tmp))
         (symlink-file (expand-file-name "escape.txt" assets-dir)))
    (unwind-protect
        (progn
          (make-directory assets-dir t)
          (make-directory journal-dir t)
          (with-temp-file secret-file (insert "TOP-SECRET"))
          (make-symbolic-link secret-file symlink-file)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ -\n"
                    "Bad links:\n"
                    "[[file:Journelly.org.assets/../../secret.txt]]\n"
                    "[[file:Journelly.org.assets/images/escape.txt]]\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count rep) 1))
                (should (= (journelly-denote-report-assets-copied rep) 0))
                (should (= (journelly-denote-report-assets-missing rep) 2))
                (should (= (length (journelly-denote-report-warnings rep)) 2)))
              (should-not (file-exists-p (expand-file-name "attachments/secret.txt" journal-dir)))
              (should-not (file-exists-p (expand-file-name "attachments/escape.txt" journal-dir)))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should-not (string-search "file:attachments/secret.txt" disk))
                (should-not (string-search "file:attachments/escape.txt" disk))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-preserve-untouched-whitespace-and-detect-trailing-spaces ()
  "In-place update preserves unrelated whitespace/blank lines and detects trailing-space edits."
  (let* ((tmp (make-temp-file "journelly-uoe-ws-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nClean entry v1\n"
                    "* [2026-12-06 Sun 09:00] @ -\nSpace entry\nLast line\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 2))
              (let* ((created (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents created) (buffer-string)))
                     ;; Add header trailing spaces + extra blank line, two trailing spaces on
                     ;; 09:00's last line, and extra blank lines + trailing spaces on manual entry.
                     (tweaked (concat
                               (string-replace "\n\n* 09:00 Space entry"
                                               "  \n\n\n* 09:00 Space entry"
                                               (string-replace "Last line\n"
                                                               "Last line  \n"
                                                               disk))
                               "\n\n* 11:00 Manual entry  \n")))
                (with-temp-file created (insert tweaked))
                ;; Edit both 09:00 and 10:00 in Journelly.org.
                (with-temp-file src-file
                  (insert "* [2026-12-06 Sun 10:00] @ -\nClean entry v2\n"
                          "* [2026-12-06 Sun 09:00] @ -\nSpace entry\nLast line edited\n"))
                (let ((rep (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count rep) 1))
                  (should (= (journelly-denote-report-conflict-count rep) 1)))
                (let ((after (with-temp-buffer (insert-file-contents created) (buffer-string))))
                  ;; 09:00 trailing spaces triggered conflict and survived.
                  (should (string-search "Last line  \n" after))
                  (should-not (string-search "Last line edited" after))
                  ;; 10:00 updated cleanly while unrelated header/separator/manual whitespace stayed intact.
                  (should (string-search "* 10:00 Clean entry v2\n" after))
                  (should (string-search "  \n\n\n* 09:00 Space entry" after))
                  (should (string-search "\n\n\n* 11:00 Manual entry  \n" after)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-structural-id-ignores-example-and-conflicts-on-planning ()
  "Ignore `:JOURNELLY_ID:' inside `#+begin_example'; flag planning line before `:PROPERTIES:' as conflict."
  (let* ((tmp (make-temp-file "journelly-uoe-struct-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day6 (expand-file-name "20261206T080000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day6
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 08:00 Documentation note\n"
                    "#+begin_example\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T09:00\n"
                    ":END:\n"
                    "#+end_example\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nPlanned entry v1\n"
                    "* [2026-12-06 Sun 09:00] @ -\nReal entry on day 6\n"
                    "* [2026-12-05 Sat 08:00] @ -\nReal entry on day 5\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            ;; Even with current-time far in the future, example-block ID must NOT stop scan!
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 20)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((init (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count init) 3))
                (should (null (journelly-denote-report-stopped-at-id init)))))

            ;; Insert SCHEDULED planning line before :PROPERTIES: on 10:00.
            (let ((disk (with-temp-buffer (insert-file-contents day6) (buffer-string))))
              (with-temp-file day6
                (insert (string-replace "* 10:00 Planned entry v1\n:PROPERTIES:\n"
                                        "* 10:00 Planned entry v1\nSCHEDULED: <2026-12-08 Tue>\n:PROPERTIES:\n"
                                        disk))))

            ;; Within lookback window, unchanged source skips cleanly; changed source triggers Sync Conflict!
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((noop (journelly-denote-sync)))
                (should (= (journelly-denote-report-conflict-count noop) 0))
                (should (= (journelly-denote-report-updated-count noop) 0)))
              (with-temp-file src-file
                (insert "* [2026-12-06 Sun 10:00] @ -\nPlanned entry v2\n"
                        "* [2026-12-06 Sun 09:00] @ -\nReal entry on day 6\n"
                        "* [2026-12-05 Sat 08:00] @ -\nReal entry on day 5\n"))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-conflict-count rep) 1))
                (should (= (journelly-denote-report-updated-count rep) 0))
                (should (string-search "2026-12-06T10:00"
                                       (car (journelly-denote-report-warnings rep)))))
              (let ((after (with-temp-buffer (insert-file-contents day6) (buffer-string))))
                (should (string-search "SCHEDULED: <2026-12-08 Tue>" after))
                (should-not (string-search "Planned entry v2" after))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-shared-url-preserves-updated-entry-saved-title ()
  "Updated Synced Entry keeps its own saved Web Link title even if another entry fetches the same URL."
  (let* ((tmp (make-temp-file "journelly-uoe-sharedurl-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (shared-url "https://example.com/shared")
         (fetch-count 0))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert (format "* [2026-12-06 Sun 10:00] @ -\nRead %s\n" shared-url)))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links t)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'journelly-denote--fetch-web-link-title)
                       (lambda (_url) (cons "Saved Original Title" nil))))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1)))

            ;; Add 09:00 and 11:00 with the same URL, and edit 10:00 prose.
            (with-temp-file src-file
              (insert (format "* [2026-12-06 Sun 11:00] @ -\nLater %s\n" shared-url)
                      (format "* [2026-12-06 Sun 10:00] @ -\nRead %s with edited prose\n" shared-url)
                      (format "* [2026-12-06 Sun 09:00] @ -\nEarlier %s\n" shared-url)))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'journelly-denote--fetch-web-link-title)
                       (lambda (_url)
                         (setq fetch-count (1+ fetch-count))
                         (cons "Fresh Fetched Title" nil))))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count rep) 2))
                (should (= (journelly-denote-report-updated-count rep) 1))
                (should (= fetch-count 1)))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search (format "* 09:00 Earlier [[%s][Fresh Fetched Title]]\n" shared-url) disk))
                (should (string-search (format "* 10:00 Read [[%s][Saved Original Title]] with edited prose\n" shared-url) disk))
                (should (string-search (format "* 11:00 Later [[%s][Fresh Fetched Title]]\n" shared-url) disk))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-legacy-stamp-succeeds-across-metadata-style-switch ()
  "Hashless legacy Synced Entries match across metadata styles while still flagging metadata edits."
  (let* ((tmp (make-temp-file "journelly-uoe-legmeta-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          ;; 09:00 stored in `properties' style; 10:00 has manually altered location.
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 09:00 Coffee stop\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T09:00\n"
                    ":LOCATION: Tokyo\n"
                    ":WEATHER_CONDITION: Cloudy\n"
                    ":END:\n"
                    "* 10:00 Train ride\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T10:00\n"
                    ":LOCATION: Kyoto\n"
                    ":END:\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ Osaka\n"
                    "Train ride\n"
                    "* [2026-12-06 Sun 09:00] @ Tokyo\n"
                    ":PROPERTIES:\n"
                    ":WEATHER_CONDITION: Cloudy\n"
                    ":END:\n"
                    "Coffee stop\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                ;; User switched metadata style to `plain-text' before upgrading.
                (journelly-denote-metadata-style 'plain-text)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-stamped-count rep) 1))
                (should (= (journelly-denote-report-conflict-count rep) 1))
                (should (= (journelly-denote-report-updated-count rep) 0)))
              (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (should (string-search ":JOURNELLY_SOURCE_HASH: " disk))
                (should (string-search ":LOCATION: Tokyo" disk))
                (should (string-search ":LOCATION: Kyoto" disk))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-preview-existing-links-leaves-hashed-entry-untouched ()
  "Previewing Web Link backfill on a hashed Synced Entry leaves file and synced hash untouched."
  (let* ((tmp (make-temp-file "journelly-uoe-prevlinks-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (url "https://example.com/article"))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert (format "* [2026-12-06 Sun 09:00] @ -\nRead %s\n" url)))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (before (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                (cl-letf (((symbol-function 'journelly-denote--fetch-web-link-title)
                           (lambda (_u) (cons "Article Title" nil))))
                  (let ((prev (journelly-denote-preview-existing-links)))
                    (should (plist-get prev :dry-run))
                    (should (= (plist-get prev :files-updated) 1))
                    (should (= (plist-get prev :entries-updated) 1))
                    (with-current-buffer "*Journelly -> Denote Journal Convert Links*"
                      (should (string-search (format "[[%s][Article Title]]" url)
                                             (buffer-string))))))
                (should (equal before
                               (with-temp-buffer (insert-file-contents day-file) (buffer-string))))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Convert Links*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-add-alongside-conflict-preserves-trailing-spaces ()
  "Adding a new entry on a day with a trailing-space Sync Conflict preserves spaces across retries."
  (let* ((tmp (make-temp-file "journelly-uoe-addws-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ -\nFirst entry\nLast line\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))
              (let* ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'")))
                     (disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                ;; Append two trailing spaces to 09:00's last body line and add a manual entry with trailing spaces.
                (with-temp-file day-file
                  (insert (string-replace "Last line\n" "Last line  \n" disk)
                          "\n* 11:00 Manual note  \n"))
                ;; Edit 09:00 AND add a brand-new 10:00 entry on the same day.
                (with-temp-file src-file
                  (insert "* [2026-12-06 Sun 10:00] @ -\nSecond entry added\n"
                          "* [2026-12-06 Sun 09:00] @ -\nFirst entry\nLast line edited on phone\n"))

                ;; Run 1: adds 10:00, flags 09:00 as Sync Conflict, preserves both sets of trailing spaces.
                (let ((r1 (journelly-denote-sync-all)))
                  (should (= (journelly-denote-report-added-count r1) 1))
                  (should (= (journelly-denote-report-updated-count r1) 0))
                  (should (= (journelly-denote-report-conflict-count r1) 1)))
                (let ((after1 (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "* 10:00 Second entry added\n" after1))
                  (should (string-search "Last line  \n" after1))
                  (should (string-search "* 11:00 Manual note  \n" after1))
                  (should-not (string-search "Last line edited on phone" after1)))

                ;; Run 2: MUST STILL flag 09:00 as Sync Conflict and preserve all trailing spaces!
                (let ((r2 (journelly-denote-sync-all)))
                  (should (= (journelly-denote-report-added-count r2) 0))
                  (should (= (journelly-denote-report-updated-count r2) 0))
                  (should (= (journelly-denote-report-conflict-count r2) 1)))
                (let ((after2 (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "Last line  \n" after2))
                  (should (string-search "* 11:00 Manual note  \n" after2))
                  (should-not (string-search "Last line edited on phone" after2)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-convert-existing-links-toctou-skips-write ()
  "Converting existing Web Links skips writing and warns if the file changes during title lookup."
  (let* ((tmp (make-temp-file "journelly-uoe-conv-toctou-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (url "https://example.com/slow-backfill")
         (shown nil))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file src-file
            (insert (format "* [2026-12-06 Sun 09:00] @ -\nCheck %s\n" url)))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7)))
                      ((symbol-function 'display-buffer)
                       (lambda (buf &rest _) (push (buffer-name buf) shown) nil)))
              (should (= (journelly-denote-report-added-count (journelly-denote-sync)) 1))
              (let ((day-file (car (directory-files journal-dir t "^20261206T.*__journal\\.org\\'"))))
                (setq shown nil)
                (cl-letf (((symbol-function 'journelly-denote--fetch-web-link-title)
                           (lambda (_u)
                             (let ((existing (with-temp-buffer
                                               (insert-file-contents day-file)
                                               (buffer-string))))
                               (with-temp-file day-file
                                 (insert existing "* 16:00 Concurrent manual entry\n")))
                             (cons "Fetched Backfill Title" nil))))
                  (let ((res (journelly-denote-convert-existing-links nil)))
                    (should (= (plist-get res :files-updated) 0))
                    (should (= (plist-get res :entries-updated) 0))
                    (should (null (plist-get res :changes)))
                    (should (= (length (plist-get res :warnings)) 1))
                    (should (string-search (file-name-nondirectory day-file)
                                           (car (plist-get res :warnings))))
                    (should (member "*Journelly -> Denote Journal Convert Links*" shown))))
                (let ((disk (with-temp-buffer (insert-file-contents day-file) (buffer-string))))
                  (should (string-search "* 16:00 Concurrent manual entry" disk))
                  (should (string-search (format "* 09:00 Check %s\n" url) disk))
                  (should-not (string-search "Fetched Backfill Title" disk)))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Convert Links*")))
        (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-mismatched-end-src-inside-example-does-not-stop-sync ()
  "A literal `#+end_src' inside `#+begin_example' does not close the example block early."
  (let* ((tmp (make-temp-file "journelly-uoe-blktype-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day6 (expand-file-name "20261206T080000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          (with-temp-file day6
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* 08:00 Example block containing literal end_src\n"
                    "#+begin_example\n"
                    "#+end_src\n"
                    ":PROPERTIES:\n"
                    ":JOURNELLY_ID: 2026-12-06T09:00\n"
                    ":END:\n"
                    "#+end_example\n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 09:00] @ -\nUnsynced day 6 entry\n"
                    "* [2026-12-05 Sat 08:00] @ -\nUnsynced day 5 entry\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 20))))
              (let ((rep (journelly-denote-sync)))
                (should (= (journelly-denote-report-added-count rep) 2))
                (should (null (journelly-denote-report-stopped-at-id rep)))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-merge-unsorted-existing-headings-chronological-and-verbatim ()
  "Adding a Journelly Entry sorts unsorted existing headings chronologically while preserving whitespace."
  (let* ((tmp (make-temp-file "journelly-uoe-unsorted-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day5 (expand-file-name "20261205T080000__journal.org" journal-dir))
         (day6 (expand-file-name "20261206T080000__journal.org" journal-dir)))
    (unwind-protect
        (progn
          (make-directory journal-dir t)
          ;; Day 5: reverse-ordered timed headings (12:00 then 08:00) with trailing spaces.
          (with-temp-file day5
            (insert "#+title:  \n#+filetags:   :journal:\n\n\n"
                    "* 12:00 Afternoon note  \n"
                    "Body line  \n"
                    "* 08:00 Morning note  \n"))
          ;; Day 6: untimed heading before timed heading (Tasks then 08:00) with trailing spaces.
          (with-temp-file day6
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    "* Tasks  \n"
                    "- Buy milk  \n"
                    "* 08:00 Early note  \n"))
          (with-temp-file src-file
            (insert "* [2026-12-06 Sun 10:00] @ -\nDay six midday\n"
                    "* [2026-12-05 Sat 10:00] @ -\nDay five midday\n"))
          (let ((journelly-denote-source-file src-file)
                (journelly-denote-image-max-width nil)
                (journelly-denote-convert-links nil)
                (denote-directory journal-dir)
                (denote-journal-directory journal-dir)
                (denote-journal-keyword "journal")
                (denote-journal-title-format "")
                (denote-file-type 'org))
            (cl-letf (((symbol-function 'current-time)
                       (lambda () (journelly-denote-test--time 2026 12 7))))
              (let ((rep (journelly-denote-sync-all)))
                (should (= (journelly-denote-report-added-count rep) 2)))
              ;; Day 5 must be ordered 08:00, 10:00, 12:00 with header & block trailing spaces intact.
              (let ((d5 (with-temp-buffer (insert-file-contents day5) (buffer-string))))
                (should (string-prefix-p "#+title:  \n#+filetags:   :journal:\n\n\n" d5))
                (should (string-search "* 08:00 Morning note  \n" d5))
                (should (string-search "* 12:00 Afternoon note  \nBody line  \n" d5))
                (should (< (string-search "* 08:00 Morning note  " d5)
                           (string-search "* 10:00 Day five midday" d5)))
                (should (< (string-search "* 10:00 Day five midday" d5)
                           (string-search "* 12:00 Afternoon note  " d5))))
              ;; Day 6 must be ordered 08:00, 10:00, Tasks with trailing spaces intact.
              (let ((d6 (with-temp-buffer (insert-file-contents day6) (buffer-string))))
                (should (string-search "* 08:00 Early note  \n" d6))
                (should (string-search "* Tasks  \n- Buy milk  \n" d6))
                (should (< (string-search "* 08:00 Early note  " d6)
                           (string-search "* 10:00 Day six midday" d6)))
                (should (< (string-search "* 10:00 Day six midday" d6)
                           (string-search "* Tasks  " d6)))))))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-fetch-title-reports-redirect-target ()
  "An empty title names the redirect target, without its query or fragment."
  (let ((url-user-agent "default-agent"))
    ;; No redirect, including URLs that url.el rewrites before the request.
    (dolist (url '("http://example.org/a" "http://example.org" "http://EXAMPLE.org:80/a"
                   "http://example.org/中文?q=文#节"))
      (should (equal (car (journelly-denote-test--fetch-via-proxy url ""))
                     '(nil . "no HTML title found"))))
    (should (equal (car (journelly-denote-test--fetch-via-proxy
                         "http://example.org/a" ""
                         "http://example.net/land/page?poc_token=SECRET#frag"))
                   '(nil . "no HTML title found; redirected to example.net/land/page")))))

(defun journelly-denote-test--set-title (marked title &optional mode)
  "Set TITLE on the link at the `|' in MARKED; return the new buffer text.
MODE is the major mode of the buffer."
  (with-temp-buffer
    (when mode (funcall mode))
    (insert marked)
    (goto-char (point-min))
    (search-forward "|")
    (delete-char -1)
    (journelly-denote-set-web-link-title title)
    (buffer-string)))

(ert-deftest journelly-denote-test-set-web-link-title-forms ()
  "Set the title of bare and bracket Web Links, in Org mode and outside it."
  (pcase-dolist
      (`(,marked ,expected)
       '(("See |https://example.com/a. Next" "See [[https://example.com/a][New]]. Next")
         ("See https://example.com/a|. Next" "See [[https://example.com/a][New]]. Next")
         ("看 https://exam|ple.com/a，好" "看 [[https://example.com/a][New]]，好")
         ("(|https://example.com/a_(b))" "([[https://example.com/a_(b)][New]])")
         ("|https://example.com/1 https://example.com/2"
          "[[https://example.com/1][New]] https://example.com/2")
         ("https://example.com/1 |https://example.com/2"
          "https://example.com/1 [[https://example.com/2][New]]")
         ("* 09:00 [[https://example.com/a][Just a |moment...]] :t:"
          "* 09:00 [[https://example.com/a][New]] :t:")
         ("|[[http://example.com/a]] tail" "[[http://example.com/a][New]] tail")
         ("[[https://example.com/a][[PDF] |Old]]" "[[https://example.com/a][New]]")
         ("[[https://example.com/q\\[1\\]][|Old]]" "[[https://example.com/q\\[1\\]][New]]")
         ("=code= |https://example.com/a" "=code= [[https://example.com/a][New]]")
         ("[[https://example.com/1][x]]|[[https://example.com/2][y]]"
          "[[https://example.com/1][x]][[https://example.com/2][New]]")
         ("#+begin_src text\nx\n#+end_src\n|https://example.com/a"
          "#+begin_src text\nx\n#+end_src\n[[https://example.com/a][New]]")
         ("- |https://example.com/a" "- [[https://example.com/a][New]]")
         ("|HTTP://example.com/a" "[[HTTP://example.com/a][New]]")
         ("|HTTPS://example.com/a" "[[HTTPS://example.com/a][New]]")
         ("[[HTTP://example.com/a][|Old]]" "[[HTTP://example.com/a][New]]")
         ("[[HTTPS://example.com/a][|Old]]" "[[HTTPS://example.com/a][New]]")
         ("<|https://example.com/a>" "<[[https://example.com/a][New]]>")
         ;; No synced hash: never add one.
         ("* 09:00 |https://example.com/a\n:PROPERTIES:\n:JOURNELLY_ID: x\n:END:\n"
          "* 09:00 [[https://example.com/a][New]]\n:PROPERTIES:\n:JOURNELLY_ID: x\n:END:\n")))
    (dolist (mode '(fundamental-mode org-mode))
      (should (equal (journelly-denote-test--set-title marked "New" mode)
                     expected))))
  (should (equal (journelly-denote-test--set-title "|https://example.com/a" " A [1]\n&amp; B ")
                 "[[https://example.com/a][A {1} & B]]"))
  ;; A pasted Org link gives only its description.
  (dolist (pasted '("[[https://example.org/other][Pasted [PDF] title]]"
                    " [[https://example.com/a][Pasted [PDF] title]]\n"))
    (should (equal (journelly-denote-test--set-title "|https://example.com/a" pasted)
                   "[[https://example.com/a][Pasted {PDF} title]]")))
  ;; Text around a link is a title, not a pasted link.
  (should (equal (journelly-denote-test--set-title "|https://example.com/a" "See [[x][y]]")
                 "[[https://example.com/a][See {{x}{y}}]]"))
  ;; An interactive call pre-fills the old title.
  (let (asked)
    (with-temp-buffer
      (insert "[[https://example.com/a][Old]]")
      (goto-char (point-min))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt &optional initial &rest _)
                   (setq asked (list prompt initial))
                   "Typed")))
        (call-interactively #'journelly-denote-set-web-link-title))
      (should (equal asked '("Title for https://example.com/a: " "Old")))
      (should (equal (buffer-string) "[[https://example.com/a][Typed]]")))))

(defun journelly-denote-test--should-refuse (marked title mode)
  "Check that TITLE at the `|' in MARKED, in MODE, fails and changes nothing."
  (with-temp-buffer
    (funcall mode)
    (insert marked)
    (goto-char (point-min))
    (search-forward "|")
    (delete-char -1)
    (let ((before (buffer-string)))
      (should-error (journelly-denote-set-web-link-title title) :type 'user-error)
      (should (equal (buffer-string) before)))))

(ert-deftest journelly-denote-test-set-web-link-title-errors ()
  "Refuse other text at point and an empty title, and leave the buffer unchanged."
  (pcase-dolist
      (`(,marked ,title)
       '(("plain |words" "New")
         ("https://example.com/a then |words" "New")
         ("[[file:attachments/a.jpg][|photo]]" "New")
         ("=|https://example.com/a=" "New")
         ("~[[https://example.com/a][|x]]~" "New")
         (":SOURCE_URL: |https://example.com/a" "New")
         (":URL+: |https://example.com/a" "New")
         ("#+begin_src text\n|https://example.com/a\n#+end_src" "New")
         ("#+begin_example\n[[https://example.com/a][|x]]\n#+end_example" "New")
         ("[[|https://example.com/a][a title\nover two lines]]" "New")
         ("[[file:a.txt][[see] |https://example.com/a]]" "New")
         ("|https://example.com/a" " \n\t ")
         ("[[https://example.com/a][|Old]]" "")))
    (dolist (mode '(fundamental-mode org-mode))
      (journelly-denote-test--should-refuse marked title mode)))
  ;; Syntax that starts on an earlier line, or that only Org knows.
  (dolist (marked '("=start\n|https://example.org/a end="
                    "~start\n|https://example.org/a end~"
                    "[[file:a][See\n|https://example.org/a here]]"
                    "[[https://example.org/x][See\n|https://example.org/a here]]"
                    "* h\n:PROPERTIES:\n:URL+: |https://example.org/a\n:END:\n"
                    ": |https://example.org/a"
                    "#+begin_export html\n|https://example.org/a\n#+end_export"
                    "src_sh{curl |https://example.org/a}"))
    (journelly-denote-test--should-refuse marked "New" 'org-mode)))

(ert-deftest journelly-denote-test-set-web-link-title-refuses-source-file ()
  "Never edit the Journelly source file, under any name or in any buffer."
  (let* ((tmp (make-temp-file "journelly-source-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (alias (expand-file-name "alias.org" tmp))
         (text "https://example.com/a\n")
         (journelly-denote-source-file src-file))
    (unwind-protect
        (progn
          (with-temp-file src-file (insert text))
          (make-symbolic-link src-file alias)
          ;; The third pass has no file on disk to compare.
          (dolist (file (list src-file alias 'deleted))
            (let* ((buf (find-file-noselect (if (eq file 'deleted) src-file file)))
                   (indirect (make-indirect-buffer buf " *journelly-indirect*")))
              (when (eq file 'deleted) (delete-file src-file))
              (unwind-protect
                  (dolist (b (list buf indirect))
                    (with-current-buffer b
                      (goto-char (point-min))
                      (should-error (journelly-denote-set-web-link-title "New")
                                    :type 'user-error)
                      (cl-letf (((symbol-function 'read-string)
                                 (lambda (&rest _) (error "Prompted"))))
                        (should-error (call-interactively
                                       #'journelly-denote-set-web-link-title)
                                      :type 'user-error))
                      (should (equal (buffer-string) text))))
                (kill-buffer indirect)
                (kill-buffer buf)))))
      (delete-directory tmp t))))

(defun journelly-denote-test--title-refreshes-hash-p (marked)
  "Set a title at the `|' in a clean Synced Entry that has body MARKED.
Return non-nil if the command refreshed the synced hash."
  (with-temp-buffer
    (let* ((bar (string-search "|" marked))
           (body (concat (substring marked 0 bar) (substring marked (1+ bar))))
           (base (concat "* 09:00\n:PROPERTIES:\n:JOURNELLY_ID: x\n:END:\n" body))
           (old (journelly-denote--compute-synced-hash base)))
      (insert (journelly-denote--set-block-hashes base "src" old))
      (goto-char (- (point-max) (- (length body) bar)))
      (journelly-denote-set-web-link-title "New")
      (should (string-search "][New]]" (buffer-string)))
      (let ((stored (journelly-denote--block-property
                     (buffer-string) "JOURNELLY_SYNCED_HASH")))
        (unless (equal stored old)
          (should (equal stored (journelly-denote--compute-synced-hash
                                 (buffer-string))))
          t)))))

(ert-deftest journelly-denote-test-set-web-link-title-hash-rule ()
  "Refresh the synced hash only if a later sync gives the same title again."
  (pcase-dolist
      (`(,marked ,refreshes)
       '(("|https://example.com/a" t)
         ("https://example.com/a |https://example.com/a" t)
         ("|https://example.com/a [[https://example.com/a][New]]" t)
         ("|https://example.com/a [[https://example.com/a/b][Other]]" t)
         ("[[https://example.com/a][|Old]]" nil)
         ("|[[https://example.com/a]]" nil)
         ("[[https://example.com/a][Other]] |https://example.com/a" nil)
         ("|https://example.com/a [[https://example.com/a][Other]]" nil)
         ("|https://example.com/a [[https://example.com/a][new]]" nil)
         ("|https://example.com/a [[https://example.com/a][[x] New]]" nil)))
    (should (eq (journelly-denote-test--title-refreshes-hash-p marked) refreshes)))
  ;; Sync does not reuse saved titles when it does not convert links.
  (let ((journelly-denote-convert-links nil))
    (should-not (journelly-denote-test--title-refreshes-hash-p
                 "|https://example.com/a"))))

(ert-deftest journelly-denote-test-set-web-link-title-synced-entry ()
  "After a later change in Journelly.org, no hand-set title is lost.
Sync keeps the title of a clean bare Web Link.  It reports a Sync Conflict for
an existing Org link, for two titles of one URL, and for a local edit."
  (let* ((tmp (make-temp-file "journelly-set-title-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (a "https://example.com/a")
         (b "https://example.com/b")
         (c "https://example.com/c")
         (d "https://example.com/d")
         (source (lambda (suffix)
                   (with-temp-file src-file
                     (insert (format "* [2026-12-06 Sun 10:00] @ -\nDirty %s%s\n" d suffix)
                             (format "* [2026-12-06 Sun 09:00] @ -\nWait %s%s\n" b suffix)
                             (format "* [2026-12-06 Sun 08:00] @ -\nRead\n\n%s%s\n" a suffix)
                             (format "* [2026-12-06 Sun 07:00] @ -\nCite [[%s][Other]] and %s%s\n"
                                     c c suffix)))))
         (buf nil))
    (unwind-protect
        (let ((journelly-denote-source-file src-file)
              (journelly-denote-image-max-width nil)
              (journelly-denote-convert-links t)
              (denote-directory journal-dir)
              (denote-journal-directory journal-dir)
              (denote-journal-keyword "journal")
              (denote-journal-title-format "")
              (denote-file-type 'org))
          (make-directory journal-dir t)
          (funcall source "")
          (cl-letf (((symbol-function 'current-time)
                     (lambda () (journelly-denote-test--time 2026 12 7)))
                    ((symbol-function 'journelly-denote--fetch-web-link-title)
                     (lambda (url)
                       (if (equal url b)
                           (cons "Just a moment..." nil)
                         (cons nil "offline"))))
                    ((symbol-function 'display-buffer) (lambda (&rest _) nil)))
            (journelly-denote-sync)
            (setq buf (find-file-noselect
                       (car (directory-files journal-dir t "__journal\\.org\\'"))))
            (with-current-buffer buf
              (cl-flet* ((block-at (time)
                           (cl-find-if
                            (lambda (text) (string-prefix-p (concat "* " time) text))
                            (mapcar (lambda (blk) (plist-get blk :text))
                                    (plist-get (journelly-denote--scan-org-journal-blocks
                                                (buffer-substring-no-properties
                                                 (point-min) (point-max)))
                                               :blocks))))
                         (prop (time key)
                           (journelly-denote--block-property (block-at time) key))
                         ;; Go to the last TEXT in the entry at TIME.
                         (visit (time text)
                           (goto-char (point-min))
                           (search-forward (block-at time))
                           (search-backward text))
                         (set-title-keeps-hash (time text)
                           (let ((old (prop time "JOURNELLY_SYNCED_HASH")))
                             (visit time text)
                             (journelly-denote-set-web-link-title "Real")
                             (should (equal (prop time "JOURNELLY_SYNCED_HASH") old)))))
                (visit "10:00" "Dirty")
                (forward-word)
                (insert " (mine)")
                (set-title-keeps-hash "10:00" d)
                (set-title-keeps-hash "09:00" "moment")
                (set-title-keeps-hash "07:00" c)
                ;; Clean bare link, edited while narrowed to its line.
                (let ((old-synced (prop "08:00" "JOURNELLY_SYNCED_HASH"))
                      (old-source (prop "08:00" "JOURNELLY_SOURCE_HASH")))
                  (visit "08:00" a)
                  (narrow-to-region (line-beginning-position) (line-end-position))
                  (journelly-denote-set-web-link-title "Real")
                  (should (equal (buffer-string) (format "[[%s][Real]]" a)))
                  (widen)
                  (should-not (equal (prop "08:00" "JOURNELLY_SYNCED_HASH") old-synced))
                  (should (equal (prop "08:00" "JOURNELLY_SYNCED_HASH")
                                 (journelly-denote--compute-synced-hash (block-at "08:00"))))
                  (should (equal (prop "08:00" "JOURNELLY_SOURCE_HASH") old-source)))
                (save-buffer)
                (funcall source " updated")
                (let ((rep (journelly-denote-sync)))
                  (should (= (journelly-denote-report-updated-count rep) 1))
                  (should (= (journelly-denote-report-conflict-count rep) 3)))
                (should (string-search (format "[[%s][Real]] updated" a)
                                       (block-at "08:00")))
                (dolist (kept (list (list "07:00" c) (list "09:00" b) (list "10:00" d)))
                  (should (string-search (format "[[%s][Real]]" (cadr kept))
                                         (block-at (car kept))))
                  (should-not (string-search "updated" (block-at (car kept)))))))))
      (when (buffer-live-p buf)
        (with-current-buffer buf (set-buffer-modified-p nil))
        (kill-buffer buf))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*"))) (kill-buffer b))
      (delete-directory tmp t))))

;; A plain-text `Location:' URL is rendered again on each sync.
(defun journelly-denote-test--location-title-survives (add-title)
  "Check that a title ADD-TITLE puts on a `Location:' URL is not lost by sync.
ADD-TITLE takes the URL and the journal buffer is current."
  (let* ((tmp (make-temp-file "journelly-location-title-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (url "https://example.org/a")
         (source (lambda (body)
                   (with-temp-file src-file
                     (insert (format "* [2026-12-06 Sun 09:00] @ %s\n%s\n" url body)))))
         (buf nil))
    (unwind-protect
        (let ((journelly-denote-source-file src-file)
              (journelly-denote-metadata-style 'plain-text)
              (journelly-denote-convert-links t)
              (denote-directory journal-dir)
              (denote-journal-directory journal-dir)
              (denote-journal-keyword "journal")
              (denote-journal-title-format "")
              (denote-file-type 'org))
          (make-directory journal-dir t)
          (funcall source "Body")
          (cl-letf (((symbol-function 'current-time)
                     (lambda () (journelly-denote-test--time 2026 12 7)))
                    ((symbol-function 'journelly-denote--fetch-web-link-title)
                     (lambda (_) (cons "New" nil)))
                    ((symbol-function 'display-buffer) #'ignore))
            (let ((journelly-denote-convert-links nil))
              (journelly-denote-sync))
            (setq buf (find-file-noselect
                       (car (directory-files journal-dir t "__journal\\.org\\'"))))
            (with-current-buffer buf
              (funcall add-title url)
              (funcall source "Body updated")
              (should (= (journelly-denote-report-conflict-count (journelly-denote-sync)) 1))
              (should (string-search (format "Location: [[%s][New]]" url)
                                     (buffer-string))))))
      (when (buffer-live-p buf)
        (with-current-buffer buf (set-buffer-modified-p nil))
        (kill-buffer buf))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*"))) (kill-buffer b))
      (delete-directory tmp t))))

(ert-deftest journelly-denote-test-set-web-link-title-location-line ()
  "A title set on a `Location:' URL gives a Sync Conflict, not a silent loss."
  (journelly-denote-test--location-title-survives
   (lambda (url)
     (goto-char (point-min))
     (search-forward (concat "Location: " url))
     (backward-char)
     (journelly-denote-set-web-link-title "New")
     (save-buffer))))

(ert-deftest journelly-denote-test-convert-existing-links-location-line ()
  "A title added to a `Location:' URL gives a Sync Conflict, not a silent loss."
  (journelly-denote-test--location-title-survives
   (lambda (_url)
     (journelly-denote-convert-existing-links nil)
     (revert-buffer t t))))

;; Literal examples are not competing titles.
(ert-deftest journelly-denote-test-sync-keeps-title-ignores-protected-text ()
  "Count competing Web Link titles only outside blocks and verbatim spans."
  (let* ((journelly-denote-convert-links t)
         (url "https://example.org/a")
         (other (format "[[%s][Other]]" url))
         (check (lambda (body)
                  (journelly-denote--sync-keeps-title-p
                   (format "* 09:00\n:PROPERTIES:\n:JOURNELLY_ID: x\n:END:\n[[%s][New]]\n%s\n"
                           url body)
                   url "New"))))
    (dolist (body (list (format "#+begin_src text\n%s\n#+end_src" other)
                        (format "#+begin_example\n%s\n#+end_example" other)
                        (format "Type =%s= here" other)
                        (format "Type ~%s~ here" other)))
      (should (funcall check body)))
    (dolist (body (list other
                        (format "=code= %s" other)
                        (format "[[%s][[PDF] Other]]" url)))
      (should-not (funcall check body)))))

;; One URL as an explicit Org link and as a bare Web Link.
(ert-deftest journelly-denote-test-explicit-and-bare-link-to-one-url ()
  "Keep the fetched title of a bare link next to an explicit link to its URL.
A legacy entry stamps cleanly when the fetched title equals the explicit one."
  (let* ((tmp (make-temp-file "journelly-mixed-" t))
         (src-file (expand-file-name "Journelly.org" tmp))
         (journal-dir (expand-file-name "journal/" tmp))
         (day-file (expand-file-name "20261206T090000__journal.org" journal-dir))
         (url "https://example.com/doc")
         (title "Fetched")
         (source (lambda (suffix)
                   (with-temp-file src-file
                     (insert (format "* [2026-12-06 Sun 10:00] @ -\nRead [[%s][Label]] and %s%s\n"
                                     url url suffix)
                             (format "* [2026-12-06 Sun 09:00] @ -\nSee [[%s][Same]] and %s\n"
                                     url url))))))
    (unwind-protect
        (let ((journelly-denote-source-file src-file)
              (journelly-denote-convert-links t)
              (denote-directory journal-dir)
              (denote-journal-directory journal-dir)
              (denote-journal-keyword "journal")
              (denote-journal-title-format "")
              (denote-file-type 'org))
          (make-directory journal-dir t)
          (with-temp-file day-file
            (insert "#+title:\n#+filetags:   :journal:\n\n"
                    (format "* 09:00 See [[%s][Same]] and [[%s][Same]]\n" url url)
                    ":PROPERTIES:\n:JOURNELLY_ID: 2026-12-06T09:00\n:END:\n"))
          (funcall source "")
          (cl-letf (((symbol-function 'current-time)
                     (lambda () (journelly-denote-test--time 2026 12 7)))
                    ((symbol-function 'journelly-denote--fetch-web-link-title)
                     (lambda (_) (cons title nil)))
                    ((symbol-function 'display-buffer) #'ignore))
            (let ((rep (journelly-denote-sync)))
              (should (= (journelly-denote-report-stamped-count rep) 1))
              (should (= (journelly-denote-report-conflict-count rep) 0)))
            (setq title "Fresh")
            (funcall source " again")
            (should (= (journelly-denote-report-updated-count (journelly-denote-sync)) 1))
            (should (string-search
                     (format "[[%s][Label]] and [[%s][Fetched]] again" url url)
                     (with-temp-buffer
                       (insert-file-contents day-file)
                       (buffer-string))))))
      (when-let* ((b (get-buffer "*Journelly -> Denote Journal Sync*"))) (kill-buffer b))
      (delete-directory tmp t))))

(provide 'journelly-denote-test)
;;; journelly-denote-test.el ends here
