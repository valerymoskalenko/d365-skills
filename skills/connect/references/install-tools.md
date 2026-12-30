# Install the tools

Read this when `pwsh`, `az` or `gh` isn't found, or the user asks to install the tools. The rules in [SKILL.md](../SKILL.md) apply.

The scripts need **PowerShell 7.4 or later** (`pwsh`) and the **Azure CLI** (`az`), on Windows and on macOS. A Mac needs Apple silicon (M1 or later). PAC CLI and Visual Studio Code aren't needed.

**1. Check.** Do this the first time on a computer, and whenever `pwsh` or `az` isn't found. These two commands only read, and work in zsh, bash, Git Bash and Windows PowerShell:

```text
pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
az version
```

If `pwsh` shows 7.4 or later and `az version` shows `azure-cli`, go to "Check access" in SKILL.md.

**On macOS, "not found" doesn't mean "not installed".** An app started from the Dock may not see the folders of these programs. Before you say that one is missing, try its full path:

```text
/usr/local/bin/pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
/opt/homebrew/bin/az version
```

If `/usr/local/bin/pwsh` works, don't install anything for it. Write `/usr/local/bin/pwsh` instead of `pwsh` in every command of this plugin's skills. The scripts find `az` and `gh` in the Homebrew folder themselves.

**2. Ask once.** Say what is missing and that installing changes this computer. Ask with options: install now, or not now. Install only after a yes.

- Never run `sudo`, and never ask for a password. The installer asks for it in its own window: Windows asks "Do you want to allow this app to make changes", and macOS asks for the Mac password.
- Install only from the sources below. Don't use other download sites or scripts.

**3. Install on Windows** with `winget`. Windows may ask for permission:

```text
winget install --exact --id Microsoft.PowerShell --source winget --accept-package-agreements --accept-source-agreements
winget install --exact --id Microsoft.AzureCLI --source winget --accept-package-agreements --accept-source-agreements
```

If `winget` isn't found, give the user these Microsoft pages: [PowerShell on Windows](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) (the MSI package) and [Azure CLI on Windows](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) (the MSI).

**4. Install PowerShell on macOS** with Microsoft's `.pkg` package, the way that [Microsoft recommends](https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-macos):

1. Run `uname -m`. If it isn't `arm64`, stop: the plugin doesn't support Macs with an Intel processor. Tell the user, and install nothing.
2. Find the newest stable release: `curl -fsSL https://api.github.com/repos/PowerShell/PowerShell/releases/latest`. Take the `browser_download_url` of the file that ends in `-osx-arm64.pkg`. Use it only if it starts with `https://github.com/PowerShell/PowerShell/releases/download/`.
3. Download it into a new folder: `mkdir -p "$TMPDIR/d365-install" && curl -fL -o "$TMPDIR/d365-install/powershell.pkg" "<link>"`.
4. Check the signature: `pkgutil --check-signature "$TMPDIR/d365-install/powershell.pkg"`. Continue only if it says `signed` and names `Developer ID Installer: Microsoft Corporation`. Otherwise delete the file and stop.
5. Open it: `open "$TMPDIR/d365-install/powershell.pkg"`. Tell the user to click through the installer and to enter the Mac password in its window. Wait until the user says it's done.
6. Check: `/usr/local/bin/pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'`. Then delete the folder: `rm -rf "$TMPDIR/d365-install"`.

**5. Install the Azure CLI on macOS.** Microsoft supports only [Homebrew](https://learn.microsoft.com/cli/azure/install-azure-cli-macos) for this.

- Check for Homebrew: `/opt/homebrew/bin/brew --version`.
- **If Homebrew is there,** run `/opt/homebrew/bin/brew update && /opt/homebrew/bin/brew install azure-cli`. It doesn't need a password.
- **If Homebrew is missing,** use its `.pkg` installer from the [latest Homebrew release](https://github.com/Homebrew/brew/releases/latest). Take the `.pkg` link from `curl -fsSL https://api.github.com/repos/Homebrew/brew/releases/latest`, only if it starts with `https://github.com/Homebrew/brew/releases/download/`. Download, check and open it as in step 4, but the signature must name a `Developer ID Installer` certificate. Show the user the name, and continue only after a yes. Then install the Azure CLI with `/opt/homebrew/bin/brew`.

**6. GitHub CLI (`gh`), only for a Business Central project on GitHub (AL-Go).** Check with `gh --version`, on macOS also with `/opt/homebrew/bin/gh --version`. If it's missing, ask as in step 2, and then:

- **Windows:** `winget install --exact --id GitHub.cli --source winget --accept-package-agreements --accept-source-agreements` ([GitHub CLI on Windows](https://github.com/cli/cli/blob/trunk/docs/install_windows.md)).
- **macOS:** `/opt/homebrew/bin/brew install gh`, with Homebrew as in step 5 ([GitHub CLI on macOS](https://github.com/cli/cli/blob/trunk/docs/install_macos.md)). Don't use the `.pkg` file: GitHub says that it isn't signed.
- **Sign-in,** after step 8: the user runs `gh auth login --hostname github.com --web` in their own terminal and chooses the account that works for this customer. Don't run it for them. The account must be able to read the repository. Listing secrets and variables needs a collaborator.

**7. d365bap.tools, only to create an environment** with the `environments` skill. It is an [open source module of the D365 community](https://github.com/d365collaborative/d365bap.tools), not from Microsoft. It needs PowerShell **7.6**: if `pwsh` is older, update it with step 3 or 4 first. The plugin uses only version 0.5.45. Ask as in step 2, and name the module, its version and its source, the PowerShell Gallery. After the yes:

- **Windows: for all users.** The folder for one user is often in OneDrive, which can disturb a module. It needs an administrator: Windows asks "Do you want to allow this app to make changes". Tell the user before you start it. Run this in PowerShell 7:

  ```powershell
  Start-Process -FilePath "$PSHOME\pwsh.exe" -Verb RunAs -Wait -ArgumentList '-NoProfile', '-Command', '"Install-Module -Name d365bap.tools -RequiredVersion 0.5.45 -Repository PSGallery -Scope AllUsers -Force"'
  ```

  If the user isn't an administrator, use the command for macOS.
- **macOS: for this user,** because all users would need `sudo`:

  ```text
  pwsh -NoProfile -Command 'Install-Module -Name d365bap.tools -RequiredVersion 0.5.45 -Repository PSGallery -Scope CurrentUser -Force'
  ```

It also installs the newest PSFramework, ImportExcel and Az.Accounts. Older versions of all four modules stay, but the user's own scripts load the newest one, unless they name a version. Say so before the yes. Then check it: `pwsh -NoProfile -Command 'Get-Module -ListAvailable d365bap.tools | Select-Object Version, ModuleBase'` must show 0.5.45. **Don't load the module or run its commands:** it would use the sign-in that is active. `Get-D365BapTools.ps1` of the `environments` skill then shows the account and the tenant that it uses for a project.

**8. Restart Claude.** Programs that were just installed are found only after Claude is closed completely and opened again. Tell the user to do this, then run step 1 again and continue with "Check access" in SKILL.md.
