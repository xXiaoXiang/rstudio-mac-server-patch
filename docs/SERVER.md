# Native RStudio Server and Manager on macOS

The Server and native Manager are independent packages for arm64 macOS 13+.
Server Base installs `/Applications/RStudioServer.app`; its small executable owns
the background service, while its resources contain rserver, rsession and the
matching browser UI. The separately versioned Manager executable and helpers live
under `/Library/Application Support/RStudioServer/Manager`. The service host in
the signed Server app launches its UI, so there is only one visible app. Electron
Desktop remains `RStudio.app`.

## Install and update

Install R separately (for example native Homebrew R). Choose the **Full** PKG for
a new installation, or install **Server Base** and then **Manager only**. The Full
installer includes the original two component packages and records them separately.
Manager only also works with the previously released combined RStudioServer.app.
When upgrading from that release, quit its standalone Manager first; the new
Manager installer removes that matching old app bundle after verifying its ID.

Before updating Base or Full, quit every R session with **Session → Quit Session**;
closing a browser tab is insufficient. Before updating Manager only, close its
window; Server sessions can remain running. A Manager-only update changes
neither Server files nor its running/startup state. Existing user homes, account
records and administrator configuration are retained.

On first Base installation the PKG creates the service identity, PAM configuration
and absent `/etc/rstudio/rserver.conf`, then requests background startup and starts
the service when allowed. Approve **RStudio Server** in **System Settings → Login
Items** if macOS asks. A background LaunchDaemon runs before graphical login; it
is not an Open at Login application. Apple controls that approval. Upgrades restore
previously enabled startup and preserve deliberately disabled startup.

The service identity is a hidden, non-interactive `rstudio-server` system account
with an unused UID/GID below 500. It is separate from RStudio sign-in users. launchd
starts rserver with root authority so it can launch each authenticated user's
session under that user's UID and private home. Quitting Manager does not stop Server.

Apps are currently ad hoc signed and the PKGs unsigned. Developer ID signing and
notarization remain separate distribution steps. R, Homebrew and Conda are not
bundled. The [README](../README.md) describes the release assets and workflows;
[maintenance](MAINTAINING-SERVER.md) describes source builds and versioning.

## Service and configuration controls

Open **RStudioServer.app**. Its launcher opens the Manager window, which shows running and automatic
startup states, with independent start/stop and enable/disable controls. Enabling
startup requests registration through the installed Base service host. If approval
is pending, follow the System Settings shortcut. A manual start with startup disabled
runs until stopped or rebooted. Changing startup or Server state requires the same
macOS authorization as the installed Base. Opening RStudioServer.app forwards to
Manager when it is installed.

Service commands remain available without Manager:

If Manager is absent or fails to launch, opening RStudioServer.app shows the
Server process and automatic-startup states, selectable CLI instructions, Copy
Commands, a Login Items settings shortcut, and Refresh Status. The process state
does not establish HTTP readiness. `approval-required` means macOS is waiting for
background-item approval; it does not mean that the Server is running.
The same instructions are available without opening a window:

```sh
/Applications/RStudioServer.app/Contents/MacOS/RStudioServer --service-help
sudo /Applications/RStudioServer.app/Contents/MacOS/RStudioServer --enable-service
# Approve RStudio Server in System Settings > General > Login Items & Extensions.
sudo /Applications/RStudioServer.app/Contents/MacOS/RStudioServer --disable-service
```

