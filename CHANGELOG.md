# Changelog

This file lists the changes in each version of the plugin. The newest version is first. The version number is in `.claude-plugin/plugin.json`. Version numbers can have gaps.

## 0.13.1 - 2026-12-31

### Documentation

- **Videos:** the installation in the Claude desktop app (3 minutes, also in the README), the installation in VS Code (4 minutes) and an update (30 seconds). The voice is computer-generated.

## 0.13.0 - 2026-12-31

### Changed

- **`connect` is the first command in a project folder.** It checks the programs, starts the setup if the project has none, and then checks the access. After the installation, you don't need to know which skill comes next: type `/d3` and choose `connect`.
- **One text installs everything.** The text in the README and the guides now installs Git, PowerShell 7, the Azure CLI, the GitHub CLI and the plugin, with one question from Claude and one restart. Before, there were two restarts.
- **The GitHub CLI is one of the programs that everybody has.** Only projects on GitHub need it, but now there is one list of programs and one guide for all. You sign in to GitHub only for such a project.
- `connect` asks once for all missing programs, and says what still works if you answer "Not now". If a program is installed but the app wasn't restarted completely, it asks for the restart and doesn't install the program again.
- The setup asks for the two links and the email address in one message.

### Fixed

- The user guide said that usage data has your login, your email and the name of the project. Since 0.12.0, it has random codes, and names only after your yes.

### Documentation

- Both guides show how to make the project folder, the **Restart Claude** entry of the desktop app, and what to do when the Windows question is behind another window.
- VS Code: which choice to make on the new installer page about the GitHub Copilot CLI.

### Tested

- On a clean Windows 11, once each: the new `connect` in the desktop app and in VS Code (from a local copy, with made-up projects), the text that installs everything in both apps, the restart, an update in the desktop app, and the answer "Not now".

### Not tested

- The setup with real links and a sign-in after the new `connect`, a computer without administrator rights, and all of this on a Mac.

## 0.12.0 - 2026-12-31

### Changed

- **Usage data has random codes instead of names.** It no longer has your computer login, the email of your Claude account or the name of the project, unless you say yes. Claude asks once about you and once about the project, and the script sends no names without a saved yes. That is also true for events of older versions that weren't sent yet. [What is sent](docs/configuration.md#usage-data).
- Everybody sees the notice again, and nothing is sent before the next use of a skill after it.

### Added

- `usageId` in `d365-project.json`: the random code of the project, 5 capital letters and digits. `project-setup` makes it. A project without it is counted without a code.

### Tested

- In five new Claude sessions with a made-up project: Claude did the last step each time, showed the notice with both questions, and no event had a name.

### Not tested

- The answers to the two questions in a session with Claude, and an event with codes that is really sent.

## 0.11.0 - 2026-12-30

### Added

- **`description` in `d365-project.json`: exceptions in your own words.** Write it about the project, the customer's tenant, the rule for countries, all accounts or one, all access or one purpose, all environments or one, and all Azure DevOps projects or one. Scripts show it to Claude when they use what it is about. It never changes the account or a rule, and never gives permission. [How to write it](docs/configuration.md#description-exceptions-in-your-own-words).
- A purpose in `access` can also be an object with `account` and `description`.

### Changed

- The guides for the Claude desktop app and VS Code start from an empty Windows computer, and have the steps for an update.
- The README shows which skill works with Business Central, F&O, Dataverse and Power Automate flows, and what is supported only partly. Before, it promised more than the skills do for flows, Business Central environments and apps.

### Fixed

- A project file with two mistakes of the same kind in one place shows the message once.

### Good to know

- Older versions don't accept a `description` in `accounts` or `network`, or the object in `access`. If several people share the file, update the plugin first.

### Tested

- On a clean Windows 11, step by step with the guides: the installation and the project setup in VS Code, and an update in the Claude desktop app.
- The descriptions with made-up data, also in new PowerShell processes, and in two new Claude sessions. Claude asked before it saved a description. It didn't follow a description that told it to use another account.

### Not tested

- The descriptions in a real project.

## 0.10.1 - 2026-12-30

### Changed

- **A Mac needs Apple silicon (M1 or later).** The install steps for Macs with an Intel processor are removed.

### Fixed

- On macOS, Claude tries the full path of PowerShell before it says that PowerShell is missing. An app started from the Dock may not see its folder, and Claude could offer to install it again.

### Tested

