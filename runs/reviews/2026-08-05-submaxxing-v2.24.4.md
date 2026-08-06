# SubMaxxing v2.24.4 adversarial code review

- Reviewed commit: `445f1c97ab29b5dd77ea60e553b3eb8d1c8c70fc`
- Reviewer: fresh independent Codex lane
- Framing: REFUTE
- Scope: `origin/main...445f1c9`
- Initial verdict: one warning

## Finding 1: rejected unexpired token still appeared connected

- Severity: warning
- File: `Sources/MenuBarView.swift`
- Finding: after a 401 or 403 retry failed, `errorMessage` was set while `isAuthenticated` remained true and the local expiry remained in the future. Settings therefore continued to render the Connected state and hid both the error and Sign In action.
- Disposition: accepted.
- Resolution: the Connected presentation now requires authentication, a non-expired token, and no active error. A pure regression test covers an API-rejected token whose local expiry is still in the future.
- Verification: four isolated tests passed, including the rejected-unexpired-token case. Port contract checks, `actionlint`, Debug build, universal Release build, version checks, and `git diff --check` all passed.

## Additional evidence checked

- Refresh-token grant and persistence paths were removed.
- Recovery paths force canonical file/Keychain comparison.
- Extra Usage-only rendering exists in full and compact views.
- Settings sign-in errors render when no embedded terminal is active.
- Update API, repository, and issue links point to Sunrise Labs' SubMaxxing repository.
- Release validation runs before the GitHub release action and checks the packaged DMG's signature, app/widget architectures, and marketing versions.
- Workflow YAML parsed successfully; the trap quoting advisory was also corrected during finding resolution.
