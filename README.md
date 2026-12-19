# haz.el

An Emacs major mode for [Hazel](https://hazel.org) programs.

Hazel is a live functional language with typed holes, edited structurally.
`haz.el` presents Hazel source and the programs Hazel's headless editor prints
("projections"). Hazel remains the authority on edit validity, types, holes and
evaluation; Emacs shows and navigates what Hazel printed.

## Status

0.1.0, read-only. Visiting a `.hz` file gives highlighting and a read-only
buffer. In a generated view, highlighting and hole jumps are confined to the
printed projection.

The package is lint-clean (package-lint with `package-lint-main-file` set to
haz.el; checkdoc). The intended MELPA recipe is `recipes/haz` (not submitted);
it ships the tutorial lessons with the package.

| Key | Command |
|---|---|
| `M-n` / `M-p` | next / previous visible hole marker (`¿`), wrapping |
| `C-c C-q` | ask Reazon (miniKanren) about the accepted observation: open-hole status, named holes, declared fill suggestions; never edits |
| `C-c C-m` | open the contextual controls menu (`haz-dispatch`, a Transient): built-in Navigate and Query groups plus the groups of any tunings enabled in the buffer |
| `M-x haz-status` | open a magit-style status buffer for the visited `.hz` file |

`haz-status` runs Hazel's headless session asynchronously with a single
`{"op":"look"}` and renders the observation in read-only magit-section
sections: the printed Program (highlighted), the Value, and one collapsible
section per hole with its sort, line:column, expected type and scope. Inside
the status buffer: `g` refreshes, `TAB` toggles a section, `RET` on a hole
visits the source at that line and column, `f` on a hole prompts for code and
fills it through Hazel (the accepted observation is shown; a refusal is shown
and changes nothing), `w` writes the accepted fills, `k` discards them after
confirmation, `$` shows the raw NDJSON request and response, `q` quits. The
CLI command and directory are customizable via `haz-hazel-command` and
`haz-hazel-directory`.

Accepted fills stay in the status buffer until you write them, like staged
changes in magit. By default `w` writes Hazel's program to the `.hz` file
(Hazel keeps your comments and layout) and refreshes from it. Set
`haz-status-write-target` to `ops` for a tentative mode: the `.hz` file is
left alone and the fills are saved beside it as `FILE.hz.ndjson`, which the
next `M-x haz-status` on that file replays, unless the file has changed
since. `w` and `f` are refused when the file changed after the observation on
screen (`g` refreshes), because a hole's ordinal belongs to the observation
it was read from.

Numbering: hole ordinals count from 0, in the order Hazel lists the holes
(a hole's `ordinal` in the observation, sent as `hole` in a `fill_hole`
step), while lines and columns count from 1,
as in Emacs's mode line. The status buffer shows both as Hazel sends them.

Library functions for derived modes: `haz-insert-projection`,
`haz-insert-source`, `haz-clear-projection`, `haz-read-rows` (NDJSON replies
from Hazel's headless CLI), `haz-open-nearby-log`. A derived mode or a room
extends `haz-dispatch` by registering a tuning with `haz-define-tuning`
(`(TITLE VERB...)` groups, each verb `(KEY DESCRIPTION COMMAND [:if
PREDICATE])`) and adding its name to the buffer-local `haz-tunings` list. A
key claimed by two sources in one buffer is an error when the menu is built,
naming both owners.


## Hole glyph

Hazel prints an unfilled hole as `¿`. By default haz.el *displays* each hole
marker as 🍔: I can haz cheeseburger?, and a hamburger menu of things that could
go there. The buffer text stays `¿`, so hole positions and what Hazel reads back
are unchanged. For Hazel's own marker:

    (setq haz-hole-glyph "¿")

or `M-x customize-option RET haz-hole-glyph`. Any other string works too.

## Tutorial

`M-x haz-tutorial` picks one of the lessons in `tutorial/` (each models one
rule of haz.el as a Hazel program with holes), writes its runnable program to
a scratch file — the shipped `.hzt` is never edited — and shows the prompt in
a side window. Fill holes with `RET` → `f` on a 🍔 marker, write the accepted
fills with `w` in the status buffer, then `C-c C-c` (`haz-tutorial-check`)
runs `hazel test --verbose` asynchronously and shows each test as PASS / FAIL
/ INDET. `C-c C-s` shows the solution after confirmation. See
tutorial/README.md.

## Planned

Features expected of an ML-family mode such as tuareg or reason-mode, adapted
to Hazel:

1. An editable `haz-mode` for source, with the current viewer as
   `haz-view-mode`; syntax table, `# … #` comments, full keyword set
   (`test`, `typfun`, `rec`, `fix`, `module`, …) and all hole forms
   (`?`, `?e`, `?t`, `?p`, `?tp`, `¿`).
2. SMIE indentation and motion (`let … in`, `case | p => e end`, `test … end`).
3. imenu, which-function, defun navigation.
4. Evaluate the buffer through Hazel's headless CLI; `next-error`; flymake.
5. Type at point, eldoc and formatting, if the CLI exposes them.

Hazel-specific: a list of holes with expected types, and filling a named hole
through Hazel with a revision check, so that a stale edit is refused rather
than applied.

## Tests

Needs [reazon](https://github.com/nickdrozd/reazon) on the load path.

    emacs -Q --batch -L . -L <reazon-dir> -l test/haz-test.el -f ert-run-tests-batch-and-exit

The other suites (`test/haz-*-test.el`) also need `transient` and
`magit-section`. Tests that drive the real Hazel CLI expect a Hazel checkout
with the headless session built, at `~/worktrees/hazel/hole-info` or wherever
`HAZ_TEST_HAZEL_DIR` points; without one they are skipped.

## Licence

MIT, the same as Hazel. See `LICENSE`.
