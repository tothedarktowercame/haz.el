;;; haz-test.el --- Tests for haz.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -l test/haz-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'haz)

(ert-deftest haz-highlights-and-navigates-only-the-printed-program ()
  (with-temp-buffer
    (haz-mode)
    (let ((inhibit-read-only t))
      (insert "Summary says let and ¿\n")
      (haz-insert-projection '(:program "let x = \"¿\" in ¿ + ¿")))
    (font-lock-ensure)
    (should-not (get-text-property (point-min) 'face))
    (should (eq (get-text-property haz--projection-start 'face) 'font-lock-keyword-face))
    (let* ((holes (haz--hole-positions)) (first (car holes)) (second (cadr holes)))
      (should (= (length holes) 2))
      (should (eq (get-text-property first 'face) 'haz-hole-face))
      (goto-char (point-min))
      (call-interactively (key-binding (kbd "M-n")))
      (should (= (point) first))
      (call-interactively (key-binding (kbd "M-n")))
      (should (= (point) second))
      (call-interactively (key-binding (kbd "M-n")))
      (should (= (point) first))          ; wraps at the end
      (call-interactively (key-binding (kbd "M-p")))
      (should (= (point) second)))))      ; wraps at the beginning

(ert-deftest haz-selects-mode-for-hz-files ()
  (with-temp-buffer
    (setq buffer-file-name "/tmp/haz-auto-mode-test.hz")
    (set-auto-mode)
    (should (eq major-mode 'haz-mode))
    (should buffer-read-only)))

(ert-deftest haz-highlights-directly-visited-source-without-an-observation ()
  (with-temp-buffer
    (setq buffer-file-name "/tmp/haz-font-lock-test.hz")
    (insert "let x = \"¿\" in ¿")
    (haz-mode)
    (font-lock-ensure)
    (should buffer-read-only)
    (should (eq (get-text-property (point-min) 'face) 'font-lock-keyword-face))
    (goto-char (point-min))
    (search-forward "¿")
    (should (eq (get-text-property (1- (point)) 'face) 'font-lock-string-face))
    (search-forward "¿")
    (should (eq (get-text-property (1- (point)) 'face) 'haz-hole-face))
    (should-not haz--observation)
    (should-not (haz--hole-positions))))

(ert-deftest haz-dispatch-without-controls-is-a-user-error ()
  (with-temp-buffer
    (haz-mode)
    (should (eq (key-binding (kbd "C-c C-m")) #'haz-dispatch))
    (should-error (haz-dispatch) :type 'user-error)
    (let (called)
      (setq haz-dispatch-function (lambda () (interactive) (setq called t)))
      (haz-dispatch)
      (should called))))

(ert-deftest haz-read-rows-skips-non-json-lines ()
  (with-temp-buffer
    (insert "starting hazel...\n{\"revision\":0,\"ok\":true}\nnoise\n{\"ok\":false}\n")
    (should (equal (haz-read-rows)
                   '((:revision 0 :ok t) (:ok :false))))))

(ert-deftest haz-opens-nearby-log-read-only-and-chooses-between-variants ()
  (let* ((directory (make-temp-file "haz-log-test-" t))
         (fill (expand-file-name "fill.ndjson" directory))
         (variant (expand-file-name "variant.ndjson" directory)))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (setq buffer-file-name (expand-file-name "source.hz" directory))
            (haz-mode)
            (should-error (haz-open-nearby-log) :type 'user-error)
            (make-directory (expand-file-name "not-a-file.ndjson" directory))
            (write-region "{\"op\":\"look\"}\n" nil fill)
            (save-current-buffer
              (haz-open-nearby-log)
              (should (equal buffer-file-name fill))
              (should buffer-read-only)
              (should (equal (buffer-string) "{\"op\":\"look\"}\n")))
            (write-region "{\"op\":\"snapshot\"}\n" nil variant)
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt names &rest _)
                         (should (equal names '("fill.ndjson" "variant.ndjson")))
                         "variant.ndjson")))
              (haz-open-nearby-log)
              (should (equal buffer-file-name variant))
              (should buffer-read-only))))
      (dolist (file (list fill variant))
        (when-let* ((buffer (get-file-buffer file)))
          (kill-buffer buffer)))
      (delete-directory directory t))))

;;;; Hole glyph

(ert-deftest haz-hole-glyph-changes-display-not-text ()
  (with-temp-buffer
    (haz-mode)
    (let ((inhibit-read-only t))
      (haz-insert-projection '(:program "let x = \"¿\" in ¿")))
    (font-lock-ensure)
    (let* ((holes (haz--hole-positions)) (hole (car holes)))
      (should (= (length holes) 1))
      (should (equal (get-text-property hole 'display) "🍔"))
      (should (eq (get-text-property hole 'face) 'haz-hole-face))
      (should (equal (buffer-substring-no-properties hole (1+ hole)) "¿"))
      ;; A ¿ inside a string literal is not a hole and keeps its glyph.
      (let ((in-string (+ 2 (string-match "\"¿" (buffer-string)))))
        (should (equal (buffer-substring-no-properties in-string (1+ in-string)) "¿"))
        (should-not (get-text-property in-string 'display)))
      ;; Vegan option: no display substitution, and switching back
      ;; removes the earlier one.
      (setq-local haz-hole-glyph "¿")
      (font-lock-flush) (font-lock-ensure)
      (should-not (get-text-property hole 'display))
      (should (eq (get-text-property hole 'face) 'haz-hole-face))
      (should (equal (plist-get haz--observation :program)
                     "let x = \"¿\" in ¿")))))

;;;; Reazon

(require 'haz-reazon)

(ert-deftest haz-reazon-distinguishes-named-holes-from-open-status ()
  (should (equal (haz-reazon-query "named holes" '(:open ["a" "b"]) nil)
                 '("a" "b")))
  ;; A nested hole: nothing fillable by name, but the program is still open.
  (should-not (haz-reazon-query "named holes" '(:open [] :open_holes t) nil))
  (should (equal (haz-reazon-query "open-hole status" '(:open [] :open_holes t) nil)
                 '("open holes")))
  (should (equal (haz-reazon-query "open-hole status" '(:open [] :open_holes :false) nil)
                 '("no open holes")))
  (should-error (haz-reazon-query "bogus" '(:open []) nil) :type 'user-error))

(ert-deftest haz-query-is-advisory-and-needs-an-observation ()
  (with-temp-buffer
    (haz-mode)
    (should (eq (key-binding (kbd "C-c C-q")) #'haz-query))
    (should-error (haz-query "named holes") :type 'user-error)
    (let ((candidate '("x" "\"cert\"" "declared")))
      (let ((inhibit-read-only t))
        (haz-insert-projection '(:program "let x = ¿ in x" :revision 0
                                 :open ["x"] :open_holes t)
                               (list candidate)))
      (let ((before (buffer-string)) (observation haz--observation))
        (should (string-match-p "r0: x ← \"cert\" \\[declared; not applied\\]"
                                (haz-query "fill suggestions")))
        (should (equal before (buffer-string)))
        (should (eq observation haz--observation)))
      ;; Once Hazel reports the program closed, no suggestion is offered.
      (let ((inhibit-read-only t))
        (erase-buffer)
        (haz-insert-projection '(:program "let x = \"cert\" in x" :revision 1
                                 :open [] :open_holes :false)
                               (list candidate)))
      (should (string-match-p "r1: none" (haz-query "fill suggestions")))
      (should (string-match-p "r1: no open holes" (haz-query "open-hole status"))))))

(provide 'haz-test)
;;; haz-test.el ends here
