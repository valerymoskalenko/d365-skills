# User guide: VS Code

How to install the plugin in **VS Code**, and connect your first project. The plugin works the same way in a terminal. If you don't use VS Code, take the [guide for the Claude desktop app](claude-desktop.md): it is easier to start with.

**Video, 4 minutes:** sections 1 to 4 of this guide. Turn the sound on: the player starts without it. The voice is computer-generated. Small things can look different on your computer.

<video src="https://github.com/user-attachments/assets/28e7e1f9-b411-4d16-a162-a339da1be181" controls></video>

You need:

- a paid Claude plan (Pro, Max, Ultra, Team or Enterprise);
- the permissions in the [requirements](../../README.md#requirements);
- approval from your organization and your client. Your AI provider processes everything that Claude reads.

1. [Install VS Code and Claude Code](#1-install-vs-code-and-claude-code)
2. [Make a folder for the project](#2-make-a-folder-for-the-project)
3. [Install the plugin](#3-install-the-plugin)
4. [Connect a project](#4-connect-a-project)
5. [Connect the data sources](#5-connect-the-data-sources)
6. [Ask your first question](#6-ask-your-first-question)
7. [Update the plugin](#7-update-the-plugin)
8. [If something doesn't work](#8-if-something-doesnt-work)

## 1. Install VS Code and Claude Code

Do this once for each computer. If you already work with Claude Code in VS Code, go to [step 2](#2-make-a-folder-for-the-project).

1. Open [code.visualstudio.com/download](https://code.visualstudio.com/download), select **Download** under **Windows** and open the file. Accept the license, and select **Next** until the page **GitHub Copilot CLI**. There, choose **Don't add the copilot command**, because this plugin doesn't need it. Leave all other choices as they are: **Next**, **Install**, and then **Finish**.

   ![The page GitHub Copilot CLI of the installer, with the choice Don't add the copilot command](images/04-copilot-page.png)

2. VS Code asks you to sign in to GitHub Copilot. You don't need it for this plugin: select **Continue without Signing In**. Choose the colors that you like, and select **Get Started**.

   ![The first window of VS Code with Continue without Signing In](images/14-skip-copilot.png)

3. Press `Ctrl+Shift+X` and search for `Claude Code`. Install **Claude Code for VS Code** from **Anthropic**, with the blue check mark. Many other extensions have a similar name and aren't from Anthropic.

   ![The Claude Code extension from Anthropic, first in the list](images/15-claude-code-extension.png)

4. VS Code asks whether you trust the publisher. Check that it is **Anthropic** and that it owns **anthropic.com**. Then select **Trust Publisher & Install**.

   ![VS Code asks whether you trust the publisher Anthropic](images/16-trust-anthropic.png)

> **The chat on the right side of a new VS Code is GitHub Copilot, not Claude.** You can close it.

## 2. Make a folder for the project

Use one main folder, with a separate folder directly inside it for each project:

```text
C:\CodeRepo\
├─ Contoso\
└─ Fabrikam\
```

**Open only the folder of the project that you work on.** Claude then sees only this project, and nothing from another client gets into the answer. To switch, open the folder of the other project. To ask about all projects at once, open the main folder: see [Work with several projects](README.md#work-with-several-projects).

If the project already has a folder, use that one. If you use TFVC, choose a folder outside the mapped folders, normally one level above them.

**To make the folder on Windows:** press `Win+E` to open File Explorer, select **This PC** and open the drive **C:**. Right-click an empty place, select **New > Folder** and type `CodeRepo`. Press `Enter`, open the new folder, and make a folder in it with the name of your project, such as `Contoso`.

### Open and trust the folder

In VS Code, select **File > Open Folder** and open the **project** folder, for example `C:\CodeRepo\Contoso`. The pictures show the main folder, but the steps are the same.

> **Trust a folder only if you created it or know who did.** Files in a trusted folder can run programs on your computer. Trusting the main folder in VS Code also trusts all the folders inside it. If you aren't sure, stop and ask a colleague.

1. If VS Code shows **Restricted Mode**, select **Manage**.

   ![The Manage link in the Restricted Mode bar in VS Code](images/01-restricted-mode.png)

2. If you trust the folder, select **Trust** (1). Then close the **Workspace Trust** window (2).

   ![The Trust button and the close button in the Workspace Trust window](images/02-trust-in-vs-code.png)

3. After you trust the folder, the Claude icon is on the left side. If you don't see it, repeat step 2.

   ![The Claude icon at the bottom of the bar on the left](images/17-claude-icon.png)

   Select the Claude Code icon there or at the top right (1). If Claude Code asks about this folder and you trust it, select **Trust folder** (2).

   ![The Claude Code icon, and the Trust folder button in the Claude Code question](images/03-trust-in-claude-code.png)

   If you see `command 'claude-vscode.editor.openLast' not found`, as in this picture, check whether Claude Code has opened. If it hasn't, wait a few seconds and select the icon again. If that doesn't help, press `Ctrl+Shift+P` and select **Developer: Reload Window**.

4. The first time, Claude Code asks how you want to sign in. Select **Claude.ai subscription** and sign in in the browser.

   ![The sign-in choices of Claude Code](images/18-sign-in-vscode.png)

## 3. Install the plugin

Do this once for each computer.

1. Open Claude Code, paste this into the prompt box and send it:

   ```text
   Install Git, PowerShell 7, the Azure CLI and the GitHub CLI if they are missing. Then install the Claude Code plugin d365-skills for my user from the GitHub marketplace valerymoskalenko/d365-skills. I am not technical: ask me once before you install, and tell me what to click.
   ```

2. Claude checks what is missing, and asks once before it installs the programs and the plugin. Agree to all of them: select the answer, and then **Submit answer**. Claude might also ask for permission to run a command. Read it first. If you don't understand it, ask Claude to explain it.

   ![Claude asks whether to install the four programs and the plugin](images/20-install-programs-vscode.png)

   Claude can add that the plugin is an early pilot and that it hasn't reviewed the scripts. Both are true: the code is public, and anyone can read it.

   Windows then asks for some of the programs whether the app may make changes to your device. Check the publisher each time, and select **Yes**:

   | Program | Why | What Windows shows |
   | --- | --- | --- |
   | Git | Claude Code downloads the plugin with it | Name **Git for Windows**, publisher **Johannes Schindelin** |
   | PowerShell 7 | The plugin's scripts run in it | Normally nothing |
   | Azure CLI | The Microsoft sign-in | Only the name **Microsoft**, publisher **Microsoft Corporation** |
   | GitHub CLI | Projects on GitHub, mostly Business Central | Name **GitHub CLI**, publisher **GitHub, Inc.** |

   ![Windows asks whether to allow Git for Windows from Johannes Schindelin](images/09-windows-asks-git.png)

   **The question can be behind other windows.** If nothing happens for some minutes, look for a flashing shield on the taskbar and select it:

   ![A flashing shield on the Windows taskbar](images/13-flashing-shield.png)

   If the name or the publisher is different, select **No** and ask a colleague. On a work computer, your IT department may have to allow the installation.

3. When Claude says that it is finished, close VS Code completely with **File > Exit**, and open it again from the Start menu. Then it finds the new programs. Claude's last message can describe this step and the next one in other words: you can follow this guide.

**If you already have Git,** you can also type the command, and `connect` installs the other programs later. VS Code then asks whether you trust the marketplace: check the name `valerymoskalenko/d365-skills` and select **Trust marketplace and continue**.

```text
/plugin install d365-skills --marketplace valerymoskalenko/d365-skills
```

Then start a new session. In a terminal, `/d3` shows only a few skills, so type `/d365-skills:connect`.

> **Usage data is on by default, until 31 March 2027.** The plugin tells its maintainer which skills you use and whether they work, with two random codes, one for you and one for the project, and your approximate city. It never sends your questions or data from your customer's systems. Claude shows a notice before anything is sent. Claude also asks two questions: may the maintainer see who you are (your computer login and the email of your Claude account), and may the maintainer see the name of the project? Without your yes, only the codes are sent. If you, your organization or your client don't want this, send `Turn off the usage data of the D365 skills.` before you connect a project. [Everything that is saved](../configuration.md#usage-data).

## 4. Connect a project

Do this once for each project. The installation doesn't do it for your first project. Open the project's folder in VS Code.

### Prepare the information

- **A link to the Azure DevOps project**, copied from the browser. If the project doesn't use Azure DevOps, tell Claude during the setup. You can still look up data and [keep project notes](README.md#keep-project-notes).
- **A link to one environment** (F&O, Dataverse or Business Central), copied from the browser. If you don't have one, you can continue without it. For Business Central, the link often doesn't say which customer it is, so also have the customer's domain, such as `contoso.com`.
- **The email account** that you use to open these links, such as `alex@contoso.com`. If you use different accounts, note which one is for which link.

You don't need tenant IDs. **Don't put passwords, codes or tokens in the chat or in the project folder.**

> **Does the client allow sign-in only from some countries?** Ask the client's administrator which ones before you sign in, and tell Claude during the setup. Don't test a location by trying to sign in.

### Set up the project

1. Start a new Claude Code session with **+** at the top right, and type `/d3`. The skills of the plugin are in the list. Choose **d365-skills:connect** and send it.

   ![The list of the plugin's skills after typing /d3, with connect selected](images/19-connect-vscode.png)

2. Claude checks the programs first. If one is missing, agree to install it. Then close VS Code with **File > Exit**, open it again, and repeat step 1.
3. Claude asks for your links and your email account. Paste them into the prompt box. If you don't know something, say so.
4. Claude shows a short summary. Check the project, the account for each link and whether each environment is **production**. If you don't know, say so: the plugin then treats the environment as production. If anything is wrong, tell Claude what to change. Confirm only when everything is right.
5. Claude saves the file, and then offers to check your access and to sign in. First read [Connect the data sources](#5-connect-the-data-sources). Claude can also offer project notes and a short list of skills for this folder. You can say no to both.

Claude saves this information in `d365-project.json`, in the project folder. The file contains no passwords, but it can contain email addresses and links. Don't send it to other clients or add it to a client's repository.

During this setup, Claude might ask for permission to run commands. Read each command first. If you don't understand it, ask Claude to explain it before you allow it.

## 5. Connect the data sources

The project file only says where your systems are. Now sign in to them. You need this once for each account, and again when Microsoft asks for it.

First make sure that you are in a country that the client allows. **Never paste a password or a code into the chat.**

### Azure DevOps

1. If Claude hasn't checked your access yet, send:

   ```text
   Check my ADO access for this project.
   ```

2. If you need to sign in, Claude tells you which account and tenant to use. **If you use a separate browser profile for this client, don't agree yet.** First send:

   ```text
   I need to use another browser profile. Give me a sign-in link.
   ```

   Make sure that the link starts with `https://login.microsoftonline.com/`. Open it in the right browser profile, and keep the Claude Code session open until you finish.

3. Otherwise, agree to the sign-in, and sign in on the Microsoft page in your browser. Never paste a password or code into the chat.
4. Claude checks your access again. The project is ready when the status is `ok`.

### F&O, Dataverse and Business Central

Send this with the name of your environment:

```text
Help me sign in to read data in UAT.
```

Sign in on the Microsoft page, as for Azure DevOps. Then try one record that you know, for example:

```text
Find customer US-001 in UAT, company USMF.
```

- If you use another account for data than for Azure DevOps, send `Use alex@contoso.com to read data in this project.` with your address.
- Access to Dataverse doesn't include F&O. If one works and the other doesn't, ask the administrator for a user there.
- To add an environment later, send `Add an environment to this project.` and paste its link.

### GitHub, only for Business Central projects that use AL-Go

The plugin reads GitHub through the GitHub CLI, which is already installed. Only for these projects, you also sign in to GitHub. Send this with the name of your repository:

```text
Show the last builds of the GitHub repository contoso/bc-app.
```

If you aren't signed in, Claude gives you a command. Open **PowerShell 7** from the Start menu, paste the command and press `Enter`. Sign in in the browser with the GitHub account for this customer. GitHub shows a one-time code: type it only on github.com, never in the chat. Then send the question again.

## 6. Ask your first question

```text
What changed in ADO in this project this week?
```

Open 2 or 3 of the work items from the answer and compare them with Azure DevOps. If nothing changed, try the last 30 days.

**To connect another project,** make a folder for it and repeat the steps from [Connect a project](#4-connect-a-project).

**What else you can ask** is in [Use the plugin](README.md): several projects, work items, notes, data, problems, builds, access and environments. Read [Protect client data](README.md#protect-client-data) before you share a result.

## 7. Update the plugin

The plugin doesn't update by itself, but you can turn that on: type `/plugin` in Claude Code, open **Marketplaces**, select the plugin's marketplace and turn auto-update on. New versions then load the next time you start Claude Code. A plugin from a local folder is always the version in that folder.

## 8. If something doesn't work

| Problem | What to do |
| --- | --- |
| Nothing happens during the installation | Windows is probably waiting for your answer behind another window. Look for a flashing shield on the taskbar and select it |
| Windows asks for an administrator password | Ask your IT department to install Git, PowerShell 7, the Azure CLI and the GitHub CLI. Then restart VS Code and send the text in step 1 of the installation again. It installs only what is missing |
| The skills aren't in the `/d3` list | Press `Ctrl+Shift+P`, select **Developer: Reload Window** and start a new session. If that doesn't help, check the [installation](#3-install-the-plugin) |
| `Something went wrong while adding this marketplace` | Git is probably missing. Select **Close**, and use the text in [step 1 of the installation](#3-install-the-plugin): then Claude installs Git too. Or [install Git yourself](https://git-scm.com/downloads), close VS Code completely, open it and try again |
| Claude doesn't find PowerShell 7, the Azure CLI or the GitHub CLI | Close VS Code completely with **File > Exit** and open it again. If that doesn't help, send `connect` |

For messages such as `sign-in-required` or `access-denied`, see [the list for both apps](README.md#if-something-doesnt-work).
