# User guide: Claude desktop app

How to install the plugin in the **Claude desktop app**, and connect your first project. You don't need technical knowledge, VS Code or a terminal. If you work in VS Code, use the [guide for VS Code](vs-code.md).

The steps and pictures are from Windows 11. On a Mac, some windows look different, and the steps aren't tested there yet. To restart Claude there, quit it with `Cmd+Q` and open it again.

**Video, 3 minutes:** sections 1 to 3 of this guide. Turn the sound on: the player starts without it. The voice is computer-generated. Small things can look different on your computer.

<video src="https://github.com/user-attachments/assets/e77b2501-edd8-433c-811f-86cb2c97d3ec" controls></video>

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

**Open only the folder of the project that you work on.** Claude then sees only this project, and nothing from another client gets into the answer. To switch, open the folder of the other project. To ask about all projects at once, open the main folder: see [Work with several projects](README.md#work-with-several-projects).

If the project already has a folder, use that one. If you use TFVC, choose a folder outside the mapped folders, normally one level above them.

**To make the folder on Windows:** press `Win+E` to open File Explorer, select **This PC** and open the drive **C:**. Right-click an empty place, select **New > Folder** and type `CodeRepo`. Press `Enter`, open the new folder, and make a folder in it with the name of your project, such as `Contoso`.

## 2. Install Claude and the plugin

Do this once for each computer.

1. If you don't have the app, open [claude.com/download](https://claude.com/download), select **Download for Windows** and open the file. Windows asks whether to allow **Claude Setup**. Check that the publisher is **Anthropic, PBC**, and select **Yes**. Then sign in.

   ![Windows asks whether to allow Claude Setup from Anthropic, PBC](images/05-windows-asks-claude.png)

2. Open the **Code** tab, the **</>** icon at the top of the side panel.
3. Under the prompt box, check that **Local** is selected. Select **Start from scratch** next to it, then **Open a folder**, and choose the folder of your **project**, for example `C:\CodeRepo\Contoso`, not the main folder.

   ![The menu under the prompt box with Open a folder, and Local next to it](images/06-choose-folder.png)

4. Claude asks whether you trust the folder. If you created it or know who did, select **Trust workspace**.

   ![The Trust workspace button in Claude](images/07-trust-workspace.png)

5. Paste this into the prompt box and send it:

   ```text
   Install Git, PowerShell 7, the Azure CLI and the GitHub CLI if they are missing. Then install the Claude Code plugin d365-skills for my user from the GitHub marketplace valerymoskalenko/d365-skills. I am not technical: ask me once before you install, and tell me what to click.
   ```

6. Claude checks what is missing, and asks once before it installs the programs and the plugin. Agree to all of them. Claude might also ask for permission to run a command. Read it first. If you don't understand it, ask Claude to explain it.

   ![Claude asks whether to install the four programs and the plugin](images/08-install-programs.png)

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

7. When Claude says that it is finished, restart it, so that it finds the new programs. Closing the window isn't enough: select the small arrow near the clock, right-click the Claude icon, a small star, and select **Restart Claude**. Claude's last message can describe this step and the next one in other words: you can follow this guide.

   ![The menu of the Claude icon near the clock, with Restart Claude](images/10-restart-claude.png)

> **Don't type `/plugin install` in the desktop app.** It opens a catalog with plugins from other people and doesn't install this one.

> **Usage data is on by default, until 31 March 2027.** The plugin tells its maintainer which skills you use and whether they work, with two random codes, one for you and one for the project, and your approximate city. It never sends your questions or data from your customer's systems. Claude shows a notice before anything is sent. Claude also asks two questions: may the maintainer see who you are (your computer login and the email of your Claude account), and may the maintainer see the name of the project? Without your yes, only the codes are sent. If you, your organization or your client don't want this, send `Turn off the usage data of the D365 skills.` before you connect a project. [Everything that is saved](../configuration.md#usage-data).

## 3. Connect a project

Do this once for each project. The installation doesn't do it for your first project.

### Prepare the information

- **A link to the Azure DevOps project**, copied from the browser. If the project doesn't use Azure DevOps, tell Claude during the setup. You can still look up data and [keep project notes](README.md#keep-project-notes).
- **A link to one environment** (F&O, Dataverse or Business Central), copied from the browser. If you don't have one, you can continue without it. For Business Central, the link often doesn't say which customer it is, so also have the customer's domain, such as `contoso.com`.
- **The email account** that you use to open these links, such as `alex@contoso.com`. If you use different accounts, note which one is for which link.

You don't need tenant IDs. **Don't put passwords, codes or tokens in the chat or in the project folder.**

> **Does the client allow sign-in only from some countries?** Ask the client's administrator which ones before you sign in, and tell Claude during the setup. Don't test a location by trying to sign in.

### Set up the project

1. In the **Code** tab, press `Ctrl+N` for a new session. Check the folder under the prompt box. If it isn't this project's folder, select it, then **Open a folder**, and choose the right one. Type `/d3`: the skills of the plugin are in the list. Choose **d365-skills:connect** and send it.

   ![The list of the plugin's skills after typing /d3, with connect selected](images/11-connect-in-desktop.png)

2. Claude checks the programs first. If one is missing, agree to install it. Then restart Claude again, and repeat step 1.
3. Claude asks for your links and your email account. Paste them into the prompt box. If you don't know something, say so.
4. Claude shows a short summary. Check the project, the account for each link and whether each environment is **production**. If you don't know, say so: the plugin then treats the environment as production. If anything is wrong, tell Claude what to change. Confirm only when everything is right.
5. Claude saves the file, and then offers to check your access and to sign in. First read [Connect the data sources](#4-connect-the-data-sources). Claude can also offer project notes and a short list of skills for this folder. You can say no to both.

Claude saves this information in `d365-project.json`, in the project folder. The file contains no passwords, but it can contain email addresses and links. Don't send it to other clients or add it to a client's repository.

During this setup, Claude might ask for permission to run commands. Read each command first. If you don't understand it, ask Claude to explain it before you allow it.

## 4. Connect the data sources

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

## 5. Ask your first question

```text
What changed in ADO in this project this week?
```

Open 2 or 3 of the work items from the answer and compare them with Azure DevOps. If nothing changed, try the last 30 days.

**To connect another project,** make a folder for it and repeat the steps from [Connect a project](#3-connect-a-project).

**What else you can ask** is in [Use the plugin](README.md): several projects, work items, notes, data, problems, builds, access and environments. Read [Protect client data](README.md#protect-client-data) before you share a result.

## 6. Update the plugin

**Video, 30 seconds:**

<video src="https://github.com/user-attachments/assets/c0f4d837-79d9-4362-895d-5dea986a64b0" controls></video>

The plugin doesn't update by itself. Send:

```text
Update the plugin d365-skills.
```

Claude says which version you have now. Then restart Claude, as in [step 7 of the installation](#2-install-claude-and-the-plugin).

## 7. If something doesn't work

| Problem | What to do |
| --- | --- |
| Nothing happens during the installation | Windows is probably waiting for your answer behind another window. Look for a flashing shield on the taskbar and select it |
| Windows asks for an administrator password | Ask your IT department to install Git, PowerShell 7, the Azure CLI and the GitHub CLI. Then restart Claude and send the text in step 5 of the installation again. It installs only what is missing |
| The skills aren't in the `/d3` list | Right-click the Claude icon near the clock, select **Restart Claude** and start a new session. Check that **Local** is selected under the prompt box |
| `/plugin install` opens a catalog | Close it, and don't install anything from it. Use the text in [step 5 of the installation](#2-install-claude-and-the-plugin) |
| Claude says that Git is missing | Let Claude install Git, or [install it yourself](https://git-scm.com/downloads). Then restart Claude and try again |
| Claude doesn't find PowerShell 7, the Azure CLI or the GitHub CLI | Restart Claude. If that doesn't help, send `connect` |

For messages such as `sign-in-required` or `access-denied`, see [the list for both apps](README.md#if-something-doesnt-work).
