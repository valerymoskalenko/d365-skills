# D365 Skills

![d365-skills icon](assets/icon.svg)

**Ask Claude about your Dynamics 365 project in your own words, and get the answer from the real systems.**

[![Release](https://img.shields.io/github/v/release/valerymoskalenko/d365-skills?label=release)](https://github.com/valerymoskalenko/d365-skills/releases)
[![Tests](https://github.com/valerymoskalenko/d365-skills/actions/workflows/tests.yml/badge.svg)](https://github.com/valerymoskalenko/d365-skills/actions/workflows/tests.yml)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A plugin for Claude Code, for the people who run Dynamics 365 projects: consultants, administrators, support, project managers and developers. It works with Finance & Operations (F&O, also called FSCM), Business Central (BC), Dataverse, Power Automate flows and Azure DevOps. You don't need to know PowerShell, OData or the names of the skills. The plugin is free, and Claude Code needs a [paid Claude plan](#requirements).

| Today you | With this plugin you ask |
| --- | --- |
| Look through work items, logs and code to understand an error | *"What's wrong here?"* with a screenshot, or *"Has this error been reported before?"* |
| Open an environment, find the form and filter it | *"Find customer US-001 in UAT, company USMF"* or *"Show the open sales orders in BC, company CRONUS USA"* |
| Check the license, the security group, the user and the role one by one | *"Why can't Alex get into UAT?"* |
| Click through pipelines, runs and approvals | *"Why did the last build fail, and what is on UAT now?"* |
| Collect the news of each project before a status meeting | *"What changed in Contoso and Fabrikam this week?"* |
| Compare two environments by hand | *"What's different between UAT and PROD?"* |

**Why not just ask Claude without it?**

- **The right customer, every time.** Each project folder says which tenant, account and environment to use. The scripts check them before they read, so two customers don't get mixed up.
- **It says what it doesn't know.** An answer shows where it comes from. A failed or incomplete read never looks like "nothing found".
- **It mostly reads.** It can make a few changes, one at a time, and only after your yes to a preview, every time: [the list](#what-it-can-change).
- **Your own sign-in.** You sign in with Microsoft in the browser, and it sees only what your account can see. It never asks for a password.

> **Status: early pilot.** Used on Windows. On macOS, only automatic checks with made-up data have run, not the desktop app. The changes to pull requests, runs, releases, roles, users and environments have been tested only with made-up data, never on a real system. See [what was tested](docs/design.md#what-was-tested) and [what is planned](TODO.md).
>
> **Usage data is on by default** until 31 March 2027, with random codes and no names, unless you agree to names. [What is sent, and how to turn it off](#usage-data).

**Start here:** [Install](#install) · [Skills](#skills) · [What it can change](#what-it-can-change) · [Privacy and security](#privacy-and-security) · [User guide](docs/guide/README.md) · [Changelog](CHANGELOG.md)

## Install

This repository is also a Claude Code plugin marketplace with one plugin, `d365-skills`. Check the [requirements](#requirements) first.

**Video, 3 minutes:** the installation in the Claude desktop app, and the first project. Turn the sound on: the player starts without it. The voice is computer-generated. For VS Code, there is a video in [its guide](docs/guide/vs-code.md).

<video src="https://github.com/user-attachments/assets/e77b2501-edd8-433c-811f-86cb2c97d3ec" controls></video>

**In the Claude desktop app or in VS Code** (both tested on a clean Windows 11):

1. Desktop app: open the **Code** tab, and choose **Local** and a folder for your project under the prompt box. VS Code: open the folder, and then Claude Code.
2. Paste this:

   ```text
   Install Git, PowerShell 7, the Azure CLI and the GitHub CLI if they are missing. Then install the Claude Code plugin d365-skills for my user from the GitHub marketplace valerymoskalenko/d365-skills. I am not technical: ask me once before you install, and tell me what to click.
   ```

3. Claude asks once, and installs what is missing: Git, PowerShell 7, the Azure CLI, the GitHub CLI and the plugin. Windows also asks whether some of them may make changes. Agree if the publisher is **Johannes Schindelin** (Git), **Microsoft Corporation** or **GitHub, Inc.** If nothing happens, look for a flashing shield on the taskbar: the question is behind another window.
4. Restart the app. Desktop app: select the small arrow near the clock, right-click the Claude icon and select **Restart Claude**. VS Code: select **File > Exit** and open it again. On a Mac, quit the app with `Cmd+Q` and open it again.
5. **Connect your first project:** start a new session in the project's folder, type `/d3` and choose **connect**. You need only a link to Azure DevOps, a link to one D365 environment (F&O, Business Central or Dataverse) and the email account that you use for them. Claude finds the technical details, such as tenant IDs, and shows you what it will save. Do this once for each project.

Every step, with pictures: the guide for the [Claude desktop app](docs/guide/claude-desktop.md) or for [VS Code](docs/guide/vs-code.md).

**In a terminal,** or in VS Code if you already have Git: type this in Claude Code. Then start a new session and type `/d365-skills:connect`, which installs the other programs. Don't use it in the desktop app. There it opens a catalog with other plugins and doesn't install this one.

```text
/plugin install d365-skills --marketplace valerymoskalenko/d365-skills
```

This needs Claude Code 2.1.275 or later. You can also type `/plugins`, add `valerymoskalenko/d365-skills` under **Marketplaces**, and install `d365-skills` under **Plugins**.

You need to install it only once for each computer. A plugin that is installed for your user in one of these places is also available in the others, because they all read the same settings.

**Install it only from this repository.** Fake copies of popular skills have been used to steal passwords ([JFrog, December 2026](https://research.jfrog.com/post/leaderboardcoup-skills-sh-campaign-windows-infostealer/)). This plugin isn't published on skill directories, so a copy there isn't ours.

**Updates:** Claude Code doesn't update plugins from this kind of marketplace by itself. In the desktop app, ask Claude: `Update the plugin d365-skills.` Then restart Claude. In VS Code or a terminal, you can turn on automatic updates: type `/plugin`, open **Marketplaces**, select `d365-skills` and turn auto-update on ([documentation](https://code.claude.com/docs/en/plugins/install.md#keep-plugins-updated)). Or update the marketplace there yourself. Then start a new session.

<details>
<summary><b>From a local copy</b></summary>

You can also add the folder of a copy of this repository as the marketplace, or run this command in a terminal, which also adds the marketplace:

```text
claude plugin install d365-skills --marketplace C:\path\to\d365-skills
```

On macOS, use a path such as `~/CodeRepo/d365-skills`. If the terminal doesn't recognize `claude`, use VS Code. The VS Code extension doesn't always add this command to the terminal. Claude Code reads a plugin installed this way directly from that folder, so don't move or delete it. After you update the folder, start a new session.

</details>

**Install only one copy,** for example from GitHub or from a local folder, not both. Otherwise Claude sees every skill twice.

## Skills

You don't need these names: ask in your own words, and Claude chooses the skill. ✅ means supported, 🔸 means partly (see the notes).

| Skill | What it does | BC | FSCM | Data&shy;verse | Automate Flow |
| --- | --- | :-: | :-: | :-: | :-: |
| `issue-triage` | Looks for the likely cause of a problem in work items, notes, local code, data and documentation. Shows the evidence, what isn't known and the next step | ✅ | ✅ | ✅ | 🔸 ¹ |
| `data-read` | Reads records, setup, the audit history, solutions, columns and forms, flows and their runs, and the errors, apps, job queue and telemetry of BC | ✅ | ✅ | ✅ | 🔸 ¹ |
| `access-check` | Finds the first thing that is missing when a person can't get in, and who fixes it. Compares two people. After your yes, gives one role or adds one user | 🔸 ² | ✅ | ✅ | |
| `environments` | Lists the environments with their version, apps, running operations, licenses and storage. Compares two. After your yes, creates one developer environment (UDE) or sandbox (USE) | 🔸 ³ | ✅ | ✅ | |
| `dual-write` | Which maps run, are stopped or failed, initial sync errors, field mappings, a backup of all maps, and differences between environments | | ✅ | ✅ | |
| `builds-and-releases` | Builds, runs, releases and pull requests in Azure DevOps, and AL-Go on GitHub: why one failed, who must approve, what is deployed where. After your yes, in Azure DevOps: one pull request, run or release | ✅ | ✅ | 🔸 ⁴ | 🔸 ⁴ |
| `tfvc-code` | F&O code in TFVC: compares branches or a local folder, shows what isn't merged, and prepares a check-in that you make | | ✅ | | |
| `ado-work-items` | Finds and reads Azure DevOps work items and recent commits, and reports what changed in a period, for one project or many. After your yes, creates one item, adds a comment or changes a state | ✅ | ✅ | ✅ | ✅ |
| `project-setup` | Sets up a project folder from links, step by step. Keeps the project notes: contacts, history, decisions and open questions | ✅ | ✅ | ✅ | |
| `connect` | **Start here.** Installs the programs that the skills need, starts the setup of a new project, and checks the country, tenant, account and access. Starts a sign-in if you agree | ✅ | ✅ | ✅ | ✅ |
| `report-issue` | Prepares an issue about this plugin without client data. You submit it | ✅ | ✅ | ✅ | ✅ |

1. Only flows that are in a solution: their definition, runs and errors.
2. Reads a person's access to BC, but never changes it.
3. For BC: the list, the type, the quota and the storage. Not the version, the operations or a comparison.
4. As in any pipeline of the project. It doesn't read what is inside a solution or a flow: that is `data-read`.

`ado-work-items`, `connect` and `report-issue` work the same way for every product. FSCM is Dynamics 365 Finance and Supply Chain Management, also called F&O ([all names](docs/product-names.md)).

## What it can change

Everything else is only read. Each change is one at a time, and **only after your yes to a preview, every time**:

- **Azure DevOps:** create a work item, add a comment, change a state, create or update a pull request, start a run, create a release.
- **Dataverse and F&O:** give one person one security role, or add one user.
- **Power Platform:** create one F&O developer environment (UDE) or sandbox (USE).

It can't take these changes back, and it never approves anything.

## When not to use it

- **X++ or AL development.** These skills don't write or build code.
- **Changing data or settings in F&O, Dataverse or Business Central, dual-write maps, or existing environments.** They only read them. The one exception is a role or a user in F&O or Dataverse, after your yes.
- **Copying an environment.** They check the rules, and you copy it in the admin center.
- **Taking something back.** They can't remove a role or a user, cancel a run, or delete a work item, pull request, release or environment. They never approve anything.
- **Checking in TFVC code.** They prepare it, and you check in with Visual Studio.
- **On-premises products:** Dynamics AX 2012, Dynamics NAV or Business Central on your own server.
- **As a security boundary.** Claude can also run commands that don't use this plugin, so use accounts with only the permissions you need.

## How it works

Use one folder for each project, and open it in the Claude desktop app or in VS Code:

```text
C:\CodeRepo\
├─ Contoso\
│  ├─ d365-project.json
│  └─ ...
└─ Fabrikam\
   ├─ d365-project.json
   └─ ...
```

`d365-project.json` has no secrets. It lists the customer's tenant, the accounts you use and what each one is for, the environments, the Azure DevOps projects and, if needed, the allowed countries. You can use several accounts, even from different home tenants. Only a small part of the file is strict, for safety. Every project has exceptions, such as an account that works only with the VPN: write them [in your own words](docs/configuration.md#description-exceptions-in-your-own-words), and Claude sees them at the right moment. Scripts read this file, not the README. A report can cover one project, or every active project under a folder such as `C:\CodeRepo`.

Before each Azure DevOps project or environment is read or changed, the shared module:

1. checks the country of your public IP address, if a network rule applies;
2. gets a token from the Azure CLI profile of the chosen account;
3. checks that the token is for the resource's tenant (normally the customer's) and for that account.

It then sends requests only to a fixed list of addresses: the configured Azure DevOps project, the chosen environment, and Microsoft's services for administration and telemetry (see [Privacy and security](#privacy-and-security)). If a check fails, the result says that nothing was read. It never looks like "no changes" or "no rows".

A change has its own steps: a draft, a preview that only reads, your yes, one request that is never repeated, and a check of the result.

**GitHub is different:** the plugin reads it through the GitHub CLI, with the account that is signed in there. The country rule isn't checked for GitHub.

Claude can also run commands that don't use this module, so it isn't a security boundary. Use accounts with only the permissions you need.

## Requirements

- Windows, or macOS on a Mac with Apple silicon (M1 or later)
- [Git](https://git-scm.com/downloads), to install the plugin from GitHub and to update it
- PowerShell 7.4 or later, the Azure CLI and the GitHub CLI. The text in [Install](#install) installs them and Git, after you agree. If one is missing later, say **"connect"**. Or use their own pages: PowerShell for [Windows](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) or [macOS](https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-macos), the Azure CLI for [Windows](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) or [macOS](https://learn.microsoft.com/cli/azure/install-azure-cli-macos), and the [GitHub CLI](https://cli.github.com)
- Only for Business Central projects on GitHub (AL-Go): your own sign-in to the GitHub CLI, with `gh auth login`
- Only to create an environment: PowerShell 7.6 and the community module [d365bap.tools](https://github.com/d365collaborative/d365bap.tools) 0.5.45. When you ask for a new environment, Claude offers to install the module
- Claude Code: the **Code** tab of the Claude desktop app (a **Local** session), VS Code, or a terminal. It needs a Claude Pro, Max, Ultra, Team or Enterprise plan
- Permissions of the accounts in `d365-project.json`. You need only the ones for the questions that you ask:

| For | The account needs |
| --- | --- |
| `ado-work-items`, `builds-and-releases`, `tfvc-code` | Read access to the work items, code, builds, releases and environments of the Azure DevOps project. For a change, also the right to make it, such as "Contribute to pull requests", "Queue builds" or "Create releases" |
| `data-read` | A user with read permissions in the F&O or Dataverse environment, or a licensed user in the Business Central environment. For the telemetry of Business Central: a role that can read the Application Insights resource, such as Monitoring Reader |
| `dual-write` | System administrator in both F&O and Dataverse ([Microsoft](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/dual-write-troubleshooting-dual-write-module)). For the state of the maps, also an account that sees the environment in the Power Platform admin center |
| `environments`, and the errors, apps and changes of Business Central | A Power Platform, Dynamics 365 or Global Administrator for the Power Platform, and a Business Central or Dynamics 365 Administrator for Business Central. Other accounts see only a part |
| `access-check` | An account that can read users and licenses in Microsoft Entra ID. The sign-in log needs Microsoft Entra ID P1 or P2 and a role such as Reports Reader. For a person's access to Azure DevOps: a Project Collection Administrator. To give a role in Dataverse: the right to assign it |

## What it can access

| What | Why | When |
| --- | --- | --- |
| **Shell:** `pwsh` with the plugin's own scripts, the Azure CLI, for AL-Go the GitHub CLI, and for a new environment the module d365bap.tools | Everything that the skills do | When you ask for it |
| **Installers:** `winget` on Windows, Microsoft's package and Homebrew on macOS | Install PowerShell 7, the Azure CLI, the GitHub CLI and, for a new environment, d365bap.tools | After your yes |
| **Microsoft sign-in**, through the Azure CLI | A token for Azure DevOps, F&O, Dataverse, Business Central, Microsoft Graph, Azure or the Power Platform. The plugin never sees your password | After you agree to sign in |
| **GitHub sign-in** of the GitHub CLI | Read one repository. The plugin never asks for its token | When you ask about AL-Go. You sign in yourself |
| **Your customer's systems:** the Azure DevOps projects and environments in `d365-project.json`, and the users, licenses and environments of the tenant | Read them. Write only [these changes](#what-it-can-change), one at a time | Reads: when you ask. Changes: after your yes to each one |
| **Public services:** `ipinfo.io` (your country), Microsoft's public sign-in addresses (tenant IDs), and web searches with general text | Country rules, setup and problem analysis | See "Privacy and security" |
| **Usage data:** an Application Insights resource in Azure that the maintainer reads (`*.in.applicationinsights.azure.com`) | Receives [which skills you use, with random codes, and names only after your yes](docs/configuration.md#usage-data) | After a notice, at the end of a skill or script, at most once in 5 minutes. You can turn it off |
| **Files:** the project folder, and `d365-skills` in your local application data | Setup, notes, reports, search results, drafts of changes, backups of dual-write maps and copies of TFVC code for reading | When you ask |

It has no hooks and no background jobs.

## Usage data

**Usage data is on by default, until 31 March 2027.** The plugin sends its maintainer, Valery Moskalenko, which skills and scripts you use and whether they work, with two random codes, one for you and one for the project, and your approximate city. The codes stay the same, so they show that it is the same person and project, but not who. Only after your yes, it also sends your computer login and the email of your Claude account, and, as a separate question, the name of the project. It never sends your questions, error texts or data from your customer's systems. Claude shows a notice first, and nothing is sent before the next use of a skill after it. **To turn it off,** say `Turn off the usage data of the D365 skills.` You can do that right after the installation. [Everything that is saved](docs/configuration.md#usage-data).

## Privacy and security

- **Usage data** is on by default until 31 March 2027. It has a code that stays the same for you and one for each project. If you say yes, it also has your computer login, the email of your Claude account or the name of your project, which can be the name of your customer. The administrators of the Azure subscription can read it too. If your organization or your client doesn't allow that, turn it off: say `Turn off the usage data of the D365 skills.` [Details](docs/configuration.md#usage-data).
- **Sign-in:** you sign in through Microsoft. These scripts and skills never ask for passwords, sign-in codes or personal access tokens. On Windows, Azure CLI [encrypts its token cache](https://learn.microsoft.com/cli/azure/msal-based-azure-cli). Don't copy or sync `.azure*` folders.
- **Azure DevOps hosts:** requests go to `dev.azure.com`. Text searches also send the search text to `almsearch.dev.azure.com`, classic releases are on `vsrm.dev.azure.com`, and a person's access level is on `vsaex.dev.azure.com`. A firewall must allow all four.
- **Admin services:** the list of environments and their storage is on `api.bap.microsoft.com`, and one environment, its operations and the storage of the tenant on `api.powerplatform.com`. Users, licenses, sign-ins and your administrator roles are on `graph.microsoft.com`.
- **Access checks** read personal data, such as licenses and failed sign-ins, about one named person, or two to compare. "Who can open this app" also lists the users who have a role of that app.
- **Dual-write:** the state of the maps comes from the service behind the dual-write page (`projectmanagementservice.<cluster>.powerapps.com`). Microsoft doesn't document it. The skill says so in its answers.
- **F&O, Dataverse and Business Central data:** requests go only to the environment that you name. Business Central has one address (`api.businesscentral.dynamics.com`) and one token for all environments of a customer, so there the environment name in `d365-project.json` decides which one is read. Rows are saved only if you ask for a file, or for more than 50 rows. The files are in `%LOCALAPPDATA%\d365-skills\data`. Read only the data that you need, especially personal and bank data.
- **Location check:** if a network rule applies, your public IP address is sent to [ipinfo.io](https://ipinfo.io/). No project data is sent. You can [use another service](docs/configuration.md#location-lookup).
- **Setup:** to find tenant IDs, setup contacts the Azure DevOps, Dataverse and F&O addresses from your links without signing in. It also sends your email's domain, but not the full address, to Microsoft's public sign-in service.
- **Changes:** before each change, Claude shows you the preview with the exact target and content, and asks, also if you said "don't ask me". This is an instruction to Claude, not a technical block. If you want Claude Code itself to ask every time, add the rules in [templates/permission-rules.json](templates/permission-rules.json) to your [settings](https://code.claude.com/docs/en/permissions).
- **Giving access:** Microsoft documents the requests for Dataverse, but not those for F&O. The preview says so. The plugin can't take a role or a user back: an administrator does it by hand.
- **New environments:** they are created with d365bap.tools, a community module that isn't from Microsoft. It runs in its own process with the sign-in of the project, and only after the tenant and the account of its token were checked. It uses an action that Microsoft doesn't document, and the preview says so. In a tenant that must choose a macro region, the plugin sends one documented request instead.
- **Logs of builds** can have passwords or keys. The scripts hide what looks like one, but can't find every one.
- **Project notes** can contain client and personal data. Don't commit, share or sync them without permission. The check for secrets finds only common patterns.
- **Reports, search results, work items, dual-write backups and copies of code** contain project data and are saved in `%LOCALAPPDATA%\d365-skills`. Delete old files. Don't send a report about several projects to a client.
- **Public searches:** `issue-triage` can search Microsoft Learn and other public sources. Its instructions allow only general text, such as a standard message, and no client data. This isn't a technical block.
- **AI processing:** anything Claude reads, including reports, is processed by your AI provider. Get your organization's and your client's approval first.

## Documentation

- **User guide for the [Claude desktop app](docs/guide/claude-desktop.md) and for [VS Code](docs/guide/vs-code.md):** install, and connect a project
- **[Use the plugin](docs/guide/README.md):** what you can ask, with examples
- [Configuration reference](docs/configuration.md)
- [Product names](docs/product-names.md): F&O, FSCM, AX, BC, NAV and others
- [Design and decisions](docs/design.md)
- [To do](TODO.md)
- [Contributing](CONTRIBUTING.md) and [security policy](SECURITY.md)
- [Changelog](CHANGELOG.md)

## Problems, ideas and development

Say **"report a problem with this skill"** or **"I have an idea for the plugin"**. Claude prepares the text without client data, and you submit it. For a security problem, see [SECURITY.md](SECURITY.md).

Skills and scripts must run on **Windows and macOS** with **PowerShell 7.4 or later**, in the Code tab of the Claude desktop app, in VS Code and in a terminal. The rules for writing them are in [CLAUDE.md](CLAUDE.md), under "Windows and macOS" and "Scripts and modules".

Tests use synthetic data and need Pester 5.5 or later:

```powershell
Import-Module Pester -MinimumVersion 5.5.0
Invoke-Pester -Path .\tests
.\tools\Test-RepoLeak.ps1 -TermFile '<your term file>'
```

The term file is a text file outside the repository with the names that must never be published, one per line.

## License

[MIT](LICENSE). This is a community project and is not affiliated with or supported by Microsoft.
