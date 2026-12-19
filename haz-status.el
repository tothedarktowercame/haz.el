;;; haz-status.el --- Magit-style status buffer for a Hazel program -*- lexical-binding: t; -*-

;; Author: Joseph Corneli
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `haz-status' opens a read-only status buffer for the visited .hz
;; file, in the spirit of magit's status buffer: it runs Hazel's
;; headless session asynchronously with a single {"op":"look"} and
;; renders the observation as magit-section sections — the printed
;; Program, the Value, and one collapsible section per hole with its
;; expected type and scope.  Hazel remains the authority; this buffer
;; never edits the program.
;;
;; Keys:
;;   g     refresh (replays the buffer's accepted operations)
;;   TAB   toggle the section at point (magit-section)
;;   RET   on a hole, visit the source at the hole's line and column
;;   f     on a hole, fill it through Hazel (accepted state is shown;
;;         a refusal is shown and changes nothing)
;;   k     discard the accepted operations (after confirmation)
;;   $     show the raw NDJSON request and response of the last run
;;   q     quit-window
;;
;; The .hz file is never written.  The session's revisions live for one
;; process, so the buffer keeps a list of accepted operations and
;; replays them on every run, with "expected_revision":"next".

;;; Code:

(require 'cl-lib)
(require 'haz)
(require 'magit-section)
(require 'seq)

(defgroup haz-status nil
  "Status buffer over Hazel's headless session."
  :group 'haz
  :prefix "haz-status-")

(defcustom haz-hazel-command '("hazel" "--built")
  "Command (list of strings) that runs the already-built Hazel CLI."
  :type '(repeat string))

(defcustom haz-hazel-directory nil
  "Working directory for the Hazel CLI, or nil for `default-directory'."
  :type '(choice (const nil) directory))

(defcustom haz-status-write-target 'file
  "Where \\<haz-status-mode-map>\\[haz-status-write] writes the accepted fills.
`file': write Hazel's program to the .hz file (the default), after which
the file and its buffer show the fills and the stored fills are cleared.
`ops': the tentative mode; the .hz file is left untouched and the fills
are saved as NDJSON beside it (FILE.ndjson), to be replayed the next
time a status buffer is opened on the file."
  :type '(choice (const :tag "Write the .hz file" file)
                 (const :tag "Save fills beside it, tentatively" ops)))

(defvar-local haz-status--file nil
  "The .hz file this status buffer reports on.")
(defvar-local haz-status--process nil
  "The running Hazel CLI process for this buffer, if any.")
(defvar-local haz-status--last-request nil
  "The NDJSON request sent in the last run.")
(defvar-local haz-status--last-response nil
  "The raw stdout of the last run.")
