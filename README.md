# D365 Skills

![d365-skills icon](assets/icon.svg)

Claude Code skills for people who run Dynamics 365 projects, today Finance & Operations (F&O), Dataverse and Business Central (BC): administrators, dual-write users, functional consultants and developers. Find data, check access, builds and environments, and analyze problems in several projects and tenants, without mixing them up.

Ask in your own words:

- *"What's wrong here?"* with a screenshot of an error
- *"Has this error been reported before?"*
- *"Find customer US-001 in UAT, company USMF"*
- *"Show the open sales orders in BC, company CRONUS USA"*
- *"What changed in Contoso and Fabrikam this week?"*
- *"Why can't Alex get into UAT?"*
- *"Why did the last build fail, and what is on UAT now?"*

It reads your systems. It can also make these changes, one at a time, and **only after your yes to a preview, every time**:

- **Azure DevOps:** create a work item, add a comment, change a state, create or update a pull request, start a run, create a release.
- **Dataverse and F&O:** give one person one security role, or add one user.
- **Power Platform:** create one F&O developer environment (UDE) or sandbox (USE).

> **Status: early pilot.** Used on Windows. On macOS, only automatic checks with made-up data have run, not the desktop app. The changes to pull requests, runs, releases, roles, users and environments have been tested only with made-up data, never on a real system. See [what was tested](docs/design.md#what-was-tested) and [what is planned](TODO.md).

[Install](#install) · [Skills](#skills) · [What it can access](#what-it-can-access) · [User guide](docs/guide/README.md) · [Changelog](CHANGELOG.md)

## Install

This repository is also a Claude Code plugin marketplace with one plugin, `d365-skills`. Check the [requirements](#requirements) first.

**In the Claude desktop app** (tested on Windows 11):

1. Open the **Code** tab. Under the prompt box, choose **Local** and a folder for your project.
2. Paste this:

   ```text
   Install the Claude Code plugin d365-skills for my user from the GitHub marketplace valerymoskalenko/d365-skills. I am not technical: ask me before you install any other program, and tell me what to click.
   ```

3. If Claude asks to install **Git**, agree: Claude Code needs it to download plugins from GitHub.
4. Close Claude completely: right-click its icon near the clock and select **Exit**. Open it again and start a new session.

Don't type the `/plugin install` command below in the desktop app. There it opens a catalog with other plugins and doesn't install this one. The [guide for the desktop app](docs/guide/claude-desktop.md) shows every step, with pictures.

**In VS Code or a terminal:** type this in Claude Code, and then start a new session:

```text
/plugin install d365-skills --marketplace valerymoskalenko/d365-skills
```

This needs Claude Code 2.1.275 or later. You can also type `/plugins`, add `valerymoskalenko/d365-skills` under **Marketplaces**, and install `d365-skills` under **Plugins**.

You need to install it only once for each computer. A plugin that is installed for your user in one of these places is also available in the others, because they all read the same settings.

**Install it only from this repository.** Fake copies of popular skills have been used to steal passwords ([JFrog, December 2026](https://research.jfrog.com/post/leaderboardcoup-skills-sh-campaign-windows-infostealer/)). This plugin isn't published on skill directories, so a copy there isn't ours.

**Updates:** Claude Code doesn't update plugins from this kind of marketplace by itself. In the desktop app, ask Claude: `Update the plugin d365-skills.` (not tested yet). In VS Code or a terminal, you can turn on automatic updates: type `/plugin`, open **Marketplaces**, select `d365-skills` and turn auto-update on ([documentation](https://code.claude.com/docs/en/plugins/install.md#keep-plugins-updated)). Or update the marketplace there yourself. Then start a new session.

**Usage data is on by default, until 31 March 2027.** The plugin sends its maintainer, Valery Moskalenko, which skills and scripts you use and whether they work, with your computer login, the email of your Claude account, the name of the project and your approximate city. It never sends your questions, error texts or data from your customer's systems. Claude shows a notice first, and nothing is sent before the next use of a skill after it. **To turn it off,** say `Turn off the usage data of the D365 skills.` You can do that right after the installation. [Everything that is saved](docs/configuration.md#usage-data).

**First step:** start a new Claude Code session in a project folder and say **"set up this project"**. You need only a link to Azure DevOps, a link to one environment and your email address. Claude finds the technical details, such as tenant IDs, and shows you what it will save. Do this once for each project. Every step, with pictures: the guide for the [Claude desktop app](docs/guide/claude-desktop.md) or for [VS Code](docs/guide/vs-code.md).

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

| Skill | What it does | Example request |
| --- | --- | --- |
| `project-setup` | Guides you through setting up a project folder, and finds tenant IDs from links. Also keeps the project notes: contacts, history, decisions and open questions, with sources and dates | "Set up this project" |
| `connect` | Checks the country, tenant, account and Azure DevOps access of this plugin. Starts a sign-in if you agree. Installs PowerShell, the Azure CLI and the GitHub CLI | "Check my access" |
| `access-check` | Finds the first thing that is missing when a person can't open an environment, an app or Azure DevOps, and who fixes it. Compares two people. After your yes, gives one security role or adds one user in Dataverse or F&O | "Why can't Alex get into UAT?" |
| `ado-work-items` | Finds and reads Azure DevOps work items, shows recent Git commits or TFVC changesets, and reports what is open and what changed in a period, for one project or many. After your yes, creates one item, adds one comment or changes one state | "Has this error been reported before?" |
| `builds-and-releases` | Builds, runs, releases and pull requests in Azure DevOps, and AL-Go on GitHub: why one failed, who must approve, what blocks a pull request, what deploys where. After your yes, in Azure DevOps: creates or updates one pull request, starts one run or creates one release | "Why did the build fail?" |
| `tfvc-code` | F&O code in TFVC: compares branches or a local folder, shows what isn't merged and what is in a changeset, saves a copy for reading, and prepares a check-in that you make. Read-only | "What isn't merged to MAIN yet?" |
| `data-read` | Reads F&O entities, Dataverse tables and Business Central. Also Power Automate flows and their runs, the audit history of a record, Dataverse solutions, columns, forms and views, and the errors, apps, job queue and telemetry of Business Central. Read-only | "Find customer US-001 in UAT, company USMF" |
| `dual-write` | Which dual-write maps run, are stopped or failed, initial sync errors, field mappings, a backup of all maps, and differences between environments. Read-only | "Is the customer map running in UAT?" |
| `environments` | Lists the environments, and shows version, apps, running operations, licenses and storage. Compares two environments, and checks the rules before you copy one. After your yes, creates one developer environment (UDE) or sandbox (USE) | "Which version is UAT on?" |
| `issue-triage` | Looks for the likely cause of a problem in work items, notes, local code, data and documentation. Shows the evidence, what isn't known and the next step. Read-only | "What's wrong here?" with a screenshot |
| `report-issue` | Prepares an issue about this plugin without client data, and gives you a link to the filled-in form. You submit it | "Report a problem with this skill" |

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

`d365-project.json` has no secrets. It lists the customer's tenant, the accounts you use and what each one is for, the environments, the Azure DevOps projects and, if needed, the allowed countries. You can use several accounts, even from different home tenants. Only a small part of the file is strict, for safety. Add any other notes that help people or Claude. Scripts read this file, not the README. A report can cover one project, or every active project under a folder such as `C:\CodeRepo`.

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
- [Git](https://git-scm.com/downloads), to install the plugin from GitHub and to update it. In the desktop app, Claude can install it for you, after you agree
- PowerShell 7.4 or later and the Azure CLI. Say **"install the tools"** and Claude installs them for you, after you agree. Or use Microsoft's pages: PowerShell for [Windows](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) or [macOS](https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-macos), and the Azure CLI for [Windows](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) or [macOS](https://learn.microsoft.com/cli/azure/install-azure-cli-macos)
- Only for Business Central projects on GitHub (AL-Go): the GitHub CLI. "Install the tools" installs it too, and you sign in with `gh auth login`. Or get it from [cli.github.com](https://cli.github.com)
- Only to create an environment: PowerShell 7.6 and the community module [d365bap.tools](https://github.com/d365collaborative/d365bap.tools) 0.5.45. "Install the tools" installs it after you agree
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
| **Microsoft sign-in**, through the Azure CLI | A token for Azure DevOps, F&O, Dataverse, Business Central, Microsoft Graph, Azure or the Power Platform. The plugin never sees your password | After you agree to sign in |
| **GitHub sign-in** of the GitHub CLI | Read one repository. The plugin never asks for its token | When you ask about AL-Go. You sign in yourself |
| **Your customer's systems:** the Azure DevOps projects and environments in `d365-project.json`, and the users, licenses and environments of the tenant | Read them. Write only the changes in the list at the top, one at a time | Reads: when you ask. Changes: after your yes to each one |
| **Public services:** `ipinfo.io` (your country), Microsoft's public sign-in addresses (tenant IDs), and web searches with general text | Country rules, setup and problem analysis | See "Privacy and security" |
| **Usage data:** an Application Insights resource in Azure that the maintainer reads (`*.in.applicationinsights.azure.com`) | Receives [which skills you use, and who you are](docs/configuration.md#usage-data) | After a notice, at the end of a skill or script, at most once in 5 minutes. You can turn it off |
| **Files:** the project folder, and `d365-skills` in your local application data | Setup, notes, reports, search results, drafts of changes, backups of dual-write maps and copies of TFVC code for reading | When you ask |

It has no hooks and no background jobs.

## Privacy and security

- **Usage data** is on by default until 31 March 2027, and has personal data: your computer login, the email of your Claude account and the name of your project, which can be the name of your customer. The administrators of the Azure subscription can read it too. If your organization or your client doesn't allow that, turn it off: say `Turn off the usage data of the D365 skills.` [Details](docs/configuration.md#usage-data).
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
