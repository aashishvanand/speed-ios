# TODO

Open work is tracked as GitHub issues in
[aashishvanand/speed-ios](https://github.com/aashishvanand/speed-ios/issues) —
one issue per item, so progress (and branching/PRs) is per item. This file is
only a pointer; do not add items here.

On 2026-12-12 every open item from the former local-only `TODO.md` was moved
to an issue (original wording preserved in each issue body):

## Open

App Store / submission:

- [#6](https://github.com/aashishvanand/speed-ios/issues/6) — Capture Mac screenshots (narrow + wide) after granting Screen Recording permission
- [#7](https://github.com/aashishvanand/speed-ios/issues/7) — Reserve "Edge Speed – Internet Test" in App Store Connect
- [#9](https://github.com/aashishvanand/speed-ios/issues/9) — Declare App Accessibility features in App Store Connect per device (blocked by #8)

Accessibility / on-device verification:

- [#8](https://github.com/aashishvanand/speed-ios/issues/8) — On-device accessibility verification: VoiceOver, Increase Contrast, Voice Control (iPhone, Mac, Apple TV)
- [#10](https://github.com/aashishvanand/speed-ios/issues/10) — iPhone Duo: fold and unfold while a test is running

Engine / performance checks (2026-11-16 audit):

- [#13](https://github.com/aashishvanand/speed-ios/issues/13) — Check: p90 headline may overstate slow or bursty links
- [#14](https://github.com/aashishvanand/speed-ios/issues/14) — Check: macOS hidden/minimized run finishes with a sane number
- [#15](https://github.com/aashishvanand/speed-ios/issues/15) — Measure whether idle latency and jitter moved (Low)
- [#12](https://github.com/aashishvanand/speed-ios/issues/12) — Profile glass, blur and shadow effects on older devices before optimizing

Future:

- [#11](https://github.com/aashishvanand/speed-ios/issues/11) — Translate the String Catalog once a second language is chosen

## Considered, not doing

Recorded as closed wontfix in
[#16](https://github.com/aashishvanand/speed-ios/issues/16) (icon-only tvOS
toolbar buttons, TLS pinning, a broad performance rewrite, Larger Text on Mac
and Apple TV, upload from a temp file, explicit minimum TLS version, moving
the team ID / bundle IDs out of `project.yml`).

## History

Completed items used to be removed from the former local-only `TODO.md` as
they were done; that record now lives in git history and `CHANGELOG.md`. The
2026-11-07, 2026-11-11, 2026-11-16, 2026-12-05 and 2026-12-06 audits/reviews
referenced there are implemented unless an open issue above says otherwise.

## Working an issue

Branch per issue (e.g. `fix/13-p90-slow-link-check` from `dev`), and put
`Closes #N` in the PR so merging closes the issue.
