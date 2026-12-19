;;; haz-transient.el --- Contextual dispatch menu for haz.el -*- lexical-binding: t; -*-

;; Author: Joseph Corneli
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `haz-dispatch' (C-c C-m) opens a Transient menu of the controls
;; available in the current Hazel buffer.  The menu is rebuilt on each
;; invocation from two sources:
;;
;; - built-in groups (Navigate, Query) with verbs conditioned on the
;;   buffer state, and
;; - the groups of the tunings named in the buffer-local `haz-tunings'
;;   list, each registered beforehand with `haz-define-tuning'.
;;
;; A key claimed by two sources in the same buffer is an error, raised
;; when the menu is built, naming both owners; nothing is silently
;; shadowed.

;;; Code:

(require 'cl-lib)
(require 'transient)

(declare-function haz-next-hole "haz" ())
(declare-function haz-previous-hole "haz" ())
(declare-function haz-open-nearby-log "haz" ())
(declare-function haz-query "haz" (question))
(declare-function haz--nearby-logs "haz" ())
(defvar haz--observation)

(defgroup haz-transient nil
  "Dispatch menu and tunings for Hazel buffers."
  :group 'haz
  :prefix "haz-")

(defvar haz-tuning-registry nil
  "Alist of (NAME . PROPS) for tunings registered with `haz-define-tuning'.
PROPS is a plist with :groups; see `haz-define-tuning'.")

(defvar-local haz-tunings nil
  "List of tuning names whose groups join this buffer's `haz-dispatch' menu.
A derived mode or a room sets this buffer-locally; each name must have
been registered with `haz-define-tuning'.")

(defvar haz--requested-tunings nil
  "Tunings dynamically requested for the menu being built, if any.
Bound by `haz-dispatch-with-tunings'; the initial setup stashes the
value in the prefix's scope so a Transient refresh keeps the same
tunings after the dynamic binding is gone.")

(defmacro haz-define-tuning (name &rest props)
  "Register a tuning named NAME (a symbol) with PROPS.
PROPS is a plist.  Its :groups entry is a list of (TITLE VERB ...)
groups, where each VERB is (KEY DESCRIPTION COMMAND [:if PREDICATE]).
A buffer enables a tuning by adding NAME to `haz-tunings'; its groups
then appear in that buffer's `haz-dispatch' menu."
  (declare (indent 1))
  (dolist (group (plist-get props :groups))
    (unless (and (consp group) (stringp (car group)))
      (error "A tuning group must be (TITLE VERB ...), got %S" group))
    (dolist (verb (cdr group))
      (unless (and (stringp (nth 0 verb)) (stringp (nth 1 verb)) (nth 2 verb))
        (error "A tuning verb must be (KEY DESCRIPTION COMMAND ...), got %S" verb))))
  `(progn
     (setf (alist-get ',name haz-tuning-registry) (list :groups ',(plist-get props :groups)))
     ',name))

(defun haz--builtin-groups ()
  "Return the built-in groups for the current buffer as (TITLE OWNER VERB...).
Built-ins exist only in buffers derived from `haz-mode'; a menu opened
elsewhere (for example by `haz-dispatch-with-tunings') shows tunings only."
  (when (derived-mode-p 'haz-mode)
    (append
     (list (list "Navigate" "the built-in Navigate group"
                 '("n" "next hole" haz-next-hole)
                 '("p" "previous hole" haz-previous-hole)
                 '("l" "open nearby log" haz-open-nearby-log
                   :if (lambda () (haz--nearby-logs)))))
     (when haz--observation
       (list (list "Query" "the built-in Query group"
                   '("r" "ask Reazon about the observation" haz-query)))))))

(defun haz--menu-tunings ()
  "Return the tuning names for the menu being built.
A dynamic request (`haz-dispatch-with-tunings') wins; on a Transient
refresh the request is recovered from the prefix's scope; otherwise the
buffer-local `haz-tunings' applies."
  (or haz--requested-tunings
      (and transient--prefix
           (eq (oref transient--prefix command) 'haz-dispatch)
           (plist-get (oref transient--prefix scope) :tunings))
      haz-tunings))

(defun haz--tuning-groups ()
  "Return the enabled tunings' groups as (TITLE OWNER VERB...) lists."
  (mapcan
   (lambda (name)
     (let ((entry (alist-get name haz-tuning-registry)))
       (unless entry
         (error "Buffer enables an unregistered Hazel tuning: %S" name))
       (mapcar (lambda (group)
                 (append (list (car group) (format "the `%s' tuning" name))
                         (cdr group)))
               (plist-get entry :groups))))
   (haz--menu-tunings)))

(defun haz--verb-spec (verb)
  "Translate a (KEY DESCRIPTION COMMAND [:if PREDICATE]) VERB to a suffix spec."
  (append (cl-subseq verb 0 3)
          (when-let* ((predicate (plist-get (nthcdr 3 verb) :if)))
            (list :if predicate))))

(defun haz--dispatch-groups ()
  "Build the Transient group specs for this buffer's Hazel menu.
Signal an error, naming both owners, if two sources claim one key."
  (let ((seen nil) (specs nil))
    (dolist (group (append (haz--builtin-groups) (haz--tuning-groups)))
      (let ((title (nth 0 group)) (owner (nth 1 group)) (children nil))
        (dolist (verb (nthcdr 2 group))
          (let ((key (nth 0 verb)))
            (when-let* ((previous (assoc key seen)))
              (error "Duplicate key \"%s\" in Hazel controls: used by both %s and %s"
                     key (cdr previous) owner))
            (push (cons key owner) seen)
            (push (haz--verb-spec verb) children)))
        (push (vconcat (list title) (nreverse children)) specs)))
    (nreverse specs)))

;;;###autoload (autoload 'haz-dispatch "haz-transient" nil t)
(transient-define-prefix haz-dispatch ()
  "Open the contextual controls for this buffer.
The menu is rebuilt from the built-in groups plus the groups of the
tunings enabled in `haz-tunings' each time it opens."
  [:class transient-columns
   :setup-children haz--dispatch-setup-children])

(defun haz--dispatch-setup-children (_children)
  "Return this buffer's Hazel groups as parsed Transient columns.
A dynamic tuning request is stashed in the prefix's scope so that a
later refresh rebuilds the same menu."
  (when (and haz--requested-tunings transient--prefix)
    (oset transient--prefix scope (list :tunings haz--requested-tunings)))
  (transient-parse-suffixes 'haz-dispatch (haz--dispatch-groups)))

;;;###autoload
(defun haz-dispatch-with-tunings (tunings)
  "Open `haz-dispatch' showing TUNINGS regardless of `haz-tunings'.
TUNINGS is a list of names registered with `haz-define-tuning'.  The
request is stored in the prefix's scope, so a Transient refresh keeps
showing the same tunings after this function returns."
  (let ((haz--requested-tunings tunings))
    (call-interactively #'haz-dispatch)))

(provide 'haz-transient)
;;; haz-transient.el ends here