Run each command only for the operation you intend. Enabling startup can return
exit 3 while approval is pending; approve the background item before starting.
Disabling startup unregisters/stops the job. A manual start does not enable
startup at boot. After approval, use the commands below and verify the configured
HTTP address (the default is http://127.0.0.1:8787/).

```sh
sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/rstudio-server start
sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/rstudio-server stop
sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/rstudio-server restart
/Applications/RStudioServer.app/Contents/MacOS/RStudioServer --service-status
```

The browser URL is http://127.0.0.1:8787 with the default configuration:

```ini
www-address=127.0.0.1
auth-none=0
auth-validate-users=1
```

**Admin Info → Open /etc/rstudio in Finder** opens the configuration directory.
Use an administrator editor to change `rserver.conf` or create `rsession.conf`.
Set `www-address`/`www-port` for networking, and `rsession-which-r` for an explicit
R installation. launchd does not read shell profiles; its PATH includes native
Homebrew locations. Restart Server after configuration changes. For example:

```sh
sudo /usr/bin/nano /etc/rstudio/rserver.conf
sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/rstudio-server configure-network 127.0.0.1 8787
```

The network helper validates numeric addresses/ports, preserves unrelated settings
and retains `rserver.conf.previous`. Authentication remains enabled by default.

## Remove components

Quit Server R sessions before uninstalling Base:

```sh
sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/uninstall-rstudio-server
```

This removes the Base app, service registration and installer-owned service identity.
User accounts/homes, modified or pre-existing settings, logs and database are
preserved. Full uninstall also removes installed Manager files from
`/Library/Application Support/RStudioServer/Manager` and forgets its receipt.
Extra administrator-added files are retained; empty support directories are removed.
Shared Conda environments and R package libraries are preserved. Service-only
removal retains Manager. If you selected Conda R, use
**Use System R** before removing Manager because that R selection uses Manager's
session launcher. Removing or updating Manager does not uninstall Base.

## Optional package-library sharing with an rstudio group

macOS supports supplementary local groups and inheritable file-system ACLs.
**Admin Info → Shared R Library Help…** generates commands for creating the
`rstudio` group, adding/removing a user, granting/removing package-library ACLs,
and choosing a library inside R. The window only displays/copies commands;
administrators choose which ones to run in their own Terminal. Creating an
account, creating a group, or selecting Conda R does not enable shared writes.

The group supplements each account's existing groups. It does not change its
UID, primary `staff` group, hidden status, private home or authentication policy.
For example, after creating the group, an administrator can enroll an account:

```sh
sudo /usr/sbin/dseditgroup -o create -r 'RStudio shared R library users' rstudio
sudo /usr/sbin/dseditgroup -o edit -a r_user1 -t user rstudio
/usr/sbin/dseditgroup -o checkmember -m r_user1 rstudio
```

Inspect a pre-existing group instead of recreating it. Quit the user's R session
and reconnect after changing group membership so the new process receives the
updated supplementary groups. Hiding an account in the login window does not
affect group membership or permission to use R.

The help window restricts generated library targets to:

| R installation | Package library to share |
| --- | --- |
| Homebrew R 4.6 | `/opt/homebrew/lib/R/4.6/site-library` |
| Selected Conda prefix | `<prefix>/lib/R/rstudio-library` |

For another Homebrew R minor version, edit the version field. The target must
already exist and must not be a symlink. The ACL commands use `find -P`, affect
existing directories/files and set directory inheritance for future packages,
including packages installed with a restrictive umask. Other ACLs and ownership
are preserved. Do not grant access to the whole Homebrew/Conda prefix or to R's
base package directory (`lib/R/library`).

Write access and default installation location are separate. Homebrew R normally
places a user's home library first, even if the shared site library is writable.
Users can choose the shared destination explicitly:

```r
shared <- "/opt/homebrew/lib/R/4.6/site-library"
install.packages("PACKAGE_NAME", lib = shared)
```

To prefer it for a session, use this guarded block; users may put it in their own
`~/.Rprofile` for future sessions. The manager does not edit personal profiles.

```r
shared <- "/opt/homebrew/lib/R/4.6/site-library"
if (dir.exists(shared) && file.access(shared, 2L) == 0L) {
  .libPaths(c(shared, .libPaths()))
}
```

**Remove Group ACL** removes the listed `rstudio` grants, including inherited
entries. Existing file owners may still modify their own files; removing a group
grant does not revoke ownership. Inspect existing ACLs before changing them.
Earlier development environments with an `everyone` write ACL require explicit
review/removal of that broader ACL before access can be limited to `rstudio`.
Group sharing is for mutually trusted users: any writer can alter code loaded by
others. R's `00LOCK` directories can cause simultaneous package installs to need
retrying. User/project startup files and renv remain free to select other libraries.

## Shared Conda R environment

Open **R Environment…** in the manager to select one Conda environment for every
Server user. The Server continues to run as one authenticated service; each R
session still runs under its user's UID and private home.

**Use Conda R** accepts an existing arm64 Conda
environment containing R. Miniforge, Miniconda and Anaconda environments use the
same prefix layout. Choose the environment folder, not its R executable. Paths
must not contain whitespace or shell metacharacters. **Use System R** restores
the R-related server settings saved before the first selection. With the default
configuration, this restores system R and users' home package libraries. Existing
custom R or library settings still apply; individual project/user startup files
can also override R's library defaults.

The selected environment uses these settings:

- `rsession-which-r=<prefix>/bin/R` and
  `rsession-ld-library-path=<prefix>/lib` select R and its native libraries.
- A bundled session launcher sets `CONDA_PREFIX`, adds `<prefix>/bin` to `PATH`,
  and restores macOS `DYLD` library paths immediately before executing
  `rsession` as the authenticated user.
- For a member of `rstudio` who can write to `<prefix>/lib/R/rstudio-library`,
  `R_LIBS_USER`, `R_LIBS` and `--r-libs-user` select that shared package library.
  Other users retain their personal library defaults. The administrator enables
  group writes separately using **Shared R Library Help…**; Conda's
  `<prefix>/lib/R/library`, R executable and other files stay protected.
- When the environment contains Python, `RETICULATE_PYTHON` selects it.

The launcher does not run `conda init`, shell profiles or arbitrary activation
hooks. Packages requiring custom activation hooks may need additional setup.
User/project R startup files and renv remain available; this is a default shared
library, not a restriction on users choosing project libraries.

Do not run privileged R processes using the shared package library. Packages in
this library are separate from Conda's package records. Selecting a Conda R
installation alone does not create a group or grant shared write permission.

Quit all active R sessions using **Session → Quit Session**, then stop the Server
before switching R, creating an environment, changing Conda packages or removing
an environment. The helper refuses changes while sessions or the service remain.
It does not kill sessions or automatically restart the Server. Start the Server
and open new sessions after applying the setting. Mount external volumes before
starting the Server when they contain the selected environment.

### Create and manage environments

Set **Conda executable** to the base installation's `bin/conda`, for example
`/opt/conda/bin/conda`. Manager checks the executable, environment structure, arm64 R library and reported
R home. It does not enforce Conda/R ownership, group membership, or write modes
on the environment or its parent directories. Selecting an environment does not
change those permissions. System configuration and installation records retain
their existing protections.

Enter a managed environment name and numeric R/Python versions, then choose
**Create Environment**. New environments are created under
`/Library/RStudioServer/conda-envs/<name>` from conda-forge. Creating an environment
does not select it automatically. Choose its folder with **Use Conda R**.
The shared R package library is created with ordinary protected permissions;
administrators may opt in to group writes using the help commands above.

**Install / Update Packages** installs space-separated Conda package specifications
into that managed environment. Version constraints such as `r-base=4.6` are
accepted; channel URLs and command-line options are rejected. To update a package,
specify the desired version. Switch away from the environment and stop the Server
before modifying it. **Remove Environment…** requires confirmation and moves the
shared R package library into a sibling `<name>-retained-library.*` directory
before Conda removes the environment. Only environments created by the manager
can be modified or removed through these controls. Existing external environments
can be selected; their Conda packages remain managed by their administrator.

For an environment on an external disk, select the actual environment directory
(for example, /Volumes/External/conda/envs/shared-r), rather than its parent envs
directory. A successful selection means the configuration was saved; it does not
verify that the background Server can access the disk. Terminal, Manager's
administrator shell and the background Server have separate macOS privacy contexts.
Selecting the folder or running the selection command in Terminal does not grant
the Server access.

**Request External Disk Access…** launches the Base app in the foreground to
read the configured external environment's bin/R script. According to Apple's
NSRemovableVolumesUsageDescription documentation, accessing an external file
without implied consent can trigger the system removable-volume prompt. The Base
app includes a purpose string for that prompt. Choose Allow if macOS asks. Unlike
a file picker, this action requests access directly from the Base app's identity.

If macOS remembers a previous refusal, it may not ask again. The Base dialog can
copy this Apple-documented reset command for you to run in your own Terminal:

    /usr/bin/tccutil reset SystemPolicyRemovableVolumes org.rstudio.RStudioServer

Resetting clears this app's existing removable-volume decision; it does not grant
access. Retry the foreground request afterwards. Do not reset all privacy grants.
Restart Server and check a new R session after the prompt. A successful foreground
read does not verify that the background daemon can access the same disk.

In the observed failure, rserver could not read the external bin/R and exited with
Operation not permitted; Files and Folders did not offer a Removable Volumes switch.
If the foreground request does not solve background access, **Open Full Disk
Access** opens that settings page and **Show RStudioServer in Finder** reveals the
app. Click +, add /Applications/RStudioServer.app, enable it and restart Server.
This is broad protected-file access and requires the administrator's manual choice.
The app cannot enable it itself.

To avoid that grant, create an environment on the startup disk outside protected
folders, such as /Library/RStudioServer/conda-envs. An /opt/conda symlink pointing
to an external disk still requires access to the external disk. Recreate Conda
environments at their new prefix rather than moving directories with embedded
absolute paths. **Copy Command & Open Terminal** can apply configuration if the
Manager administrator shell is denied; it does not authorize Server disk access.
Disk grants do not change Unix ownership or write modes.

The manager requests administrator authorization and keeps its window responsive
while Conda solves/downloads packages. Conda operations use a clean environment,
conda-forge and the classic solver, without loading the invoking user's Conda
plugins or shell initialization. Conda is installed separately; the Server PKG
does not bundle a Conda distribution.

CLI equivalents after installing Manager:

```sh
sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-conda create /opt/conda/bin/conda shared-r 4.6 3.14
sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-conda select /Library/RStudioServer/conda-envs/shared-r
# Quit sessions and stop Server before restoring:
sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-conda system
```

`/etc/rstudio/shared-conda-prefix` stores the selection. Original R settings remain
in `/etc/rstudio/.shared-conda-original` until shared mode is disabled. Uninstall
preserves environments, shared R packages and administrator-modified configuration.
Before uninstalling permanently, use **Use System R** to restore configuration
that refers to the bundled launcher.

## Access to macOS protected folders

macOS privacy controls can deny a session access to Documents, Desktop and
Downloads even when the authenticated UID owns those folders. A graphical login
is not required to initialize the user's home. In the tested VM, granting
**RStudioServer.app** access in **System Settings → Privacy & Security → Full
Disk Access**, then reconnecting the session, allowed access to protected folders.
This grants broad privacy access to the trusted Server app; ordinary Unix file
ownership and permissions still apply. Granting this access is an administrator's
choice. For projects that do not need protected folders, use a private directory
such as ~/Rprojects or a custom account home on your chosen storage.

## Authentication and account preferences

The shipped /etc/pam.d/rstudio profile uses macOS pam_opendirectory.so for both
password authentication and account-policy validation. no_check_shell allows
RStudio-only accounts with /usr/bin/false as their login shell; home-directory
and enabled-account checks remain in effect. Disabling an account or removing
its usable password also prevents this password-based web authentication.

Normal local accounts begin at UID 501. The automatic minimum UID is therefore
501 on macOS, while Linux keeps its existing detection and fallback. An
administrator can override auth-minimum-user-id and restrict access using
auth-required-user-group.

Account visibility is independent of Server support. Administrators may choose
visible users, hidden users, or dedicated RStudio-only users. IsHidden affects
login-window presentation; it is not an authentication or isolation boundary.
A non-login shell alone should not be treated as a complete policy forbidding
all graphical or remote access.

### Create a hidden RStudio user with an explicit home

Open **Admin Info** in Manager, enter the account name and home directory,
choose whether it is hidden, then copy the **Create User** command into Terminal.
The helper uses macOS utilities and does not require Python or Homebrew. Example:

    sudo /bin/mkdir -m 755 /Users/RStudioHomes
    sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-users create-user rstudio_alice --home /Users/RStudioHomes/rstudio_alice --hidden

The storage parent must already exist; mkdir is needed only once. Account
creation securely prompts for a password in Terminal. Sign in to the Server with
rstudio_alice and that password. The account has its own UID, staff primary group,
/usr/bin/false login shell, and a private 0700 home. Use --visible instead of
--hidden, or omit both, for a visible account. No existing account or home is
adopted, overwritten or recursively chowned.

Storage paths must be root-owned and must not be group/world-writable, including
their resolved ancestors. For an external volume, mount it first and enable file
ownership. An administrator can prepare a dedicated APFS volume, for example:

    sudo /usr/sbin/diskutil enableOwnership /Volumes/RStudioData
    sudo /usr/sbin/chown root:wheel /Volumes/RStudioData
    sudo /bin/chmod 755 /Volumes/RStudioData
    sudo /bin/mkdir -m 755 /Volumes/RStudioData/RStudioHomes
    sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-users create-user rstudio_alice --home /Volumes/RStudioData/RStudioHomes/rstudio_alice --hidden

Use the actual mounted volume name. The volume must be mounted and unlocked
before the user starts an R session; a login-screen hidden account does not
automatically unlock external storage.

Choose **Change Visibility** or **Delete User** in the help window for their
individual commands. Only accounts created by this helper can be modified by it:

    sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-users set-user-visibility rstudio_alice visible
    sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-users set-user-visibility rstudio_alice hidden
    sudo /Library/Application\ Support/RStudioServer/Manager/bin/rstudio-server-users delete-user rstudio_alice

Quit all of that user's sessions before deletion. Deletion refuses active
processes and changed account identities. It preserves the home and changes its
top directory to root:wheel, mode 0700, so another account cannot inherit access
through UID reuse. The helper retains its UID allocation history under the
root-only /var/db/rstudio-server/accounts directory. Passwords are never supplied
in command arguments. Server group restrictions, if configured, still apply.

Each session uses its authenticated system account. Private home directories
must have restrictive ownership and permissions. Directory Service's
NFSHomeDirectory may point to an administrator-selected directory on another
volume, provided the volume enforces ownership, is mounted when needed, and is
accessible to the account. A shared HOME value without distinct UIDs would not
provide this separation.

## Uninstall and retained data

To replace a development build with a release build, install the new PKG over
the existing app after quitting Server sessions and Manager. A full
uninstall is optional for this upgrade; it can remove unchanged default settings
and unregister startup, so startup may need to be enabled again after reinstall.

Choose **Uninstall Server** in Admin Info for the removal command, or run:

    sudo /Applications/RStudioServer.app/Contents/Resources/app/bin/uninstall-rstudio-server

First choose Session > Quit Session in every active Server session, then quit
RStudio Server Manager. Closing browser tabs alone does not quit sessions.
The uninstaller unregisters/stops the LaunchDaemon,
removes only the service user/group created by this installer (checking their
identities), removes unchanged installer-created PAM/default configuration,
removes empty installer-created directories, forgets the package receipt and
removes /Applications/RStudioServer.app. It also removes Manager's executable,
helpers, license and installation marker from its Application Support directory,
including installations of older Manager packages identified by their receipt.
It preserves additional administrator files and shared Conda environments.
It preserves pre-existing or modified
configuration, end-user accounts and homes, logs, database, backups and account
management records. Retained standard Server data/log directories become
root-owned/private before the installer-owned service identity is removed.
On reinstall rserver assigns its database/runtime ownership to its service user.

Removing an end-user account is a separate explicit delete-user command. Use it
before uninstalling the app if desired. User data is never recursively deleted.
Dragging the app into Trash cannot execute uninstall scripts on macOS; use the
uninstaller first. Uninstalling does not require changing RStudio Desktop.
R, Homebrew and source-build dependencies are separate from the app installation
and remain installed.
