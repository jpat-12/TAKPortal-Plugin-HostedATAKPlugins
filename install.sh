#!/usr/bin/env bash
# Installs the ATAK Plugin Repo (Update Server) feature into an existing TAK Portal
# deployment. See PLAN.md for what this feature does and README.md for usage.
#
#   git clone https://github.com/<owner>/TAKPortal-Plugin-HostedATAKPlugins ~/TAKPortal-Plugin-HostedATAKPlugins
#   ~/TAKPortal-Plugin-HostedATAKPlugins/install.sh [path-to-TAK-Portal]
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/patches"
TARGET="${1:-$HOME/TAK-Portal}"

echo "==> Target TAK Portal install: $TARGET"

if [[ ! -e "$TARGET/.git" ]]; then
  echo "ERROR: $TARGET is not a git repository." >&2
  echo "This installer patches an existing TAK Portal checkout in place." >&2
  echo "If you don't have TAK Portal installed yet, follow the README's Quick Start first:" >&2
  echo "  git clone https://github.com/AdventureSeeker423/TAK-Portal $TARGET" >&2
  exit 1
fi

shopt -s nullglob
PATCHES=("$PATCH_DIR"/[0-9][0-9][0-9][0-9]-*.patch)
shopt -u nullglob
if [[ ${#PATCHES[@]} -eq 0 ]]; then
  echo "ERROR: no patch files found in $PATCH_DIR" >&2
  exit 1
fi

cd "$TARGET"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "ERROR: $TARGET has uncommitted changes." >&2
  echo "Commit or stash them first (git stash -u), then re-run this installer." >&2
  exit 1
fi

# Patches apply in filename order. Each is skipped if a commit with its subject is already
# in the checkout, so re-running the installer after an update applies only the new ones.
# (Read the log into a variable first: `git log | grep -q` trips pipefail via SIGPIPE.)
for PATCH_FILE in "${PATCHES[@]}"; do
  APPLIED_SUBJECTS="$(git log --format=%s)"
  SUBJECT="$(git mailinfo /dev/null /dev/null < "$PATCH_FILE" | sed -n 's/^Subject: //p')"
  if [[ -n "$SUBJECT" ]] && grep -qxF -- "$SUBJECT" <<<"$APPLIED_SUBJECTS"; then
    echo "==> Already applied: $(basename "$PATCH_FILE")"
    continue
  fi
  echo "==> Applying $(basename "$PATCH_FILE")..."
  if ! git am --3way "$PATCH_FILE"; then
    echo "ERROR: $(basename "$PATCH_FILE") failed to apply cleanly." >&2
    echo "Run 'git am --abort' in $TARGET, then apply the remaining files in $PATCH_DIR manually, in order." >&2
    exit 1
  fi
done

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
echo "==> Done. In TAK Portal, open Plugin Manager -> ATAK Update Server, create a device token"
echo "    for each device (devices are refused until one exists), and save."
echo "    See docs/atak-plugin-repo.md in the TAK Portal checkout for setup + troubleshooting."
