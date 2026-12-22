# TAK Portal — ATAK Plugin Hosting (Update Server) Feature

**Goal:** Extend `AdventureSeeker423/TAK-Portal` (https://github.com/AdventureSeeker423/TAK-Portal) so that
the plugins it already manages (TAK.gov downloads + manual uploads, under the existing **Plugin
Manager** module) can be served directly to ATAK devices via ATAK's built-in **TAK Package Mgmt
Preferences → Remote Repository Configuration → Update Server URL** feature — no separate
distribution server required.

This document is a complete, step-by-step implementation plan: what to build, why, in what order,
and how to verify each step. It assumes a working clone of TAK Portal and basic Node/Express
familiarity, but explains every ATAK-specific detail from scratch, since there is no written
spec for that protocol.

> **Status:** built as `patches/0001` and `0002` for TAK Portal 1.3.58. Since 1.3.74 TAK Portal has
> its own way to do this: Plugin Manager builds the plugin list and copies it to the TAK Server's
> `/update` folder, and the enrollment and preference QR codes point ATAK at it. Patch 0001 no longer
> applies to current TAK Portal. Check that built-in feature first.

---

## 0. Background — where the ATAK facts come from

There is no public spec for this protocol. The ATAK side of this plan is what the client code does.
Check it against ATAK-CIV's published source,
[TAK-Product-Center/atak-civ](https://github.com/TAK-Product-Center/atak-civ), in
`atak/ATAK/app/src/main/java/com/atakmap/android/update/`:

- `RemoteProductProvider` — drives the whole "Update Server" preference feature
- `ProductRepository` / `ProductInformation` — parse the plugin list file
- `http/GetRepoIndexOperation` / `http/RepoIndexRequest` — fetch the plugin list file
- `http/GetApkOperation` / `http/ApkFileRequest` — fetch an individual plugin APK

The published source is 5.5.1.9 and the feature targets 5.6.0, so confirm on a 5.6 phone.
Don't decompile the SDK's `main.jar`: its license forbids it.
The preference names are in the SDK's `docs/preferences.txt`.

---

## 1. The protocol ATAK speaks (full reference)

### 1.1 The preferences involved

On the ATAK device: **Settings → TAK Package Mgmt Preferences**

| Preference key | UI label | Purpose |
|---|---|---|
| `appMgmtEnableUpdateServer` | "Update Server" | Master on/off switch |
| `atakUpdateServerUrl` | "Update Server URL" | Base URL of your repo |
| `updateServerCaLocation` / `updateServerCaPassword` | SSL/TLS TrustStore | Only needed for a private/self-signed CA |
| `atakPluginScanningOnStartup`, `repoStartupSync` | Plugin Loading / Auto Sync | Local behavior, not server-relevant |

**Hard requirement:** `RemoteProductProvider.rebuild()` refuses any URL that doesn't start with
`https`. A plain `http://` update server URL is rejected client-side before any request is even
made ("Update Server must be HTTPs"). TAK Portal's recommended deployment already terminates TLS at
Caddy, so this is satisfied for free — just make sure the plugin-repo endpoints are reachable over
the same HTTPS host Caddy fronts.

### 1.2 Fetching the plugin list ("repo index")

ATAK resolves `atakUpdateServerUrl` into a request in this order (see
`RemoteProductProvider.rebuild()` / `getFile()` and `GetRepoIndexOperation.GetFile()`):

1. **Version-specific probe first.** ATAK appends its own ABI version as a path segment and tries
   that first, e.g. `https://portal.example.org/repo/5.6.0/product.infz`. If that request throws a
   connection error (e.g. 404), it silently falls back to the base URL.
2. **Base URL resolution:**
   - If the URL already ends in `.inf` → GET that exact path, response body is treated as **plain
     text**.
   - If it ends in `.infz` → GET that exact path, response body is treated as a **ZIP file**
     containing `product.inf` at its root.
   - Otherwise → a trailing `/` is added if missing, then `product.infz` is appended.
3. **Request sequence per URL attempt:**
   - `HEAD {url}` — if the response is `401` or `403`, ATAK pops a username/password dialog on the
     device and retries both HEAD and GET with `Authorization: Basic ...`.
   - `GET {url}` — must return `200`. A `Content-Length` header is used for progress reporting but
     is not strictly required.
4. The downloaded `.infz` is unzipped locally on the device; `product.inf` inside it is what
   actually gets parsed.

**Practical takeaway:** your server must support `HEAD` and `GET` on the same path, return the
`.infz` as a real ZIP (`application/zip`) whose only meaningful entry is `product.inf`, and
optionally support `401`/`403` + HTTP Basic Auth if you want to gate access.

### 1.3 `product.inf` line format

Plain text, UTF-8, one record per line, `\n`-separated. Lines starting with `#` are comments and
ignored (`ProductRepository.parseRepo`).

There are two accepted record shapes (`ProductInformation.create`). Use the **full 12–13 field**
form — it's the only one that carries icon, hash, and compatibility metadata:

```
Android,plugin,com.example.myplugin,My Plugin,1.2.3,4,myplugin.apk,myplugin.png,A short description,3a7bd3e2360a3d...,21,4.5.0,2048576
```

| # | Field | Notes |
|---|---|---|
| 1 | `platform` | Must be literally `Android`. `Windows`/`iOS` values exist in the enum but are silently dropped by `ProductInformation.create` for this client — don't bother emitting them. |
| 2 | `productType` | One of `app`, `plugin`, `systemplugin`. Your uploaded APKs are almost always `plugin`. |
| 3 | `packageName` | Android package id, e.g. `com.example.myplugin`. |
| 4 | `simpleName` | Display name shown in ATAK's plugin list. |
| 5 | `version` | Display version string (`versionName`), e.g. `1.2.3`. |
| 6 | `revision` | Integer `versionCode`. **This is what ATAK compares against the installed app's versionCode to decide "update available".** Must increase every release. |
| 7 | `appUri` | Path/URL to the APK. May be relative (see §1.5) or absolute `http(s)://`. |
| 8 | `iconUri` | Path/URL to a PNG icon. Same relative-resolution rule as `appUri`. |
| 9 | `description` | Free text. Literal commas must be escaped as `\u002c`; newlines as `\n` (see `ProductInformation.getString`). |
| 10 | `hash` | **SHA-256** of the APK file, lowercase hex. Used by the client to skip re-downloading an unchanged file. |
| 11 | `osRequirement` | Minimum Android SDK int, e.g. `21`. |
| 12 | `takRequirement` | Required ATAK plugin-api version string, e.g. `4.5.0`. Pulled from the APK's own `plugin-api` `<meta-data>` entry (see §2.2). |
| 13 | *(optional)* `fileSize` | APK size in bytes. |

A record is only considered valid by `ProductInformation.isValid()` if every one of fields 1–12 is
non-empty (or it falls back to the much looser 4-field short form: `packageName,simpleName,revision,url`
— avoid that form, it drops icon/hash/compat data entirely).

### 1.4 Fetching an individual APK

Same HEAD→(401/403→Basic Auth)→GET dance as §1.2, via `GetApkOperation`/`ApkFileRequest`. Two
extra things:

- Also supports `Authorization: Bearer <token>` (checked before falling back to Basic Auth).
- Before downloading, ATAK compares the local cached file's size + SHA-256 against the `hash`/size
  from `product.inf` and skips the download if unchanged (`checkAlreadyDownloaded`). This is why an
  accurate `hash` field matters — get it wrong and devices will either always re-download or (worse)
  silently keep a stale APK because the hash you published happens to match what they already have.

### 1.5 Relative URL resolution (`RemoteProductProvider.install()`)

If `appUri`/`iconUri` is already an absolute `http://` or `https://` URL, ATAK uses it as-is —
**this is the simplest and most robust option for a hosted backend**, and what this plan uses.

If it's relative, ATAK resolves it against the *directory* of whichever repo-index URL actually
succeeded in §1.2 (i.e. `.../repo/` if the base attempt worked, or `.../repo/5.6.0/` if the
version-specific one did), optionally re-inserting the ABI-version path segment. This dual
resolution logic is exactly the kind of thing that's easy to get subtly wrong on the server side, so
**this plan always emits absolute URLs for `appUri`/`iconUri`** to sidestep it entirely.

---

## 2. What TAK Portal already has (don't rebuild this)

Confirmed by reading `services/plugins.service.js` and `routes/plugins.routes.js` directly from the
repo (branch `main`):

- `data/plugins/` — where uploaded/downloaded APK files physically live.
- `data/plugin-manifest.json` — JSON manifest, shape:
  ```json
  {
    "takGovLink": { "linked": false, "linkCode": null, "linkCodeExpiry": null },
    "plugins": [
      {
        "id": "…",
        "name": "…",
        "description": "…",
        "filename": "plugin_1234_myplugin.apk",
        "size": 2048576,
        "downloadedAt": "2026-07-30T12:00:00.000Z",
        "source": "tak.gov" | "upload" | "url",
        "atakFlavor": "ATAK-CIV" | null,
        "atakVersion": "5.6.0" | null,
        "package_name": "com.example.myplugin" | null,
        "favorite": false,
        "version": "1.2.3" | null,
        "revision_code": 4 | null
      }
    ]
  }
  ```
- `routes/plugins.routes.js` mounted as:
  ```js
  app.use("/api/plugins", requirePermission("page.plugin_manager"), require("./routes/plugins.routes"));
  ```
  i.e. **every existing plugin route requires an Authentik-backed admin session.** That's correct
  for the admin UI, but it is the wrong auth model for the endpoints ATAK devices will hit — ATAK's
  HTTP client only understands HTTP Basic Auth / Bearer tokens / anonymous, never a cookie-based SSO
  session. **New device-facing routes must be mounted outside `requirePermission`.**
- There's already precedent for this split in `server.js`: `/api/public/locate` is mounted with its
  own CORS middleware, separate from the authenticated `/api/*` routes. The new repo routes follow
  the same pattern.

**Gaps to fill** (the manifest currently has none of these):
- No SHA-256 hash stored anywhere.
- No `osRequirement` / `takRequirement` (plugin-api) fields.
- `package_name` / `version` / `revision_code` are populated for TAK.gov downloads but are `null`
  for plain uploads and URL downloads (`addPluginFromFile` / `addPluginFromUrl` don't inspect the
  APK at all today).

---

## 3. Design decisions

| Decision | Choice | Why |
|---|---|---|
| Where to compute APK metadata (hash, package name, versionCode, plugin-api) | **At ingest time** (upload / TAK.gov download / URL download), cached into the manifest | Avoids re-parsing/hashing potentially large APKs on every repo-index request. Mirrors what ATAK itself does when sideloading (`ProductInformation.createImpl` inspects the APK's own `AndroidManifest.xml`), so results match device expectations. |
| `product.inf` generation | **Generated on request, from the manifest**, not written to disk on every manifest change | Manifest changes are infrequent (admin uploads); repo-index requests are what matters for freshness. Cheap to regenerate on the fly since it's just string formatting once metadata is cached — see §5. |
| `product.infz` | Built in-memory per request using a zip library (`archiver` or `adm-zip`), not persisted to disk | Same reasoning; avoids stale-cache bugs and keeps the feature self-contained (no cleanup job needed). |
| `appUri` / `iconUri` | **Always absolute URLs** pointing at new `/repo/*` routes | Sidesteps ATAK's relative-URL resolution quirks (§1.5) entirely — simplest, least surprising. |
| Auth model for device-facing routes | New, **separate** optional HTTP Basic Auth, stored in `settings.json`, independent of Authentik | ATAK cannot do SSO/cookie auth; Basic Auth is the only thing its update-server client speaks besides anonymous. |
| Icons | Extract the real app icon PNG from the APK at ingest time if feasible; otherwise omit gracefully | `iconUri` is a required field for a "full" valid record (§1.3), so *something* must be served — a generated placeholder is an acceptable fallback if icon extraction proves unreliable. |
| Version-specific repo path (`/repo/<abi>/product.infz`) | Serve the **same** content at both `/repo/product.infz` and `/repo/<abi>/product.infz` | Cheapest way to satisfy ATAK's version-specific probe (§1.2 step 1) without needing per-ATAK-version plugin sets, given TAK Portal doesn't currently track "which ABI is this APK built against" reliably enough to differentiate. |

---

## 4. Step-by-step implementation

### Step 0 — Repo setup

1. Fork `https://github.com/AdventureSeeker423/TAK-Portal` on GitHub (or clone directly if you have
   push access / are just running this privately).
2. Clone it locally.
3. Create a feature branch: `git checkout -b feature/atak-plugin-repo`.
4. `npm install` and confirm the existing app boots (`node server.js` or whatever `takportal start`
   wraps) before making changes, so you have a clean baseline to diff against.

### Step 1 — Add APK-inspection dependency

Add an APK-parsing library capable of reading `AndroidManifest.xml` (package name, versionName,
versionCode, `<meta-data>` entries) out of an unopened `.apk` (which is just a ZIP) without needing
the Android SDK's `aapt` binary installed on the host.

```bash
npm install app-info-parser
```

`app-info-parser` (pure JS, no native deps, already handles APK's binary XML manifest format) is
the right choice here specifically because TAK Portal runs in a plain Node Docker container with no
Android tooling — shelling out to `aapt`/`aapt2` would add a whole SDK dependency to the image.

**Why this matters for correctness:** ATAK's own sideload path (`ProductInformation.createImpl`,
§0) reads exactly two `<meta-data>` keys off the APK to determine plugin
compatibility:
- `plugin-api` → this is your `takRequirement` field
- `app_desc` → optional, a plugin-supplied description string, useful as a fallback for the
  `description` field if the manifest entry has none

Reading these directly from the APK — the same source of truth ATAK itself uses — is far more
reliable than asking whoever uploads a plugin to type in a compatibility string by hand.

### Step 2 — New service: `services/apkInspect.service.js`

Responsibilities:
1. Given a file path to an `.apk`, return:
   ```js
   {
     packageName: "com.example.myplugin",
     versionName: "1.2.3",
     versionCode: 4,
     pluginApi: "4.5.0" | null,   // from <meta-data name="plugin-api">
     appDesc: "…" | null,          // from <meta-data name="app_desc">
     sha256: "3a7bd3e2360a3d…",
     size: 2048576,
     isPlugin: boolean              // true if pluginApi was present (mirrors ATAK's own "is this a plugin vs a bare app" check)
   }
   ```
2. SHA-256: use Node's built-in `crypto` module, stream the file rather than reading it fully into
   memory (`fs.createReadStream(path).pipe(crypto.createHash('sha256'))`) — APKs can be tens to
   hundreds of MB and TAK Portal already allows uploads up to 500MB (see the existing `multer`
   config in `routes/plugins.routes.js`).
3. Icon extraction (best-effort, wrap in try/catch, never fail the whole ingest over this):
   - `app-info-parser`'s APK parser exposes an `icon` field (base64 PNG) in many cases by resolving
     the manifest's `application/icon` resource reference. If present, decode and write it to
     `data/plugins/icons/<id>.png`.
   - If extraction fails or returns nothing, fall back to a static placeholder PNG shipped in
     `assets/` (add one, e.g. `assets/plugin-icon-placeholder.png`) so `iconUri` is never empty.

### Step 3 — Wire metadata extraction into ingest

Modify the three existing ingest paths in `services/plugins.service.js` so every new/updated
manifest entry gets the fields from Step 2 attached:

- `addPluginFromFile(sourceFilePath, meta)` (manual upload)
- `addPluginFromUrl(downloadUrl, meta)` (arbitrary URL download)
- `downloadTakGovPlugin(pluginItem)` (TAK.gov download)

In each, after the APK is written to its final path in `data/plugins/` (i.e. after
`fs.renameSync(tempPath, destPath)` or equivalent) and before `saveManifest(manifest)`, call the new
inspection service and merge its result into the `plugin` object being pushed:

```js
const apkInfo = await apkInspect.inspect(destPath); // wrap in try/catch — never let a bad APK block upload
const plugin = {
  ...existingFields,
  package_name: plugin.package_name || apkInfo.packageName || null,
  version: plugin.version || apkInfo.versionName || null,
  revision_code: plugin.revision_code != null ? plugin.revision_code : apkInfo.versionCode,
  sha256: apkInfo.sha256,
  pluginApi: apkInfo.pluginApi,          // NEW field
  osRequirement: apkInfo.osRequirement || 21, // sane default; APK min-SDK is also readable via app-info-parser if you want to be precise
  iconFile: apkInfo.iconExtracted ? `${id}.png` : null, // NEW field
  description: plugin.description || apkInfo.appDesc || null,
};
```

Prefer values already explicitly provided by the admin (e.g. a manually-typed description) over
what was auto-extracted, but always prefer *extracted* `package_name`/`version`/`revision_code`
over anything the TAK.gov API or the upload form guessed, since the APK's own manifest is
authoritative.

### Step 4 — Backfill migration for already-ingested plugins

Anyone who's already uploaded plugins before this feature ships will have manifest entries missing
`sha256`/`pluginApi`/etc. Add a one-time migration that runs at server startup (or as an explicit
CLI script, whichever fits TAK Portal's existing patterns — check `scripts/` for precedent, e.g.
`scripts/audit-map-icons.js` is a good template to copy):

```js
// scripts/backfill-plugin-metadata.js
// Iterates manifest.plugins, for any entry missing sha256, re-runs apkInspect.inspect()
// against its file in data/plugins/, and re-saves the manifest.
```

Run this once manually after deploying (`node scripts/backfill-plugin-metadata.js`), and also call
it automatically (idempotent, cheap no-op if nothing's missing) from `plugins.service.js`'s
`listPlugins()`/`loadManifest()` path guarded by a "already migrated" flag in the manifest, so
fresh clones self-heal without a manual step.

### Step 5 — New service: `services/productRepo.service.js`

This is the core of the feature: turns the manifest into ATAK's `product.inf` text format.

```js
const { getPublicBaseUrl } = require("./env"); // however TAK Portal already resolves its own external URL — check services/env.js for an existing helper before inventing a new one

function escapeField(value) {
  if (value == null) return "";
  return String(value).replace(/,/g, "\\u002c").replace(/\n/g, "\\n");
}

function buildProductInfLine(plugin, baseUrl) {
  const appUri = `${baseUrl}/repo/apk/${plugin.id}`;
  const iconUri = plugin.iconFile
    ? `${baseUrl}/repo/icon/${plugin.id}`
    : `${baseUrl}/repo/icon/placeholder`;
  return [
    "Android",
    "plugin",
    escapeField(plugin.package_name),
    escapeField(plugin.name),
    escapeField(plugin.version || "0.0.0"),
    plugin.revision_code != null ? plugin.revision_code : 1,
    appUri,
    iconUri,
    escapeField(plugin.description || plugin.name),
    plugin.sha256 || "",
    plugin.osRequirement || 21,
    escapeField(plugin.pluginApi || ""),
    plugin.size || "",
  ].join(",");
}

function buildProductInf() {
  const manifest = loadManifest(); // reuse plugins.service's loader, or extract shared loader into a small shared module to avoid duplicate file reads
  const baseUrl = getPublicBaseUrl();
  const eligible = manifest.plugins.filter(p =>
    p.package_name && p.sha256 && p.pluginApi // only emit fully-valid records — anything missing required fields would just be silently rejected by ATAK anyway (§1.3), so filter proactively and log a warning instead
  );
  const skipped = manifest.plugins.length - eligible.length;
  if (skipped > 0) console.warn(`[productRepo] Skipping ${skipped} plugin(s) missing required metadata (run the backfill script)`);
  const lines = eligible.map(p => buildProductInfLine(p, baseUrl));
  return lines.join("\n") + "\n";
}

module.exports = { buildProductInf };
```

Key design point: **filter out incomplete records rather than emitting invalid ones.** A malformed
line just gets logged and skipped by ATAK's own parser (`ProductRepository.parseRepo` catches
per-line failures), but proactively filtering server-side means your logs tell you *why* a plugin
isn't showing up on devices, instead of that information only existing in ATAK's on-device debug
log.

`getPublicBaseUrl()`: check `services/env.js` first — TAK Portal likely already has a concept of its
own externally-reachable URL (needed for email links, QR codes, etc. based on the routes list). Use
whatever it already exposes rather than adding a second source of truth for "what's my public URL."

### Step 6 — `product.infz` builder

Add `archiver` (or `adm-zip` — pick whichever is already a transitive dependency if one is, to avoid
adding a new package unnecessarily; check `package.json` first):

```bash
npm install archiver
```

```js
// services/productRepo.service.js (continued)
const archiver = require("archiver");

function streamProductInfz(res) {
  res.setHeader("Content-Type", "application/zip");
  res.setHeader("Content-Disposition", 'attachment; filename="product.infz"');
  const archive = archiver("zip", { zlib: { level: 9 } });
  archive.on("error", (err) => { throw err; });
  archive.pipe(res);
  archive.append(buildProductInf(), { name: "product.inf" });
  archive.finalize();
}

module.exports = { buildProductInf, streamProductInfz };
```

Streaming straight into the HTTP response (rather than writing a temp file) keeps this stateless and
avoids any cleanup/concurrency concerns for what should be an infrequent, low-traffic endpoint.

### Step 7 — New router: `routes/repo.routes.js`

```js
const router = require("express").Router();
const path = require("path");
const fs = require("fs");
const productRepo = require("../services/productRepo.service");
const pluginsSvc = require("../services/plugins.service");

// GET/HEAD both need to work — Express automatically maps HEAD to a defined GET handler,
// so we only need to define .get() routes (see: https://expressjs.com/en/4x/api.html#app.get.method — HEAD requests are dispatched to GET handlers with the body stripped automatically).

router.get(["/product.inf", "/:abiVersion/product.inf"], (req, res) => {
  res.setHeader("Content-Type", "text/plain; charset=utf-8");
  res.send(productRepo.buildProductInf());
});

router.get(["/product.infz", "/:abiVersion/product.infz"], (req, res) => {
  productRepo.streamProductInfz(res);
});

// APK download — id-based, NOT filename-based, to avoid any path-traversal surface (see Step 9)
router.get("/apk/:id", (req, res) => {
  const filePath = pluginsSvc.getPluginFilePath(req.params.id); // already exists, used by the authenticated download route today
  if (!filePath || !fs.existsSync(filePath)) return res.status(404).end();
  res.setHeader("Content-Type", "application/vnd.android.package-archive");
  res.sendFile(filePath);
});

router.get("/icon/:id", (req, res) => {
  if (req.params.id === "placeholder") {
    return res.sendFile(path.join(__dirname, "..", "assets", "plugin-icon-placeholder.png"));
  }
  const iconPath = pluginsSvc.getPluginIconPath(req.params.id); // new small helper, mirrors getPluginFilePath
  if (!iconPath || !fs.existsSync(iconPath)) {
    return res.sendFile(path.join(__dirname, "..", "assets", "plugin-icon-placeholder.png"));
  }
  res.setHeader("Content-Type", "image/png");
  res.sendFile(iconPath);
});

module.exports = router;
```

Mount in `server.js`, **outside** `requirePermission`, near the other public route
(`/api/public/locate`) for consistency:

```js
// Public, device-facing ATAK plugin repo. No Authentik session possible here —
// ATAK's HTTP client only speaks Basic Auth / Bearer / anonymous.
app.use("/repo", optionalRepoBasicAuth, require("./routes/repo.routes"));
```

`optionalRepoBasicAuth` is defined in Step 9.

### Step 8 — `getPluginFilePath` / `getPluginIconPath` in `plugins.service.js`

`getPluginFilePath(id)` already exists (used by the current authenticated `/:id/download` route) —
confirm its exact signature and reuse it as-is rather than duplicating logic. Add the analogous:

```js
function getPluginIconPath(id) {
  const manifest = loadManifest();
  const plugin = manifest.plugins.find(p => p.id === id);
  if (!plugin || !plugin.iconFile) return null;
  return path.join(PLUGINS_DIR, "icons", plugin.iconFile);
}
```

### Step 9 — Optional HTTP Basic Auth for the `/repo` routes

Add two new settings keys (in `settings.example.json`, following the existing flat-JSON pattern in
`services/settings.service.js`):

```json
{
  "PLUGIN_REPO_ENABLED": true,
  "PLUGIN_REPO_BASIC_AUTH_ENABLED": false,
  "PLUGIN_REPO_BASIC_AUTH_USER": "",
  "PLUGIN_REPO_BASIC_AUTH_PASS_HASH": ""
}
```

Store the password **hashed** (bcrypt, same library TAK Portal presumably already uses for any
local credential storage — check `package.json`/`services/authentikTokens.service.js` for
precedent), never in plaintext, even though this isn't a high-value credential — it's still best
practice and costs nothing extra.

Middleware:

```js
// services/repoAuth.middleware.js
const bcrypt = require("bcrypt");
const settings = require("./settings.service");

function optionalRepoBasicAuth(req, res, next) {
  const cfg = settings.get();
  if (!cfg.PLUGIN_REPO_ENABLED) return res.status(404).end();
  if (!cfg.PLUGIN_REPO_BASIC_AUTH_ENABLED) return next();

  const header = req.headers.authorization || "";
  const [scheme, encoded] = header.split(" ");
  if (scheme !== "Basic" || !encoded) {
    res.setHeader("WWW-Authenticate", 'Basic realm="TAK Portal Plugin Repo"');
    return res.status(401).end();
  }
  const [user, pass] = Buffer.from(encoded, "base64").toString("utf8").split(":");
  if (user !== cfg.PLUGIN_REPO_BASIC_AUTH_USER || !bcrypt.compareSync(pass || "", cfg.PLUGIN_REPO_BASIC_AUTH_PASS_HASH || "")) {
    res.setHeader("WWW-Authenticate", 'Basic realm="TAK Portal Plugin Repo"');
    return res.status(401).end();
  }
  next();
}

module.exports = optionalRepoBasicAuth;
```

This maps directly onto ATAK's own expected flow from §1.2: a `401` with no/bad credentials, and
ATAK's client will prompt the device user for a username/password and retry automatically. No
custom protocol needed on the ATAK side — this is exactly what `RemoteProductProvider` already
handles.

**Why this is optional, not mandatory:** many CAP/agency deployments run TAK Portal behind a VPN or
otherwise-restricted network already, and would rather have zero extra credentials for their field
devices to manage. Making it a toggle (default off) respects that, while still being one click away
for anyone who wants it.

### Step 10 — Admin UI: Plugin Manager page additions

In `views/plugin-manager.ejs`, add a small "ATAK Update Server" panel:

- Read-only field showing the exact URL to paste into ATAK: `https://<publicBaseUrl>/repo/`
  (computed server-side from the same `getPublicBaseUrl()` used in Step 5, so it's always correct
  even behind a reverse proxy with a different external hostname).
- Toggle: enable/disable the repo (`PLUGIN_REPO_ENABLED`).
- Toggle + two fields: enable Basic Auth, username, password (write-only — never echo the hash
  back).
- A small live count: "X of Y plugins are currently visible to ATAK devices" (X = eligible count
  from Step 5's filter, Y = total) with a link/tooltip explaining that plugins missing required
  metadata (pre-migration uploads that haven't been backfilled, or non-plugin APKs with no
  `plugin-api` meta-data) are hidden from the repo until fixed.

Backend: extend `routes/plugins.routes.js` (still under `requirePermission`, this is admin-only
config) with:
- `GET /api/plugins/repo-settings` → current settings + the eligible/total count
- `POST /api/plugins/repo-settings` → update `PLUGIN_REPO_ENABLED` /
  `PLUGIN_REPO_BASIC_AUTH_*`

### Step 11 — Reverse proxy / Caddy notes

Update `docs/caddy.md` with a note that `/repo/*` needs to be proxied through exactly like every
other TAK Portal route — no special Caddy config should be required if the existing `reverse_proxy`
block already forwards the whole domain, but call this out explicitly since it's the one thing that
will silently break the feature for anyone running a more selective/path-based Caddy config than the
documented default.

### Step 12 — Tests

Follow the existing pattern in `tests/` (plain Node scripts run via `scripts/run-tests.js`, per the
file listing — check one existing test like `tests/mapIcon.test.js` for the exact harness/assertion
style before writing new ones, to stay consistent).

New: `tests/productRepo.test.js`
- Given a fabricated manifest with 2 complete + 1 incomplete plugin entries, assert
  `buildProductInf()` emits exactly 2 lines, each with 13 comma-separated fields, correctly escapes
  a description containing a literal comma and a newline, and omits the incomplete entry.
- Assert `buildProductInf()` never throws on an empty manifest (`plugins: []`) — should just return
  `""`.

New: `tests/apkInspect.test.js`
- Against a small known test-fixture APK (add one under `tests/fixtures/`, similar to the existing
  `tests/fixtures/mission-sample.kml` pattern — a tiny signed debug APK with a `plugin-api`
  meta-data entry is enough, doesn't need to be a real functioning plugin) assert `packageName`,
  `versionCode`, `versionName`, `pluginApi`, and `sha256` all come back correctly.

### Step 13 — Manual end-to-end verification (do this before calling it done)

1. Deploy the branch to a real (or test) TAK Portal instance reachable over HTTPS.
2. Upload or TAK.gov-download at least one real plugin APK through the existing Plugin Manager UI.
3. Confirm it shows up as "eligible" in the new panel from Step 10. If not, check server logs for
   the `[productRepo] Skipping N plugin(s)...` warning from Step 5 and figure out which field is
   missing.
4. `curl -I https://<host>/repo/product.infz` — confirm `200`, `Content-Type: application/zip`.
5. `curl https://<host>/repo/product.infz -o /tmp/product.infz && unzip -p /tmp/product.infz product.inf`
   — eyeball the line, confirm field count and that `appUri`/`iconUri`/`hash` all look sane.
6. On a real ATAK device (or emulator): Settings → TAK Package Mgmt Preferences → enable Update
   Server → set Update Server URL to `https://<host>/repo/` → trigger a manual sync (or wait for
   Auto Sync). Confirm the plugin appears in ATAK's plugin list with the correct name/icon/version,
   and that tapping install downloads and installs it successfully.
7. Bump the `revision_code` of that same plugin (re-upload a newer build) and confirm ATAK correctly
   flags it as "update available" and that re-installing pulls the new APK (verify via the SHA-256
   in `product.inf` changing).
8. If Basic Auth is enabled: confirm ATAK correctly prompts for credentials on first sync and
   remembers them for subsequent syncs; confirm a wrong password correctly fails with a `401` and
   does **not** leak whether the username was valid (constant-time comparison — `bcrypt.compareSync`
   already gives you this for the password half; the username comparison should also not
   short-circuit in an observably different way, though for a low-value credential like this it's a
   minor concern, not a blocker).

### Step 14 — Security review checklist

- [ ] `routes/repo.routes.js`'s `/apk/:id` and `/icon/:id` routes resolve `id` only against the
      manifest (`pluginsSvc.getPluginFilePath(id)` / `getPluginIconPath(id)`) — **never** build a
      filesystem path directly from user input (no `path.join(PLUGINS_DIR, req.params.filename)`
      anywhere), which is what prevents path traversal (`../../etc/passwd`-style) entirely, since
      `id` values only ever map to paths that already exist in the manifest.
- [ ] `/repo/*` is confirmed unreachable when `PLUGIN_REPO_ENABLED` is false (404, not just
      hidden-but-working).
- [ ] Confirm the `express.static` mounts elsewhere in `server.js` (e.g. `/branding`,
      `/mutual-aid-logos`) don't accidentally overlap with `/repo` in a way that could expose
      `data/plugins/` directly without going through the id-based routes.
- [ ] `archiver`/zip building has no untrusted input path (it only ever zips a string you generated,
      never a user-supplied file), so there's no zip-slip risk here — confirm that stays true if
      this is ever extended to zip real files instead of a generated string.
- [ ] Rate limiting: check whether TAK Portal already has global rate limiting (`express-rate-limit`
      or similar) applied ahead of all routes; if so, confirm `/repo` inherits it. If not, this is a
      good moment to add a light one specifically to `/repo` (e.g. 60 req/min per IP) since it's now
      an endpoint reachable without an Authentik login.

### Step 15 — Documentation

Add `docs/atak-plugin-repo.md`:
- What this feature is, in plain language, for the audience running TAK Portal (agency IT admins,
  not necessarily developers).
- Screenshot placeholders: the new Plugin Manager panel, and ATAK's own Update Server Preferences
  screen with the URL filled in.
- The exact steps a field-device admin needs to follow on the ATAK side (Settings → TAK Package Mgmt
  Preferences → …), written for a non-developer.
- A short troubleshooting section: "plugin not showing up" → check the eligible/total count in the
  admin panel; "ATAK says Update Server must be HTTPS" → confirm your public URL is actually
  `https://`, not proxied incorrectly; "device keeps re-downloading the same APK" → likely a
  `sha256` mismatch, re-run the backfill script.

Link this new doc from the main `README.md`'s feature list / table of contents, matching how the
other `docs/*.md` guides are already linked.

### Step 16 — Rollout

1. Update `CHANGELOG.md` (existing file — follow its current format) with a new entry describing the
   feature.
2. Open the PR against `AdventureSeeker423/TAK-Portal` `main`, referencing this design doc's summary
   in the PR description (not the whole file — link back to it or paste the "Design decisions" table
   from §3 as the executive summary).
3. Call out explicitly in the PR description that this introduces the **first unauthenticated
   (or separately-authenticated) public routes** in the app, distinct from the Authentik-gated
   admin surface, since that's a meaningful architectural precedent worth a maintainer's explicit
   sign-off, not just a routine feature addition.
4. If maintaining as a private fork instead of upstreaming: still keep the branch structured as
   above so it stays rebase-friendly against upstream `main` as TAK Portal continues to evolve.

---

## 5. File change summary

| File | Change |
|---|---|
| `package.json` | add `app-info-parser`, `archiver` (or existing zip lib), confirm `bcrypt` already present |
| `services/apkInspect.service.js` | **new** — SHA-256 + APK manifest metadata extraction |
| `services/productRepo.service.js` | **new** — `product.inf` text generation + `.infz` streaming |
| `services/repoAuth.middleware.js` | **new** — optional Basic Auth gate for `/repo` |
| `services/plugins.service.js` | extend `addPluginFromFile`/`addPluginFromUrl`/`downloadTakGovPlugin` to call `apkInspect`; add `getPluginIconPath` |
| `routes/repo.routes.js` | **new** — device-facing `/repo/*` endpoints |
| `routes/plugins.routes.js` | add `GET/POST /api/plugins/repo-settings` |
| `server.js` | mount `/repo` route (outside `requirePermission`) |
| `views/plugin-manager.ejs` | new "ATAK Update Server" panel |
| `settings.example.json` | add `PLUGIN_REPO_*` keys |
| `assets/plugin-icon-placeholder.png` | **new** — fallback icon |
| `scripts/backfill-plugin-metadata.js` | **new** — one-time migration for pre-existing manifest entries |
| `tests/productRepo.test.js`, `tests/apkInspect.test.js` | **new** |
| `docs/atak-plugin-repo.md` | **new** — admin-facing guide |
| `docs/caddy.md` | note about `/repo` needing to be proxied |
| `README.md` | link the new doc |
| `CHANGELOG.md` | entry |

---

## 6. Appendix — quick protocol cheat sheet

```
Device preference:
  appMgmtEnableUpdateServer = true
  atakUpdateServerUrl       = https://portal.example.org/repo/

Request flow:
  HEAD https://portal.example.org/repo/<abi>/product.infz   (probe, may 404 → fallback)
  HEAD https://portal.example.org/repo/product.infz         → 200 (or 401 → Basic Auth retry)
  GET  https://portal.example.org/repo/product.infz         → application/zip containing product.inf

product.inf line (13 fields, comma-separated):
  Android,plugin,<packageName>,<simpleName>,<version>,<versionCode>,
  <absolute apkUrl>,<absolute iconUrl>,<description>,<sha256>,<minSdk>,<pluginApiVersion>,<sizeBytes>

APK fetch:
  HEAD/GET https://portal.example.org/repo/apk/<pluginId>    → application/vnd.android.package-archive
  Icon:
  HEAD/GET https://portal.example.org/repo/icon/<pluginId>   → image/png
```
