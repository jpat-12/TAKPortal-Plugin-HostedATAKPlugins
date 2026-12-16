# TAKPortal-Plugin-HostedATAKPlugins

Adds an **ATAK Update Server** to [TAK Portal](https://github.com/AdventureSeeker423/TAK-Portal):
the plugins TAK Portal's Plugin Manager already holds (TAK.gov downloads and manual uploads) can be
installed and updated on ATAK devices straight from TAK Portal, through ATAK's built-in
**Settings → TAK Package Mgmt Preferences → Remote Repository Configuration → Update Server URL**.
No separate distribution server is needed.

This repo does not contain TAK Portal itself. It ships the feature as `git am` patches that the
installer applies to an existing TAK Portal checkout.

| Path | What it is |
|---|---|
| `patches/0001-atak-plugin-repo.patch` | The feature: APK inspection (package, version, plugin-api, SHA-256), `product.inf`/`product.infz` generation, the `/repo/*` routes, Plugin Manager admin panel, backfill script, tests, docs. |
| `patches/0002-repo-require-auth.patch` | Requires device authentication on `/repo/*` by default, adds per-device tokens, and checks each APK against its published SHA-256 before serving it. |
| `install.sh` | Applies the patches, in order, to a TAK Portal checkout and restarts it. |
| `PLAN.md` | Design notes and the ATAK Update Server protocol, as read from the ATAK-CIV 5.6.0 SDK. |

## Compatibility

- **TAK Portal:** the patches were written against TAK Portal 1.3.58 (upstream commit `4f718ddd`,
  2026-07-31) and apply cleanly there. Later TAK Portal releases may conflict, typically only in
  `CHANGELOG.md`/`README.md`; the installer stops and tells you if a patch does not apply.
- **ATAK:** the repo-index protocol was read from ATAK-CIV 5.6.0. Devices must reach TAK Portal
  over `https://`; ATAK refuses a plain-HTTP Update Server URL.
- **Node:** whatever your TAK Portal version requires (see its `package.json` `engines`).

## Install

On the TAK Portal host, with a clean TAK Portal checkout (commit or stash local changes first):

```bash
git clone https://github.com/jpat-12/TAKPortal-Plugin-HostedATAKPlugins ~/TAKPortal-Plugin-HostedATAKPlugins
~/TAKPortal-Plugin-HostedATAKPlugins/install.sh ~/TAK-Portal
```

The installer applies each patch that is not already in the checkout, runs `npm install`, and, if
TAK Portal runs under Docker (`./takportal` plus `docker`), rebuilds and restarts the container.
Re-running it after pulling this repo applies only the new patches.

If you deploy with the documented Caddy + Authentik setup, add `/repo/*` to the `@public` path list
in your Caddyfile (see `docs/caddy.md` in the patched TAK Portal). ATAK's update client cannot sign
in to Authentik, so `/repo/*` must bypass forward-auth; TAK Portal then enforces its own device
authentication on those routes.

## Configure

1. In TAK Portal, open **Plugin Manager** and download or upload at least one plugin.
2. Open the **ATAK Update Server** section and make sure the server is enabled.
3. Leave **Device access** on **Require a device token or login** (the default).
4. Click **Create token** for each device or team, and copy the token: it is shown only once.
5. On each device, set the Update Server URL to the repo URL shown in the panel
   (e.g. `https://portal.example.org/repo/`) and sync. When ATAK asks for a login, enter any
   username and the token as the password.

Settings are stored in TAK Portal's `data/settings.json`:

| Key | Default | Meaning |
|---|---|---|
| `PLUGIN_REPO_ENABLED` | `"true"` | `"false"` makes every `/repo/*` request return 404. |
| `PLUGIN_REPO_AUTH_MODE` | `"credentials"` | `credentials`, `portal` or `anonymous` (see below). Empty or unknown means `credentials`. |
| `PLUGIN_REPO_DEVICE_TOKENS` | `[]` | Per-device tokens: id, label, created date and SHA-256 hash only. Manage them from the panel. |
| `PLUGIN_REPO_BASIC_AUTH_ENABLED` | `"false"` | Also accept one shared Basic Auth login. |
| `PLUGIN_REPO_BASIC_AUTH_USER` / `_PASS_HASH` | empty | The shared login. The password is stored as an scrypt hash; set it from the panel. |
| `TAK_PORTAL_PUBLIC_URL` | (TAK Portal setting) | Must be the `https://` URL devices use; plugin download links in `product.inf` are built from it. |

Full setup, troubleshooting and the device-side steps are in `docs/atak-plugin-repo.md` of the
patched TAK Portal.

## Security notes

- **Authentication is required by default.** In `credentials` mode, a request needs a valid
  per-device token (as `Authorization: Bearer <token>`, or as the Basic Auth password) or the
  shared login. With no token or login configured, every request is refused.
- **Per-device tokens** are 256-bit random values. TAK Portal keeps only their SHA-256 hash and
  shows the token once. Revoke a token from the panel when a device is lost or retired; prefer
  tokens over the shared login, which cannot be revoked for a single device.
- **`portal` mode** keeps `/repo/*` behind TAK Portal's normal Authentik session. ATAK's own update
  client cannot complete an Authentik login, so this only suits setups where something in front of
  TAK Portal supplies that session. It refuses all requests if `PORTAL_AUTH_ENABLED` is off.
- **`anonymous` mode is risky and is an explicit opt-in.** Anyone who can reach the URL can list
  and download every plugin, and see which plugins your organization runs. Plugins from TAK.gov
  are licensed to your organization and may not be redistributable. Use it only on a network that
  is already access-controlled (VPN or isolated LAN). The panel asks for confirmation and the
  server logs a warning when it is on.
- **SHA-256 checks.** Each APK's SHA-256 is computed when it is added and published in
  `product.inf`. Before serving `/repo/apk/:id`, TAK Portal re-checks the file on disk against that
  hash and refuses (HTTP 409, logged) if it changed. Plugins without a valid hash are not listed.
- `/repo/*` has its own per-IP rate limit (60 requests per minute).
- Keep TLS on: serve TAK Portal over `https://` only. Tokens and Basic Auth credentials travel in
  request headers.
- Never commit `data/settings.json`, tokens, or real portal URLs to this or any public repo.

### Upgrading from the first version of this feature

The first patch served `/repo/*` anonymously unless Basic Auth was turned on. After applying
`0002`, devices that synced anonymously are refused until you create a device token (or shared
login) and enter it on each device. A shared Basic Auth login that was already on keeps working.

## Development

Tests run inside a patched TAK Portal checkout:

```bash
cd ~/TAK-Portal
node tests/repoAuth.test.js
node tests/productRepo.test.js
node tests/apkInspect.test.js
npm test            # the whole TAK Portal suite
```

To change the feature, make commits in a TAK Portal checkout that has the existing patches applied,
then export each new commit as the next numbered patch (`git format-patch -1 HEAD`, renamed to
`patches/000N-short-name.patch`). Don't edit an existing patch: installs that already applied it
skip it by subject, so a changed patch would never reach them.

## License

This repo is under the Apache License 2.0; see [LICENSE](LICENSE). TAK Portal itself is
AGPL-3.0, and a patched TAK Portal remains under TAK Portal's license.
