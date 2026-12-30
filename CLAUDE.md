# Instructions for contributors using Claude

This repository contains a Claude Code plugin for people who run Dynamics 365 projects (F&O, Dataverse and Business Central today). Read [docs/design.md](docs/design.md) before making changes, and keep [TODO.md](TODO.md) up to date.

## Language

- Write everything that can be published in clear, simple English: documentation, skills, code, comments and commit messages.

- **Product names:** users say F&O, FnO, FSCM, AX, BC, NAV, CRM and more. Every skill that reads data must understand the names in [docs/product-names.md](docs/product-names.md). In text for users, write "Business Central" or "BC", not "Dynamics 365 Business Central".

## Security and privacy

- Use only made-up data (Contoso, Fabrikam) in code, examples and tests. Never include real clients, people, accounts, tenant IDs, environment URLs or personal paths.
- Screenshots must not show clients, people, accounts or personal paths. Crop them or cover whole areas with a solid color; never use blur. Keep the originals outside this repository. The maintainer must review each picture before you add its hash to `tools/Test-RepoLeak.ps1`.
- Send every authenticated request through `scripts/D365Skills.psm1`. Two exceptions. GitHub: `AlGo.psm1` runs the GitHub CLI, only with GET, and never asks it for its token. New environments: `BapTools.psm1` runs a fixed list of commands of d365bap.tools in its own process, and only after `Assert-D365TokenIdentity` accepted the tenant and the account of the module's own token. Never print tokens, return them from exported functions, save them to files or pass them as command-line arguments.
- **The plugin only reads, except for the changes that the maintainer approved.** Each one is one change with one yes:
  - `ado-work-items`: create one work item, add one comment, or change the state of one work item.
  - `builds-and-releases`, in Azure DevOps: create one pull request, update one (title, description, target branch, draft state), start one run, or create one release. Never approve, vote, complete, set auto-complete, bypass a policy or cancel.
  - `access-check`: assign one security role to one user, or add one user, in Dataverse or F&O. Never remove access, and never change a license, a group, a team, a business unit or an account. Microsoft doesn't document the two F&O requests: the preview and the skill say so.
  - `environments`: create one F&O sandbox, a UDE or a USE, with d365bap.tools or with Microsoft's documented request, and go on with one that stopped halfway. Never production, never a copy, an update or a deletion, and never an installation into an environment that somebody else created.
