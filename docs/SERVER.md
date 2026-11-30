# Server Base installation and administration

This branch owns the arm64 Server engine and system-service package. See the
[Base README](../README.md) for build/install instructions. Native controls, account
help and shared Conda management are developed independently on `main`:

- [Installation and admin guide](https://github.com/xXiaoXiang/rstudio-mac-server-patch/blob/main/docs/SERVER.md)
- [Component maintenance](https://github.com/xXiaoXiang/rstudio-mac-server-patch/blob/main/docs/MAINTAINING-SERVER.md)

Base retains the original service identity and filesystem paths. Initial installs
request automatic startup; upgrades preserve an explicitly disabled setting.
Manager-only updates do not change the Server installation or restart it.

Full uninstall also removes the separately installed Manager payload from
/Library/Application Support/RStudioServer/Manager and forgets its package receipt.
Older Manager installations are recognized by their receipt; new packages include
an ownership marker. Quit Manager and Server R sessions before uninstalling.
Additional administrator files, shared Conda environments and user data are retained.
Service-only removal retains Manager.
