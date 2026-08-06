# SubMaxxing v2.24.4 release ledger

- Date: 2026-08-05
- Loop: full
- Branch: `codex/release-v2.24.2`
- Release: `v2.24.4`
- Status: in progress

## Goal

Ship the approved local SubMaxxing build without losing behavior from the upstream ports, with fork-owned update paths and a universal macOS release.

## Scope

- Prevent SubMaxxing from consuming Claude Code's shared single-use refresh token.
- Prefer the freshest valid Claude credential across the credentials file and canonical Keychain item.
- Restore automatic update checks against the SubMaxxing repository.
- Preserve Extra Usage rendering in full and compact views.
- Surface sign-in failures outside the embedded terminal.
- Build release artifacts for Apple silicon and Intel Macs.
- Keep project instructions, release notes, site metadata, and Homebrew metadata aligned.

## Release plan

1. Update the changelog, README release summary, site changelog, and both target versions.
2. Regenerate the Xcode project and build Debug plus a universal Release candidate.
3. Commit and push the first green checkpoint.
4. Run an independent, read-only adversarial review focused on feature loss and release integrity.
5. Resolve all material findings, rebuild, and record the evidence in-repo.
6. Open a pull request, wait for CI and reviewer quiescence, then merge.
7. Tag the unused `v2.24.4`, verify the GitHub release and downloaded DMG, and update Homebrew with the GitHub-served SHA-256.
8. Validate the public release and reconcile the local checkout.

## Existing evidence

- User inspected the locally opened universal Release build and approved shipping it.
- Debug build passed before release preparation.
- Universal Release build passed before release preparation.
- `lipo` confirmed `arm64` and `x86_64` slices in both the app and widget.
- Static review found and fixed seven port regressions before release preparation.

## Gates

- [x] Independent plan review
- [x] Release notes and versions synchronized
- [x] Debug build green
- [x] Universal Release build green
- [x] First green checkpoint pushed
- [x] Independent code review complete
- [x] Review findings resolved and reverified
- [x] Pull request CI green
- [ ] Pull request merged
- [ ] GitHub release published
- [ ] Downloaded DMG signature and architectures verified
- [ ] Homebrew cask updated
- [ ] Post-release validation complete

## Evidence log

Release actions and verification results are appended here as the loop progresses.

- Independent plan review verdict: BLOCK. Four blockers identified before release changes: conflicting upstream `v2.24.2` tag, stale-file retry behavior, post-publication architecture checks, and missing reproducible behavior checks.
- Resolution implemented: moved to unused `v2.24.4`, forced recovery paths to compare file and Keychain credentials, added unit and source-contract tests, and moved DMG signature/architecture/version validation ahead of publication.
- Port behavior contract script passed.
- Three isolated credential-selection tests passed with zero failures and no app launch or live credential access.
- Debug app build passed.
- Universal Release app build passed.
- App and widget binaries both contain `x86_64` and `arm64` slices.
- App and widget plists both report marketing version `2.24.4` and build `41`.
- Independent code review found one Settings-state warning for server-rejected credentials whose local expiry was still in the future. The finding was accepted, fixed, and reverified.
- The Settings-state finding is resolved. Four isolated tests passed with zero failures, including server rejection before local expiry.
- `actionlint` passed both GitHub workflows.
- Final port contract check, Debug build, universal Release build, app/widget architecture checks, version checks, and `git diff --check` passed.
- Existing compiler warnings remain unchanged in `MenuBarView`, `UsageManager`, and `HotkeyManager`; none are introduced by this release.
- PR CI run `31068937121` failed before tests because the clean GitHub macOS image lacked `rg`. The contract script was made dependency-free with system `grep`; app code was unaffected.
- PR #4 CI run `31068970909` passed in 1m20s on the clean GitHub macOS runner. The pull request was mergeable and clean with no comments or reviews pending.
