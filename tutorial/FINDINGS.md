# haz-tutorial lesson 2 — findings (E-hazel-mode, 2026-12-19)

Discovery packet: one lesson, `02-revisions.hzt`, in Hazel's `.hzt`
tutorial format, and what Hazel's tooling does with it. Environment:
`/home/joe/worktrees/hazel/hole-info` (built CLI via `./hazel --built`;
not rebuilt, not edited).

## 1. Does `./hazel --built test` report INDET on @code and PASS on @solution?

Yes. Extracting the shipped file's sections (code or solution, then
the `@test` block, so the tests are in scope of `step`) and running
`./hazel --built test --verbose` on each:

- `@code` (hole open): `Test Results: All tests indeterminate` — all
  three tests `INDET`.
- `@solution`: `Test Results: All tests passing!` — all three tests
  `PASS`.

Note: Hazel's `==` does not decide equality of constructors carrying
data, so `test step(...) == Accepted((1, "cert-id")) end` stays INDET
even with the solution filled. The lesson therefore tests through
`case` patterns (`| Accepted((1, "\"cert-id\"")) => true | _ => false`),
which evaluate. Equality on the nullary `Refused` does evaluate.

## 2. Does tutorial-verify / tutorial-decode accept a lesson file outside hazel-programs/tutorial?

No. Both operate only on the compiled-in slide list
`Web.TutorialSettings.lessons` (see `src/CLI/TutorialDecode.re`:
`verify` and `decode` fold over that list; the optional argument to
`tutorial-decode` is a title *substring* filter, not a path). Verified:

- `./hazel --built tutorial-verify` → `57/57 slides round-trip cleanly
  (0 mismatched)`, exit 0.
- `./hazel --built tutorial-decode /tmp/hs2/code.hz` → prints nothing,
  exit 0 (the path was matched as a title substring and matched no
  slide).

So an external `.hzt` like this one cannot be checked by those
commands; only extraction to `.hz` plus `./hazel --built test` (as in
question 1) exercises a lesson that is not compiled in.

## 3. What does the web Tutorial mode need to load an extra lesson?

Compilation. `src/tutorialslides/Slides.re` embeds every lesson at
compile time with `ppx_blob` (`[%blob "01-holes.hzt"]`), and
`Web.TutorialText` parses that embedded list at startup
(`TutorialText.all`). There is no runtime loading path. Per the
comment in `Slides.re`: "Adding a slide = add the file and a line
here." So shipping this lesson in Hazel's web Tutorial mode would mean
committing it under `hazel-programs/tutorial/` plus one entry in
`Slides.re` and rebuilding. No Hazel changes were made.

## 4. Which .hzt sections are required, and what do @flags mean?

Parser: `src/web/exercises/TutorialText.re`
(`parse_sections`/`spec_of`). Structurally no section is required —
every field has a fallback:

- Text before any marker is the `@code` section (markerless default).
- `@title` — falls back to a title derived from the filename
  (`02-revisions` → `02 - Revisions`).
- `@prompt` — falls back to "Work through the inline instructions in
  the editor below."
- `@code` — an empty buffer if absent.
- `@test` — defaults to `test true end` if absent.
- `@solution`, `@reference` — optional (`None` if absent).
- `@hint`, `@hints` — empty if absent.
- `@flags` — space/newline-separated tokens:
  - `wrapper` — wrap the impl so tests see its bindings;
  - `show_report` — show the grading report for the slide;
  - `version=N` — slide format version (default 1);
  - `id=<uuid>` — stable slide id (default: a deterministic
    per-index id `0x70000000+i`-based UUID).

The lesson uses `show_report version=1 id=b0000002-...`, mirroring the
upstream lessons' id style. Not used: `wrapper` (the tests only need
`step` and the constructors, and the shipped `@code`+`@test`
concatenation verifies under the CLI without any wrapper semantics).

## ERT cross-reference

The `@prompt` names the right ERT test: there is none.
`grep -n ert-deftest /home/joe/code/haz.el/test/haz-test.el` lists
`haz-query-is-advisory-and-needs-an-observation` as the closest, but it
is about observations, not revisions; no test pins the stale-revision
refusal. The prompt says so and points at the headless-session golden
case 4 (`test/headless-session/expected.txt` in the Hazel worktree) as
the only executable pin today.

## Addendum 2026-12-19 (lessons 1, 3, 4, 5)

- **No `let rec`.** `let rec f : T = ...` is a parse error
  (`menhir ... column 7`). Recursion works automatically when the
  binding carries an arrow type annotation: `let len : [Int] -> Int =
  fun xs -> ... len ...` — see hazel-programs/README.md. (`fix f ->
  fun ...` also parses and evaluates.)
- **`==` on tuples of strings evaluates** (lesson 1 tests
  `view(("¿", false)) == ("🍔", "¿")` directly). The earlier caveat was
  only about constructors with payloads.
- **`==` stays INDET when a string literal contains an escaped quote**
  (`"\"cert\""`): the same expression with a plain `"cert"` string
  PASSes. Avoid embedded quotes in test strings.
- A test that does not evaluate the hole at all (e.g. the empty-menu
  case in lesson 4, or testing a helper that is already complete in
  lesson 3) PASSes even in `@code`; route such tests through the
  reader's function if "all INDET while open" is wanted.
