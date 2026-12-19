;;; haz-reazon.el --- Reazon queries over Hazel observations -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Relational queries (miniKanren, via the reazon package) over the
;; observation Hazel returned.  A query reads the observation and the
;; view's declared candidate fills.  No query calls Hazel, changes a
;; revision, or checks a proposed fill: a suggestion is not an edit.

;;; Code:

(require 'reazon)

(defconst haz-reazon-questions
  '("open-hole status" "named holes" "fill suggestions")
  "Questions `haz-reazon-query' answers.")

(reazon-defrel haz-reazon--membero (item items)
  "Relate ITEM to an element of the finite list ITEMS."
  (reazon-fresh (head tail)
    (reazon-conso head tail items)
    (reazon-conde
     ((reazon-== head item))
     ((haz-reazon--membero item tail)))))

(reazon-defrel haz-reazon--suggestiono (open candidates suggestion)
  "A declared SUGGESTION is available only when the observation is OPEN.
CANDIDATES is the list of declared fills."
  (reazon-== open t)
  (haz-reazon--membero suggestion candidates))

(defun haz-reazon-query (question observation candidates)
  "Run QUESTION over OBSERVATION and its declared CANDIDATES.
QUESTION is one of `haz-reazon-questions'.  Return a list of answers."
  (let ((open (plist-get observation :open_holes))
        (names (append (plist-get observation :open) nil)))
    (pcase question
      ("open-hole status"
       (reazon-run* q
         (reazon-conde ((reazon-== open t) (reazon-== q "open holes"))
                       ((reazon-== open :false) (reazon-== q "no open holes")))))
      ("named holes" (reazon-run* q (haz-reazon--membero q names)))
      ("fill suggestions" (reazon-run* q (haz-reazon--suggestiono open candidates q)))
      (_ (user-error "Unknown Reazon question: %s" question)))))

(provide 'haz-reazon)
;;; haz-reazon.el ends here
