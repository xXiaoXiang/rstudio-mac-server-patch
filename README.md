# RStudio Server Base for arm64 macOS

This branch maintains only the Server port, native dependencies, Open Directory
PAM integration, matching browser UI, initial configuration and system-service
lifecycle. The independent native Manager is developed on the default
[`main`](https://github.com/xXiaoXiang/rstudio-mac-server-patch/tree/main) branch.

The checksummed patch series applies to numeric official tags from 2026.11 onward;
the supported baseline is `v2026.11.0+203`. No full upstream fork is stored here.
The local maintained source branch is `macos-server/base`. Its minimal native
service host retains `/Applications/RStudioServer.app` and the original service
identity. Management windows and interactive account/Conda helpers live in
`RStudioServerManager.app`, in a separate installer and update cycle.

## Build

On an arm64 Mac with Xcode Command Line Tools and Homebrew:

```sh
git clone --depth=1 --branch 'v2026.11.0+203' https://github.com/rstudio/rstudio.git upstream
python3 tools/release.py apply --source upstream --tag 'v2026.11.0+203'
bash tools/build-macos.sh "$PWD/upstream" 'v2026.11.0+203' "$PWD/dist"
```

The result is `RStudioServerBase-<RStudio-version>-arm64.pkg`, the full patched
source, provenance and checksums. The tools select version metadata from the
requested official tag and install release-specific dependencies. No system
Server installation or session/account test is performed during the build.
R is installed separately on the destination Mac. Apps are currently ad hoc
signed and PKGs unsigned; Developer ID signing/notarization are separate steps.

## Install and update

A first installation provisions absent authentication/configuration, a dedicated
hidden service identity, and requests system startup. It starts the background
Server when macOS allows registration. Approve RStudio Server under **System
Settings → Login Items** when requested. An upgrade preserves disabled startup,
existing settings and user homes; quit active R sessions before updating Base.
Manager-only updates can leave Server sessions running.

The service and configuration CLI remains at
`/Applications/RStudioServer.app/Contents/Resources/app/bin/rstudio-server`.
`Contents/MacOS/RStudioServer` is a minimal SMAppService host; it opens the separate
Manager when installed. Account/Conda administration commands forward to Manager.
Base keeps installation-only identity/directory utilities and a tiny compatibility
forwarder for older Conda session-launcher paths.

## Automation and source maintenance

The default-branch **Build and publish macOS Server Base** workflow checks weekly
on Monday at 04:23 UTC / 12:23 Hong Kong. It pins this branch before planning and
building on `macos-26` arm64. It builds new numeric upstream tags, up to four per
run, and publishes `server-v*` releases with binary/source/provenance/checksum
assets. Preview/development tags and old legacy all-in-one releases are separate.
Normal weekly checks do not rebuild published Base tags when Manager or patch
revision changes. An explicit manual `upstream_tag` can deliberately replace an
existing Base. Only publishing jobs can write releases.

Export focused source commits after their exact upstream boundary:

```sh
python3 tools/export-patches.py --source /path/to/rstudio-source \
  --base v2026.11.0+203 --branch macos-server/base --revision 6
python3 -m unittest discover -s tests -v
```

Guides remain outside the patches. Keep the Base workflow definition synchronized
with its default-branch copy because GitHub schedules only run on the default
branch. The Base validation workflow checks patches, compiles the service host and
runs non-mutating lifecycle tests. Real installation/upgrade/reboot behavior needs
VM validation; CLI tests do not establish it.

[Installation/admin guide on main](https://github.com/xXiaoXiang/rstudio-mac-server-patch/blob/main/docs/SERVER.md)
· [Component maintenance](https://github.com/xXiaoXiang/rstudio-mac-server-patch/blob/main/docs/MAINTAINING-SERVER.md)

Source and tooling are licensed under AGPL-3.0; see [COPYING](COPYING).
