;;; haz-transient-test.el --- Tests for haz-transient.el -*- lexical-binding: t; -*-

;;; Commentary:

;; Run from the repository root:
;;   emacs -Q --batch -L . -L <reazon-dir> -l test/haz-transient-test.el \
;;     -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'transient)
(require 'haz)

(defun haz-transient-test--keys (groups)
  "Return the list of verb keys offered by Transient group specs GROUPS."
  (mapcan (lambda (group) (mapcar #'car (cdr (append group nil)))) groups))

(defmacro haz-transient-test--with-tuning (name groups &rest body)
  "Register NAME with GROUPS, run BODY, then unregister NAME."
  (declare (indent 2))
  `(let ((haz-tuning-registry (copy-alist haz-tuning-registry)))
     (setf (alist-get ',name haz-tuning-registry) (list :groups ,groups))
     ,@body))

(ert-deftest haz-dispatch-offers-built-ins-only-without-tunings ()
  (with-temp-buffer
    (haz-mode)
    (let ((keys (haz-transient-test--keys (haz--dispatch-groups))))
      (should (equal keys '("n" "p" "l"))))
    (let ((inhibit-read-only t))
      (haz-insert-projection '(:program "let x = ¿ in x" :revision 0)))
    (let ((keys (haz-transient-test--keys (haz--dispatch-groups))))
      (should (member "r" keys))
      (should (equal (cl-set-difference keys '("n" "p" "l") :test #'equal) '("r"))))))

(ert-deftest haz-dispatch-tuning-groups-are-buffer-local ()
  (haz-transient-test--with-tuning haz-test-tuning
      '(("Room" ("x" "room action" ignore)))
    (with-temp-buffer
      (haz-mode)
      (setq haz-tunings '(haz-test-tuning))
      (let ((groups (haz--dispatch-groups)))
        (should (member "x" (haz-transient-test--keys groups)))
        (should (member "Room" (mapcar (lambda (g) (aref g 0)) groups))))
      (with-temp-buffer
        (haz-mode)
        (should-not (member "x" (haz-transient-test--keys (haz--dispatch-groups))))))
    (with-temp-buffer
      (haz-mode)
      (setq haz-tunings '(haz-test-no-such-tuning))
      (should-error (haz--dispatch-groups)))))

(ert-deftest haz-dispatch-drops-verbs-whose-predicate-is-false ()
  (with-temp-buffer
    (haz-mode)
    ;; No .hz buffer-file-name: the built-in `l' verb's :if is false.
    (call-interactively #'haz-dispatch)
    (unwind-protect
        (let ((suffix (cl-find-if
                       (lambda (object)
                         (and (transient-suffix-p object)
                              (equal (oref object key) "l")))
                       transient--suffixes)))
          (should suffix)
          ;; Transient refuses an inactive suffix in its pre-command hook,
          ;; not by unbinding the key, so the inactive flag is what to check.
          (should (oref suffix inactive)))
      (transient--do-exit))))

(ert-deftest haz-dispatch-rejects-a-key-claimed-by-two-owners ()
  (haz-transient-test--with-tuning haz-test-shadowing-tuning
      '(("Room" ("n" "shadows built-in next hole" ignore)))
    (with-temp-buffer
      (haz-mode)
      (setq haz-tunings '(haz-test-shadowing-tuning))
      (let ((err (should-error (haz--dispatch-groups))))
        (should (string-match-p "Duplicate key \"n\"" (cadr err)))
        (should (string-match-p "built-in Navigate group" (cadr err)))
        (should (string-match-p "haz-test-shadowing-tuning" (cadr err))))))
  (haz-transient-test--with-tuning haz-test-shadowing-a
      '(("A" ("z" "first" ignore)))
    (haz-transient-test--with-tuning haz-test-shadowing-b
        '(("B" ("z" "second" ignore)))
      (with-temp-buffer
        (haz-mode)
        (setq haz-tunings '(haz-test-shadowing-a haz-test-shadowing-b))
        (let ((err (should-error (haz--dispatch-groups))))
          (should (string-match-p "haz-test-shadowing-a" (cadr err)))
          (should (string-match-p "haz-test-shadowing-b" (cadr err))))))))

(ert-deftest haz-dispatch-invokes-a-tuning-verb-by-key ()
  (let (ran)
    (haz-transient-test--with-tuning haz-test-runnable-tuning
        `(("Room" ("x" "run it" ,(lambda () (interactive) (setq ran t)))))
      (with-temp-buffer
        (haz-mode)
        (setq haz-tunings '(haz-test-runnable-tuning))
        (call-interactively #'haz-dispatch)
        (unwind-protect
            (let ((suffix (cl-find-if
                           (lambda (object)
                             (and (transient-suffix-p object)
                                  (equal (oref object key) "x")))
                           transient--suffixes)))
              (should suffix)
              (should-not (oref suffix inapt))
              ;; Press the key: resolve it through the menu's own keymap.
              (let ((command (lookup-key transient--transient-map "x")))
                (should (commandp command))
                (call-interactively command))
              (should ran))
          (transient--do-exit))))))

(ert-deftest haz-dispatch-has-no-built-ins-outside-haz-mode ()
  (haz-transient-test--with-tuning haz-test-outside-tuning
      '(("Room" ("x" "room action" ignore)))
    (with-temp-buffer
      ;; fundamental-mode: no Navigate/Query, tunings still available.
      (should-not (haz--dispatch-groups))
      (setq haz-tunings '(haz-test-outside-tuning))
      (should (equal (haz-transient-test--keys (haz--dispatch-groups)) '("x"))))))

(ert-deftest haz-dispatch-with-tunings-survives-refresh-and-runs-verbs ()
  (let (ran)
    (haz-transient-test--with-tuning haz-test-explicit-tuning
        `(("Room" ("x" "run it" ,(lambda () (interactive) (setq ran t)))))
      (with-temp-buffer
        ;; fundamental-mode, no haz-tunings: the request alone governs.
        (haz-dispatch-with-tunings '(haz-test-explicit-tuning))
        (unwind-protect
            (progn
              (should-not (cl-find-if
                           (lambda (object)
                             (and (transient-suffix-p object)
                                  (member (oref object key) '("n" "p" "l" "r"))))
                           transient--suffixes))
              ;; Refresh after the dynamic binding is gone: same menu.
              (transient--refresh-transient)
              (let ((command (lookup-key transient--transient-map "x")))
                (should (commandp command))
                (call-interactively command))
              (should ran)
              (should (equal (plist-get (oref transient--prefix scope) :tunings)
                          '(haz-test-explicit-tuning))))
          (transient--do-exit))))))

(provide 'haz-transient-test)
;;; haz-transient-test.el ends here
