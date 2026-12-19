;;; haz-hole.el --- Per-hole menu for haz-mode buffers -*- lexical-binding: t; -*-

;; Author: Joseph Corneli
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; RET or mouse-1 on a hole marker (the ¿ that font-lock shows as
;; `haz-hole-glyph') opens `haz-dispatch' with the `hole' tuning:
;; fill the hole through Hazel's status buffer, show it there, or ask
;; Reazon.  The hole is identified by the 1-based line:column of the ¿,
;; which is what Hazel's `holes' list reports.

;;; Code:

(require 'cl-lib)
(require 'haz-transient)
(require 'magit-section)

(declare-function haz-status "haz-status" ())
(declare-function haz-status-mode "haz-status" ())
(declare-function haz-status-refresh "haz-status" ())
(declare-function haz-status-fill-hole "haz-status" (code))
(declare-function haz-status--buffer-name "haz-status" (file))
(declare-function haz-query "haz" (question))
(defvar haz-status--file)
(defvar haz-status--row)
(defvar haz-status--process)
(defvar haz-status-after-render-hook)
(defvar haz-status--accepted-ops)
(declare-function haz-status--file-changed-p "haz-status" ())
(defvar haz--observation)
(defvar haz-reazon-questions)
(defvar magit-root-section)

(defvar-local haz--hole-requested nil
  "Hole identity (:line :column) dynamically bound for the hole menu.")

(defun haz-hole--hole-face-p (face)
  "Return non-nil if FACE is `haz-hole-face' or an alias of it.
Buffers built on haz-mode under another name (futon3c's rooms) keep
their own face symbol as a `face-alias' of `haz-hole-face'."
  (let ((seen nil))
    (while (and (symbolp face) face (not (eq face 'haz-hole-face))
                (not (memq face seen)))
      (push face seen)
      (setq face (get face 'face-alias)))
    (eq face 'haz-hole-face)))

(defun haz-hole--at-point ()
  "Return (:line L :column C) when point is on a hole marker, else nil.
A ¿ inside a string literal has the string face, not `haz-hole-face',
so it is not a hole here — matching what Hazel reports."
  (when (and (eq (char-after) ?¿)
             (haz-hole--hole-face-p (get-text-property (point) 'face)))
    ;; Count characters, not columns: the display glyph (🍔, width 2)
    ;; would skew `current-column' past the first marker on a line.
    (list :line (line-number-at-pos)
          :column (1+ (- (point) (line-beginning-position))))))

(defun haz-hole--current ()
  "Return the identity of the hole this menu is for.
The hole at point wins over the prefix's scope: in batch Emacs the
post-command cleanup that clears `transient--prefix' never runs, so a
stale scope must not leak between invocations."
  (or haz--hole-requested
      (haz-hole--at-point)
      (and transient--prefix
           (eq (oref transient--prefix command) 'haz-dispatch)
           (plist-get (oref transient--prefix scope) :hole))))

(haz-define-tuning hole
  :groups
  (("Hole"
    ;; Both work through the status buffer of the visited .hz file, so
    ;; they are offered only in buffers visiting one.
    ("f" "Fill through Hazel" haz-hole-fill
     :if (lambda () buffer-file-name))
    ("s" "Show in status" haz-hole-show-in-status
     :if (lambda () buffer-file-name))
    ("q" "Ask Reazon" haz-hole-query
     :if (lambda () haz--observation)))))

;;;###autoload
(defun haz-hole-dispatch ()
  "Open the menu for the hole marker at point.
Bound on hole markers via the `keymap' text property (see
`haz--hole-face-spec'), so RET elsewhere keeps its other bindings."
  (interactive)
  (when (mouse-event-p last-input-event)
    (posn-set-point (event-start last-input-event)))
  (let ((hole (haz-hole--at-point)))
    (unless hole (user-error "No hole at point"))
    (let ((haz--hole-requested hole))
      (haz-dispatch-with-tunings '(hole)))
    ;; Stash the hole identity in the prefix's scope, like the tuning
    ;; request, so a Transient refresh rebuilds the menu for the same hole.
    (when (and transient--prefix
               (eq (oref transient--prefix command) 'haz-dispatch))
      (oset transient--prefix scope
            (plist-put (oref transient--prefix scope) :hole hole)))))

;;;; Status buffer cooperation

(defun haz-hole--status-buffer (file)
  "Return the status buffer for FILE, creating it without running Hazel."
  (or (get-buffer (haz-status--buffer-name file))
      (with-current-buffer (get-buffer-create (haz-status--buffer-name file))
        (haz-status-mode)
        (setq haz-status--file file)
        (current-buffer))))

(defun haz-hole--with-status-observation (file fn)
  "Open the status buffer for FILE and call FN there with an observation.
FN runs immediately if the buffer already shows one, else once the
next render lands; no `accept-process-output' loop, so Emacs never blocks."
  (let ((buffer (haz-hole--status-buffer file)))
    (with-current-buffer buffer
      (let ((hook-fn (gensym "haz-hole-status-")))
        (fset hook-fn (lambda ()
                        (remove-hook 'haz-status-after-render-hook hook-fn t)
                        (funcall fn)))
        (cond
         ;; Accepted fills live only in the status buffer, so this file's
         ;; hole positions no longer describe Hazel's program.
         (haz-status--accepted-ops
          (message "%d accepted fill(s) are in the status buffer; \
fill from there, w writes them, k discards them"
                   (length haz-status--accepted-ops)))
         ((and haz-status--row (not (haz-status--file-changed-p)))
          (funcall hook-fn))
         (t
          (add-hook 'haz-status-after-render-hook hook-fn nil t)
          (haz-status-refresh)))))
    (pop-to-buffer buffer)))

(defun haz-hole--find-in-observation (hole row)
  "Return the entry of ROW's holes list at HOLE's line:column, or nil."
  (cl-find-if (lambda (entry)
                (and (= (plist-get entry :line) (plist-get hole :line))
                     (= (plist-get entry :column) (plist-get hole :column))))
              (append (plist-get row :holes) nil)))

(defun haz-hole--hole-sections ()
  "Return the hole sections of the current status buffer."
  (let (found)
    (cl-labels ((walk (section)
                  (when (eq (oref section type) 'haz-hole)
                    (push section found))
                  (mapc #'walk (oref section children))))
      (when magit-root-section (walk magit-root-section)))
    (nreverse found)))

(defun haz-hole--expected-type (hole file)
  "Return HOLE's expected type if FILE's status buffer has an observation.
Never starts a Hazel run just to answer this."
  (let* ((buffer (get-buffer (haz-status--buffer-name file)))
         (row (and buffer (buffer-local-value 'haz-status--row buffer)))
         (match (and row (haz-hole--find-in-observation hole row))))
    (and match (plist-get match :expected))))

(defun haz-hole-fill (code)
  "Fill the menu's hole through Hazel with CODE.
Opens or reuses the file's status buffer; once its observation is
rendered, fills the hole whose line:column matches."
  (interactive
   (let* ((hole (haz-hole--current))
          (expected (and hole buffer-file-name
                         (haz-hole--expected-type hole buffer-file-name))))
     (unless buffer-file-name
       (user-error "This buffer is not visiting a .hz file"))
     (unless hole (user-error "No hole here"))
     (list (read-string (format "Fill hole at %d:%d%s: "
                                (plist-get hole :line) (plist-get hole :column)
                                (if expected
                                    (format " (expects %s)" expected)
                                  ""))))))
  (let ((hole (haz-hole--current))
        (file buffer-file-name))
    (unless file (user-error "This buffer is not visiting a .hz file"))
    (unless hole (user-error "No hole here"))
    (haz-hole--with-status-observation
     file
     (lambda ()
       (let ((match (haz-hole--find-in-observation hole haz-status--row)))
         (if (not match)
             (message "No hole at %d:%d in Hazel's observation"
                      (plist-get hole :line) (plist-get hole :column))
           (goto-char (oref (cl-find-if
                             (lambda (section)
                               (= (plist-get (oref section value) :ordinal)
                                  (plist-get match :ordinal)))
                             (haz-hole--hole-sections))
                            start))
           (haz-status-fill-hole code)))))))

(defun haz-hole-show-in-status ()
  "Open the file's status buffer with point on the menu's hole section."
  (interactive)
  (let ((hole (haz-hole--current))
        (file buffer-file-name))
    (unless file (user-error "This buffer is not visiting a .hz file"))
    (unless hole (user-error "No hole here"))
    (haz-hole--with-status-observation
     file
     (lambda ()
       (let ((match (haz-hole--find-in-observation hole haz-status--row)))
         (if (not match)
             (message "No hole at %d:%d in Hazel's observation"
                      (plist-get hole :line) (plist-get hole :column))
           (goto-char (oref (cl-find-if
                             (lambda (section)
                               (= (plist-get (oref section value) :ordinal)
                                  (plist-get match :ordinal)))
                             (haz-hole--hole-sections))
                            start))))))))

(defun haz-hole-query (question)
  "Ask Reazon QUESTION about the accepted observation, from the hole menu."
  (interactive
   (progn
     (require 'haz-reazon)
     (list (completing-read "Ask Reazon about Hazel: " haz-reazon-questions nil t))))
  (haz-query question))

(provide 'haz-hole)
;;; haz-hole.el ends here
