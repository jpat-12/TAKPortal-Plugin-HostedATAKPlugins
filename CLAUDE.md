# CLAUDE.md: TAKPortal-Plugin-HostedATAKPlugins

Facts the code can't show. What it does: PLAN.md. Install and compatibility: README.md.

## Framework
Work here follows the TAK-Template-AgentWorkspace framework: its root CLAUDE.md plus
`templates/claude/CLAUDE.infra.md` (TAK Portal is a web front-end on a TAK host). Run
the template's secret-scan preflight and stage files by name before every commit.

## Shape
- This repo is only numbered patches (`patches/000N-*.patch`) plus `install.sh`, which
  applies them in order to an existing TAK Portal checkout. There is no code to build here.
- Patches target TAK Portal 1.3.58; the ATAK side targets 5.6.0.
- TAK Portal 1.3.74 and later has its own plugin hosting, and patch 0001 no longer applies to
  current TAK Portal. See the status note in PLAN.md before adding a patch.
- Read ATAK behavior from the published source (TAK-Product-Center/atak-civ). Never decompile the
  SDK: its license forbids it.

## Build environment
- Node, at whatever version the target TAK Portal's `package.json` `engines` requires.
- To change the feature: in a scratch TAK Portal checkout with the existing patches applied,
  commit the change, then `git format-patch -1 HEAD` and save it as the next
  `patches/000N-short-name.patch`.
- **Never edit an existing patch**: installs skip patches by commit subject, so a changed
  patch never reaches them.
- Tests run inside the patched checkout: `node tests/repoAuth.test.js`,
  `node tests/productRepo.test.js`, `node tests/apkInspect.test.js`, then `npm test`.

## Versioning
- No version file; each new numbered patch is the release unit.

## Never run without Jon asking
- `install.sh` against any real TAK Portal deployment (it runs `npm install` and rebuilds
  and restarts the container).
- Anything that pushes or tags.
- Never commit APKs, repo credentials, or real Portal hostnames.

## Done means
- Every patch applies cleanly, in order, to a clean TAK Portal 1.3.58 checkout.
- The three feature tests and TAK Portal's `npm test` pass in that checkout.
- Secret-scan preflight clean.
