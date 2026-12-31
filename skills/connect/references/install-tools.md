# Install the tools

Read this when `pwsh`, `az` or `gh` isn't found, or the user asks to install the tools. The rules in [SKILL.md](../SKILL.md) apply.

Every user needs **PowerShell 7.4 or later** (`pwsh`), the **Azure CLI** (`az`) and the **GitHub CLI** (`gh`), on Windows and on macOS. A Mac needs Apple silicon (M1 or later). PAC CLI and Visual Studio Code aren't needed.

**1. Check.** Do this the first time on a computer, and whenever `pwsh`, `az` or `gh` isn't found. These three commands only read, and work in zsh, bash, Git Bash and Windows PowerShell:

```text
pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
az version
gh --version
```

If `pwsh` shows 7.4 or later, and `az` and `gh` show their versions, go back to the skill that sent you here, or to "Start here" in SKILL.md, step 2. For d365bap.tools, go to step 7.

**On macOS, "not found" doesn't mean "not installed".** An app started from the Dock may not see the folders of these programs. Before you say that one is missing, try its full path:

```text
/usr/local/bin/pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
/opt/homebrew/bin/az version
/opt/homebrew/bin/gh --version
```

If `/usr/local/bin/pwsh` works, don't install anything for it. Write `/usr/local/bin/pwsh` instead of `pwsh` in every command of this plugin's skills. The scripts find `az` and `gh` in the Homebrew folder themselves.

**On Windows, "not found" can mean that the app wasn't restarted completely.** Before you ask, look for `%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe` or `C:\Program Files\PowerShell\7\pwsh.exe`, `C:\Program Files\Microsoft SDKs\Azure\CLI2\wbin\az.cmd` and `C:\Program Files\GitHub CLI\gh.exe`. If the file is there, don't install that program again: go to step 8.

**2. Ask once, for everything that is missing.** For example: "The Dynamics 365 skills need three free programs: PowerShell 7 and the Azure CLI from Microsoft, and the GitHub CLI from GitHub. Two are missing. Install them now? Windows asks for permission, sometimes more than once." Options: "Install" and "Not now". Don't offer a part of them. Install only after a yes.

- **"Not now":** don't ask again in this chat, also if another step says "Install the tools". Without `pwsh`, stop here: no script works, so the project can't be set up. Without `az`, set up the project, but skip the access check and the sign-in: Azure DevOps, F&O, Dataverse and Business Central can't be read. Without `gh`, only GitHub can't be read. Say this, and that `connect` installs them later.

- Never run `sudo`, and never ask for a password. The installer asks for it in its own window: Windows asks "Do you want to allow this app to make changes", and macOS asks for the Mac password.
- Install only from the sources below. Don't use other download sites or scripts.

**3. Install on Windows** with `winget`, one after the other. First tell the user what Windows asks: the GitHub CLI is from **GitHub, Inc.**, and for the Azure CLI the name is only **Microsoft**, from **Microsoft Corporation**. The question can be behind other windows: then a shield flashes on the taskbar.

```text
winget install --exact --id Microsoft.PowerShell --source winget --accept-package-agreements --accept-source-agreements
winget install --exact --id Microsoft.AzureCLI --source winget --accept-package-agreements --accept-source-agreements
winget install --exact --id GitHub.cli --source winget --accept-package-agreements --accept-source-agreements
```

If `winget` isn't found, give the user these pages: [PowerShell on Windows](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) (the MSI package), [Azure CLI on Windows](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) (the MSI) and [GitHub CLI on Windows](https://github.com/cli/cli/blob/trunk/docs/install_windows.md).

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

**6. Install the GitHub CLI on macOS** with `/opt/homebrew/bin/brew install gh`, with Homebrew as in step 5 ([GitHub CLI on macOS](https://github.com/cli/cli/blob/trunk/docs/install_macos.md)). Don't use the `.pkg` file: GitHub says that it isn't signed.

**Sign-in to GitHub,** on both systems, only for a Business Central project on GitHub (AL-Go), and after step 8. Nobody else needs it. The user runs `gh auth login --hostname github.com --web` in their own terminal and chooses the account that works for this customer. Don't run it for them. The account must be able to read the repository. Listing secrets and variables needs a collaborator.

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

**8. Restart, once,** after everything is installed. Claude finds the new programs only after a complete restart: closing the window isn't enough. A new session doesn't know this chat, so tell the user what to send: `connect`, or their question again if the project is already set up. Until then, the user can prepare a link to the Azure DevOps project, a link to one environment and the email address for them. Don't ask for anything else: no tenant and no list of countries. Say only what fits their app:

- **Claude desktop app on Windows:** "Select the small arrow near the clock, right-click the Claude icon and select **Restart Claude**. Then start a new session in the same folder, and send `connect`."
- **VS Code on Windows:** "Select **File > Exit** and open VS Code again. Then start a new Claude Code session in the same folder, and send `connect`."
- **On a Mac:** "Quit the app with `Cmd+Q` and open it again. Then start a new session in the same folder, and send `connect`."
- **In a terminal:** "Close the terminal and open a new one. Then start Claude Code in the same folder, and send `connect`."
