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
;;   g     refresh (run look again)
;;   TAB   toggle the section at point (magit-section)
;;   RET   on a hole, visit the source at the hole's line and column
;;   $     show the raw NDJSON request and response of the last run
;;   q     quit-window

;;; Code:

(require 'cl-lib)
(require 'haz)
(require 'magit-section)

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

(defvar-local haz-status--file nil
  "The .hz file this status buffer reports on.")
(defvar-local haz-status--process nil
  "The running Hazel CLI process for this buffer, if any.")
(defvar-local haz-status--last-request nil
  "The NDJSON request sent in the last run.")
(defvar-local haz-status--last-response nil
  "The raw stdout of the last run.")

(defvar-keymap haz-status-mode-map
  :parent magit-section-mode-map
  "g" #'haz-status-refresh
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
      (haz-status-refresh)
      (pop-to-buffer (current-buffer)))))

(defun haz-status-refresh ()
  "Run Hazel's headless session with a single look and render the result."
  (interactive)
  (unless haz-status--file (user-error "No Hazel file is attached to this buffer"))
  (when (process-live-p haz-status--process)
    (delete-process haz-status--process))
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert "Waiting for Hazel…\n"))
  (let* ((ops (make-temp-file "haz-status-ops-" nil ".ndjson"
                              (setq haz-status--last-request "{\"op\":\"look\"}\n")))
         (stderr (generate-new-buffer " *haz-status stderr*"))
         (status-buffer (current-buffer))
         (default-directory (or haz-hazel-directory default-directory))
         (process
          (make-process
           :name "haz-status"
           :buffer (generate-new-buffer " *haz-status out*")
           :command (append haz-hazel-command
                            (list "headless-session" haz-status--file ops))
           :stderr stderr
           :noquery t)))
    (process-put process 'status-buffer status-buffer)
    (process-put process 'stderr-buffer stderr)
    (process-put process 'ops-file ops)
    (setq haz-status--process process)
    (set-process-sentinel
     process
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (haz-status--finish proc))))))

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
                    (haz-status--render row)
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

(defun haz-status--render (row)
  "Render observation ROW (a plist from `haz-read-rows') in this buffer."
  (magit-insert-section (haz-status)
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
                (insert "  (empty)\n")))))))))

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
