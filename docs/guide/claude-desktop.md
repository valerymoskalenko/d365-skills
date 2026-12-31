# User guide: Claude desktop app

How to install the plugin in the **Claude desktop app**, and connect your first project. You don't need technical knowledge, VS Code or a terminal. If you work in VS Code, use the [guide for VS Code](vs-code.md).

The steps and pictures are from Windows 11. On a Mac, some windows look different, and the steps aren't tested there yet.

You need:

- a paid Claude plan (Pro, Max, Ultra, Team or Enterprise);
- the permissions in the [requirements](../../README.md#requirements);
- approval from your organization and your client. Your AI provider processes everything that Claude reads.

1. [Make a folder for the project](#1-make-a-folder-for-the-project)
2. [Install Claude and the plugin](#2-install-claude-and-the-plugin)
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

## 2. Install Claude and the plugin

Do this once for each computer.

1. If you don't have the app, open [claude.com/download](https://claude.com/download), select **Download for Windows** and open the file. Windows asks whether to allow **Claude Setup**. Check that the publisher is **Anthropic, PBC**, and select **Yes**. Then sign in.

   ![Windows asks whether to allow Claude Setup from Anthropic, PBC](images/05-windows-asks-claude.png)

2. Open the **Code** tab, the **</>** icon at the top of the side panel.
3. Under the prompt box, check that **Local** is selected. Select **Start from scratch** next to it, then **Open a folder**, and choose the folder that you made in [step 1](#1-make-a-folder-for-the-project).

   ![The menu under the prompt box with Open a folder, and Local next to it](images/06-choose-folder.png)

4. Claude asks whether you trust the folder. If you created it or know who did, select **Trust workspace**.

   ![The Trust workspace button in Claude](images/07-trust-workspace.png)

5. Paste this into the prompt box and send it:

   ```text
   Install the Claude Code plugin d365-skills for my user from the GitHub marketplace valerymoskalenko/d365-skills. I am not technical: ask me before you install any other program, and tell me what to click.
   ```

6. Claude says what is missing and asks before it installs something.

   ![Claude asks whether to install Git, with the buttons Install Git and Not now](images/08-install-git.png)

   Agree to these programs:

   | Program | Why | What Windows asks |
   | --- | --- | --- |
   | Git | Claude Code downloads the plugin with it | Name **Git for Windows**, publisher **Johannes Schindelin** |
   | PowerShell 7 | The plugin's scripts run in it | Possibly nothing |
   | Azure CLI | The Microsoft sign-in | Only the name **Microsoft**, publisher **Microsoft Corporation** |

   ![Windows asks whether to allow Git for Windows from Johannes Schindelin](images/09-windows-asks-git.png)

   The question can be behind other windows: look for a flashing icon on the taskbar. If the name or the publisher is different, select **No** and ask a colleague. On a work computer, your IT department may have to allow the installation.

7. Close Claude completely, so that it finds the new programs. Closing the window isn't enough: select the small arrow near the clock, right-click the Claude icon and select **Exit**. Then open Claude again from the Start menu.

   ![The menu of the Claude icon near the clock, with Exit at the bottom](images/10-exit.png)

8. Press `Ctrl+N` for a new session, and check that your project's folder is still selected. Type `/d3`: the skills of the plugin are in the list.

   ![The list of the plugin's skills after typing /d3](images/11-skills-in-desktop.png)

9. If Claude didn't install PowerShell 7 and the Azure CLI in step 6, delete `/d3` and send `Install the tools.` Choose **PowerShell 7 + Azure CLI**. When it's done, repeat step 7.

   ![Claude asks which tools to install](images/12-install-tools.png)

   For the Azure CLI, Windows shows only the name **Microsoft**:

   ![Windows asks whether to allow Microsoft from Microsoft Corporation](images/13-windows-asks-azure.png)

> **Don't type `/plugin install` in the desktop app.** It opens a catalog with plugins from other people and doesn't install this one.

> **Usage data is on by default, until 31 March 2027.** The plugin tells its maintainer which skills you use and whether they work, with two random codes, one for you and one for the project, and your approximate city. It never sends your questions or data from your customer's systems. Claude shows a notice before anything is sent. Claude also asks two questions: may the maintainer see who you are (your computer login and the email of your Claude account), and may the maintainer see the name of the project? Without your yes, only the codes are sent. If you, your organization or your client don't want this, send `Turn off the usage data of the D365 skills.` before you connect a project. [Everything that is saved](../configuration.md#usage-data).

## 3. Connect a project

Do this once for each project. Start a new session (`Ctrl+N`) and check that the project's folder is selected under the prompt box.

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

The plugin doesn't update by itself. Send:

```text
Update the plugin d365-skills.
```

Claude says which version you have now. Then close Claude with **Exit** and open it again.

## 7. If something doesn't work

| Problem | What to do |
| --- | --- |
| The skills aren't in the `/d3` list | Close Claude with **Exit** (its icon near the clock), open it again and start a new session. Check that **Local** is selected under the prompt box |
| `/plugin install` opens a catalog | Close it, and don't install anything from it. Use the text in [step 5 of the installation](#2-install-claude-and-the-plugin) |
| Claude says that Git is missing | Let Claude install Git, or [install it yourself](https://git-scm.com/downloads). Then close Claude with **Exit**, open it and try again |
| Claude doesn't find PowerShell 7 or the Azure CLI | Close Claude with **Exit** and open it again. If that doesn't help, send `Install the tools.` |
| Windows asks for an administrator password | Ask your IT department to install Git, PowerShell 7 and the Azure CLI |

For messages such as `sign-in-required` or `access-denied`, see [the list for both apps](README.md#if-something-doesnt-work).