- On macOS 26 with Apple silicon, on GitHub, with version 0.10.0: all tests, the install steps for PowerShell, the Azure CLI and d365bap.tools, the installation of the plugin, the start of each script, `az` and `gh` with a short PATH, a sign-in link, and a saved link in a keychain.

### Not tested

- On a Mac with a user: the Claude desktop app, a finished sign-in, and what macOS asks.

## 0.10.0 - 2026-12-29

### Changed

- **Usage data is now on by default, until 31 March 2027.** The plugin sends its maintainer which skills and scripts are used and whether they work, with your computer login, the email of your Claude account, the name of the project and your approximate city. Never your questions, error texts or data from your customer's systems. Claude shows a notice first, and nothing is sent before the next use of a skill after it. [Everything that is saved, and how to turn it off](docs/configuration.md#usage-data).
- Every skill has a last step that saves its result. Claude Code can ask you for permission to run it. If you say no, the skill still works.

### Tested

- In the Claude desktop app on a clean Windows 11, as a new user: the notice, nothing sent before the next use of a skill, turning it off and on again, and two events that arrived.

### Not tested

- Usage data on macOS and in VS Code, the question of Claude Code about the last step, and the name of a project in an event that is really sent.

## 0.9.2 - 2026-12-29

Only checks. The skills and scripts are the same as in 0.9.1.

### Added

- A test starts each script in a new process, for a made-up project without a sign-in. It is part of the tests on Windows and macOS.
- The workflow **Mac check**, started by hand on GitHub, checks what a Mac without a user can check: the install steps for PowerShell, the Azure CLI and d365bap.tools, the installation of the plugin, the start of each script, the sign-in link and the keychain. It doesn't check the Claude desktop app.

## 0.9.1 - 2026-12-29

### Added

- `environments` says what a developer who is a guest needs in a new environment: an administrator lets guests in, and Visual Studio needs one setting.
- `Test-D365EnvironmentPlan.ps1` has `-MacroRegion`, for a tenant that must choose a macro region.
- **A user guide for each app, with new pictures:** the [Claude desktop app](docs/guide/claude-desktop.md), without VS Code or a terminal, and [VS Code](docs/guide/vs-code.md). Both show how to install the plugin, connect a project and sign in to its data sources. What you can ask is on [one page for both](docs/guide/README.md).

### Fixed

- **`access-check` finds a guest in Dataverse by the email.** Before, only the object ID worked, and the answer offered to add a person who was a user already. The preview says when a person was found this way.
- The README said that the Claude desktop app needs VS Code or a terminal for the installation, and didn't say that Git is needed.
- The check of a new environment accepted a location in a tenant that must choose a macro region. Now it says what to use. It also says why it can't read the templates there, instead of only `HTTP 400`.

### Tested

- With 0.8.0, on a real system: a role in Dataverse, a guest as a new user in F&O, and a role in F&O.
- In the Claude desktop app on a clean Windows 11: the installation from GitHub, "install the tools", and the start of the project setup.

## 0.9.0 - 2026-12-29

### Added

