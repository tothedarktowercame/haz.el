# haz.el tutorial

Each lesson models ONE rule of haz.el as a small Hazel program with holes
for the reader to fill. The tests are INDET while the holes are open and
PASS with the solution; at least one test per lesson is a refusal/negative
case, so a solution that always says "yes" fails. The `@prompt` states the
rule in plain words and names the ERT test (and, where there is one, the
golden headless-session case in the Hazel worktree) that pins the same rule
in the real code.

## Running a lesson

Extract the reader-facing code or the solution into a runnable .hz and run
Hazel's test runner:

    python3 tutorial/extract.py tutorial/LESSON.hzt code > /tmp/lesson.hz
    path/to/hazel/hazel --built test --verbose /tmp/lesson.hz   # a Hazel checkout with the headless session

`code` is the lesson with open holes (all tests INDET); `solution` is the
reference fill (all tests PASS). A wrong fill should FAIL at least one
test, not merely stay INDET.

## Lessons

| Lesson | Rule | ERT pin | Golden pin |
|---|---|---|---|
| 01-hole-glyph | A hole is displayed as 🍔 but its text stays ¿; a ¿ inside a string is not a hole | `haz-hole-glyph-changes-display-not-text` (test/haz-test.el) | — |
| 02-revisions | An edit names its revision; a stale edit is refused and changes nothing | `haz-status-hazel-refuses-a-stale-revision` | case 4 |
| 03-suggestions-are-not-edits | Reazon proposes, only Hazel applies: a suggestion leaves the session unchanged | `haz-query-is-advisory-and-needs-an-observation` (test/haz-test.el) | — |
| 04-tunings | A menu is groups of (key, description); a key claimed by two owners is an error naming both | `haz-dispatch-rejects-a-key-claimed-by-two-owners` (test/haz-transient-test.el) | — |
| 05-ordinals | A hole is addressed by its ordinal at a revision; against a changed file or moved revision it is refused | `haz-status-fill-refuses-when-the-file-changed` (test/haz-status-test.el) | "fill_hole fills nested and unnamed holes by ordinal…" |

Golden cases live in `test/headless-session/run.sh` and `expected.txt` of
the Hazel headless session: case 4 is on the `headless-session` branch
(hazelgrove/hazel#3325), the ordinal case on `headless-session-holes` in
tothedarktowercame/hazel. Case numbers move as cases are added, so a case
is cited by its heading when it is not one of the first few.

See FINDINGS.md for the .hzt format details and Hazel caveats (no `let
rec`; `==` caveats on constructors and on strings with embedded quotes).