(defvar-local haz-status--accepted-ops nil
  "Accepted operations, as NDJSON strings with \"expected_revision\":\"next\".
Every run replays them; a refusal never enters this list.")
(defvar-local haz-status--refusal nil
  "The refusal (CODE . MESSAGE) of the last run, shown until the next run.")
(defvar-local haz-status--revision nil
  "The revision of the observation on screen.")
(defvar-local haz-status--row nil
  "The observation row on screen.")
(defvar-local haz-status--replay-broken nil
  "Non-nil when the last run could not replay every accepted fill.")
(defvar-local haz-status--file-hash nil
  "SHA-1 of the file contents the observation on screen was computed from.")

(defun haz-status--file-sha1 (file)
  "Return the SHA-1 of FILE's bytes, or nil if it cannot be read."
  (when (file-readable-p file)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (secure-hash 'sha1 (current-buffer)))))

(defun haz-status--file-changed-p ()
  "Return non-nil if the file differs from the one the observation used."
  (not (equal haz-status--file-hash
              (haz-status--file-sha1 haz-status--file))))

(defvar-local haz-status-after-render-hook nil
  "Hook run, in this buffer, after an observation is rendered.")

(defvar-keymap haz-status-mode-map
  :parent magit-section-mode-map
  "g" #'haz-status-refresh
  "f" #'haz-status-fill-hole
  "k" #'haz-status-discard
  "w" #'haz-status-write
  "$" #'haz-status-show-session
  "RET" #'haz-status-visit-hole
  "q" #'quit-window)

(define-derived-mode haz-status-mode magit-section-mode "Haz-Status"
  "Read-only status buffer for a Hazel program, over magit-section."
  :group 'haz
  (setq-local font-lock-defaults '(haz--font-lock t)))

(defun haz-status--buffer-name (file)
  "Return the status buffer name for FILE."
  (format "*haz-status: %s*" (file-name-nondirectory file)))

;;;###autoload
(defun haz-status ()
  "Open a status buffer for the visited .hz file."
  (interactive)
  (unless buffer-file-name (user-error "This buffer is not visiting a file"))
  (let ((file buffer-file-name))
    (with-current-buffer (get-buffer-create (haz-status--buffer-name file))
      (haz-status-mode)
      (setq haz-status--file file)
      (haz-status--load-sidecar)
      (haz-status-refresh)
      (pop-to-buffer (current-buffer)))))

(defun haz-status-refresh ()
  "Re-run the session, replaying this buffer's accepted operations."
  (interactive)
  (haz-status--run (append haz-status--accepted-ops nil)))

(defun haz-status--run (ops &optional submitted-step)
  "Run the session on OPS (a list of NDJSON op strings), asynchronously.
When OPS is empty a single look is sent.  SUBMITTED-STEP, if non-nil, is
the new fill_hole step that OPS ends with; `haz-status--finish' then
checks the replay and the step's fate instead of simply rendering."
  (unless haz-status--file (user-error "No Hazel file is attached to this buffer"))
  (when (process-live-p haz-status--process)
    (delete-process haz-status--process))
  (setq haz-status--refusal nil
        haz-status--replay-broken nil)
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert "Waiting for Hazel…\n"))
  (let* ((request (concat (mapconcat #'identity (or ops '("{\"op\":\"look\"}"))
                                     "\n")
                          "\n"))
         (ops-file (make-temp-file "haz-status-ops-" nil ".ndjson"
                                   (setq haz-status--last-request request)))
         (stderr (generate-new-buffer " *haz-status stderr*"))
         (status-buffer (current-buffer))
         (default-directory (or haz-hazel-directory default-directory))
         (process
          (make-process
           :name "haz-status"
           :buffer (generate-new-buffer " *haz-status out*")
           :command (append haz-hazel-command
                            (list "headless-session" haz-status--file ops-file))
           :stderr stderr
           :noquery t)))
    (process-put process 'status-buffer status-buffer)
    ;; Hazel reads the file when it starts; remember which contents it saw.
    (process-put process 'file-hash (haz-status--file-sha1 haz-status--file))
    (process-put process 'stderr-buffer stderr)
    (process-put process 'ops-file ops-file)
    (process-put process 'submitted-step submitted-step)
    (setq haz-status--process process)
    (set-process-sentinel
     process
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (haz-status--finish proc))))))

(defun haz-status--fill-step-json (ordinal code revision)
  "Return the fill_hole step for ORDINAL with CODE at REVISION as JSON."
  (json-serialize (list :op "step"
                        :expected_revision revision
                        :tool "fill_hole"
                        :args (list :hole ordinal :code code))))

(defun haz-status--store-step (step)
  "Return STEP (a JSON op string) with \"expected_revision\":\"next\".
Stored operations replay without depending on counting."
  (json-serialize
   (plist-put (json-parse-string step :object-type 'plist)
              :expected_revision "next")))

(defun haz-status--finish (process)
  "Render the result of the finished Hazel PROCESS in its status buffer."
  (let ((buffer (process-get process 'status-buffer))
        (stderr-buffer (process-get process 'stderr-buffer))
        (ops-file (process-get process 'ops-file))
        (exit (process-exit-status process)))
    ;; A run superseded by a later refresh (g pressed again) was killed on
    ;; purpose: it must not overwrite the newer run's display or clear its
    ;; process slot.
    (when (and (buffer-live-p buffer)
               (eq process (buffer-local-value 'haz-status--process buffer)))
      (with-current-buffer buffer
        (setq haz-status--file-hash (process-get process 'file-hash))
        (setq haz-status--process nil
              haz-status--last-response
              (when (buffer-live-p (process-buffer process))
                (with-current-buffer (process-buffer process)
                  (buffer-string))))
        (let ((inhibit-read-only t))
          (erase-buffer)
          (if (and (zerop exit) haz-status--last-response)
              (let* ((response haz-status--last-response)
                     (rows (with-temp-buffer
                             (insert response)
                             (haz-read-rows))))
                (if-let* ((row (car rows)))
                    (haz-status--finish-rows rows
                                             (process-get process 'submitted-step))
                  (insert "Hazel returned no observation rows.\n")))
            (insert (format "Hazel failed (exit status %s).\n\n" exit))
            (when (buffer-live-p stderr-buffer)
              (insert "stderr (tail):\n")
              (insert (haz-status--tail stderr-buffer 10) "\n"))))))
    (when (buffer-live-p (process-buffer process))
      (kill-buffer (process-buffer process)))
    (when (buffer-live-p stderr-buffer)
      (kill-buffer stderr-buffer))
    (when (and ops-file (file-exists-p ops-file))
      (delete-file ops-file))))

(defun haz-status--tail (buffer lines)
  "Return the last LINES lines of BUFFER as a string."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-max))
      (forward-line (- lines))
      (buffer-substring-no-properties (point) (point-max)))))

(defun haz-status--finish-rows (rows submitted-step)
  "Render ROWS of a finished run; SUBMITTED-STEP is the new step, if any.
With a step, the replayed accepted operations must reproduce the
on-screen revision before the step's fate is considered; a refusal
changes nothing and is shown until the next run."
  (if (not submitted-step)
      (haz-status--render-replay rows)
    (let* ((replay-rows (butlast rows))
           (replayed (car (last replay-rows)))
           (final (car (last rows))))
      (cond
       ((and replayed (/= (plist-get replayed :revision) haz-status--revision))
        (setq haz-status--refusal
              (cons "replay_conflict"
                    (format "replay does not reproduce revision %s (got %s)"
                            haz-status--revision (plist-get replayed :revision))))
        (haz-status--render haz-status--row))
       ((equal (plist-get final :status) "accepted")
        (setq haz-status--accepted-ops
              (append haz-status--accepted-ops
                      (list (haz-status--store-step submitted-step))))
        (haz-status--render final)
        (message "Hazel accepted: revision %s" (plist-get final :revision)))
       (t
        (setq haz-status--refusal
              (cons (format "%s" (plist-get final :code))
                    (format "%s" (plist-get final :message))))
        (haz-status--render haz-status--row))))))

(defun haz-status--render-replay (rows)
  "Render a replay of the accepted operations whose results are ROWS.
If Hazel refused a stored operation (the .hz file changed since it
was accepted), show the refusal and the last observation Hazel made,
rather than rendering the refusal row as if it were a program."
  (let ((refused (seq-find (lambda (row)
                             (equal (plist-get row :status) "refused"))
                           rows))
        (shown (seq-find (lambda (row) (plist-member row :program))
                         (reverse rows))))
    (when refused
      (setq haz-status--replay-broken t)
      (setq haz-status--refusal
            (cons (format "%s" (plist-get refused :code))
                  (format "a stored fill no longer applies (%s); k discards them"
                          (plist-get refused :message)))))
    (if shown
        (haz-status--render shown)
      (insert (format "Refused: %s — %s\nHazel made no observation.\n"
                      (car haz-status--refusal) (cdr haz-status--refusal))))))

(defun haz-status--render (row)
  "Render observation ROW (a plist from `haz-read-rows') in this buffer."
  (setq haz-status--row row
        haz-status--revision (plist-get row :revision))
  (magit-insert-section (haz-status)
    (when haz-status--refusal
      (insert (propertize (format "Refused: %s — %s\n"
                                  (car haz-status--refusal)
                                  (cdr haz-status--refusal))
                          'face 'haz-hole-face)))
    (magit-insert-section (program)
      (magit-insert-heading "Program")
      (haz-insert-projection row)
      (insert "\n"))
    (magit-insert-section (value)
      (magit-insert-heading "Value")
      (insert "  " (format "%s" (plist-get row :value)) "\n"))
    (let ((holes (append (plist-get row :holes) nil)))
      (magit-insert-section (holes)
        (magit-insert-heading (format "Holes (%d)" (length holes)))
        (dolist (hole holes)
          (magit-insert-section (haz-hole hole)
            (magit-insert-heading
             (format "Hole %d · %s · %d:%d · expected %s"
                     (plist-get hole :ordinal)
                     (plist-get hole :sort)
                     (plist-get hole :line)
                     (plist-get hole :column)
                     (or (plist-get hole :expected) "?")))
            (magit-insert-section (haz-hole-scope nil t)
              (magit-insert-heading "Scope")
              (if-let* ((scope (append (plist-get hole :scope) nil)))
                  (dolist (binding scope)
                    (insert (format "  %s : %s\n"
                                    (plist-get binding :name)
                                    (plist-get binding :type))))
                (insert "  (empty)\n")))))))
  (run-hooks 'haz-status-after-render-hook)))

(defun haz-status-visit-hole ()
  "Visit the source at the line and column of the hole section at point."
  (interactive)
  (let ((section (magit-current-section)))
    (unless (and section (eq (oref section type) 'haz-hole))
      (user-error "No hole at point"))
    (let ((hole (oref section value)))
      (pop-to-buffer (find-file-noselect haz-status--file))
      (goto-char (point-min))
      (forward-line (1- (plist-get hole :line)))
      (forward-char (1- (plist-get hole :column))))))

(defun haz-status-fill-hole (code)
  "Fill the hole at point through Hazel with CODE, without editing the file.
The step carries the revision of the observation on screen; a refusal is
shown in the buffer and changes nothing."
  (interactive
   (let* ((section (magit-current-section))
          (hole (and section (eq (oref section type) 'haz-hole)
                     (oref section value))))
     (unless hole (user-error "No hole at point"))
     (list (read-string (format "Fill hole %s (expects %s): "
                                (plist-get hole :ordinal)
                                (or (plist-get hole :expected) "?"))))))
  (let* ((section (magit-current-section))
         (hole (and section (eq (oref section type) 'haz-hole)
                    (oref section value))))
    (unless hole (user-error "No hole at point"))
    (unless haz-status--revision
      (user-error "No observation on screen yet"))
    ;; Ordinals belong to the observation; a replay against a file that has
    ;; changed since would apply this one to whatever hole now has it.
    (when (haz-status--file-changed-p)
      (user-error "%s changed since this observation; g refreshes"
                  (file-name-nondirectory haz-status--file)))
    (haz-status--run
     (append haz-status--accepted-ops
             (list (haz-status--fill-step-json (plist-get hole :ordinal)
                                               code
                                               haz-status--revision)))
     (haz-status--fill-step-json (plist-get hole :ordinal)
                                 code
                                 haz-status--revision))))

(defun haz-status-discard ()
  "Discard the accepted operations and refresh from the file, after asking."
  (interactive)
  (when (yes-or-no-p "Discard the accepted operations and re-read the file? ")
    (setq haz-status--accepted-ops nil)
    (haz-status-refresh)))

(defun haz-status--sidecar (file)
  "Return the tentative-fills file for FILE."
  (concat file ".ndjson"))

(defun haz-status--load-sidecar ()
  "Load tentatively saved fills for this buffer's file, if still valid.
The first line records the SHA-1 of the file the fills were accepted
against; if the file has changed since, the fills are not loaded."
  (let ((sidecar (haz-status--sidecar haz-status--file)))
    (when (file-readable-p sidecar)
      (let* ((lines (split-string (with-temp-buffer
                                    (insert-file-contents sidecar)
                                    (buffer-string))
                                  "\n" t))
             (meta (ignore-errors
                     (json-parse-string (car lines) :object-type 'plist))))
        (if (equal (plist-get meta :file_sha1)
                   (haz-status--file-sha1 haz-status--file))
            (setq haz-status--accepted-ops (cdr lines))
          (message "Not loading %s: %s has changed since those fills"
                   (file-name-nondirectory sidecar)
                   (file-name-nondirectory haz-status--file)))))))

(defun haz-status-write ()
  "Write the accepted fills, to the file or beside it.
See `haz-status-write-target'.  Refused when there is nothing to write,
when the file changed since the observation, or when the last run could
not replay every accepted fill."
  (interactive)
  (cond
   ((null haz-status--accepted-ops)
    (user-error "No accepted fills to write"))
   ((process-live-p haz-status--process)
    (user-error "Hazel is still running; wait for it"))
   (haz-status--replay-broken
    (user-error "Not every accepted fill applies to the file; k discards them"))
   ((haz-status--file-changed-p)
    (user-error "%s changed since this observation; g refreshes"
                (file-name-nondirectory haz-status--file))))
  (let ((file haz-status--file))
    (pcase haz-status-write-target
      ('ops
       ;; Read the buffer-local fills here: inside `with-temp-file' they
       ;; would be the temp buffer's (nil).
       (let ((ops haz-status--accepted-ops))
         (with-temp-file (haz-status--sidecar file)
           (insert (json-serialize
                    (list :haz "accepted-fills"
                          :file_sha1 (haz-status--file-sha1 file)))
                   "\n")
           (dolist (op ops) (insert op "\n"))))
       (message "Saved %d fill(s) beside %s; the file is unchanged"
                (length haz-status--accepted-ops)
                (file-name-nondirectory file)))
      (_
       (let ((program (plist-get haz-status--row :program))
             (final-newline (with-temp-buffer
                              (insert-file-contents file)
                              (and (> (buffer-size) 0)
                                   (eq (char-before (point-max)) ?\n)))))
         (unless (stringp program)
           (user-error "No program on screen to write"))
         (let ((coding-system-for-write 'utf-8-unix))
           (with-temp-file file
             (insert program (if final-newline "\n" "")))))
       (when (file-exists-p (haz-status--sidecar file))
         (delete-file (haz-status--sidecar file)))
       (setq haz-status--accepted-ops nil)
       (let ((visiting (find-buffer-visiting file)))
         (when (and visiting (not (buffer-modified-p visiting)))
           (with-current-buffer visiting
             (revert-buffer :ignore-auto :noconfirm :preserve-modes))))
       (message "Wrote Hazel's program to %s" (file-name-nondirectory file))
       (haz-status-refresh)))))

(defun haz-status-show-session ()
  "Show the raw NDJSON request and response of the last run, read-only."
  (interactive)
  (let ((request haz-status--last-request)
        (response haz-status--last-response)
        (name (format "%s session*" (buffer-name))))
    (with-current-buffer (get-buffer-create name)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "request:\n" (or request "(none)") "\nresponse:\n"
                (or response "(none)") "\n"))
      (special-mode)
      (pop-to-buffer (current-buffer))
      (current-buffer))))

(provide 'haz-status)
;;; haz-status.el ends here