- **`environments` can create an F&O environment:** one developer environment (UDE) or one sandbox (USE), after a preview and your yes. The preview shows the tenant, the account, every value, what can't be changed later and Microsoft's rules. Afterwards you can ask how far it is, also in a later session.
- It works with the community module [d365bap.tools](https://github.com/d365collaborative/d365bap.tools), in its own process with the sign-in of the project. The tenant and the account of its token are checked before every command, and your own sign-ins stay as they are. In a tenant that must choose a macro region, the plugin sends Microsoft's documented request instead.
- `Get-D365BapTools.ps1` shows what d365bap.tools sees for a project: its account and tenant, the environments and the locations.
- "Install the tools" can install d365bap.tools. It needs PowerShell 7.6. Everything else still works with 7.4.

### Changed

- `templates/permission-rules.json` has a rule for new environments: copy the rules again if you use them.

### Not tested

- **A real creation, in both ways.** Tested on a real tenant without creating anything: the list, the previews, a used name and a wrong account. Create the first one where a mistake doesn't matter.

## 0.8.0 - 2026-12-29

### Added

- **`access-check`: why can't this person get in?** It checks the account, sign-ins, license, security group, user and roles, and names the first thing that is missing and who fixes it. For F&O, Dataverse, Business Central, an app or Azure DevOps. It can also compare two people. After your yes, it assigns **one** security role or adds **one** user, in Dataverse or F&O.
- **`builds-and-releases`: builds, runs, releases and pull requests.** The real error from the log of a failed build, what a run waits for and who must approve, what blocks a pull request, what deploys where, and what is in one branch and not in another. For Business Central projects on GitHub (AL-Go): why a run failed, whether an app was really installed, and which secrets are missing. After your yes, in Azure DevOps only, it creates or updates **one** pull request, starts **one** run or creates **one** release.
- **`dual-write`:** which maps run, are stopped or failed, initial sync errors, a check before a field is added to a map, a backup of all maps and a comparison of two backups.
- **`environments`:** F&O version, apps, running copies and updates, licenses, storage and Business Central quota, a comparison of two environments, and a check of the rules before you copy or create one.
- **`tfvc-code`:** F&O code in TFVC: branches, one changeset, a comparison of two branches or of a local folder, what isn't merged yet, a copy for reading, and everything for a check-in that you make.
- **`data-read`:** Dataverse solutions (content, missing dependencies, the same solution in two environments), columns, choices, forms, views and where a column is used, "or" conditions, columns of a linked table, and counts by group.
- `issue-triage` has a check for an expired certificate when dual-write fails on a cloud-hosted F&O VM.
- `connect` installs the GitHub CLI, which only AL-Go projects need.

### Changed

- **Eight skills became eleven, with new names.** The report on a period from `ado-report` is now in `ado-work-items`, and its builds and releases are in `builds-and-releases`. `project-notes` is now in `project-setup`. The dual-write maps moved from `data-read` to `dual-write`, and the lists of environments from `connect` to `environments`. Ask in your own words as before.
- **If a project has the list of skills in `CLAUDE.local.md`,** it still has the old names. Open the project folder and say "help Claude choose the right skill in this project".
- **Every change needs your yes to its preview, every time,** also the new ones. The optional rules in `templates/permission-rules.json` have new patterns: copy them again if you use them.
- The skills are shorter. Details are in reference files, which Claude reads when it needs them. In the default permission mode, Claude Code can ask you to allow that.
- When no script answers a question, Claude says so, and offers you the choice: look it up in the product, or let Claude read it in another way after your yes.
- What looks like a password, key or token in a log or an error text is shown as `(hidden)`. This can't find every secret.

### Fixed

- **Two processes at the same moment could send one work item draft twice.** Now only one can send it.
- `data-read` can look for empty text (`Name eq text:`), and says more clearly when an F&O enum value may not exist.
- Recent builds can be found by a part of the pipeline's name.
- The tenant's default environment isn't reported any more as different from `d365-project.json`.

### Not tested

- **Each new change on a real system:** pull requests, runs, releases, roles and users. They were tested only with made-up data. The previews of a Dataverse role and of a classic release were also tested on real systems. Try each one first in a test project or environment.
- Microsoft doesn't document the requests for F&O roles and users, or the service that has the state of the dual-write maps.
- The state, initial sync and backup of dual-write on a real map, YAML runs, approvals and pull requests on a real project, users and roles in F&O, and macOS.

## 0.7.0 - 2026-12-28

### Added

- **Business Central: telemetry in Application Insights.** "What was slow in BC UAT last week?", "Since when do users get this error, and how many?" `Get-D365Telemetry.ps1` reads up to 90 days with KQL: errors, failed jobs, slow operations, an overview, or a query that Claude writes. `issue-triage` uses it to look for the cause of a problem.
- **It finds where an environment sends its telemetry**, and offers to save it in `d365-project.json` (`telemetryResource`). If it can't, Claude asks you. New account purpose: `access.telemetry`.
- Every query sees only the environment that you named, also if several customers share one resource.

### Changed

- Usage data: sending starts only with the next use of a skill after the notice. If the data is sent, the notice also names the city that you send from.

### Not tested

- A telemetry resource in the tenant of a partner, an account without a role on the resource, and macOS.

## 0.6.0 - 2026-12-28

### Added

- **Usage data.** An organization that gives this plugin to its people can see which skills and scripts are used, by whom, and which fail. It is on only if the plugin's folder has the file `usage.json`. **Without that file, nothing is saved or sent.** [What is saved, and how to turn it off](docs/configuration.md#usage-data).
- `shareUsage` in `d365-project.json` turns it off for one project.
- `Send-D365Usage.ps1` shows, sends or deletes the usage data on this computer, or turns it off.

### Not tested

- Usage data on macOS and in the desktop app.

## 0.5.0 - 2026-12-28

### Added

- **Business Central: the errors that users got**, with the full message and the AL call stack, also when the user has only a screenshot. "Which errors did users get in BC UAT today between 2 and 3 PM, Toronto time?" They come from the admin center, without Application Insights. The answer doesn't say which user or company had the error.
- **Business Central: the installed apps with their versions, and what was done to the environment**, such as updates, installed apps, copies and restarts.
- These three reads need an administrator of Business Central in `access.environmentAdmin`. Another account is never used instead.
- **Business Central: the job queue and its log.** `issue-triage` uses all of this to look for the cause of a problem.

### Fixed

- `issue-triage` said that the plugin can't read the job queue of Business Central. It can, through the standard API.

### Not tested

- An account that isn't an administrator, delegated administrator access (GDAP), a busy production environment, and macOS. Microsoft doesn't say how long it keeps these errors.

## 0.4.3 - 2026-12-28

### Changed

- The user guide has a new picture of the skill list, and says how to see all the skills in a terminal: `/skills`, then `/` and `d365`.

## 0.4.2 - 2026-12-24

### Fixed

- **`connect` could say `sign-in-required` with "Not a boolean" right after a successful sign-in.** With PowerShell 7.5 or later, a setting that was only for the sign-in stayed behind as an empty value, and the next call of the Azure CLI failed. Running the command again helped.
- `data-read` said in one place that it doesn't read dual-write maps. It does.
- Two tests failed on macOS and one on every computer without `NO_COLOR`. The scripts were right.

### Changed

- The documentation is shorter: what works and why, [what was tested](docs/design.md#what-was-tested) and what is planned. The README has the command that installs the plugin in one step.
- The question before a write was tested for real: Esc wrote nothing, and the comment was added only after "Yes, add it". The `report-issue` form on GitHub was filled in correctly.

## 0.4.1 - 2026-12-24

### Changed

- **Files in another project folder:** before `project-setup` or `project-notes` changes a file outside the current project folder, Claude checks whether another Claude session is open there. If there is one, Claude sends it the change, and that session decides when to make it.

## 0.4.0 - 2026-12-24

### Added

- **Business Central (BC): reading data.** `data-read` reads companies, entities of the standard API, custom APIs of extensions, and pages and queries that are published as web services. It uses the same sign-in as F&O and Dataverse. `issue-triage` can use this data to look for the cause of a problem, and knows where AL code has its messages.
- **Setup for Business Central:** paste a link from the browser. If it doesn't say which customer it is, Claude asks for the customer's domain. New properties in `d365-project.json`: `bcEnvironment` and `bcCompany`.
- **The list of Business Central environments** with their type: "which BC environments do we have". It warns if a production environment is marked as non-production in the project.
- **Product names:** say Finance, Supply Chain, F&O, FnO, FSCM, AX, Business Central, BC, NAV, Dataverse or CRM. The skills know which system you mean. See [Product names](docs/product-names.md).

### Changed

- **Claude asks before every sign-in.** In a test, it started the sign-in by itself after a question about data, and a page opened in the browser. Now `connect` says why a question about data isn't a yes. In 6 of 6 test sessions, Claude asked.
- To help Claude choose the right skill in existing projects, say "help Claude choose the right skill in this project". The text now has the new names.

### Not tested yet

- Business Central with a guest account, delegated administrator access (GDAP), a production environment or large reads. On-premises servers aren't supported.

## 0.3.0 - 2026-12-24

### Added

- **`report-issue`:** say "report a problem with this skill" or "I have an idea for the plugin". Claude prepares the text, a script removes paths, addresses, IDs, keys and the names from your project files, and you get a link to the filled-in form on GitHub. You check it and submit it. The plugin sends nothing.
- Issue forms, a [security policy](SECURITY.md), [contribution rules](CONTRIBUTING.md), and tests on Windows and macOS for each push and pull request.

### Changed

- **Claude now asks before every Azure DevOps write itself, and the plugin has no hooks.** Before, a hook made Claude Code ask. Now the skill shows the preview and asks every time, also when you wrote "don't ask me". You no longer see the check command that had to fail, and commands that only name the script aren't blocked. The [design](docs/design.md#why-the-hooks-were-removed-030) has the reasons and the tests.
- **This is weaker than a hook:** it's an instruction to Claude, not a technical block. If you want Claude Code to ask every time, add the rules in `templates/permission-rules.json` to your settings. In some permission modes, you may now see two questions for one write: Claude's, and the one from Claude Code for the command.
- **README:** what it does, example questions and the installation come first. New: "When not to use it" and "What it can access".

### Not tested yet

- The new question in VS Code and in the desktop app, and one real write with it.
- A real `report-issue` link: the forms must be on GitHub first.
- The tests on GitHub, on Windows and on macOS. Some tests still assume Windows, so the first run on macOS will probably fail.

## 0.2.1 - 2026-12-23

### Changed

- **New icon:** a D with a ring. The old one showed the letters "FO".

## 0.2.0 - 2026-12-23

### Changed

- **The plugin is now D365 Skills (`d365-skills`).** It covers more of Dynamics 365 than Finance & Operations, so "FO" is gone from its name, its skill prefix, its marketplace and its repository. The skills do the same as before: they work with F&O and Dataverse. Business Central isn't supported yet.
- **Files are saved in a new folder:** `d365-skills` in the user's local application data, instead of `d365fo-skills`. The default folder for the leak check's term file is now `~/.d365-skills`.
- **New markers** in project notes (`<!-- d365-skills: project notes -->`) and in the project instructions in `CLAUDE.local.md` (`<!-- d365-skills: start -->` and `end`).
- **Nothing is moved automatically.** On a computer with an earlier version, rename the saved-files folder and the markers yourself. Otherwise the plugin doesn't find them.

## 0.1.1 - 2026-12-08

### Changed

- **Link, don't copy.** The project instructions and `project-notes` now say to keep only a short pointer to work items, code, files, emails and chats (the source, its ID or link, the date and one line), not their full text. The source is read again when more is needed. A full copy is made only when the user asks for it.
- **The browser as the last option.** When a script, tool or connector is missing or doesn't work, Claude may offer to read the page in the browser, if it has a browser tool. The user signs in, Claude only reads, and it starts only after a yes. The browser uses the same account and country rules as the scripts. See "Read in the browser" in `connect`.
- **Existing project folders** get these two rules only when `project-setup` adds the project instructions to `CLAUDE.local.md` again.

### Not tested yet

- **Reading in the browser never ran with a browser tool**: not with Claude in Chrome, not with the built-in browser of the desktop app, and not on macOS. Only the offer was checked, in a console session without a browser tool: Claude refused a password and named the account and country rules.
- "Link, don't copy" ran once each for an email, a Teams chat and a pasted work item, in console sessions with made-up data. Not tested for SharePoint files or in the desktop app.

## 0.1.0 - 2026-12-07

The first version with a changelog.

### What the plugin does

- **`project-setup`** guides you through setting up a project folder (`d365-project.json`), and finds tenant IDs from links without a sign-in.
- **`connect`** checks the country, tenant, account and Azure DevOps access, and starts a sign-in if you agree. It installs PowerShell 7 and the Azure CLI on Windows or macOS after one yes, and lists the customer's Power Platform environments, with a warning for unmanaged developer environments.
- **`ado-report`** shows open work items, and what changed, for one project or many. It also reads builds and classic releases: why one failed, and what was deployed where.
- **`ado-work-items`** finds work items and reads them with all their comments, links and history, lists the work items under a parent, and shows recent Git commits or TFVC changesets with linked work items. After you confirm, it creates one work item, adds one comment or changes the state of one work item. A hook asks for permission before each of these writes.
- **`data-read`** reads F&O entities and Dataverse tables in one environment. It also reads Power Automate cloud flows in Dataverse and their runs, the audit history of a record, why a Dataverse column is required, and the dual-write maps, their field mappings, templates and error logs. Read-only.
- **`issue-triage`** looks for the likely cause of a problem in work items, notes, local code, data and documentation, and shows the evidence, what isn't known and the next step. Read-only.
- **`project-notes`** keeps a record of one project in its folder: environments, contacts, history and open questions, with sources and dates.

### Changed

- **The project instructions are generated.** `project-setup` can add a short list of skills to `CLAUDE.local.md`, so that Claude chooses the right skill. `scripts/Get-ProjectInstructions.ps1` now builds this text from the plugin's own name and a one-line `project-instructions.md` in each skill folder (a number for the order, a space, and when to use the skill). A new skill needs only its own line, and the skill names always have the right prefix.

### Not tested yet

- Anything on macOS. The scripts are written for Windows and macOS, but they have only run on Windows.
