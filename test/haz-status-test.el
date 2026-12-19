;;; haz-status-test.el --- Tests for haz-status.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -L <reazon-dir> -L <magit-section-dir> \
;;     -l test/haz-status-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'haz-status)

(defvar haz-test-hazel-dir
  (file-name-as-directory
   (or (getenv "HAZ_TEST_HAZEL_DIR")
       (expand-file-name "~/worktrees/hazel/hole-info")))
  "Hazel checkout with the headless session built; tests that need it skip
when it is missing.  Set HAZ_TEST_HAZEL_DIR to use another checkout.")

;; The golden case headed "every hole is listed with its expected type and
;; scope; a ¿ in a string is not a hole" in test/headless-session/expected.txt
;; of the Hazel worktree (case numbers move as cases are added).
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
  (expand-file-name "hazel" haz-test-hazel-dir))

(defconst haz-status-test--room-holes
  (expand-file-name "test/headless-session/room_holes.hz" haz-test-hazel-dir))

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
                 haz-test-hazel-dir))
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

;; A run that has already exited but whose sentinel has not run yet when g
;; is pressed again must not, once its sentinel runs, overwrite the newer
;; run's "Waiting" display or clear its process slot.
(ert-deftest haz-status-superseded-run-does-not-overwrite-the-newer-one ()
  (let* ((file (make-temp-file "haz-status-twice-" nil ".hz" "let a = ¿ in a"))
         (row "{\"status\":\"looked\",\"revision\":0,\"program\":\"let a = ¿ in a\",\"value\":\"?\",\"open\":[\"a\"],\"open_holes\":true,\"holes\":[]}")
         (haz-hazel-command
          (list "sh" "-c" (format "sleep \"$HAZ_DELAY\"; echo '%s'" row) "sh"))
         (process-environment (cons "HAZ_DELAY=0" process-environment)))
    (unwind-protect
        (with-current-buffer (find-file-noselect file)
          (haz-status)
          (with-current-buffer (haz-status--buffer-name file)
            ;; Let the first run exit without letting Emacs run its sentinel.
            (let ((end (+ (float-time) 0.5))) (while (< (float-time) end)))
            (setq process-environment (cons "HAZ_DELAY=2" process-environment))
            (haz-status-refresh)
            (let ((newer haz-status--process))
              (accept-process-output nil 0.3)  ; the stale sentinel runs here
              (should (eq haz-status--process newer))
              (should (string-match-p "Waiting for Hazel" (buffer-string))))
            (let ((deadline (+ (float-time) 10)))
              (while (and (< (float-time) deadline) haz-status--process)
                (accept-process-output nil 0.1)))
            (should (string-match-p "Program" (buffer-string)))))
      (delete-file file))))

