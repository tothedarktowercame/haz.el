;;; haz-tutorial-test.el --- Tests for haz-tutorial.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -L <reazon-dir> -L <magit-section-dir> \
;;     -L <compat-dir> -L <cond-let-dir> -L <llama-dir> \
;;     -l test/haz-tutorial-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'haz-status)
(require 'haz-tutorial)

(defvar haz-test-hazel-dir
  (file-name-as-directory
   (or (getenv "HAZ_TEST_HAZEL_DIR")
       (expand-file-name "~/worktrees/hazel/hole-info")))
  "Hazel checkout with the headless session built; tests that need it skip
when it is missing.  Set HAZ_TEST_HAZEL_DIR to use another checkout.")

(defconst haz-tutorial-test--lessons
  '("01-hole-glyph" "02-revisions" "03-suggestions-are-not-edits"
    "04-tunings" "05-ordinals"))

(defun haz-tutorial-test--lesson-file (base)
  (expand-file-name (concat base ".hzt") (haz-tutorial--directory)))

(ert-deftest haz-tutorial-extraction-matches-extract-py ()
  (skip-unless (executable-find "python3"))
  (dolist (base haz-tutorial-test--lessons)
    (let ((file (haz-tutorial-test--lesson-file base)))
      (dolist (part '("code" "solution"))
        (let* ((sections (haz-tutorial--parse-sections
                          (with-temp-buffer
                            (insert-file-contents file)
                            (buffer-string))))
               (elisp (concat (haz-tutorial--program sections part) "\n"))
               (python (with-temp-buffer
                         (should (zerop (call-process "python3" nil t nil
                                                      "tutorial/extract.py"
                                                      file part)))
                         (buffer-string))))
          (should (equal elisp python)))))))

(defun haz-tutorial-test--open-lesson (base)
  "Open lesson BASE via `haz-tutorial' with the choice stubbed."
  (let ((file (haz-tutorial-test--lesson-file base))
        (title nil))
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (re-search-forward "^@title\n\\(.+\\)")
      (setq title (match-string-no-properties 1)))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt _collection &rest _) title)))
      (haz-tutorial))))

(ert-deftest haz-tutorial-opens-a-scratch-and-never-touches-the-lesson ()
  (let* ((bytes (mapcar (lambda (base)
                          (cons base (haz-file-bytes
                                      (haz-tutorial-test--lesson-file base))))
                        haz-tutorial-test--lessons))
         (lesson-buffer nil))
    (save-window-excursion
      (haz-tutorial-test--open-lesson "05-ordinals")
      (setq lesson-buffer (current-buffer))
      (unwind-protect
          (with-current-buffer lesson-buffer
            (should (derived-mode-p 'haz-mode 'haz-tutorial-mode))
          (should (string-match-p "haz-tutorial-" haz-tutorial--scratch))
          (should (file-exists-p haz-tutorial--scratch))
          ;; The scratch holds the runnable program: tests, then the expression.
          ;; (Bind the buffer-local scratch name before with-temp-buffer,
          ;; where it would be nil.)
          (let* ((scratch haz-tutorial--scratch)
                 (text (with-temp-buffer
                         (insert-file-contents scratch)
                         (buffer-string))))
            (should (string-match-p "^test " text))
            (should (string-match-p "¿" text)))
          ;; The prompt window buffer shows the lesson's @prompt.
          (should (buffer-live-p haz-tutorial--prompt-buffer))
          (should (string-match-p
                   "ordinals belong to a revision"
                   (with-current-buffer haz-tutorial--prompt-buffer
                     (downcase (buffer-string)))))
          ;; The shipped lessons are untouched.
          (dolist (pair bytes)
            (should (equal (cdr pair)
                           (haz-file-bytes
                            (haz-tutorial-test--lesson-file (car pair))))))))
      (kill-buffer lesson-buffer)
      (when-let* ((prompt (buffer-local-value 'haz-tutorial--prompt-buffer
                                              lesson-buffer)))
        (when (buffer-live-p prompt) (kill-buffer prompt))))))

(defconst haz-tutorial-test--hazel
  (expand-file-name "hazel" haz-test-hazel-dir))

