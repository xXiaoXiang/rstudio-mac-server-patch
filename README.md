# RStudio Server and Manager for arm64 macOS

This community port separates the Server engine from its native management app.
R and Conda are installed separately. Download installers from
[Releases](https://github.com/xXiaoXiang/rstudio-mac-server-patch/releases).

| Branch | Maintained code | Release tags |
| --- | --- | --- |
| `server-base` | arm64 dependencies, Open Directory/PAM, Server/browser UI, initial configuration and system-service lifecycle | `server-v2026.11.1+204` |
| `main` (default) | independent native Manager, service controls, user/admin help, shared Conda R and optional `rstudio` group library sharing | `manager-v1.1.0` |

`main` incorporates `dev/shared-conda-r` and all previous `main` changes. The old
development branch remains available as history. Server patches live only on
`server-base`; Manager sources are ordinary files under `manager/`, without an
upstream RStudio checkout or build dependencies.

## Choose an installer

- **Server Base** (`RStudioServerBase-<RStudio-version>-arm64.pkg`): Server engine,
  matching browser UI, PAM configuration, service identity and minimal service host.
- **Manager only** (`RStudioServerManager-<manager-version>-arm64.pkg`): the
  management app and its helpers. Use this to update controls/help/Conda features
  while keeping the installed Server and active R sessions.
- **Full** (`RStudioServer-<RStudio-version>-Manager-<manager-version>-arm64.pkg`):
  the same Manager component plus the latest verified, published Server Base.
  The Server is reused as a component; it is not recompiled for Manager releases.

Server Base installs one visible app, `/Applications/RStudioServer.app`, which
contains the signed service host and opens the separately versioned Manager.
Manager binaries/helpers live under `/Library/Application Support/RStudioServer/Manager`;
no second app bundle is installed. Its installer removes the earlier standalone
Manager app after checking its bundle ID and confirming it is not running. The
Manager also supports previously released all-in-one Server installations.
Close the Manager window before a Manager-only update. Quit all Server R sessions before a
Base or Full update. Settings, accounts and user homes are preserved.

A first Base installation prepares authentication/configuration, enables startup
and starts the service. macOS may require administrator approval under **System
Settings → Login Items** before it can run. Base upgrades preserve an explicitly
disabled startup setting. Manager-only installation does not change service state.

Apps are currently ad hoc signed and PKGs are unsigned. Developer ID signing and
Apple notarization are not configured. These are community packages, not official
Posit releases. Installation and administration: [Server guide](docs/SERVER.md).

## Independent release workflows

**Build and publish macOS Server Base** runs every Monday at **04:23 UTC / 12:23
Hong Kong**. The workflow is on the default branch for GitHub scheduling, but it
checks out and pins `server-base` before planning/building. It watches numeric
upstream tags from `2026.11` onward, excludes preview/development suffixes, and
builds up to four unpublished versions per run using `macos-26` arm64. A normal
weekly check does not rebuild a published Base because Manager or patch files
changed. An explicit `upstream_tag` dispatch can rebuild that Base deliberately.
Native dependency caches retain the existing release/dependency keys.

**Build and publish macOS Manager** runs when a `manager-vX.Y.Z` tag is pushed.
Set `manager/VERSION` to the same version before tagging. Each release includes
Base, Manager-only and Full PKGs together, matching Manager source, checksums and provenance.
The workflow downloads the newest published Base and verifies its GitHub asset
digests, checksums, architecture and provenance before composing the Full PKG.
It never installs Server build dependencies or compiles RStudio.

After a successful Base workflow, the Manager workflow refreshes the latest
published Manager's Full variant if a newer Base exists. It reuses the exact
published Manager PKG, including its signature; no Manager rebuild is needed. Its Manager source tag
stays fixed; obsolete Full PKG assets are removed only after the new assets pass
verification. The latest Manager release retains three current PKG choices. Checks
with no new Base, and Base runs before the first Manager release, skip this work.

Manual Manager dispatch defaults to **publish=false** for build artifacts only.
If no `manager_tag` is supplied, it uses the selected branch's `manager/VERSION`;
an explicit tag checks out that source. Publishing creates a missing version tag
at that exact commit and never moves an existing Manager tag.

Release namespaces are separate, so existing `v2026.*` all-in-one releases are
preserved. The first split release needs a successful Base build before the first
Manager tag is published. Both workflows keep build artifacts for 90 days; matching
source/provenance/checksums are also release assets. GitHub automatic source archives
contain the small repository for the tagged component, not the full RStudio tree.

## Build Manager locally

On an arm64 Mac with Xcode Command Line Tools, CMake and Ninja:

```sh
bash tools/build-manager.sh "$(cat manager/VERSION)" dist
python3 -m unittest discover -s tests -v
```

This builds and packages Manager without downloading or compiling RStudio. To
build Server Base, check out `server-base` and follow its README. Build directories,
dependencies, private configuration, generated installers and signing keys are
not committed. Detailed maintenance: [Maintaining both components](docs/MAINTAINING-SERVER.md).

## License

Source and tooling are provided under AGPL-3.0; see [COPYING](COPYING). Upstream
copyright and license notices remain with the code and packages.
