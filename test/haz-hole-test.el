;;; haz-hole-test.el --- Tests for haz-hole.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -L <reazon-dir> -L <magit-section-dir> \
;;     -L <compat-dir> -L <cond-let-dir> -L <llama-dir> \
;;     -l test/haz-hole-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'haz)
(require 'haz-status)
(require 'haz-hole)

(defvar haz-test-hazel-dir
  (file-name-as-directory
   (or (getenv "HAZ_TEST_HAZEL_DIR")
       (expand-file-name "~/worktrees/hazel/hole-info")))
  "Hazel checkout with the headless session built; tests that need it skip
when it is missing.  Set HAZ_TEST_HAZEL_DIR to use another checkout.")

(defconst haz-hole-test--case-8-source
  "let g = fun (x : Int) -> ¿ in\nlet s = \"¿\" in\n(g(¿), ¿)")

(defconst haz-hole-test--case-8-look-row
  "{\"status\":\"looked\",\"revision\":0,\"program\":\"let g = fun (x : Int) -> ¿ in\\nlet s = \\\"¿\\\" in\\n(g(¿), ¿)\",\"value\":\"(?, ?)\",\"open\":[],\"holes\":[{\"ordinal\":0,\"sort\":\"expression\",\"line\":1,\"column\":26,\"expected\":\"?\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"x\",\"type\":\"Int\"}]},{\"ordinal\":1,\"sort\":\"expression\",\"line\":3,\"column\":4,\"expected\":\"Int\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"s\",\"type\":\"String\"}]},{\"ordinal\":2,\"sort\":\"expression\",\"line\":3,\"column\":8,\"expected\":\"?\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"s\",\"type\":\"String\"}]}],\"open_holes\":true}")

(defmacro haz-hole-test--with-source (&rest body)
  "Run BODY in a haz-mode buffer holding the case-8 source."
  `(with-temp-buffer
     (setq buffer-file-name "/tmp/haz-hole-test.hz")
     (haz-mode)
     (let ((inhibit-read-only t))
       (insert haz-hole-test--case-8-source))
     (font-lock-ensure)
     ,@body))

(defun haz-hole-test--goto-hole (line column)
  "Move point to the ¿ at LINE and COLUMN (1-based)."
  (goto-char (point-min))
  (forward-line (1- line))
  (forward-char (1- column)))

(ert-deftest haz-hole-menu-opens-on-hole-markers-only ()
  (haz-hole-test--with-source
   ;; RET is bound through the marker's keymap text property.
   (haz-hole-test--goto-hole 1 26)
   (should (lookup-key (get-text-property (point) 'keymap) "RET"))
   (should (equal (haz-hole--at-point) '(:line 1 :column 26)))
   (call-interactively #'haz-hole-dispatch)
   (unwind-protect
       (let ((keys (mapcar (lambda (o) (and (transient-suffix-p o) (oref o key)))
                           transient--suffixes)))
         (should (member "f" keys))
         (should (member "s" keys))
         ;; No accepted observation: the Reazon verb is inactive.
         (let ((q (cl-find-if (lambda (o) (and (transient-suffix-p o)
                                               (equal (oref o key) "q")))
                              transient--suffixes)))
           (should q)
           (should (oref q inactive))))
     (transient--do-exit))
   ;; With an accepted observation, q becomes active.
   (setq haz--observation '(:program "x" :revision 0))
   (call-interactively #'haz-hole-dispatch)
   (unwind-protect
       (let ((q (cl-find-if (lambda (o) (and (transient-suffix-p o)
                                             (equal (oref o key) "q")))
                            transient--suffixes)))
         (should q)
         (should-not (oref q inactive)))
     (transient--do-exit))
   ;; Non-hole text: no keymap property, no hole identity.
   (goto-char (point-min))
   (should-not (get-text-property (point) 'keymap))
   (should-not (haz-hole--at-point))
   ;; The ¿ inside the string literal is not a hole.
   (haz-hole-test--goto-hole 2 10)
   (should (eq (char-after) ?¿))
   (should-not (haz-hole--at-point))))

(ert-deftest haz-hole-identifies-each-hole-by-line-and-column ()
  (haz-hole-test--with-source
   (should (equal (progn (haz-hole-test--goto-hole 1 26) (haz-hole--at-point))
                  '(:line 1 :column 26)))
   (should (equal (progn (haz-hole-test--goto-hole 3 4) (haz-hole--at-point))
                  '(:line 3 :column 4)))
   (should (equal (progn (haz-hole-test--goto-hole 3 8) (haz-hole--at-point))
                  '(:line 3 :column 8)))))

(ert-deftest haz-hole-show-in-status-lands-on-the-matching-section ()
  (let ((file (make-temp-file "haz-hole-show-" nil ".hz"
                              haz-hole-test--case-8-source)))
    (unwind-protect
        (let ((status-buffer
               (with-current-buffer (get-buffer-create
                                     (haz-status--buffer-name file))
                 (haz-status-mode)
                 (setq haz-status--file file
                       ;; The canned observation is of this file as it is now.
                       haz-status--file-hash (haz-status--file-sha1 file))
                 (let ((inhibit-read-only t))
                   (haz-status--render
                    (with-temp-buffer
                      (insert haz-hole-test--case-8-look-row "\n")
                      (car (haz-read-rows)))))
                 (current-buffer))))
          (unwind-protect
              (with-temp-buffer
                (setq buffer-file-name file)
                (haz-mode)
                (let ((inhibit-read-only t))
                  (insert haz-hole-test--case-8-source))
                (font-lock-ensure)
                (haz-hole-test--goto-hole 3 4)
                (save-window-excursion
                  (haz-hole-show-in-status)
                  (with-current-buffer status-buffer
                    (let ((section (magit-current-section)))
                      (should (eq (oref section type) 'haz-hole))
                      (should (= 1 (plist-get (oref section value) :ordinal)))))))
            (kill-buffer status-buffer)))
      (delete-file file))))

(defconst haz-hole-test--hazel (expand-file-name "hazel" haz-test-hazel-dir))

(ert-deftest haz-hole-fill-runs-through-the-real-cli ()
  (skip-unless (file-executable-p haz-hole-test--hazel))
  (skip-unless (file-readable-p
                (expand-file-name "test/headless-session/room_holes.hz" haz-test-hazel-dir)))
  (let ((file (make-temp-file "haz-hole-fill-" nil ".hz")))
    (unwind-protect
        (save-window-excursion
          (copy-file (expand-file-name "test/headless-session/room_holes.hz" haz-test-hazel-dir)
                     file t)
          (let ((bytes (with-temp-buffer (insert-file-contents file)
                                         (buffer-string)))
                (haz-hazel-command (list haz-hole-test--hazel "--built"))
                (haz-hazel-directory haz-test-hazel-dir))
            (with-temp-buffer
              (setq buffer-file-name file)
              (haz-mode)
              (let ((inhibit-read-only t))
                (insert haz-hole-test--case-8-source))
              (font-lock-ensure)
              (haz-hole-test--goto-hole 3 4)
              (cl-letf (((symbol-function 'read-string)
                         (lambda (_prompt) "41")))
                (call-interactively #'haz-hole-fill))
              ;; The status buffer's look render triggers the fill; wait in
              ;; the test, never in interactive code.
              (let* ((buffer (get-buffer (haz-status--buffer-name file)))
                     (deadline (+ (float-time) 120)))
                (should buffer)
                (while (and (< (float-time) deadline)
                            (not (equal (buffer-local-value
                                         'haz-status--revision buffer)
                                        1)))
                  (accept-process-output nil 0.2))
                (should (= 1 (buffer-local-value 'haz-status--revision buffer))))
              (should (equal bytes (with-temp-buffer
                                     (insert-file-contents file)
                                     (buffer-string)))))))
      (delete-file file)
      (when-let* ((buffer (get-buffer (haz-status--buffer-name file))))
        (kill-buffer buffer)))))

(ert-deftest haz-hole-menu-reuses-only-a-current-observation ()
  (let ((file (make-temp-file "haz-reuse-" nil ".hz"
                              haz-hole-test--case-8-source)))
    (unwind-protect
        (let ((status (haz-hole--status-buffer file))
              called refreshed)
          (with-current-buffer status
            (let ((inhibit-read-only t))
              (haz-status--render (with-temp-buffer
                                   (insert haz-hole-test--case-8-look-row "\n")
                                   (car (haz-read-rows)))))
            (setq haz-status--file-hash (haz-status--file-sha1 file)))
          (cl-letf (((symbol-function 'haz-status-refresh)
                     (lambda () (setq refreshed t)))
                    ((symbol-function 'pop-to-buffer) #'ignore))
            ;; Current observation: used at once, no Hazel run.
            (haz-hole--with-status-observation file (lambda () (setq called t)))
            (should (and called (not refreshed)))
            ;; File changed: refresh first, and only then call back.
            (setq called nil)
            (with-temp-file file (insert "let z = ¿ in z\n"))
            (haz-hole--with-status-observation file (lambda () (setq called t)))
            (should (and refreshed (not called)))
            ;; Accepted fills: the file's positions do not describe Hazel's
            ;; program, so nothing is matched or run.
            (setq called nil refreshed nil)
            (with-current-buffer status
              (setq haz-status--accepted-ops '("{}")
                    haz-status--file-hash (haz-status--file-sha1 file)
                    haz-status-after-render-hook nil))
            (haz-hole--with-status-observation file (lambda () (setq called t)))
            (should-not called)
            (should-not refreshed))
          (kill-buffer status))
      (delete-file file))))

;; Buffers built on haz-mode under another name (futon3c's rooms) put
;; their own face symbol, an alias of `haz-hole-face', on holes; and they
;; usually visit no file, where fill and show-in-status cannot work.
(ert-deftest haz-hole-menu-in-a-derived-non-file-buffer ()
  (put 'haz-hole-test--room-face 'face-alias 'haz-hole-face)
  (with-temp-buffer
    (haz-mode)
    (let ((inhibit-read-only t))
      (insert "let x = ")
      (insert (propertize "¿" 'face 'haz-hole-test--room-face))
      (insert " in x"))
    (goto-char (point-min))
    (search-forward "¿")
    (backward-char)
    ;; The aliased face is recognised as a hole.
    (should (equal (haz-hole--at-point) '(:line 1 :column 9)))
    ;; Without a file, f and s are not offered.
    (haz-hole-dispatch)
    (unwind-protect
        (dolist (key '("f" "s"))
          (let ((suffix (seq-find (lambda (obj) (equal (oref obj key) key))
                                  transient--suffixes)))
            (should suffix)
            (should (oref suffix inactive))))
      (transient-quit-all))
    ;; Called directly, they say why.
    (should (equal (cadr (should-error (haz-hole-show-in-status)
                                       :type 'user-error))
                   "This buffer is not visiting a .hz file"))))

(provide 'haz-hole-test)
;;; haz-hole-test.el ends here