(defun haz-status-test--goto-hole (ordinal)
  "Move point to the hole section with ORDINAL."
  (goto-char (oref (cl-find-if (lambda (s) (= (plist-get (oref s value) :ordinal)
                                             ordinal))
                               (haz-status-test--sections 'haz-hole))
                   start)))

(defun haz-status-test--buffer-text (buffer)
  "Return BUFFER's contents without properties."
  (with-current-buffer buffer
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest haz-status-fill-step-json-is-exact ()
  (should (equal (haz-status--fill-step-json 2 "1" 3)
                 "{\"op\":\"step\",\"expected_revision\":3,\"tool\":\"fill_hole\",\"args\":{\"hole\":2,\"code\":\"1\"}}"))
  (should (equal (haz-status--store-step (haz-status--fill-step-json 2 ")" 3))
                 "{\"op\":\"step\",\"expected_revision\":\"next\",\"tool\":\"fill_hole\",\"args\":{\"hole\":2,\"code\":\")\"}}")))

(ert-deftest haz-status-fills-holes-through-hazel ()
  (skip-unless (file-executable-p haz-status-test--hazel))
  (skip-unless (file-readable-p haz-status-test--room-holes))
  (let ((file (make-temp-file "haz-status-fill-" nil ".hz")))
    (unwind-protect
        (save-window-excursion
          (copy-file haz-status-test--room-holes file t)
          (let ((bytes (with-temp-buffer (insert-file-contents file)
                                         (buffer-string)))
                (haz-hazel-command (list haz-status-test--hazel "--built"))
                (haz-hazel-directory haz-test-hazel-dir))
            (with-temp-buffer
              (setq buffer-file-name file)
              (haz-status)
              (let ((buffer (get-buffer (haz-status--buffer-name file))))
                (should (haz-status-test--await buffer 120))
                (with-current-buffer buffer
                  ;; 1. Fill hole 1 with 41: accepted at revision 1.
                  (haz-status-test--goto-hole 1)
                  (haz-status-fill-hole "41")
                  (should (haz-status-test--await buffer 120))
                  (should (= 1 haz-status--revision))
                  (should (= 2 (length (haz-status-test--sections 'haz-hole))))
                  (should (string-match-p (regexp-quote "(?, ?)")
                                          (haz-status-test--buffer-text buffer)))
                  (should (= 1 (length haz-status--accepted-ops)))
                  ;; 2. Fill hole 0 with x + 1: accepted at revision 2.
                  (haz-status-test--goto-hole 0)
                  (haz-status-fill-hole "x + 1")
                  (should (haz-status-test--await buffer 120))
                  (should (= 2 haz-status--revision))
                  (should (string-match-p (regexp-quote "(42, ?)")
                                          (haz-status-test--buffer-text buffer)))
                  (should (= 2 (length haz-status--accepted-ops)))
                  ;; The stored ops replay without counting.
                  (should (string-match-p
                           (regexp-quote "\"expected_revision\":\"next\"")
                           (car haz-status--accepted-ops)))
                  ;; 3. A fill that is not a whole term is refused.
                  (haz-status-test--goto-hole 0)
                  (haz-status-fill-hole ") in 5")
                  (should (haz-status-test--await buffer 120))
                  (should (string-match-p "Refused: incomplete_fill"
                                          (haz-status-test--buffer-text buffer)))
                  (should (= 2 haz-status--revision))
                  (should (= 2 (length haz-status--accepted-ops)))
                  ;; 4. Stale on-screen revision: submit behind Hazel's back.
                  (setq haz-status--revision 1)
                  (haz-status-test--goto-hole 0)
                  (haz-status-fill-hole "0")
                  (should (haz-status-test--await buffer 120))
                  (should (string-match-p "Refused: \\(replay_conflict\\|revision_conflict\\)"
                                          (haz-status-test--buffer-text buffer)))
                  (should (= 2 (length haz-status--accepted-ops)))
                  ;; The file was never written.
                  (should (equal bytes (with-temp-buffer
                                         (insert-file-contents file)
                                         (buffer-string)))))))))
      (delete-file file)
      (when-let* ((buffer (get-buffer (haz-status--buffer-name file))))
        (kill-buffer buffer)))))

;; Rows the real CLI returns when a stored fill no longer applies: the
;; .hz file was edited after hole 3 was filled, so the replay refuses it.
(defconst haz-status-test--stale-replay-rows
  "{\"status\":\"accepted\",\"revision\":1,\"program\":\"let a = 1 in a\",\"value\":\"1\",\"open\":[],\"holes\":[],\"open_holes\":false}
{\"status\":\"refused\",\"revision\":1,\"code\":\"no_such_hole\",\"message\":\"no hole with that ordinal at this revision\"}
")

(ert-deftest haz-status-refresh-shows-a-stored-fill-that-no-longer-applies ()
  (with-temp-buffer
    (haz-status-mode)
    (let ((rows (with-temp-buffer
                  (insert haz-status-test--stale-replay-rows)
                  (haz-read-rows)))
          (inhibit-read-only t))
      (haz-status--finish-rows rows nil))
    ;; The refusal is shown, not swallowed.
    (should (equal (car haz-status--refusal) "no_such_hole"))
    (should (string-match-p "Refused: no_such_hole" (buffer-string)))
    ;; The last observation Hazel made is rendered, not the refusal row.
    (should (= haz-status--revision 1))
    (should (string-match-p "let a = 1 in a" (buffer-string)))
    (should (equal (mapcar (lambda (s) (oref s type))
                           (oref magit-root-section children))
                   '(program value holes)))))

;; A hole's ordinal belongs to the observation it came from.  If the
;; file changes afterwards, a replay would apply the ordinal to whatever
;; hole now has it, so the fill must be refused until g refreshes.
(ert-deftest haz-status-fill-refuses-when-the-file-changed ()
  (let ((file (make-temp-file "haz-stale-" nil ".hz"
                              haz-status-test--case-8-source)))
    (unwind-protect
        (with-temp-buffer
          (haz-status-mode)
          (setq haz-status--file file
                haz-status--file-hash (haz-status--file-sha1 file))
          (let ((inhibit-read-only t))
            (haz-status--render (haz-status-test--row)))
          (goto-char (oref (cadr (haz-status-test--sections 'haz-hole)) start))
          ;; Unchanged file: the fill would run (stub the run).
          (let (ran)
            (cl-letf (((symbol-function 'haz-status--run)
                       (lambda (&rest _) (setq ran t))))
              (haz-status-fill-hole "41"))
            (should ran))
          ;; Someone edits the file: same hole, same ordinal, now refused.
          (with-temp-file file
            (insert "let z = ¿ in\n" haz-status-test--case-8-source))
          (let (ran)
            (cl-letf (((symbol-function 'haz-status--run)
                       (lambda (&rest _) (setq ran t))))
              (should-error (haz-status-fill-hole "41") :type 'user-error))
            (should-not ran)))
      (delete-file file))))

;;;; Writing accepted fills (w)

(defmacro haz-status-test--with-accepted (source program &rest body)
  "Run BODY in a status buffer on a temp file holding SOURCE.
The buffer shows an accepted observation whose program is PROGRAM,
with one stored fill; Hazel runs are stubbed out."
  (declare (indent 2))
  `(let ((file (make-temp-file "haz-write-" nil ".hz" ,source))
         (refreshed 0))
     (unwind-protect
         (with-temp-buffer
           (haz-status-mode)
           (setq haz-status--file file
                 haz-status--file-hash (haz-status--file-sha1 file)
                 haz-status--accepted-ops
                 '("{\"op\":\"step\",\"expected_revision\":\"next\",\"tool\":\"fill_hole\",\"args\":{\"hole\":0,\"code\":\"1\"}}"))
           (let ((inhibit-read-only t))
             (haz-status--render
              (list :status "accepted" :revision 1 :program ,program
                    :value "1" :holes [])))
           (cl-letf (((symbol-function 'haz-status-refresh)
                      (lambda () (setq refreshed (1+ refreshed)))))
             ,@body))
       (when (file-exists-p (haz-status--sidecar file))
         (delete-file (haz-status--sidecar file)))
       (delete-file file))))

(ert-deftest haz-status-write-saves-hazels-program-to-the-file ()
  (haz-status-test--with-accepted "let a = ¿ in\n\n  a # kept #\n"
      "let a = 1 in\n\n  a # kept #"
    (let ((haz-status-write-target 'file))
      (haz-status-write))
    ;; The file is Hazel's program, layout and comment kept, final newline
    ;; kept because the original had one.
    (should (equal (with-temp-buffer
                     (insert-file-contents file) (buffer-string))
                   "let a = 1 in\n\n  a # kept #\n"))
    ;; The fills are now in the file, so they are no longer stored.
    (should-not haz-status--accepted-ops)
    (should (= refreshed 1))))

(ert-deftest haz-status-write-refuses-what-it-cannot-write-safely ()
  ;; File changed since the observation.
  (haz-status-test--with-accepted "let a = ¿ in a\n" "let a = 1 in a"
    (with-temp-file file (insert "let b = ¿ in b\n"))
    (should-error (haz-status-write) :type 'user-error)
    (should (equal (with-temp-buffer (insert-file-contents file)
                                     (buffer-string))
                   "let b = ¿ in b\n")))
  ;; A stored fill no longer replayed: the program on screen lacks it.
  (haz-status-test--with-accepted "let a = ¿ in a\n" "let a = 1 in a"
    (setq haz-status--replay-broken t)
    (should-error (haz-status-write) :type 'user-error)
    (should (equal (with-temp-buffer (insert-file-contents file)
                                     (buffer-string))
                   "let a = ¿ in a\n")))
  ;; Nothing accepted.
  (haz-status-test--with-accepted "let a = ¿ in a\n" "let a = ¿ in a"
    (setq haz-status--accepted-ops nil)
    (should-error (haz-status-write) :type 'user-error)))

(ert-deftest haz-status-write-tentatively-saves-fills-beside-the-file ()
  (haz-status-test--with-accepted "let a = ¿ in a\n" "let a = 1 in a"
    (let ((haz-status-write-target 'ops)
          (ops haz-status--accepted-ops))
      (haz-status-write)
      ;; The .hz file is untouched; the fills are beside it.
      (should (equal (with-temp-buffer (insert-file-contents file)
                                       (buffer-string))
                     "let a = ¿ in a\n"))
      (should (file-exists-p (haz-status--sidecar file)))
      ;; A new status buffer on the same file picks them up.
      (with-temp-buffer
        (haz-status-mode)
        (setq haz-status--file file)
        (haz-status--load-sidecar)
        (should (equal haz-status--accepted-ops ops)))
      ;; Once the file changes, they are not loaded.
      (with-temp-file file (insert "let a = ¿ in (a, a)\n"))
      (with-temp-buffer
        (haz-status-mode)
        (setq haz-status--file file)
        (haz-status--load-sidecar)
        (should-not haz-status--accepted-ops)))))

(ert-deftest haz-status-write-after-a-real-fill ()
  (skip-unless (file-executable-p haz-status-test--hazel))
  (skip-unless (file-readable-p haz-status-test--room-holes))
  (let ((file (make-temp-file "haz-status-write-" nil ".hz")))
    (unwind-protect
        (save-window-excursion
          (copy-file haz-status-test--room-holes file t)
          (let ((haz-hazel-command (list haz-status-test--hazel "--built"))
                (haz-hazel-directory haz-test-hazel-dir)
                (haz-status-write-target 'file))
            (with-temp-buffer
              (setq buffer-file-name file)
              (haz-status)
              (let ((buffer (get-buffer (haz-status--buffer-name file))))
                (should (haz-status-test--await buffer 120))
                (with-current-buffer buffer
                  (haz-status-test--goto-hole 1)
                  (haz-status-fill-hole "41")
                  (should (haz-status-test--await buffer 120))
                  (should (= 1 haz-status--revision))
                  (let ((program (plist-get haz-status--row :program)))
                    (haz-status-write)
                    (should (string-prefix-p
                             program
                             (with-temp-buffer (insert-file-contents file)
                                               (buffer-string)))))
                  ;; The refresh reads the written file: revision 0, the
                  ;; filled hole gone, nothing stored.
                  (should (haz-status-test--await buffer 120))
                  (should (= 0 haz-status--revision))
                  (should (= 2 (length (haz-status-test--sections 'haz-hole))))
                  (should-not haz-status--accepted-ops))
                (kill-buffer buffer)))))
      (delete-file file))))

(ert-deftest haz-status-hazel-refuses-a-stale-revision ()
  "One wire session: fill at r0 accepted, the same step at r0 refused.
The look afterwards reports r1 with the program the first fill made.
This is the ERT pin named by tutorial lesson 02-revisions."
  (skip-unless (file-executable-p haz-status-test--hazel))
  (skip-unless (file-readable-p haz-status-test--room-holes))
  (let ((file (make-temp-file "haz-status-stale-" nil ".hz"))
        (ops-file (make-temp-file "haz-status-stale-ops-" nil ".ndjson")))
    (unwind-protect
        (progn
          (copy-file haz-status-test--room-holes file t)
          (with-temp-file ops-file
            (insert (haz-status--fill-step-json 1 "41" 0) "\n"
                    (haz-status--fill-step-json 0 "0" 0) "\n"
                    "{\"op\":\"look\"}\n"))
          (let ((default-directory haz-test-hazel-dir))
            (with-temp-buffer
              (should (= 0 (call-process haz-status-test--hazel nil t nil
                                         "--built" "headless-session"
                                         file ops-file)))
              (pcase-let ((`(,accepted ,refused ,looked) (haz-read-rows)))
                (should (equal (plist-get accepted :status) "accepted"))
                (should (= 1 (plist-get accepted :revision)))
                (should (equal (plist-get refused :status) "refused"))
                (should (equal (plist-get refused :code) "revision_conflict"))
                (should (= 1 (plist-get refused :revision)))
                (should (equal (plist-get looked :status) "looked"))
                (should (= 1 (plist-get looked :revision)))
                ;; The stale step changed nothing.
                (should (equal (plist-get looked :program)
                               (plist-get accepted :program)))))))
      (delete-file file)
      (delete-file ops-file))))

(provide 'haz-status-test)
;;; haz-status-test.el ends here
