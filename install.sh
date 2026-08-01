#!/usr/bin/env bash
# Installs the ATAK Plugin Repo (Update Server) feature into an existing TAK Portal
# deployment. See PLAN.md for what this feature does and README.md for usage.
#
#   git clone https://github.com/<owner>/TAKPortal-Plugin-HostedATAKPlugins ~/TAKPortal-Plugin-HostedATAKPlugins
#   ~/TAKPortal-Plugin-HostedATAKPlugins/install.sh [path-to-TAK-Portal]
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_FILE="$SCRIPT_DIR/patches/0001-atak-plugin-repo.patch"
TARGET="${1:-$HOME/TAK-Portal}"

echo "==> Target TAK Portal install: $TARGET"

if [[ ! -e "$TARGET/.git" ]]; then
  echo "ERROR: $TARGET is not a git repository." >&2
  echo "This installer patches an existing TAK Portal checkout in place." >&2
  echo "If you don't have TAK Portal installed yet, follow the README's Quick Start first:" >&2
  echo "  git clone https://github.com/AdventureSeeker423/TAK-Portal $TARGET" >&2
  exit 1
fi

if [[ ! -f "$PATCH_FILE" ]]; then
  echo "ERROR: patch file not found at $PATCH_FILE" >&2
  exit 1
fi

cd "$TARGET"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "ERROR: $TARGET has uncommitted changes." >&2
  echo "Commit or stash them first (git stash -u), then re-run this installer." >&2
  exit 1
fi

if git log --oneline | grep -q "Serve managed plugins to ATAK devices via the Update Server protocol"; then
  echo "==> Patch already applied to this checkout. Skipping git am."
else
  echo "==> Applying patch..."
  if ! git am --3way "$PATCH_FILE"; then
    echo "ERROR: patch failed to apply cleanly." >&2
    echo "Run 'git am --abort' in $TARGET, then apply patches/0001-atak-plugin-repo.patch manually." >&2
    exit 1
  fi
fi

echo "==> Installing dependencies..."
npm install

if [[ -x ./takportal ]] && command -v docker >/dev/null 2>&1; then
  echo "==> Rebuilding and restarting the TAK Portal container..."
  docker compose up -d --build
else
  echo "==> No ./takportal + docker found; skipping container rebuild."
  echo "    Restart TAK Portal however you normally run it (e.g. 'npm start' or your process manager)."
fi

echo
echo "==> Done. In TAK Portal, open Plugin Manager -> ATAK Update Server to enable it."
echo "    See docs/atak-plugin-repo.md in the TAK Portal checkout for setup + troubleshooting."
