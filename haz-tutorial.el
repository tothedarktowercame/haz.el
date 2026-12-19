;;; haz-tutorial.el --- Work haz.el's tutorial lessons in Emacs -*- lexical-binding: t; -*-

;; Author: Joseph Corneli
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `haz-tutorial' lets a reader pick a lesson from the tutorial/
;; directory shipped with haz.el, work it in a scratch buffer (the
;; shipped .hzt is never edited), and check it with `hazel test'.
;; The reader fills holes with the hole menu (RET on a marker, `f'),
;; writes the accepted fills with `w' in the status buffer, and runs
;; `haz-tutorial-check' to see PASS / FAIL / INDET per test.
;;
;; The section parser and program extraction mirror tutorial/extract.py;
;; test/haz-tutorial-test.el checks they produce identical output.

;;; Code:

(require 'cl-lib)
(require 'haz)

(declare-function haz-status--buffer-name "haz-status" (file))
(defvar haz-status--accepted-ops)

(defgroup haz-tutorial nil
  "Work haz.el's tutorial lessons."
  :group 'haz
  :prefix "haz-tutorial-")

(defvar haz-hazel-command)
(defvar haz-hazel-directory)

(defvar-local haz-tutorial--sections nil
  "Alist of (NAME . BODY) for the lesson in this buffer.")
(defvar-local haz-tutorial--scratch nil
  "The scratch .hz file for the lesson in this buffer.")
(defvar-local haz-tutorial--process nil
  "The running check process for this buffer, if any.")
(defvar-local haz-tutorial--prompt-buffer nil
  "The prompt window's buffer for the lesson in this buffer.")

;;;; Section parsing (mirror of tutorial/extract.py)

(defun haz-tutorial--parse-sections (text)
  "Parse TEXT's @section markers into an alist of (NAME . BODY).
Like extract.py: only @-marked sections are found; a markerless
leading section is not treated as @code."
  (let ((sections nil) (pos 0))
    (while (string-match "^@\\(\\w+\\)\n" text pos)
      (let* ((name (match-string 1 text))
             (start (match-end 0))
             (end (if (string-match "^@\\w+\n" text start)
                      (match-beginning 0)
                    (length text))))
        (push (cons name (substring text start end)) sections)
        (setq pos end)))
    (nreverse sections)))

(defun haz-tutorial--program (sections part)
  "Return the runnable program extract.py builds from SECTIONS' PART and @test."
  (let* ((body (string-trim-right (cdr (assoc part sections))))
         (lines (split-string body "\n"))
         (last-line (car (last lines)))
         (rest (butlast lines)))
    (concat (mapconcat #'identity rest "\n") "\n"
            (string-trim-right (cdr (assoc "test" sections))) ";\n"
            last-line)))

;;;; Lesson discovery

(defun haz-tutorial--directory ()
  "Return the tutorial directory shipped beside the loaded haz.el."
  (expand-file-name
   "tutorial"
   (file-name-directory (locate-library "haz.el"))))

(defun haz-tutorial--lessons ()
  "Return an alist of (TITLE . FILE) for the shipped lessons."
  (mapcar
   (lambda (file)
     (with-temp-buffer
       (insert-file-contents file)
       (goto-char (point-min))
       (cons (if (re-search-forward "^@title\n\\(.+\\)" nil t)
                 (match-string-no-properties 1)
               (file-name-base file))
             file)))
   (sort (directory-files (haz-tutorial--directory) t "\\.hzt\\'")
         #'string-lessp)))

;;;; Buffers

(defvar-keymap haz-tutorial-mode-map
  :parent haz-mode-map
  "C-c C-c" #'haz-tutorial-check
  "C-c C-s" #'haz-tutorial-solution)

(define-derived-mode haz-tutorial-mode haz-mode "Haz-Tutorial"
  "Haz-mode for a tutorial lesson scratch buffer.
The scratch file is writable by Hazel's status buffer (`w') but not by
typing; fill holes with RET then `f' on a hole marker.

\\{haz-tutorial-mode-map}"
  :group 'haz
  (auto-revert-mode 1))

(defvar-keymap haz-tutorial-prompt-mode-map
  "c" #'haz-tutorial-check
  "s" #'haz-tutorial-solution)

(define-derived-mode haz-tutorial-prompt-mode special-mode "Haz-Prompt"
  "Read-only lesson prompt: `c' checks, `s' shows the solution."
  :group 'haz)

;;;###autoload
(defun haz-tutorial ()
  "Pick a tutorial lesson and work it in a scratch buffer.
The shipped .hzt is never edited: the runnable program (the lesson's
@code with its @test block) is written to a fresh scratch directory."
  (interactive)
  (let* ((lessons (haz-tutorial--lessons))
         (choice (completing-read "Lesson: " lessons nil t))
         (lesson-file (cdr (assoc choice lessons)))
         (sections (haz-tutorial--parse-sections
                    (with-temp-buffer
                      (insert-file-contents lesson-file)
                      (buffer-string))))
         (directory (make-temp-file "haz-tutorial-" t))
         (scratch (expand-file-name
                   (concat (file-name-base lesson-file) ".hz") directory)))
    (with-temp-file scratch
      (insert (haz-tutorial--program sections "code")))
    (let ((prompt-buffer
           (get-buffer-create (format "*haz-tutorial: %s*" choice))))
      (with-current-buffer prompt-buffer
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (cdr (assoc "prompt" sections))
                  "\nTo work it: RET on a 🍔 in the lesson opens the hole menu;"
                  "\nf fills the hole through Hazel's status buffer, where w"
                  "\nwrites the accepted fills to the lesson file.  Then check."
                  "\nThe lesson buffer is read-only: Hazel makes every edit."
                  "\n\nKeys here: c check · s show solution\n"))
        (haz-tutorial-prompt-mode)
        (setq haz-tutorial--scratch scratch
              haz-tutorial--sections sections))
      (find-file scratch)
      (haz-tutorial-mode)
      (setq haz-tutorial--scratch scratch
            haz-tutorial--sections sections
            haz-tutorial--prompt-buffer prompt-buffer)
      (display-buffer prompt-buffer
                      '((display-buffer-in-side-window) (side . right))))))

;;;; Checking

(defun haz-tutorial-check ()
  "Run `hazel test' on the lesson's scratch file, asynchronously."
  (interactive)
  (unless haz-tutorial--scratch
    (user-error "No tutorial lesson is attached to this buffer"))
  (when (process-live-p haz-tutorial--process)
    (delete-process haz-tutorial--process))
  (let* ((scratch haz-tutorial--scratch)
         (results (get-buffer-create
                   (format "*haz-tutorial check: %s*"
                           (file-name-nondirectory scratch))))
         (default-directory (or haz-hazel-directory default-directory))
         (caller (current-buffer))
         (stderr (generate-new-buffer " *haz-tutorial check stderr*"))
         (process
          (make-process
           :name "haz-tutorial-check"
           :buffer (generate-new-buffer " *haz-tutorial check out*")
           :command (append haz-hazel-command
                            (list "test" "--verbose" scratch))
           :stderr stderr
           :noquery t)))
    (with-current-buffer results
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Waiting for Hazel…\n")))
    (process-put process 'caller caller)
    (process-put process 'scratch scratch)
    (process-put process 'results-buffer results)
    (process-put process 'stderr-buffer stderr)
    (setq haz-tutorial--process process)
    (set-process-sentinel
     process
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (haz-tutorial--finish-check proc))))
    (display-buffer results
                    '((display-buffer-in-side-window) (side . bottom)))))

(defun haz-tutorial--finish-check (process)
  "Render the finished check PROCESS's results with faces."
  (let ((results (process-get process 'results-buffer))
        (caller (process-get process 'caller))
        (stderr-buffer (process-get process 'stderr-buffer))
        (exit (process-exit-status process)))
    ;; A check superseded by a newer one (c pressed again) must not
    ;; overwrite the newer run's results.
    (when (and (buffer-live-p results)
               (buffer-live-p caller)
               (eq process (buffer-local-value 'haz-tutorial--process caller)))
      (with-current-buffer results
        (let ((inhibit-read-only t)
              (output (with-current-buffer (process-buffer process)
                        (buffer-string))))
          (erase-buffer)
          (haz-tutorial--render-check output exit stderr-buffer)
          (haz-tutorial--note-unwritten-fills
           (process-get process 'scratch))))
      (with-current-buffer caller
        (setq haz-tutorial--process nil)))
    (when (buffer-live-p (process-buffer process))
      (kill-buffer (process-buffer process)))
    (when (buffer-live-p stderr-buffer)
      (kill-buffer stderr-buffer))))

(defun haz-tutorial--note-unwritten-fills (scratch)
  "Say so if SCRATCH's status buffer holds fills not yet written.
The check reads the file, so such fills are not part of what it tested."
  (let* ((status (get-buffer (haz-status--buffer-name scratch)))
         (count (and status
                     (length (buffer-local-value 'haz-status--accepted-ops
                                                 status)))))
    (when (and count (> count 0))
      (insert (propertize
               (format "\n%d accepted fill(s) in %s are not written yet, so \
this check did not see them; w there writes them.\n"
                       count (buffer-name status))
               'face 'warning)))))

(defun haz-tutorial--render-check (output exit stderr-buffer)
  "Insert OUTPUT's test lines with faces; EXIT and STDERR-BUFFER on failure."
  (dolist (line (split-string output "\n"))
    (cond
     ((string-match "^PASS" line)
      (insert (propertize line 'face 'success) "\n"))
     ((string-match "^FAIL" line)
      (insert (propertize line 'face 'error) "\n"))
     ((string-match "^INDET" line)
      (insert (propertize line 'face 'warning) "\n"))
     ((string-match "^Test Results:" line)
      (insert "\n" (propertize line 'face 'bold) "\n"))))
  (unless (zerop exit)
    (insert (propertize (format "\nhazel exited with status %d\n" exit)
                        'face 'error))
    (when (buffer-live-p stderr-buffer)
      (insert (with-current-buffer stderr-buffer
                (buffer-substring-no-properties
                 (point-min) (point-max)))))))

(defun haz-tutorial-solution ()
  "Show the lesson's @solution in a read-only buffer, after asking."
  (interactive)
  (unless haz-tutorial--sections
    (user-error "No tutorial lesson is attached to this buffer"))
  (when (yes-or-no-p "Show the solution? ")
    (let ((solution (cdr (assoc "solution" haz-tutorial--sections)))
          (buffer (get-buffer-create
                   (format "*haz-tutorial solution: %s*"
                           (file-name-nondirectory
                            (or haz-tutorial--scratch "lesson"))))))
      (with-current-buffer buffer
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (or solution "(no solution section)\n")))
        (special-mode))
      (display-buffer buffer
                      '((display-buffer-in-side-window) (side . bottom))))))

(provide 'haz-tutorial)
;;; haz-tutorial.el ends here