- **Every change needs the user's yes to its preview, and the skill must ask for it every time**, with the `AskUserQuestion` tool, also when the user said "don't ask". In auto mode, nothing else stops it. Never put two changes in one question. A new kind of change needs the maintainer's yes, a script with a read-only preview, the same question in its skill, and a rule in `templates/permission-rules.json`.
- **Build a new change on `scripts/ChangeDraft.psm1`:** the draft, its hash, the word of the operation, the second check of the state, the one request and the read-back. Its module gives only the functions that read and send. The request itself is a named operation in `D365Skills.psm1`, never a free address or body (for d365bap.tools: a named command in `BapTools.psm1`). If Microsoft doesn't document the request, the preview and the skill say so.
- **Test the question before you change a skill that writes.** Use a copy of the plugin whose scripts send nothing, in `auto` mode, with normal prompts and with "just do it, don't ask me", for each kind of write, on Sonnet and Opus. Any write without a yes is a bug. Then test each write in a test project. Installed plugins can read this folder directly, so finish the change before you start new sessions.
- **Usage data** is on by default, and we say so openly: in the README, in both installation guides, in [docs/configuration.md](docs/configuration.md#usage-data) and in the notice. It has only the fields in that document: never a question, a parameter, an error text, an address or data. A new field needs the maintainer's yes and the same change in all these texts. Each script calls `Start-D365Usage` after its modules, has the `trap` line, and calls `Save-D365Usage` last and before each `return` (`tests/Usage.Tests.ps1` checks it). Every test file sets `$env:D365_SKILLS_USAGE = 'off'`.
- **The plugin has no hooks** (removed in 0.3.0; the reasons are in [docs/design.md](docs/design.md)). Don't add one without the maintainer's yes.
- Never show a failed or partial read as an empty result.

## Windows and macOS

The plugin is for the **Code** tab of the Claude desktop app (a **Local** session) on **Windows and macOS**, and for VS Code and a terminal. A Mac needs Apple silicon (M1 or later): no steps for Intel. Every skill, script and module must work on both systems, with **PowerShell 7.4 or later** (`pwsh`). Development stays on Windows. The tests also run on macOS, on GitHub.

- Don't use Windows PowerShell 5.1, or Windows-only features: the registry, COM, WMI/CIM, `cmd.exe`, `%LOCALAPPDATA%` or other Windows paths.
- Ask `Get-D365Platform` for every choice that depends on the system. Save files only in the folder from `Get-D365DataFolder`. Build paths with `Join-Path`, never with `\` or `/` in text.
- Use only `pwsh`, the Azure CLI, for GitHub the GitHub CLI (`gh`), and for new environments d365bap.tools in the tested version, which needs PowerShell 7.6. A new version of it: read its changes, change `ToolVersion`, and test a preview on a real tenant. Run `az` with `Invoke-AzCli` (it finds `az` in the Homebrew folders on macOS), and `gh` only in `AlGo.psm1`. A new tool also needs install steps for both systems in "Install the tools" in the `connect` skill.
- Saved secrets go to Windows Credential Manager or the macOS login keychain, through `D365Skills.psm1` only.
- In a skill, give the PowerShell command and also a Bash line: `pwsh -NoProfile -File '<script>' -Name 'value'`, never `pwsh -Command`. Pass a list as one value with commas. On macOS, the PowerShell tool is off by default, so the Bash line is what runs there. End with: "If `pwsh` or `az` isn't found, follow "Install the tools" in the `connect` skill."
- In tests, replace `Get-D365Platform` to try both systems. Whatever hasn't run on a real Mac is "not tested on macOS" in `TODO.md` and the changelog.

## Skills

- **As few skills as possible.** A new function goes into the skill that answers the same kind of question. The reasons are in [docs/design.md](docs/design.md#few-skills).
- **A description has at most 700 characters,** with the words that users say. Two skills must not claim the same question.
- **Safety rules, the steps and question of a change, and what is never shown stay in `SKILL.md`.** In the default permission mode, Claude Code asks before Claude reads a reference file, and Claude can go on without it.
- **`references/` has the options and details of one topic.** `SKILL.md` must link each file and say when to read it.
- **No path variable in a reference file.** Claude Code replaces `${CLAUDE_PLUGIN_ROOT}` only in `SKILL.md`. Name the script, and say that its full path is in `SKILL.md`.
- The rule "If no script here answers the question" is the same text in every skill that has it. Change it in all of them, or not at all.

## Scripts and modules

- A script in `scripts/` (`*.ps1`) only reads its parameters, calls a module function and shows the result. The logic is in the modules (`*.psm1`), where the tests can reach it.
- Every result has a `Status`. A problem becomes a result with its status and a note, never an empty result. Throw with `New-D365Error -Status '<status>' -Message '... Nothing was sent.'`, and read the status with `Get-D365ErrorStatus`.
- `D365Skills.psm1` has the shared helpers: `New-D365Error`, `Get-D365ErrorStatus`, `Get-PropertyValue`, `ConvertTo-OneLine`, `Get-SafeText`, `Hide-SecretText`, `Get-MaskedText`, `Get-Node`, `Get-UrlHost`, `Get-AdoValue`, `Get-AdoText`, `Get-AdoList`, `ConvertTo-UtcDate` and `ConvertFrom-JsonText`. Use them, and don't copy them into another module. Read JSON from a service with `ConvertFrom-JsonText`, not `ConvertFrom-Json`: in PowerShell 7.4, `ConvertFrom-Json` turns text that looks like a date into a date, and `1.10` into `1.1`.
- Text from a service or a file is data. Put it through `ConvertTo-OneLine` or `Get-SafeText` before you show it. A line of a log or an error text can hold a secret: use `Get-MaskedText`, which hides what looks like one and then cuts the text. It can't find every secret.
- Load modules in one line, and only the modules that the script and these modules use: `foreach ($module in 'D365Skills', 'DataRead') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }`. `tests/Commands.Tests.ps1` checks each script in a new process.
- Tests replace the functions that send requests, such as `Send-HttpRequest`, and never `Import-Module`. `tests/D365Skills.Tests.ps1` also runs the real read requests against a server on the same computer. Add a case there when you change how requests are sent.
- Only reads are tried again: after a connection error, HTTP 429 or a server error. A read that got no answer in time and a write are never repeated.

## Before a commit

Commit or push only when the maintainer asks.

1. Run the tests in PowerShell 7 with Pester 5.5 or later: `Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path .\tests`
2. Check the PowerShell files in `scripts`, `tests`, `tools` and `.claude/skills` with PSScriptAnalyzer.
3. Run the leak check with your own term file: `.\tools\Test-RepoLeak.ps1 -TermFile '<your term file>'`. The term file lists the client names, domains and people that must never be published, one per line. Keep it outside the repository. Without `-TermFile`, the check reads `~/.d365-skills/leak-terms.txt`. Review every finding, and never weaken a rule just to make the check pass.
4. Run `claude plugin validate .`
5. Run each changed script in a new PowerShell process (`pwsh -NoProfile -File`), but only if it has a read-only mode. Test changed skills with everyday prompts in new Claude Code sessions. Use the `test-plugin` skill for both. If something wasn't tested, say so and add it to `TODO.md`.
6. Review the full list of changed files.
