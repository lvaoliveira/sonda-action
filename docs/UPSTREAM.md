# What the action works around, and what sonda could add

Found while building the action against sonda 0.4.0's CLI and reports.
None blocks the action; each is where a small change to sonda would let
the action do less. They're proposals for lvaoliveira/sonda, not done.

## One scan, two reports

`sonda scan` writes one `--format` per run. The action needs the JSON
report (the gate's verdict and conditions, the measures, which issues are
new, how new code was chosen: nothing in SARIF or the text output says
those) and, for code scanning, the SARIF report. It runs sonda twice with
the same arguments and a shared `--cache` directory, and the second run
reuses every file's analysis: measured at 0.1 s on sonda's own web app
(50 issues), against 1.2 s for the first run, with byte-identical JSON
with and without the cache. So the cost is small, and `--cache` is why the
action needs 0.4.0.

**Smallest change:** a second output option, such as `--sarif FILE`
alongside `--format json --output FILE`, or `--output` taking
`FORMAT=FILE` more than once. Then one run, no cache, and 0.3.0 could be
supported.

## SARIF locations from a subdirectory

The SARIF report's `artifactLocation.uri` is relative to the scanned
directory, with `uriBaseId: %SRCROOT%` and no `originalUriBaseIds`. GitHub
takes `%SRCROOT%` as the repository's root, so a scan of `services/api`
uploads findings code scanning can't match to files. The action rewrites
the URIs, prefixing the scanned directory's path from the workspace, for
every `artifactLocation` in the report (results, related locations, code
flows).

**Smallest change:** when the scanned directory is inside a git work
tree, emit `originalUriBaseIds: { "%SRCROOT%": { "uri": "file:///<top
level>/" } }` and URIs relative to the top level, or just the latter. The
action's rewrite would then be a no-op, and other SARIF consumers would
get it right too.

## The scan's duration

`sonda scan --upload` sends how long the scan took to the server, but the
JSON report has no duration. The action measures wall time around the two
runs for its `analysis-duration` output and the summary, which includes
process start-up and the SARIF run.

**Smallest change:** `duration_ms` in the JSON report, measured where the
upload's duration already is. Additive, so no `report_version` bump.

## Severity counts for minor and info

`measures` has `blocker_issues`, `critical_issues` and `major_issues` (and
their `new_` variants), but not minor and info. The summary shows the three
it has; a count of the others means a pass over `issues[]`, which the
action doesn't do for the summary (the text report shows none either).

**Smallest change:** `minor_issues` and `info_issues`, with `new_`
variants, if the gate should be able to use them; otherwise nothing.

## CRLF checkouts on Windows: every line is new

Seen on the first `windows-latest` run of the live test: the fixture,
freshly committed, scanned as "uncommitted changes, against HEAD" with
every line new (5 issues, 5 new). Git for Windows sets
`core.autocrlf=true` on GitHub's runners, so the files on disk have CRLF
while the blobs sonda reads from the object database have LF, and
`newcode.rs`'s `changed_lines` (a plain text diff, no line-ending
normalization) sees every line as changed. The action's test turns
`core.autocrlf` off for its fixture repository; a real Windows checkout
with it on would have its whole project judged as new code, which fails
most gates. Inferred from the symptom and the code, not yet reproduced
by hand.

**Smallest change:** normalize `\r\n` to `\n` on both sides before
diffing in `changed_lines` (or when reading the working-tree file), as
git itself does under `autocrlf`.

## A note on exit codes

The action runs sonda with `--no-gate` and reads `gate.passed` from the
report, so sonda's exit status is purely "the scan ran" (0) or "it
didn't" (2), and a failed gate never stops the SARIF upload that follows.
The action then exits with sonda's own code, 1, when it enforces a failed
gate. No change needed; written down so the two aren't confused.
