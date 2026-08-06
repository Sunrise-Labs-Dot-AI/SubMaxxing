#!/usr/bin/env bash
set -euo pipefail

if rg -n 'selfRefreshToken|performRefreshPOST|oauthTokenURL' Sources; then
  echo "SubMaxxing must not perform Claude OAuth refresh-token grants."
  exit 1
fi

rg -q 'resolveCredentials\(requiresCanonicalCheck: true' Sources/AuthManager.swift
rg -q '!manager\.quotas\.isEmpty \|\| manager\.extraUsage != nil' Sources/MenuBarView.swift
rg -q 'Text\("Extra usage"\)' Sources/MenuBarView.swift
rg -q 'AuthStatePresentation\.showsConnected' Sources/MenuBarView.swift
rg -q 'if let error = manager\.errorMessage, manager\.terminalSession == nil' Sources/MenuBarView.swift
rg -q 'Sunrise-Labs-Dot-AI/SubMaxxing' Sources/UpdateChecker.swift
rg -q 'checkForUpdates\(\)' Sources/UsageManager.swift

echo "Port behavior contracts verified."
