#!/usr/bin/env bash
set -euo pipefail

if grep -REn 'selfRefreshToken|performRefreshPOST|oauthTokenURL' Sources; then
  echo "SubMaxxing must not perform Claude OAuth refresh-token grants."
  exit 1
fi

grep -Eq 'resolveCredentials\(requiresCanonicalCheck: true' Sources/AuthManager.swift
grep -Eq '!manager\.quotas\.isEmpty \|\| manager\.extraUsage != nil' Sources/MenuBarView.swift
grep -Eq 'Text\("Extra usage"\)' Sources/MenuBarView.swift
grep -Eq 'AuthStatePresentation\.showsConnected' Sources/MenuBarView.swift
grep -Eq 'if let error = manager\.errorMessage, manager\.terminalSession == nil' Sources/MenuBarView.swift
grep -Eq 'Sunrise-Labs-Dot-AI/SubMaxxing' Sources/UpdateChecker.swift
grep -Eq 'checkForUpdates\(\)' Sources/UsageManager.swift

echo "Port behavior contracts verified."
