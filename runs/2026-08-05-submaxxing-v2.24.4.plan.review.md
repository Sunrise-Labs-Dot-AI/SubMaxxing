# SubMaxxing v2.24.4 plan review

- Reviewer: fresh independent Codex lane
- Framing: REFUTE
- Initial verdict: BLOCK
- Final disposition: blockers accepted for implementation and reverification

| # | Severity | Finding | Disposition | Plan change | Verified? |
|---|---|---|---|---|---|
| 1 | Critical | `v2.24.2` is an unrelated local upstream tag. | Accept | Use unused `v2.24.4`; verify local and origin tag absence before tagging. | Yes |
| 2 | Critical | Recovery could reuse any unexpired credentials file without checking a newer Keychain token. | Accept | Normal startup retains the fast path; reload after expiry or rejection requires a canonical Keychain comparison. Add unit coverage. | Yes |
| 3 | Critical | Universal-binary verification happened only after public release creation. | Accept | Verify app and widget architectures, signature, and bundle versions from the packaged DMG before the release action. | Pending workflow run |
| 4 | Critical | Main behavior changes lacked reproducible checks. | Accept | Add credential-selection unit tests plus source-contract checks for refresh-token removal, Extra Usage, Settings errors, and fork-owned updates. | Yes locally; pending CI |
| 5 | Warning | Approved preview was not tied to a final commit. | Accept | Record the release commit and rebuilt artifact evidence before tagging. | Pending commit |
| 6 | Note | CI build number overrides `project.yml`. | Accept | Treat the GitHub run number as the release artifact build number and verify the marketing version from both packaged plists. | Pending workflow run |
| 7 | Note | Release remains ad hoc signed and unnotarized. | Defer | Existing distribution posture is unchanged and documented; Developer ID notarization is outside this compatibility-fix release. | Yes |

## Reviewer evidence

The reviewer read the repository instructions, ledger, git status and diff, version settings, CI and release workflows, changelog, README, landing page, Makefile, relevant authentication/UI/update paths, tag ancestry, and available tests. It did not modify files.