(defun haz-tutorial-test--await-check (buffer)
  "Wait up to 120 s for BUFFER's check process to finish."
  (let ((deadline (+ (float-time) 120)))
    (while (and (process-live-p
                 (buffer-local-value 'haz-tutorial--process buffer))
                (< (float-time) deadline))
      (accept-process-output nil 0.2))
    (not (process-live-p (buffer-local-value 'haz-tutorial--process buffer)))))

(defun haz-tutorial-test--check-text (buffer)
  "Return BUFFER's check results buffer text."
  (with-current-buffer (get-buffer
                        (format "*haz-tutorial check: %s*"
                                (file-name-nondirectory
                                 (buffer-local-value 'haz-tutorial--scratch
                                                     buffer))))
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest haz-tutorial-check-indet-then-pass-then-fail ()
  (skip-unless (file-executable-p haz-tutorial-test--hazel))
  (let (lesson-buffer)
    (unwind-protect
        (save-window-excursion
          (let ((haz-hazel-command (list haz-tutorial-test--hazel "--built"))
                (haz-hazel-directory haz-test-hazel-dir))
            (haz-tutorial-test--open-lesson "05-ordinals")
            (setq lesson-buffer (current-buffer))
            ;; Holes open: every test INDET.
            (haz-tutorial-check)
            (should (haz-tutorial-test--await-check lesson-buffer))
            (let ((text (haz-tutorial-test--check-text lesson-buffer)))
              (should (string-match-p "^INDET" text))
              (should-not (string-match-p "^PASS" text))
              (should-not (string-match-p "^FAIL" text)))
            ;; The solution: every test PASS.  (Bind the buffer-locals
            ;; before with-temp-file, where they would be nil.)
            (let ((scratch haz-tutorial--scratch)
                  (sections haz-tutorial--sections))
              (with-temp-file scratch
                (insert (haz-tutorial--program sections "solution"))))
            ;; The file changed on disk; the lesson buffer reverts (in
            ;; interactive use auto-revert-mode does this).
            (revert-buffer t t t)
            (haz-tutorial-check)
            (should (haz-tutorial-test--await-check lesson-buffer))
            (let ((text (haz-tutorial-test--check-text lesson-buffer)))
              (should (string-match-p "^PASS" text))
              (should-not (string-match-p "^INDET\\|^FAIL" text)))
            ;; A wrong fill (accept anything): at least one FAIL.
            (let* ((file haz-tutorial--scratch)
                   (sections haz-tutorial--sections)
                   (program (haz-tutorial--program sections "solution"))
                   (wrong (progn
                            (should (string-match
                                     "if expected_revision == revision && member(holes, ordinal)"
                                     program))
                            (replace-match "if true" t t program))))
              (with-temp-file file
                (insert wrong))
              (revert-buffer t t t)
              (haz-tutorial-check)
              (should (haz-tutorial-test--await-check lesson-buffer))
              (should (string-match-p "^FAIL"
                                      (haz-tutorial-test--check-text
                                       lesson-buffer))))))
      (when (buffer-live-p lesson-buffer)
        (delete-file (buffer-local-value 'haz-tutorial--scratch lesson-buffer))
        (kill-buffer lesson-buffer)))))

(ert-deftest haz-tutorial-check-notes-unwritten-fills ()
  (require 'haz-status)
  (let* ((scratch "/tmp/haz-tutorial-note-test/05-ordinals.hz")
         (status (get-buffer-create (haz-status--buffer-name scratch))))
    (unwind-protect
        (progn
          (with-current-buffer status
            (setq-local haz-status--accepted-ops '("{}" "{}")))
          (with-temp-buffer
            (haz-tutorial--note-unwritten-fills scratch)
            (should (string-match-p "2 accepted fill(s) .* not written yet"
                                    (buffer-string))))
          ;; Written (none stored): no note.
          (with-current-buffer status (setq haz-status--accepted-ops nil))
          (with-temp-buffer
            (haz-tutorial--note-unwritten-fills scratch)
            (should (equal (buffer-string) ""))))
      (kill-buffer status))))

(ert-deftest haz-tutorial-superseded-check-does-not-overwrite ()
  (let* ((results (generate-new-buffer " *results*"))
         (old (make-process :name "old-check" :command '("true")
                            :buffer (generate-new-buffer " *old*")
                            :sentinel #'ignore :noquery t)))
    (unwind-protect
        (with-temp-buffer
          (while (process-live-p old) (accept-process-output old 0.1))
          (setq-local haz-tutorial--process 'a-newer-run)
          (with-current-buffer results (insert "Waiting for Hazel…\n"))
          (process-put old 'caller (current-buffer))
          (process-put old 'results-buffer results)
          (haz-tutorial--finish-check old)
          ;; The newer run's "Waiting" stays; the old run is not shown.
          (should (equal (with-current-buffer results (buffer-string))
                         "Waiting for Hazel…\n"))
          (should (eq haz-tutorial--process 'a-newer-run)))
      (kill-buffer results))))

(provide 'haz-tutorial-test)
;;; haz-tutorial-test.el ends here
