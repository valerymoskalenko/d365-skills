# User guide: VS Code

How to install the plugin in **VS Code**, and connect your first project. The plugin works the same way in a terminal. If you don't use VS Code, take the [guide for the Claude desktop app](claude-desktop.md): it is easier to start with.

You need:

- [VS Code](https://code.visualstudio.com/download) with the [Claude Code extension](https://marketplace.visualstudio.com/items?itemName=anthropic.claude-code). Sign in to Claude in the extension;
- a paid Claude plan (Pro, Max, Ultra, Team or Enterprise);
- the permissions in the [requirements](../../README.md#requirements);
- approval from your organization and your client. Your AI provider processes everything that Claude reads.

1. [Make a folder for the project](#1-make-a-folder-for-the-project)
2. [Install the plugin](#2-install-the-plugin)
3. [Connect a project](#3-connect-a-project)
4. [Connect the data sources](#4-connect-the-data-sources)
5. [Ask your first question](#5-ask-your-first-question)
6. [Update the plugin](#6-update-the-plugin)
7. [If something doesn't work](#7-if-something-doesnt-work)

## 1. Make a folder for the project

Use one main folder, with a separate folder directly inside it for each project:

```text
C:\CodeRepo\
├─ Contoso\
└─ Fabrikam\
```

If the project already has a folder, use that one. If you use TFVC, choose a folder outside the mapped folders, normally one level above them.

### Open and trust the folder

In VS Code, select **File > Open Folder** and open the **project** folder, for example `C:\CodeRepo\Contoso`. The pictures show the main folder, but the steps are the same.

> **Trust a folder only if you created it or know who did.** Files in a trusted folder can run programs on your computer. Trusting the main folder in VS Code also trusts all the folders inside it. If you aren't sure, stop and ask a colleague.

1. If VS Code shows **Restricted Mode**, select **Manage**.

   ![The Manage link in the Restricted Mode bar in VS Code](images/01-restricted-mode.png)

2. If you trust the folder, select **Trust** (1). Then close the **Workspace Trust** window (2).

   ![The Trust button and the close button in the Workspace Trust window](images/02-trust-in-vs-code.png)

3. Select the Claude Code icon (1). If Claude Code asks about this folder and you trust it, select **Trust folder** (2).

   ![The Claude Code icon, and the Trust folder button in the Claude Code question](images/03-trust-in-claude-code.png)

   If you see `command 'claude-vscode.editor.openLast' not found`, as in this picture, check whether Claude Code has opened. If it hasn't, wait a few seconds and select the icon again. If that doesn't help, press `Ctrl+Shift+P` and select **Developer: Reload Window**.

## 2. Install the plugin

Do this once for each computer.

1. Install [Git](https://git-scm.com/downloads) if you don't have it. In VS Code, open Claude Code and type:

   ```text
   /plugin install d365-skills --marketplace valerymoskalenko/d365-skills
   ```

   This needs Claude Code 2.1.275 or later. Other ways to install are in the [README](../../README.md#install).
2. Type `/plugin` and check that the list of installed plugins shows `d365-skills`.
3. Press `Ctrl+Shift+P` and select **Developer: Reload Window**.
4. If PowerShell 7 or the Azure CLI isn't installed yet, start a new session and send `Install the tools.` When it's done, close VS Code completely and open it again.
5. Start a new Claude Code session and type `/d3`. The list should include these eleven: `access-check`, `ado-work-items`, `builds-and-releases`, `connect`, `data-read`, `dual-write`, `environments`, `issue-triage`, `project-setup`, `report-issue` and `tfvc-code`. Then delete `/d3`.

In a terminal, `/d3` shows only a few skills at a time. To see all of them, send `/skills`, then type `/` and `d365`. Press `Esc` until the list closes.

> **Usage data is on by default, until 31 March 2027.** The plugin tells its maintainer which skills you use and whether they work, with your computer login, the email of your Claude account, the name of the project and your approximate city. It never sends your questions or data from your customer's systems. Claude shows a notice before anything is sent. If you, your organization or your client don't want this, send `Turn off the usage data of the D365 skills.` before you connect a project. [Everything that is saved](../configuration.md#usage-data).

## 3. Connect a project

Do this once for each project. Open the project's folder and start a new Claude Code session.

### Prepare the information

- **A link to the Azure DevOps project**, copied from the browser. If the project doesn't use Azure DevOps, tell Claude during the setup. You can still look up data and [keep project notes](README.md#keep-project-notes).
- **A link to one environment** (F&O, Dataverse or Business Central), copied from the browser. If you don't have one, you can continue without it. For Business Central, the link often doesn't say which customer it is, so also have the customer's domain, such as `contoso.com`.
- **The email address** that you use to open these links. If you use different addresses, note which one is for which link.

You don't need tenant IDs. **Don't put passwords, codes or tokens in the chat or in the project folder.**

> **Does the client allow sign-in only from some countries?** Ask the client's administrator which ones before you sign in, and tell Claude during the setup. Don't test a location by trying to sign in.

### Set up the project

1. Send:

   ```text
   Set up this project.
   ```

2. Answer Claude's questions and paste your links. If you don't know something, say so.
3. Claude shows a short summary. Check the project, the account for each link and whether each environment is **production**. If you don't know, say so: the plugin then treats the environment as production. If anything is wrong, tell Claude what to change. Confirm only when everything is right.

Claude saves this information in `d365-project.json`, in the project folder. The file contains no passwords, but it can contain email addresses and links. Don't send it to other clients or add it to a client's repository.

During this setup, Claude might ask for permission to run commands. Read each command first. If you don't understand it, ask Claude to explain it before you allow it.

## 4. Connect the data sources

The project file only says where your systems are. Now sign in to them. You need this once for each account, and again when Microsoft asks for it.

First make sure that you are in a country that the client allows. **Never paste a password or a code into the chat.**

### Azure DevOps

1. Send:

   ```text
   Check my ADO access for this project.
   ```

2. If you need to sign in, Claude tells you which account and tenant to use. First make sure that you are in a country that the client allows. Then agree to the sign-in.
3. Sign in on the Microsoft page in your browser. If you use a separate browser profile for this client, ask for a link **before** the sign-in starts:

   ```text
   I need to use another browser profile. Give me a sign-in link.
   ```

   Make sure that the link starts with `https://login.microsoftonline.com/`. Open it in the right browser profile, and keep the Claude Code session open until you finish. Never paste a password or code into the chat.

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

The plugin reads GitHub through the GitHub CLI. Send `Install the tools.` and choose the option with the GitHub CLI. Then sign in yourself: Claude gives you the command.

## 5. Ask your first question

```text
What changed in ADO in this project this week?
```

Open 2 or 3 of the work items from the answer and compare them with Azure DevOps. If nothing changed, try the last 30 days.

**To connect another project,** make a folder for it and repeat the steps from [Connect a project](#3-connect-a-project).

**What else you can ask** is in [Use the plugin](README.md): several projects, work items, notes, data, problems, builds, access and environments. Read [Protect client data](README.md#protect-client-data) before you share a result.

## 6. Update the plugin

The plugin doesn't update by itself, but you can turn that on: type `/plugin` in Claude Code, open **Marketplaces**, select the plugin's marketplace and turn auto-update on. New versions then load the next time you start Claude Code. A plugin from a local folder is always the version in that folder.

## 7. If something doesn't work

| Problem | What to do |
| --- | --- |
| The skills aren't in the `/d3` list | Press `Ctrl+Shift+P`, select **Developer: Reload Window** and start a new session. If that doesn't help, check the [installation](#2-install-the-plugin) |
| `Command 'git' not found` | [Install Git](https://git-scm.com/downloads). Then close VS Code completely, open it and try again |
| Claude doesn't find PowerShell 7 or the Azure CLI | Close VS Code completely and open it again. If that doesn't help, send `Install the tools.` |

For messages such as `sign-in-required` or `access-denied`, see [the list for both apps](README.md#if-something-doesnt-work).
