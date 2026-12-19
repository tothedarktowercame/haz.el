;;; haz.el --- Major mode for Hazel programs and projections -*- lexical-binding: t; -*-

;; Author: Joseph Corneli
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (reazon "0.1"))
;; Keywords: languages
;; URL: https://github.com/tothedarktowercame/haz.el
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `haz-mode' displays Hazel programs (https://hazel.org): source files
;; visited directly, and programs printed by Hazel's headless editor
;; ("projections").  Hazel stays the authority on edit validity, types,
;; holes and evaluation; this mode presents and navigates what Hazel
;; printed.  Highlighting is lexical, not based on a local AST.
;;
;; In this first release the mode is read-only.  Commands in a derived
;; mode may submit edits to Hazel; typing into the view never edits the
;; program.  Editable source support (indentation, comments, evaluation)
;; is planned; see README.md.
;;
;; Key bindings:
;;   M-n / M-p   next / previous visible hole marker
;;   C-c C-q     ask Reazon about the accepted observation (no edit)
;;   C-c C-m     contextual controls, when `haz-dispatch-function' is set

;;; Code:

(require 'cl-lib)
(require 'font-lock)

(defgroup haz nil
  "Hazel programs and structural editing projections."
  :group 'languages
  :prefix "haz-")

(defface haz-hole-face
  '((t :inherit warning :weight bold :underline t))
  "Face for explicit hole markers in Hazel's printed program.")

(defcustom haz-hole-glyph "🍔"
  "String displayed in place of each hole marker `¿'.
The default is a cheeseburger (\"I can haz cheeseburger?\"; also a
hamburger menu).  Choose `¿' to show the marker as Hazel prints it.
Only the display changes: the buffer text, what Hazel reads back and
hole positions stay `¿'."
  :type '(choice (const :tag "Cheeseburger" "🍔")
                 (const :tag "Hazel's own marker, no substitution" "¿")
                 (string :tag "Other string"))
  :group 'haz)

(defvar-local haz--observation nil
  "The accepted Hazel observation (a plist) shown in this buffer, if any.")
(defvar-local haz--projection-start nil)
(defvar-local haz--projection-end nil)
(defvar-local haz--source-only nil
  "Non-nil for generated plain source without an accepted observation.")
(defvar-local haz--candidate-fills nil
  "Declared candidate fills for this view: suggestions, not edits.")

(defvar-local haz-dispatch-function nil
  "Command that opens contextual controls for this buffer, or nil.
A derived mode or a room sets this; `haz-dispatch' calls it.")

;;;; NDJSON helpers for Hazel's headless editor protocol

(defun haz-file-bytes (path)
  "Return the exact bytes of PATH, for provenance checks."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(defun haz-read-rows ()
  "Read NDJSON response rows in the current buffer.
Lines that are not JSON objects (CLI startup diagnostics) are skipped."
  (goto-char (point-min))
  (let (rows)
    (while (re-search-forward "^{.*}$" nil t)
      (push (json-parse-string (match-string-no-properties 0)
                               :object-type 'plist :false-object :false)
            rows))
    (nreverse rows)))

;;;; Font lock

;; Match strings before individual words so a printed "¿" inside a
;; string is not a hole or a jump target.
(defconst haz--tokens
  (concat "\\(\"\\(?:[^\"\\\\]\\|\\\\.\\)*\"\\)"
          "\\|\\_<\\(" (regexp-opt '("let" "in" "fun" "if" "then" "else"
                                     "case" "end" "type"))
          "\\)\\_>"
          "\\|\\_<\\(" (regexp-opt '("true" "false")) "\\)\\_>"
          "\\|\\(¿\\)")
  "Lexical tokens: 1 string, 2 keyword, 3 constant, 4 hole marker.")

(defun haz--match-token (limit)
  "Find the next token before LIMIT inside the printed projection."
  (when (and haz--projection-start haz--projection-end
             (< (point) haz--projection-end)
             (< haz--projection-start limit))
    (goto-char (max (point) haz--projection-start))
    (let ((case-fold-search nil))
      (re-search-forward haz--tokens (min limit haz--projection-end) t))))

(defun haz--font-lock-match-token (limit)
  "Highlight a projection or plain Hazel source up to LIMIT."
  (if (and (not haz--projection-start)
           (or haz--source-only
               (and (derived-mode-p 'haz-mode) buffer-file-name)))
      (let ((case-fold-search nil))
        (re-search-forward haz--tokens limit t))
    (haz--match-token limit)))

(defconst haz--font-lock
  '((haz--font-lock-match-token
     (1 font-lock-string-face nil t)
     (2 font-lock-keyword-face nil t)
     (3 font-lock-constant-face nil t)
     (4 (haz--hole-face-spec) nil t))))

(defun haz--hole-face-spec ()
  "Face spec for a hole marker, with `haz-hole-glyph' as its display."
  (if (equal haz-hole-glyph "¿")
      'haz-hole-face
    `(face haz-hole-face display ,haz-hole-glyph)))

;;;; Mode

(defvar-keymap haz-mode-map
  "M-n" #'haz-next-hole
  "M-p" #'haz-previous-hole
  "C-c C-q" #'haz-query
  "C-c C-m" #'haz-dispatch)

;;;###autoload
(define-derived-mode haz-mode special-mode "Hazel"
  "Read-only major mode for Hazel projections and visited source files.

Highlighting is lexical, not based on a local AST.  In a generated
view, highlighting and hole jumps are restricted to the printed
projection.  Visiting a source file provides highlighting but no
accepted observation.  Commands in a derived mode may submit edits to
Hazel; typing directly into the view never edits the program.

\\{haz-mode-map}"
  :group 'haz
  (setq-local font-lock-defaults '(haz--font-lock t))
  (setq-local font-lock-extra-managed-props
              (cons 'display font-lock-extra-managed-props)))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.hz\\'" . haz-mode))

(defun haz-dispatch ()
  "Open the contextual controls for this buffer."
  (interactive)
  (unless haz-dispatch-function
    (user-error "No Hazel controls are defined for this buffer"))
  (call-interactively haz-dispatch-function))

;;;; Projections

(defun haz-clear-projection ()
  "Clear the projection metadata before a derived view redraws."
  (setq haz--observation nil
        haz--candidate-fills nil
        haz--projection-start nil
        haz--projection-end nil
        haz--source-only nil))

(defun haz-insert-source (program)
  "Insert PROGRAM with lexical highlighting and no structural observation."
  (haz-clear-projection)
  (setq haz--source-only t)
  (let ((start (point)))
    (insert program)
    (font-lock-flush start (point))))

(defun haz-insert-projection (observation &optional candidates)
  "Insert the printed program from OBSERVATION, with optional CANDIDATES.
OBSERVATION is a plist whose :program is Hazel's printed text.
CANDIDATES are declared suggestions for this view, not edits or verdicts."
  (setq haz--observation observation
        haz--source-only nil
        haz--candidate-fills candidates
        haz--projection-start (point))
  (insert (plist-get observation :program))
  (setq haz--projection-end (point))
  (font-lock-flush haz--projection-start haz--projection-end))

;;;; Hole navigation

(defun haz--hole-positions ()
  "Return positions of hole markers in the printed projection."
  (save-excursion
    (when haz--projection-start
      (goto-char haz--projection-start)
      (let (holes)
        (while (haz--match-token haz--projection-end)
          (when (match-beginning 4) (push (match-beginning 4) holes)))
        (nreverse holes)))))

(defun haz--jump-hole (direction)
  "Move to the next hole marker in DIRECTION (1 or -1), wrapping."
  (let* ((from (point)) (holes (haz--hole-positions))
         (target (cl-find-if (if (> direction 0) (lambda (p) (> p from))
                               (lambda (p) (< p from)))
                             (if (> direction 0) holes (reverse holes)))))
    (unless holes (user-error "No hole markers in the current projection"))
    (goto-char (or target (if (> direction 0) (car holes) (car (last holes)))))))

(defun haz-next-hole ()
  "Move to the next visible hole marker, wrapping at the end."
  (interactive)
  (haz--jump-hole 1))

(defun haz-previous-hole ()
  "Move to the previous visible hole marker, wrapping at the beginning."
  (interactive)
  (haz--jump-hole -1))

;;;; Reazon queries

(declare-function haz-reazon-query "haz-reazon" (question observation candidates))
(defvar haz-reazon-questions)

(defun haz-query (question)
  "Ask Reazon QUESTION about the accepted observation, without editing it.
Return the message shown."
  (interactive
   (progn
     (require 'haz-reazon)
     (list (completing-read "Ask Reazon about Hazel: " haz-reazon-questions nil t))))
  (unless haz--observation (user-error "No accepted Hazel projection to query"))
  (require 'haz-reazon)
  (let ((answers (haz-reazon-query question haz--observation haz--candidate-fills)))
    (message "Reazon · %s · r%s: %s"
             question (plist-get haz--observation :revision)
             (if answers
                 (if (equal question "fill suggestions")
                     (mapconcat (lambda (candidate)
                                  (format "%s ← %s [%s; not applied]"
                                          (nth 0 candidate) (nth 1 candidate) (nth 2 candidate)))
                                answers "; ")
                   (mapconcat #'identity answers ", "))
               "none"))))

;;;; Nearby operation logs

(defun haz--nearby-logs ()
  "Return readable sibling NDJSON files, without inferring a pairing."
  (when (and buffer-file-name (string-suffix-p ".hz" buffer-file-name))
    (let ((directory (file-name-directory buffer-file-name)))
      (when (file-accessible-directory-p directory)
        (cl-remove-if-not (lambda (file)
                            (and (file-regular-p file) (file-readable-p file)))
                          (directory-files directory t "\\.ndjson\\'"))))))

(defun haz-open-nearby-log ()
  "Visit a nearby NDJSON file read-only.  Do not run it or infer a pairing."
  (interactive)
  (let* ((logs (haz--nearby-logs))
         (file (cond
                ((null logs) (user-error "No readable .ndjson files beside this .hz file"))
                ((null (cdr logs)) (car logs))
                (t (let* ((names (mapcar #'file-name-nondirectory logs))
                          (name (completing-read "Inspect nearby NDJSON: " names nil t)))
                     (expand-file-name name (file-name-directory (car logs))))))))
    (find-file-read-only file)))

(provide 'haz)
;;; haz.el ends here
