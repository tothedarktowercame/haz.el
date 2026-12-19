;;; haz-status-test.el --- Tests for haz-status.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -L <reazon-dir> -L <magit-section-dir> \
;;     -l test/haz-status-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'haz-status)

;; Case 8 of test/headless-session/expected.txt in the Hazel worktree:
;; every hole is listed with its expected type and scope; a ¿ in a
;; string is not a hole.
(defconst haz-status-test--case-8-look-row
  "{\"status\":\"looked\",\"revision\":0,\"program\":\"let g = fun (x : Int) -> ¿ in\\nlet s = \\\"¿\\\" in\\n(g(¿), ¿)\",\"value\":\"(?, ?)\",\"open\":[],\"holes\":[{\"ordinal\":0,\"sort\":\"expression\",\"line\":1,\"column\":26,\"expected\":\"?\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"x\",\"type\":\"Int\"}]},{\"ordinal\":1,\"sort\":\"expression\",\"line\":3,\"column\":4,\"expected\":\"Int\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"s\",\"type\":\"String\"}]},{\"ordinal\":2,\"sort\":\"expression\",\"line\":3,\"column\":8,\"expected\":\"?\",\"scope\":[{\"name\":\"g\",\"type\":\"Int -> ?\"},{\"name\":\"s\",\"type\":\"String\"}]}],\"open_holes\":true}")

(defconst haz-status-test--case-8-source
  "let g = fun (x : Int) -> ¿ in\nlet s = \"¿\" in\n(g(¿), ¿)")

(defun haz-status-test--row ()
  "Parse the canned case-8 look row with `haz-read-rows'."
  (with-temp-buffer
    (insert haz-status-test--case-8-look-row "\n")
    (car (haz-read-rows))))

(defun haz-status-test--sections (type)
  "Return the sections of TYPE anywhere under the root section."
  (let (found)
    (cl-labels ((walk (section)
                  (when (eq (oref section type) type) (push section found))
                  (mapc #'walk (oref section children))))
      (walk magit-root-section))
    (nreverse found)))

(ert-deftest haz-status-renders-program-value-and-hole-sections ()
  (let ((file (make-temp-file "haz-status-case8-" nil ".hz"
                              haz-status-test--case-8-source)))
    (unwind-protect
        (with-temp-buffer
          (haz-status-mode)
          (setq haz-status--file file)
          (let ((inhibit-read-only t))
            (haz-status--render (haz-status-test--row)))
          ;; Top-level sections.
          (should (equal (mapcar (lambda (s) (oref s type))
                                 (oref magit-root-section children))
                         '(program value holes)))
          (let ((holes (haz-status-test--sections 'haz-hole)))
            ;; The ¿ inside the string literal is not a hole section.
            (should (= 3 (length holes)))
            (should (equal (mapcar (lambda (s) (plist-get (oref s value) :ordinal))
                                   holes)
                           '(0 1 2)))
            (should (equal (mapcar (lambda (s) (plist-get (oref s value) :expected))
                                   holes)
                           '("?" "Int" "?"))))
          ;; Scope names and types are rendered, collapsed by default.
          (should (string-match-p "g : Int -> ?" (buffer-string)))
          (should (string-match-p "s : String" (buffer-string)))
          (should (cl-every (lambda (s) (oref s hidden))
                            (haz-status-test--sections 'haz-hole-scope)))
          ;; RET on hole 1 visits line 3 column 4 (1-based).
          (goto-char (oref (nth 1 (haz-status-test--sections 'haz-hole)) start))
          (save-window-excursion
            (haz-status-visit-hole)
            (should (equal buffer-file-name file))
            (should (= 3 (line-number-at-pos)))
            (should (= 3 (current-column)))) ; column 4, 1-based
          ;; RET off a hole is a user error.
          (goto-char (oref (car (oref magit-root-section children)) start))
          (should-error (haz-status-visit-hole) :type 'user-error))
      (delete-file file))))

(defconst haz-status-test--hazel
  "/home/joe/worktrees/hazel/hole-info/hazel")

(defconst haz-status-test--room-holes
  "/home/joe/worktrees/hazel/hole-info/test/headless-session/room_holes.hz")

(defun haz-status-test--await (buffer seconds)
  "Wait up to SECONDS for BUFFER's Hazel process to finish."
  (let ((deadline (+ (float-time) seconds)))
    (while (and (process-live-p
                 (buffer-local-value 'haz-status--process buffer))
                (< (float-time) deadline))
      (accept-process-output nil 0.2))
    (not (process-live-p (buffer-local-value 'haz-status--process buffer)))))

(ert-deftest haz-status-runs-the-real-cli-and-logs-the-request ()
  (skip-unless (file-executable-p haz-status-test--hazel))
  (skip-unless (file-readable-p haz-status-test--room-holes))
  (let ((file (make-temp-file "haz-status-room-" nil ".hz")))
    (unwind-protect
        (save-window-excursion
          (copy-file haz-status-test--room-holes file t)
          (let ((haz-hazel-command (list haz-status-test--hazel "--built"))
                (haz-hazel-directory
                 "/home/joe/worktrees/hazel/hole-info"))
            (with-temp-buffer
              (setq buffer-file-name file)
              (haz-status)
              (let ((buffer (get-buffer (haz-status--buffer-name file))))
                (should buffer)
                (should (string-match-p "Waiting for Hazel"
                                        (with-current-buffer buffer
                                          (buffer-substring-no-properties
                                           (point-min) (point-max)))))
                (should (haz-status-test--await buffer 120))
                (with-current-buffer buffer
                  (should (= 3 (length (haz-status-test--sections 'haz-hole))))
                  ;; $ shows the raw request sent to Hazel.
                  (let ((session (save-window-excursion
                                   (haz-status-show-session))))
                    (should (string-match-p
                             (regexp-quote "{\"op\":\"look\"}")
                             (with-current-buffer session
                               (buffer-substring-no-properties
                                (point-min) (point-max)))))))))))
      (delete-file file)
      (when-let* ((buffer (get-buffer (haz-status--buffer-name file))))
        (kill-buffer buffer)))))

(ert-deftest haz-status-shows-cli-failure-in-the-buffer ()
  (let ((file (make-temp-file "haz-status-fail-" nil ".hz" "let x = ¿ in x")))
    (unwind-protect
        (save-window-excursion
          (let ((haz-hazel-command '("false")))
            (with-temp-buffer
              (setq buffer-file-name file)
              (haz-status)
              (let ((buffer (get-buffer (haz-status--buffer-name file))))
                (should (haz-status-test--await buffer 30))
                (with-current-buffer buffer
                  ;; The failure is visible in the buffer; nothing signalled.
                  (should (string-match-p
                           "Hazel failed (exit status 1)"
                           (buffer-substring-no-properties
                            (point-min) (point-max)))))))))
      (delete-file file)
      (when-let* ((buffer (get-buffer (haz-status--buffer-name file))))
        (kill-buffer buffer)))))

(provide 'haz-status-test)
;;; haz-status-test.el ends here
