#!/usr/bin/env bash
# Install a Windows app and add it to the repo (winget)
# args: <app name>
set -euo pipefail
exec mico windows install "$@"
