# Maintaining Server Base and Manager

## Branch ownership

`main` is the default Manager development branch. It was fast-forwarded from
`dev/shared-conda-r`, which already contained the former `main` release/workflow
fixes. The old branch remains intact. Manager Objective-C sources, its account and
Conda helpers, tests and packaging are maintained directly under `manager/`,
`tests/` and `tools/`.

`server-base` owns the checksummed RStudio patch series and Server release tools.
Its source branch in the local ignored RStudio checkout is `macos-server/base`,
based on `v2026.11.0+203`: native dependencies, Open Directory authentication, and
the independent Base package/service interface. Patch revision 6 contains no
management window, user-management implementation or Conda-management UI.
The former combined source branch `macos-server/shared-conda` remains intact.

GitHub only schedules workflows from its default branch. Therefore the two build
workflow definitions live on `main`; the Base workflow checks out `server-base`
and passes that exact commit to all build and publication jobs. A copy of the
Base workflow on `server-base` also permits dispatch there. When changing that
workflow, synchronize both copies. The Base branch has its own validation workflow.

## Stable installation/service interface

Base keeps `/Applications/RStudioServer.app`, bundle ID `org.rstudio.RStudioServer`,
PKG ID `org.rstudio.RStudioServer.pkg`, service label `com.rstudio.launchd.rserver`
and the existing `/etc/rstudio`, state/database/log paths. Its small native
`Contents/MacOS/RStudioServer` host owns SMAppService registration and exposes
`--service-status`, `--enable-service`, `--disable-service` and `--validate-network`.
Exit 3 when enabling means macOS approval is required. The installer must not claim
the daemon is running before approval. Fresh installations request startup;
upgrades preserve the previously disabled/enabled choice.

Manager has a separate PKG identity, `org.rstudio.RStudioServerManager`, and
installs its accessory UI executable/helpers under
`/Library/Application Support/RStudioServer/Manager`. It is not a Finder/Launchpad
app. The signed `/Applications/RStudioServer.app` bundle has a stable launcher
that opens the external Manager UI, so Manager-only updates leave the Base bundle
and its SMAppService registration unchanged. The Manager-only installer updates
only the Manager files;
it must not replace Base, mutate settings, require R sessions to quit, register a
service, or restart Server. Its own UI must be closed before replacement.

Manager owns `rstudio-server-users`, `rstudio-server-conda` and `rsession-conda`
inside its bundle. The Conda wrapper executes the installed Base's real rsession,
so it can be updated with Manager. Base retains a tiny forwarding wrapper at the
old Conda launcher path for preview configurations. The Base admin CLI forwards
account/Conda commands to Manager; its service/configuration commands are independent.
Base's installation-only account/directory primitives do not include Manager's
interactive user-management implementation.

A Full PKG is an ordered product containing the two original component PKGs.
It preserves their component receipts and the Server Base payload/signature;
it does not unpack/rewrite the Server app or compile Server again.

## Release Manager

1. Update `manager/VERSION` with a new stable semantic version and make the feature
   changes on `main`.
2. Run `bash tools/build-manager.sh "$(cat manager/VERSION)" dist` and
   `python3 -m unittest discover -s tests -v`. CI additionally checks release logic
   on Linux; macOS checks compile/package the actual app and exercise its helpers.
3. Commit/push `main`, then push the matching `manager-vX.Y.Z` tag. This builds and
   publishes Base, Manager-only and Full installers together. The standalone Base is copied
   unchanged from the verified Base release; Server is not recompiled for this step. The first Manager release requires
   a published `server-v*` Base with provenance and checksums.

The Full variant uses the numerically newest stable Base. A missing or incomplete
newest Base fails validation instead of silently using an older one. Manager source
commits and tags are immutable; publication verifies every uploaded asset digest
before editing the release or removing an obsolete Full variant. The automatic
Base-completion trigger refreshes the latest published Manager using its existing
source tag and skips when that Base is already included.

Manual dispatch can build without publishing. Keep Manager versioning independent
of RStudio: do not change Server metadata or re-export its patches for UI features.

## Release or rebase Server Base

Use a separate worktree so Manager work is unaffected:

```sh
git worktree add ../rstudio-server-base server-base
cd ../rstudio-server-base
git clone --depth=1 --branch 'v2026.11.0+203' https://github.com/rstudio/rstudio.git upstream
python3 tools/release.py apply --source upstream --tag 'v2026.11.0+203'
bash tools/build-macos.sh "$PWD/upstream" 'v2026.11.0+203' "$PWD/dist"
```

Rebase the maintained RStudio source branch using its explicit upstream boundary,
not unrelated upstream development history. Export only the focused commits:

```sh
python3 tools/export-patches.py --source /path/to/rstudio-source \
  --base v2026.11.0+203 --branch macos-server/base --revision 6
```

Increment the revision when Base patches change. Weekly detection only builds new
upstream versions; use an explicit `upstream_tag` workflow dispatch to replace an
existing Base after a deliberate Base fix. The `server-v*` tag's original source
snapshot remains fixed; provenance links the exact replacement patch commit.
Before the first split release, dispatch the Base workflow once. Existing legacy
all-in-one releases are preserved rather than reclassified as Base packages.

Account/PAM HTTP probes and reboot/uninstall tests require an administrator-chosen
VM run. They are separate from compile/packaging tests. On 2026-11-30 the real
`r_user1` (UID 502) temporary group/ACL probe passed: denial before grant, inherited
write access, nonmember denial, package install/load in the shared default library,
and denial after membership removal. Temporary group and library cleanup was
confirmed. This validates ACL/library behavior, not installation of the newly
split Base/Full package or reboot behavior.
