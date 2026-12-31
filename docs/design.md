# Design and decisions

Last updated: 2026-12-29. [TODO.md](../TODO.md) has the remaining work.

## Goals

- Help administrators, dual-write users, functional consultants and developers find data and analyze problems. Example: "Here's a screenshot of an error. What's wrong?"
- Support several projects and tenants without mixing their accounts or data.
- Keep local copies of code, Power Platform solutions and dual-write maps, so they can be searched quickly.
- Show what is open and what changed in Azure DevOps for several projects.
- Be useful to teams, partners, clients and the community, under the MIT license.

X++ development skills are out of scope.

## Decisions

| Topic | Decision |
| --- | --- |
| Format | A Claude Code plugin, used in the Code tab of the Claude desktop app (Local session), in VS Code or in a terminal |
| Platform | Windows and macOS, with PowerShell 7.4 or later and the Azure CLI. Scripts ask `Get-D365Platform` for every choice that depends on the system, so tests can try both. Development and the `test-plugin` skill stay on Windows. TFVC is read with the REST API. A check-in needs Visual Studio, and the user makes it |
| Tools | Every user has the same programs: PowerShell 7, the Azure CLI and the GitHub CLI, although only projects on GitHub need the last one. So there is one question, one restart and one guide. `connect` installs what is missing after one yes. Windows: `winget`. macOS: Microsoft's `.pkg` for PowerShell, after a signature check, and Homebrew for the other two. Claude never runs `sudo` or asks for a password: the installer asks in its own window. PAC CLI isn't used |
| Projects | One folder per project, usually under one root folder. Reports find projects by their `d365-project.json` files, so there is no separate list of projects |
| Configuration | `d365-project.json`. Scripts check strictly only what protects the user or decides where requests go. Any other properties and purposes are allowed, because Claude reads the whole file. The README is for people |
| Exceptions | A free text, `description`, is possible at every level, because projects always have exceptions that don't fit a form. Scripts show it when they use what it is about, and never act on it. A text that looks like a secret is refused |
| Tenants | One customer tenant for each project. Environments and, normally, Azure DevOps are in it. An environment or Azure DevOps project can have its own `tenantId` |
| Production | Decided by how the environment is used, not by its type in the admin center. Without a type in the configuration, it counts as production. A live production environment can have the Sandbox type |
| Accounts | Any number and any kind, also from other home tenants. `access` shows what each one is for. Scripts use the first account listed and never switch to another one |
| Network rules | Countries only, for the customer tenant or for one account. Countries that aren't listed are stopped. An account's rule replaces the tenant's rule. The tenant's rule applies only to resources in that tenant |
| Sign-in | Azure CLI with Microsoft Entra ID. Each account has its own profile. Only one account can use the default profile |
| Setup | For people without technical knowledge: links and an email address are enough. The tenant comes from the resource, not from the email domain, because a guest's domain belongs to the home tenant |
| PATs | A last resort, planned for later. Never in chat or project files |
| Environment administration | Power Platform admin center (PPAC) first. Lifecycle Services (LCS) may be added later |
| Tools | Use [d365bap.tools](https://github.com/d365collaborative/d365bap.tools), OData and Microsoft's own tools instead of rewriting them. A script uses such a tool only if the plugin can check the tenant and account of its sign-in |
| Project notes | One local file for each project, for people and Claude. Scripts don't use it as settings |
| Pilot | Read-only for connected systems, except for the changes in the next row. Local files, such as the configuration and project notes, can also change |
| Changes | One Azure DevOps work item, comment or state; one pull request created or updated, one run or one release; one security role or one user in Dataverse or F&O; one new F&O sandbox (UDE or USE). Each one after its own preview and yes |
| Later changes | Dual-write maps. Environments are copied by the user: see [Environments](#environments) |

## Project folder

This is the planned layout. The pilot needs only `d365-project.json`.

```text
<Project>\
├─ d365-project.json      tenant, accounts, environments and Azure DevOps; no secrets
├─ README.md              information for people, or the project notes
├─ PROJECT-NOTES.md       project notes, if the README isn't used for them
├─ CLAUDE.md              short project instructions; no secrets
├─ CLAUDE.local.md        personal instructions, such as which skill to use
├─ src\                   client repositories (Git or TFVC)
├─ solutions\<env>\       unpacked Power Platform solutions
├─ dual-write\<env>\      exported maps, by date
├─ communication\         emails, meeting notes and decisions
├─ analysis\              screenshots, query results and findings
└─ sync-status.json       what was copied, from where and when
```

- **Keep client repositories inside the project folder.** Don't use the repository as the project folder, so that emails and exports don't end up in the client's code. If you already use the repository as the project folder, exclude private files with `.git/info/exclude`.
- **Local copies get out of date.** Record the date, the environment, and the branch and commit or changeset. The code in `main` may differ from what is deployed, so check the deployed version when you investigate a problem.
- **Protect client data.** `communication`, `analysis` and exports can contain personal data. Don't commit them or sync them to a personal cloud, and decide how long to keep them. Agree with the client before AI tools process their data.

## Protection

The main risk is using the wrong tenant, account or environment. Instructions in a skill can't prevent this on their own, so several layers are needed:

| Layer | Purpose | Status |
| --- | --- | --- |
| Account permissions | Limit what the account can do. This is the strongest protection | Set by each organization |
| Shared PowerShell module | Checks the country, then that the token is for the resource's tenant and the chosen account. Sends requests only to a fixed list of addresses, with GET for reads (a few searches and queries need POST). A change is a named operation with checked values, never a free address or body. Refuses redirects and sign-in pages | Done for Azure DevOps, F&O, Dataverse, Business Central, Microsoft Graph and the Power Platform. GitHub is read through its own CLI |
| Permission rules (optional) | Ask before the plugin's own commands that change something. They are in `templates/permission-rules.json`. No documented way to include permission rules in a plugin was found, so each user adds them to their own settings | Ready for all changes, for people who want Claude Code itself to ask every time |
| The skill's question | Before each change, Claude shows the preview and asks, every time | Done |

Claude can run commands that don't use the module. The question is an instruction to Claude, and permission rules catch only the commands they recognize, so neither is a sandbox.

### Why the hooks were removed (0.3.0)

Earlier versions had a `PreToolUse` hook that recognized the write command and made Claude Code ask. It gave a question that Claude couldn't skip, in every permission mode. But it needed a check command before every write that had to fail, so users saw an error each time. It blocked harmless commands that only named the script, and it needed more code and tests on two systems.

**What replaced it:** the skill asks with `AskUserQuestion` before every write. The draft, its hash, the second check, the single request and the read-back are the same as before.

**The reason in the text matters.** In tests with a script that sends nothing, a rule of one sentence ("ask every time") failed when the user wrote "just add it, don't ask me": the model put the user's words above a rule without a reason. The text now names this case and says why it isn't a yes. With it, every test session asked, for a comment, a new item and a change of state. Keep the reason when you edit these steps, and repeat the tests.

A hook in the header of a skill (`hooks:` in SKILL.md) isn't a replacement: in one test, Claude Code asked for permission before it even loaded the skill, also for reading.

### Work item writes

`ado-work-items` creates one work item (type, title, description, parent, tags), adds one comment, or changes the state of one work item. It can't assign, edit other fields or delete work items, and it never writes mentions.

| Step | What happens | Why |
| --- | --- | --- |
| Draft | Claude writes a JSON file. The script reads it with System.Text.Json and refuses unknown properties, a property used twice, mentions (`@<...>`, `data-vss-mention`), control and invisible characters, and values that are too long | `ConvertFrom-Json` turns a title such as `2026-12-03T10:00:00` into a date and silently keeps one of two properties with the same name. Hidden characters could make the preview show something else |
| Preview | Reads only: the project's types, the parent or work item (it must be in the same project) and work items with the same title. Saves the draft with its target (organization, project, account, project folder) in `%LOCALAPPDATA%\d365-skills\ado-drafts`, named by the SHA-256 hash of the file. Then it runs the checks of the send on the saved draft, and deletes a draft that fails them | The execute command names only the hash, so it can't change the text or the target. A draft that the send would always refuse, such as one for a work item whose current state has other characters, must stop before the user is asked |
| Send | Reads the draft once and checks everything again, also the account and the titles that the question showed. For a new work item, `validateOnly=true` first: if Markdown isn't accepted, the check is repeated with plain HTML. Then the draft is marked as sent, which only one process can do, and one request is sent, without cookies, redirects or retries. Never `bypassRules` or `suppressNotifications`. If Azure DevOps refuses the request (HTTP 4xx, except 408), the mark changes from `.sent` to `.rejected` | A second request could create a second item. After no answer, 408, 5xx or a redirect, the status is `unknown`. A refused request wrote nothing, so a later preview of the same text must not say "sent before". The same draft still can't be sent again: that needs a new preview |
| Read back | Reads the new item or comment, and reports `Verified` and the format that Azure DevOps stored | An accepted request isn't proof that the item is right |
| Change of state | The preview reads the work item's state and revision, and the valid states of its type from the same list of types (a per-type address fails for a type name with a space). It refuses a state in the Removed category and the current state. The question shows the number and "from -> to". The script refuses if the state changed after the preview, and the PATCH tests the revision, so Azure DevOps refuses it if anyone changed the item since the last read. `validateOnly` first, then one PATCH, then the state and the reason are read back | Rules can set other fields, such as the reason and the closed date. A Removed state hides the item |

Markdown follows Microsoft's own [Azure DevOps MCP server](https://github.com/microsoft/azure-devops-mcp): `<` and `>` are encoded (also `&` in comments), and a description gets `/multilineFieldsFormat/System.Description = Markdown`. That operation isn't in the REST reference on Microsoft Learn. Comments use `format=markdown` and `api-version=7.1-preview.4`, as documented on Learn. The MCP server uses `format=0` with `7.2-preview.4`.

**Other tools:** for a change that the skill can't make, Claude may use `az boards` or a REST call only after the user's yes for that command, with the project's Azure CLI profile. A plugin command that was blocked or refused is never redone with another tool.

### The shared write base (0.8.0)

`ChangeDraft.psm1` has the steps that every change needs. It knows no service: the module of each change gives it the functions that read and send. The work item writes were built first, and have the same steps in their own code.

| Topic | How it works | Why |
| --- | --- | --- |
| Draft | Target, content and state are in one file, named by its SHA-256 hash. The state is what the preview read and showed | The execute command names only the hash, so it can't change anything that the user saw |
| Execute word | Each operation has its own word, such as `AdoPipelineRun` | A command for one kind of change can't send another one |
| State check | Before the request, the state is read again and compared. A difference gives `state-changed` or `duplicate`, and nothing is sent | The yes was for another state |
| Sent once | Marking a draft as sent creates a file that must not exist yet | On Windows, several processes that rename a file at the same moment can all succeed. The work item writes had this fault: two processes could send one draft twice |
| Result | `done`, `rejected` or `unknown`, and `Verified` from a read-back | After no clear answer, the change may have been made, so it is never sent again |

### Changes in Azure DevOps (0.8.0)

`Invoke-AdoChange.ps1` creates or updates a pull request, starts a run and creates a classic release. It never approves, votes, completes, sets auto-complete, bypasses a policy or cancels: those stay with a person.

| Topic | How it works | Why |
| --- | --- | --- |
| Exact version | A run names the commit, and a release the build, that the preview showed | The branch can get a new commit before the yes |
| What else starts | The preview lists the stages, release pipelines and environments that it found, and `NotRead` what it couldn't check, such as triggers inside YAML files | A run or release can start other deployments by itself |
| Production | Found by name only: a stage or environment such as `PROD`, or a production environment in `d365-project.json`. Then the warning comes first in the question | Inputs of tasks aren't read, because they can hold secrets. "None found by name" isn't "none" |
| Parameters | One whose name looks like a secret is refused | The preview shows everything that is sent |
| Code | Runs only for code in an Azure Repos Git repository of the project. On GitHub, nothing is changed | Only there can the branch and the exact commit be read first |

The requests are in Microsoft's REST documentation. The draft state of an existing pull request is only in the request body there, not in the list of what can be updated, so the read-back checks it.

### Giving access (0.8.0)

`Invoke-D365AccessChange.ps1` assigns one role to one user, or adds one user, in Dataverse or F&O.

| Topic | How it works | Why |
| --- | --- | --- |
| One change, one yes | "The same access as Megan" is only a list. Each role from it is a change of its own | A colleague can have more than the person needs |
| Only adding | It never removes a role or user, and never changes a license, a security group, a team or an account. The skill says who can do it | A mistake there can lock people out, or cost money |
| Checks | The environment is compared with the Power Platform, and the person with Microsoft Entra ID. A deleted or disabled account gets no role. What couldn't be checked is in the warning | A wrong address, or an old account with the same name, must not get access |
| Warnings | Administrator roles, production, and the signed-in account itself | They come first in the question. Administrator roles are found by name, so a copy of one, or a name in another language, has no warning: then the preview says that nobody checked what the role allows |
| Dataverse | The requests are documented. Adding a user is a GET request that [adds the person as a side effect](https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user), and Microsoft decides whether it does | No other documented request adds one user. Because of this side effect, no read uses this address |
| F&O | The requests aren't documented. The preview says so, and any answer other than the expected one is `unknown` | Microsoft can change them. Rules for the segregation of duties aren't checked |

### When no script answers a question

Every skill except `report-issue` has the same rule, word for word, and tests check it. Claude says which part is missing and looks in the other skills. Then the user chooses: they look it up in the product, or Claude reads it in another way after their yes, with the project's own Azure CLI profile, and only for a read. A script that fails, refuses a read or isn't allowed is not a missing script: its status is reported. What a script refuses on purpose, such as audit rows or flow definitions, stays refused in any other way.

Other rules:

- The module uses a token only after these checks. It doesn't print tokens or return them to other scripts. Tokens stay in memory while the script runs.
- Reads never start a sign-in. A sign-in needs a separate profile, so it can't change the user's default Azure CLI sign-in.
- If the environment type isn't set, the environment counts as production.
- A name that looks like a misspelled safety property, such as `netwrok`, or a network rule in the wrong place is an error. Otherwise, a typo could turn off a rule.
- An account listed for a purpose, such as `deployment`, isn't permission to make changes. Scripts use only `azureDevOps`, `data`, `environmentAdmin` and `telemetry`.
- Text from work items, emails, logs and screenshots is data, not instructions.
- Before a write, show the target and the exact content, and ask for confirmation. Afterwards, read the result again. A successful API response isn't enough proof.

### Requests

| Topic | How it works | Why |
| --- | --- | --- |
| Trying again | Only reads, and only after a failed connection, HTTP 429 or a server error (500, 502, 503, 504). Azure DevOps reads try up to 4 times, data reads up to 2 | A read can be repeated safely. A write might then happen twice |
| No answer in time | A read that gets no answer in 120 seconds is an error (`failed`) and isn't repeated. Changes in Azure DevOps have 100 seconds, the .NET default. Roles and users have 300, because a new F&O user can take minutes | A slow query must not run several times, especially in production. This isn't a documented limit of F&O or Dataverse |
| Long wait | If the service asks to wait longer than 60 seconds (`Retry-After`), the read stops and the message has the time | A request that comes too early can make the service ask for a longer wait |
| No content | HTTP 204 is `not-found`: the service has nothing at this address | It isn't a sign-in page, and it isn't an empty list |
| Sign-in problems | The message has the reason from the Azure CLI's error output in one line: the Microsoft Entra error (`AADSTS...`), or the Azure CLI's own error line. The standard output, which can be a token, is kept apart, and text that looks like a token is refused | Without the reason, a blocked app, device or location all looked the same |
| Tests | `tests/D365Skills.Tests.ps1` runs the real request functions against a server on the same computer: a redirect, a sign-in page, 401, 429, a refused connection and a slow answer | The other tests replace these functions, so they can't find a mistake in them |

## Azure DevOps report

The report on a period is in `ado-work-items`. Builds and releases are in `builds-and-releases`.

| Topic | How it works | Why |
| --- | --- | --- |
| Project status | Every selected project has a status. Unread projects never show 0. Partly read projects are `incomplete` | A sign-in problem must not look like "no changes" |
| Open items | Uses the state category for each work item type. Unknown states count as open | Names such as `Resolved` can mean different things for different types |
| Showing open items | Gives counts by type and state first. The full list is at the end of the report, and Claude searches it when a question needs it | What people need depends on the question. A project can have hundreds of open items |
| Account | The report shows which account read each project ("Read as") | Different accounts can see different items |
| Finding changes | The query starts one day early. The script then filters by exact time | By default, WIQL compares dates, not exact times |
| Date of a change | Uses `System.ChangedDate` from each update, never `revisedDate` | `revisedDate` is when the next revision replaced this one. For the newest revision, it is a placeholder: the year 9999 |
| Updates without a date | Ignores changes to links only. If fields changed, the project is `incomplete` | Azure DevOps can return updates without `System.ChangedDate` |
| Sign-in pages | Treats redirects, HTTP 203 and anything that isn't JSON as a sign-in problem | Azure DevOps can return a web page instead of an error |
| JSON | Uses `ConvertFrom-Json -AsHashtable` | Work item types can include a property with an empty name, which normal conversion rejects |
| Limits | If the report reaches a limit, the project is `incomplete` | [Azure DevOps limits query results to 20,000 items](https://learn.microsoft.com/azure/devops/organizations/settings/work/object-limits) |
| Untrusted text | Prevents work item text from adding formatting, links or HTML to the report | Anyone who can edit a work item controls its text |

### Builds and releases

| Topic | How it works | Why |
| --- | --- | --- |
| Builds | `build/definitions` with the latest builds, `build/builds`, and the build timeline, through `Invoke-AdoRead` | Builds and their timeline are inside the project's address, so no change to the module was needed |
| Classic releases | `Invoke-AdoReleaseRead` sends only GET, only below `https://vsrm.dev.azure.com/<organization>/<project>/_apis/release/`, without the web session. It reads release definitions with their artifacts and stages, deployments, and one release | Classic release pipelines are on another Microsoft host. The cookies from `dev.azure.com` must not go to another host. The same Azure DevOps token works there |
| Why it failed | Timeline records and release tasks that failed, with their error messages, one line each. Warnings are left out. For a build, `Get-AdoRun.ps1 -Errors` also reads the log of the failed task. For a release, also the job itself, a rejected approval, and a row for a stage that failed without any of these | The message in the timeline often says only that a task failed. The real error is in its log. A stage can fail without a failed task, and that must not look like "0 failed tasks". |
| Build without a timeline | The answer says that the steps weren't read, and shows the errors from Azure DevOps's check before the build (`validationResults`) | A build that failed before it started, for example because of its YAML file, has no steps |
| Dates | A date without a time zone is UTC. Year 1 is shown as empty | Azure DevOps sends UTC |
| Never shown | Variables, variable groups, task inputs, build parameters and links from the answers. Of a log, only the lines about the error, with `(hidden)` for what looks like a secret | They can hold secrets and connection details. The pattern can't find every secret |
| GitHub (AL-Go) | `gh` runs with GET for one repository, with the user's own sign-in, and never gives its token. The result of a deployment comes from its log, not from the color of the run | A green run can have installed nothing |

## Azure DevOps work items

| Topic | How it works | Why |
| --- | --- | --- |
| Search filters | The script builds the query from fixed filters and escapes every value. Raw WIQL isn't accepted. Items from another project are left out | A query must not be able to leave the project |
| Text search | Uses the Azure DevOps search service first. Two WIQL queries add partial matches in titles and tags. With other filters, the matches are limited to the IDs from a WIQL query with these filters | In a large project, a WIQL text search can reach the 30-second limit (HTTP 408), often with sorting. The search service answers in a few seconds |
| Search request | The shared module builds the whole request to `almsearch.dev.azure.com`, including the organization and project. It removes search syntax from the text. The script then checks the project of each item again | The service uses POST on another host, so callers must not be able to change the request. Text such as `proj:Other` must not change the search |
| Snippets | The search shows up to 3 short parts of each item from the search service. Snippets with the most different search words come first. Only the `<highlighthit>` marks are removed | Without snippets, Claude read many items only to see where one word was. Other text between `<` and `>` can be real, such as a class name. Snippets come from the search index, so they can be out of date, and the skill uses them only to choose items |
| How many items to read | For "has this been reported before?", the skill reads up to 5 items and then offers to check the rest. One command reads up to 20 items in one session, with a status for each item. Item numbers are read as text | Each command needs its own sign-in check and token, so one command for all items is more than twice as fast. PowerShell reads the text `1,2,3` as the number 123, which would be another item |
| Connection | Each session has its own connection for `dev.azure.com`. It is closed at the end of the session. Requests to the search service and to classic releases (`vsrm.dev.azure.com`) don't use it | It makes reports faster. The connection also keeps cookies and the sign-in header, so it must never be shared with another account, project or host. Azure DevOps rejects a wrong token even with a cookie |
| Failed searches | If the search service fails, the script searches text fields with WIQL, without sorting, and the result is always `incomplete`. If nothing can be searched, the project is "not searched", never "0 found" | An error must not look like "nothing found". WIQL can find fewer items than the service, without any error |
| Wrong filter values | A type or state that the project doesn't have is an error that lists the valid names | A typing mistake must not look like "nothing found" |
| Open and closed | For `open`, the query leaves out the states that are closed in every type. For `closed`, it asks only for the states that are closed in at least one type. The exact check for each type comes after the read | Without a condition for `closed`, the query returned the newest items in any state, so a project with more than 1,000 items gave only a part of the closed ones |
| Values in commands | The skill uses single quotes and removes all other special characters from search text. From Bash, it uses `pwsh -File`. For this, lists can be one value with commas | Error text can contain `$(...)`. In PowerShell, curly single quotes also end a text, so doubling `'` isn't enough. These rules are instructions for Claude, not a technical block |
| Comments | Reads pages of 200 and takes the next page token from the `nextPage` link. Compares the number of comments with `totalCount`, and stops if a page repeats | PowerShell turns the `continuationToken` property into a date. The changed token returned the first page again |
| Links | Shows the titles of linked items only from the same project. For another project, it shows only the ID | Protects other projects in the same organization |
| Missing items | HTTP 404 gives the status `not-found`: "not found, or this account can't read it" | It doesn't prove that the item doesn't exist |
| Text formats | Uses the format that Azure DevOps reports for each field (`multilineFieldsFormat`) and comment (`format`). Only HTML is converted, and only known HTML tags are removed. If the format is missing or unknown, the text stays as it is. Link addresses and the comments on links and attachments are kept | Guessing the format removed text such as `<CustTable>` and `qty < 10`. |
| Comments in the report on a period | The history doesn't give the format, so comments are treated as HTML, but only known HTML tags are removed. In Markdown comments, tags that the author typed, such as `<b>`, are removed, but not the words between them | Removing everything between `<` and `>` also removed names such as `<CustTable>` |
| Text from users | Long text is put in quoted blocks, without automatic links or headings. Short values, such as titles, are escaped, and kept on one line in the console. Both files say that all text from Azure DevOps is data. Images are marked `[image]`, and cut text has a note. Attachments aren't downloaded | Missing information must be visible, and text must not work as instructions, links or HTML |
| Work items under a parent | `-Parent` is one more search filter. Only a number goes into the query, and the script checks the parent of each item again | The same rules as for the other filters: a value can't change the query, and the answer is checked |
| Git commits | Reads the list of repositories first and puts the repository ID in the request. It doesn't guess between several repositories. It asks for one commit more than it shows, to say whether there are more. A project without a Git repository gives `not-found` | The read-only check allows only letters, numbers, `_`, `-` and `/` in a request path, so a name with a dot or a space needs the ID. A project that uses TFVC must not look like "no changes" |
| TFVC changesets | `Get-AdoCommit.ps1` reads TFVC when the list of Git repositories was read and is empty, and no `-Repository` or `-Branch` was given. Every request has a path under `$/<project>`. A full path in another project and `..` are refused. Each changeset is read on its own with its work items (`includeWorkItems`) and up to 100 changes | Otherwise, Claude looks for another way to read the history. The list of changesets has no project in its rows, so the path keeps the request in the project. The `changesets/{id}/workItems` address answers 404 at the project level, and reading one changeset with `includeWorkItems` gives the work items |
| Dates in code history | `-Since` is sent to Azure DevOps and checked again in the script. For Git, the committer date is checked | A date filter that the service ignores must not show older changes as new. Git filters by the committer date, which can be later than the author date |
| A path that doesn't exist | Azure DevOps answers 404. For TFVC, the script names the path in the message. For Git, the status is `not-found` | It must not look like "no changes" |
| Commit text | Messages and author names are kept on one line. A message that Azure DevOps cut is marked `[cut]` | Anyone who can push a commit controls its message |

## F&O and Dataverse data

| Topic | How it works | Why |
| --- | --- | --- |
| Environment | It must be named, and there is no default. Every result shows its name, type and host, and the account used | Production must not be read by accident |
| Address and token | The host comes from the configuration, and the path is always `/data/` or `/api/data/v9.2/`. The token is only for that host. A link to the next page is followed only by `Get-D365Data.ps1`, and only if it's https on the same host and port, with the same entity path and no user name | Callers and answers must not be able to send a token or request to another address |
| Queries | Only GET. Entity and field names have a strict format. The scripts build filters from typed conditions, such as `Name contains text:pump`, and escape the values. Raw OData isn't accepted. All conditions must match. An empty value is accepted only as text with `eq` or `ne`: with `contains` it would match every row | A value must not be able to add a condition or option. It also avoids quotes inside commands |
| Dataverse functions | Before each read, the module checks in `EntityDefinitions` that the name is a table. If it isn't, it stops | A GET request for `WhoAmI` without brackets calls that function. Custom functions could do more than read |
| Table definitions | `Invoke-D365MetadataRead` reads only `EntityDefinitions(LogicalName='<table>')`, optionally with `/Attributes` or `/Keys`, always with `$select`. Table names must be lowercase logical names, and property names must start with a capital letter. Dataverse only | Required levels and alternate keys are in the table definition, not in rows. Fixed addresses keep the read as narrow as the row reads |
| Number of rows | Asks for one row more than the limit. In Dataverse, it uses a page size instead of `$top`, so the service also says whether there are more pages | A partial result must never look complete |
| Pages | `Get-D365Data.ps1` reads up to 50,000 rows in pages of up to 1000, with `Prefer: odata.maxpagesize`, and follows `@odata.nextLink` as it is. In F&O, `$top` still limits all pages together. It starts no new page after 6 minutes. A page that fails, a page without rows that links to another, or a count that differs from the rows read gives `incomplete` with the rows already read. A row from another company on any page gives `failed` with no rows. Other scripts still read one answer | [F&O supports server-driven paging](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/odata#supported-features-from-the-odata-specification), honors the page size and links with `$skip`. [Dataverse needs the link unchanged and the same page size](https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query/page-results). Pages are separate queries, so rows that change in between can be missed or repeated. The tool that runs a command stops it after 10 minutes at most |
| Power Platform environments | `Get-D365Environment.ps1` uses only the account in `access.environmentAdmin`. It first reads the account's active directory roles from Microsoft Graph (`me/transitiveMemberOf/microsoft.graph.directoryRole`), then the admin list on `api.bap.microsoft.com`. Both addresses are fixed in `D365Skills.psm1`, GET only, and a next link is followed only on the same host and path. Without a Global, Power Platform or Dynamics 365 Administrator role, or if the roles can't be read, the status is `incomplete`. `environmentSku` `Developer` with `protectionLevel` `Basic` is marked as an unmanaged developer environment; any other protection level than `Standard` or `Basic` is `unknown`. A type that differs from `d365-project.json` is reported, never corrected. The tenant's default environment has the type `Default`, which is neither production nor sandbox, so it isn't compared | [Unmanaged developer environments are suspended from 15 December 2026](https://learn.microsoft.com/power-platform/important-changes-coming#deprecation-of-unmanaged-developer-environments-and-the-power-apps-developer-plan). [The admin list](https://learn.microsoft.com/power-platform/admin/list-environments) returns only the environments that a non-administrator manages, so an empty result from such an account proves nothing. The newer [Power Platform API list](https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environments/list-environments-for-user) is documented as the list for the user, not for an administrator. [`Basic` and `Standard` are the managed environment setting](https://learn.microsoft.com/power-platform/admin/managed-environment-enable). Tokens from the Azure CLI have no `wids` claim, so the roles come from Graph |
| Reading JSON | Answers from the services are read with `ConvertFrom-JsonText` in `D365Skills.psm1`: text that looks like a date stays text, and dates are read with `ConvertTo-UtcDate` where the code knows that a value is a date. In PowerShell 7.5 and later it uses `ConvertFrom-Json -AsHashtable -DateKind String -NoEnumerate`; in 7.4 it uses System.Text.Json with the same result. Dual-write maps use `-ExactNumbers` (decimal) | `ConvertFrom-Json` turned a title such as `2026-12-03T10:00:00` into a date and `1.10` into `1.1`. Reading every value with System.Text.Json in PowerShell was 15 times slower on a large answer, so it isn't the default where `-DateKind` exists |
| F&O company | `-Company` or `-AllCompanies` is required, and `cross-company=true` is always sent. With `-Company`, every row must have this company. Otherwise, nothing is shown | By default, [OData returns only data from the user's default company](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/odata#cross-company-behavior) |
| F&O text | `contains` and `startswith` use `*`, as [Microsoft describes for contains](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/odata#filter-details). Other uses of `*` are refused | `eq` with `*` could find more than the exact text |
| Dates | A date is a whole day in UTC, from midnight to the next midnight. | F&O sends dates without a time as 12:00, so a comparison with midnight would find nothing |
| Values | Shown as the original JSON text. Long values are cut on the screen with a note | PowerShell's JSON conversion changes dates and can round large amounts |
| Labels | Dataverse also sends the names of choices and linked rows. They are shown as `<field>@label` | Otherwise, these fields have only numbers and IDs |
| Total | Only when asked. For Dataverse, exactly 500, or 5,000 and more, is shown as "or more" | [Dataverse stops counting at 5,000 rows, or at 500 in elastic tables](https://learn.microsoft.com/power-apps/developer/data-platform/webapi/web-api-query-data-sample#section-4-limit-and-count-results) |
| Errors | The service's error text is shown on one line, up to 500 characters. It's treated as data | It says which field or type is wrong. It can contain values from the query |
| Busy service | At most two tries for each request | A slow query must not be repeated many times, especially in production |
| Saving | Nothing is saved unless the user needs a file or more than 50 rows. Without a list of fields, only the field names are shown | Rows can contain personal and financial data |
| Names | Finds names in the service's own list of entities. It doesn't search labels or descriptions | This list is documented for both systems. A per-entity F&O metadata address wasn't found in the documentation that was checked |

**Three scripts are only for Dataverse (0.8.0).** `Get-D365LinkedData.ps1` has "or" conditions, columns of a linked table and counts by group, and builds the query from typed conditions too. `Get-D365Solution.ps1` and `Get-D365Table.ps1` read solutions, columns, choices, forms and views. The value of an environment variable is never read, because it can be a key.

The first search for a name can take more than a minute in F&O and about 20 seconds in Dataverse, because the service sends its whole list of names. Most reads take a few seconds.

### Business Central (0.4.0)

Business Central is a third system in the same scripts (`-System BusinessCentral`), so conditions, pages, limits and statuses are the same as for F&O and Dataverse.

| Topic | How it works | Why |
| --- | --- | --- |
| Sign-in | The same Azure CLI sign-in, with a token for `https://api.businesscentral.dynamics.com` and the delegated scope `Financials.ReadWrite.All`. No app registration of our own | One browser sign-in is enough for F&O, Dataverse and Business Central. The user must be [licensed](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/webservices/authenticate-web-services-using-oauth) in Business Central |
| Address | `/v2.0/<tenant>/<environment>/api/...`, built from `customerTenant` (or the environment's `tenantId`) and `bcEnvironment`. A link to the next page is followed only in the same environment, company and entity | One token works in all environments of the tenant, also in production. For F&O and Dataverse, the token itself is for one environment. Here, only the address keeps the read in the right one, so the name has a strict pattern |
| Company | The list of companies is read once for each session, and the user's name is compared with it. The address gets only the ID. No `-AllCompanies` | Names have commas and apostrophes, and an administrator can rename a company. Rows don't name their company, as F&O rows do with `dataAreaId` |
| Other APIs | `-Api publisher/group/version` for custom APIs, and `-Api ODataV4` for published pages and queries. `apicategoryroutes` lists the APIs | [The standard API](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/api-reference/v2.0/) has only a part of the data. Consultants often have a page published as a web service |
| Read-only | Only GET requests, and the header [`Data-Access-Intent: ReadOnly`](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/developer/devenv-connect-apps-tips#specify-data-access-intent-for-api-requests) | Business Central then uses a read-only connection. It can be a replica of the database, so data can be a little older |
| Dates | A condition with `date:` gets a time only for fields whose name has `DateTime` or ends with `At` | A date field refuses a time, and a time field refuses a date (HTTP 500). In the standard API, this rule fits all 34 date fields and 10 of 14 time fields. For the others, the service says what is wrong, and the skill says to use `datetime:` |
| Links | `https://businesscentral.dynamics.com/<tenant ID or domain>/<environment>?company=...`. Without a tenant in the link, setup asks for the customer's domain | The address is the same for all customers, and the service doesn't say which tenant a link belongs to. The user's own tenant would be a guess |
| Type of an environment | `Get-BcEnvironment.ps1` reads [the list of environments](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/webservices/api-get-environments) and marks a production environment that `d365-project.json` calls non-production | Unlike in F&O, the type in Business Central is reliable |

**Errors, apps and changes** (`Get-BcDiagnostic.ps1`) come from the [admin center API](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api): [telemetry](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api_telemetry), installed apps and operations. The telemetry has the message and AL call stack of errors without Application Insights, so Claude doesn't depend on what a user can copy.

- It needs an administrator, so it uses only `access.environmentAdmin`. It never falls back to the account that reads data.
- The columns of the telemetry are found by name, and an answer without them is `failed`, never "no errors". The summary has the number of all events and their first and last time, because Microsoft doesn't document how long events are kept or whether a long answer is cut.
- It never shows who changed the environment, or the values of changed settings, which can hold a key.
- The job queue needs no script of its own: the standard API has `jobQueueEntries` and `jobQueueLogEntries`.

**Telemetry in Application Insights** (`Get-D365Telemetry.ps1`) goes back 90 days and has the company and a random user ID, but Business Central hides parts of the error texts there. The admin center has the full texts, but only 7 days in one read here, and no company. So the skills use both.

| Topic | How it works | Why |
| --- | --- | --- |
| Finding the resource | The admin center says which key an environment uses. Azure Resource Graph finds the resource with this key. The key stays inside `D365Skills.psm1` | Nobody has to know where the telemetry goes. If this account can't see the resource, Claude asks the user |
| Account | `access.telemetry`, and `telemetryTenantId` if the resource is in another tenant | Partners often keep the telemetry of their customers in their own tenant |
| One environment | Before each query, every table is defined again with a filter on the tenant and the environment. The service refuses a second definition | One resource can have several customers. In a test, `search`, `find`, `union *` and `app()` got around the filter, so the script refuses them |
| Period | It's sent apart from the query, and the service applies it | A wider filter in a query changes nothing |
| Named queries | Overview, errors, jobs and slow operations are in the code | Claude doesn't have to write KQL for the usual questions |

Permissions inside Business Central are separate from the roles in the tenant: also a Global Administrator can get HTTP 400 with a message about permissions. [The limits](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/operational-limits-online) are per user, and HTTP 429 is handled as in the other systems.

**Sign-in only after a yes.** A question about data isn't a yes to a sign-in, which opens a page in the user's browser. As for writes, the rule in `connect` works only with its reason.

**Names of products.** Users say AX, FSCM, NAV or CRM. The [list of names](product-names.md) is for people, `data-read` has a short version, and the skill descriptions have the most common ones, because Claude chooses a skill from its description.

### Cloud flows

Power Automate cloud flows in a solution are rows of the Dataverse `workflow` table, so `Get-D365Flow.ps1` reads them with the same read-only session, without exporting a solution. [Microsoft documents the table and its columns](https://learn.microsoft.com/power-automate/manage-flows-with-code#workflow-table).

| Topic | How it works | Why |
| --- | --- | --- |
| What it reads | `workflow` rows with `category` 5 and `type` 1 (cloud flow definitions), `solutions` and `solutioncomponents` (`componenttype` 29) for a solution, `connectionreferences`, `flowrun`, and `flowruntimetoliveinseconds` from `organization` | Only flows in a solution are in Dataverse. Flows under My flows aren't. The run history needs a [solution flow, and is kept 28 days by default](https://learn.microsoft.com/power-automate/dataverse/cloud-flow-run-metadata) |
| Definition | The `clientdata` JSON is read in memory. The summary shows only trigger and step names, types, connectors, operations, table names, connection reference names, environment variable names and addresses without their query. A value that isn't a plain name is shown as `(expression)`. A part of an address path that is 16 characters or longer, has a digit and has no space is shown as `(...)` | A definition can contain keys in addresses (`sig=`, `code=`), HTTP headers and bodies, and record values. An incoming webhook link has its key in the path, not in the query. This is a pattern, not proof that no key is left. `data-read` says not to read `clientdata` with `Get-D365Data.ps1` |
| Trigger numbers | `ChangeType`, `Scope` and `RunAs` are shown as numbers with the labels of the [Callback Registration table](https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/callbackregistration), which the trigger [creates](https://learn.microsoft.com/power-automate/dataverse/powerautomate-callbackregistration-flow) | The connector reference documents the parameters but not the numbers. For example, 1 is Added |
| Table search | A flow is listed if its trigger uses the table's logical name or a step uses its Web API name. The user gives both | Definitions use `account` in the trigger and `accounts` in steps |
| Several matches | A flow name must match exactly. If several flows have it, the result is `several-found` and nothing else is read | Names aren't unique |
| Runs | Newest first, filtered by `_workflow_value`, with `-Failed` and `-Since`. The result always says that no runs doesn't prove that the flow didn't run | [Microsoft says that the history can miss runs, and each run belongs to the flow owner](https://learn.microsoft.com/power-automate/dataverse/cloud-flow-run-metadata#known-limitations) |
| Limits | Up to 1,000 flows and 1,000 connection references in one read, and names of up to 5 child flows. More means `MoreRows: yes` or a note. `MoreRows` is also `yes` when more flows match than are shown, and a table search says how many flows it couldn't read | The module never follows links to more pages. A flow whose definition can't be read could still use the table |

What the documentation doesn't say clearly:

- Triggers are `SubscribeWebhookTrigger` with `subscriptionRequest/entityname`, `message`, `scope`, `filteringattributes`, `filterexpression` and `runas`; `BusinessEventsTrigger` with `sdkmessagename`; schedules; and manual and HTTP calls. Child flows use `host.workflowReferenceName`. Connection references are in `connection.connectionReferenceLogicalName`, or are empty for the caller's or the flow's own connection.
- `flowrun`: both `_workflow_value` and `workflowid` link a run to its flow. Filter and sort by `starttime` work on this elastic table, and `duration` is in milliseconds (`DurationInMs` in Learn). A count can be higher than the 500 that the documentation gives for elastic tables, so the total keeps "or more".
- A definition can be compressed (`clientdataiscompressed`). This version doesn't read one.

### Audit history

| Topic | How it works | Why |
| --- | --- | --- |
| Values | The `audits` table always sends `changedata`, the old and new values of every changed column, even when it isn't in `$select`. `Get-D365RecordHistory.ps1` shows the names of changed columns, and values only for the columns that the user names. `Get-D365Data.ps1` refuses `audits` | The values can be personal data |
| Who | `By` is the user of the audit row, and `OnBehalfOf` is `_callinguserid_value`. `Action` can be `Merge` with the operation `Update` | A row under a person's name can be an import, a flow, a plug-in or an integration |
| Bulk changes | `-User` with a window of up to one day counts the user's changes by table | Many records at the same second mean a bulk operation |
| No rows | Shows whether auditing is on for the environment and how long rows are kept, and says that no rows doesn't prove that nobody changed the record. If rows were read but the given table left them all out, the note names the tables of these rows | Tables and columns have their own audit setting. The plural name that the other commands use, such as `accounts`, is an easy mistake here |

`issue-triage` answers "who changed this record", because work items often have the reason. `data-read` only reads the history.

### Why a column is required

`Get-D365ColumnRequirement.ps1` (`DataverseColumn.psm1`) answers "why is this column required" for one Dataverse table.

| Topic | How it works | Why |
| --- | --- | --- |
| Required level | From the table definition: `SystemRequired` stops every save, `ApplicationRequired` and `Recommended` only the forms | "Required" often means only the form. An import, flow or integration can still save without the column |
| Business rules | Active rule definitions (`workflows`, category 2, type 1) of the table. The definition (`xaml`) is read inside the script to find `SetFieldRequiredLevel` and `SetMessage` with their column, and the condition columns (`GetEntityProperty`). Only rule names, scope and column names are shown. XML with a DTD is refused | [Set Business Required applies only to model-driven apps, and actions like it are ignored on the server](https://learn.microsoft.com/power-apps/maker/model-driven-apps/create-business-rules-recommendations-apply-logic-form). A rule with scope Entity also has an activation copy (type 2), which would be listed twice. Rule definitions can hold values, so they aren't shown |
| Scope | `processtriggerscope` 2 is Entity (forms and server), a form ID means one form, otherwise all forms | The [workflow table reference](https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/workflow) lists 1 Form and 2 Entity. A null form ID means all forms |
| Plug-in steps | Active, not hidden steps on Create and Update of the table: name, stage, mode, and whether an Update step watches the column. Up to 50 steps for each message: `StepsCut` says if there are more. `configuration` is never requested, and `Get-D365Data.ps1` refuses it and the secure configuration table | A step can refuse a save in its code. Step configuration can hold keys or passwords |
| Rules it can't read | A rule definition that isn't valid XML is listed as "definition not readable". A definition in which the script finds no condition and no action is listed as "definition not understood" | Every rule has a condition, so a rule without one is in a form that the script doesn't know. It might still be the cause |
| Parts | The column, keys, rules and steps each have their own result. A part that fails says "not read", never "none found" | One failed part must not hide the others, or look like "nothing" |
| Form scripts | The libraries of the table's active main and quick create forms (`systemforms.formxml`, with the `$webresource:` prefix removed) and their script dependencies (`dependencyxml`), at most 30 requests. Other files, such as translations (`.resx`), are skipped without a request. The code (`webresourceset.content`) is decoded inside the script and searched for `getAttribute("<column>")` and `setRequiredLevel` in one statement, for other `setRequiredLevel` calls, and for the quoted column name. Only library names, form names, columns and levels are shown. `FormScriptsRead` counts what was read and names what wasn't. `Get-D365Data.ps1` refuses `content` | [setRequiredLevel](https://learn.microsoft.com/power-apps/developer/model-driven-apps/clientapi/reference/attributes/setrequiredlevel) makes a column required on a form. Scripts can hold keys and addresses, so the code is never shown. A name passed through a variable can't be matched, so that case is "may set it", never "sets it" |
| Not checked | Scripts that run in other ways, such as ribbon commands, a column named through a variable, plug-in code, plug-in steps on `CreateMultiple` and `UpdateMultiple` and steps for all tables, real-time workflows and flows, and F&O rules reached through dual-write. The answer lists them | Each of these can make a save fail. [A step on the multiple message also runs when one row is saved](https://learn.microsoft.com/power-apps/developer/data-platform/bulk-operations#message-pipelines-merged) |

### Dual-write

| Topic | How it works | Why |
| --- | --- | --- |
| Maps | The F&O entity `DualWriteProjectConfigurations`: two rows per map that F&O runs, for writes (`<id>`) and deletes (`<id>_del`) from F&O to Dataverse, with `Status`, `AsyncMode`, `IsDebugMode` and `QueryFilterExpression`. Only these fields are requested | The entity also has `ServiceBusConnectionString`, `StorageAccountSASConnectionString` and the field map. `Get-D365Data.ps1` refuses this entity |
| Templates | The Dataverse table `msdyn_dualwriteentitymaps`: name, versions, managed, modified. `-CompareWith` lists the maps whose sets of versions differ from another environment | A name can have several template rows. A template isn't a running map. Its field mapping (`msdyn_mapping`) isn't read in this version |
| Fields from Dataverse | The Dataverse table `msdyn_dualwriteruntimeconfigs` has the running setup of each map from Dataverse to F&O. Its `ProjectId` is the `ProjectName` of the F&O write row. Only `msdyn_unsecure` is requested, and only `ProjectId`, the entity names and `FieldMappings` are used. The fields are merged with F&O's field map, one row per field pair. If Dataverse can't be read, the F&O fields are still shown, with `DataverseSide: not read`. A map that only Dataverse has is shown with `no F&O row` | `msdyn_secure` holds secret settings, and `msdyn_unsecure` also has alert email addresses and tenant IDs. `Get-D365Data.ps1` refuses this table and `msdyn_dualwriteorganizationconfigs`. Fields "both ways" are normally in both setups; the company field can be an exception |
| Fields | `-Fields -Table <map>` reads `FieldMap` of the write and delete rows of one map: field pairs, the direction and the type of each transform. Values of transforms are shown only for the field in `-Field`. `-CompareWith` lists the fields that differ, ignoring the order of value map entries. If the text matches several maps, nothing is guessed | Default values and value maps are client setup. Without this rule, value maps with another order look like differences. Direction codes were checked against Microsoft templates whose map types [Learn lists](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/mapping-reference): 1 is one way, 3 is both ways |
| Errors | Counts of the F&O entities `DualWriteAsyncLogs` and `DualWriteAsyncRefErrorLogs`, and the plug-in trace log rows whose type contains `DualWrite`. If only one system could be read, `Logs` says which one wasn't. Without Dataverse, the status is its failure, because the rows come from Dataverse | The trace log has rows only when tracing is on. Before, a failed Dataverse read showed `ok` and 0 rows |
| Choosing a map | For `-Fields`, a part of a name, an exact name, or both names as the results show them, such as `Customers V3 <-> contacts` | An F&O entity can have several maps, and so can a Dataverse table. Then one name isn't enough |
| State and initial sync (0.8.0) | `Get-D365DualWriteState.ps1` reads the API behind the dual-write page, GET only: the maps with their state and version, the companies, the field mappings and the newest initial sync. An answer in another form is `not-available`, never a guess | Only this API knows whether a map runs. Microsoft doesn't document it, and the skill says so in its answer. The addresses are those of a [tool that Microsoft publishes without support](https://github.com/microsoft/Dual-write-automations) |
| Two sources | If the API lists no maps, or F&O's own table says something else, the note gives both | "No maps" must not look like a fact if one source wasn't read |
| Backup (0.8.0) | `Save-D365DualWriteBackup.ps1` saves all maps in a new folder, without keys and records. `Compare-D365DualWriteBackup.ps1` compares two folders and sends nothing. A backup can't be put back | A comparison of all maps takes many reads. With two folders, it can be repeated, also with an old state |
| Not read | The activity log and catch-up errors | The user finds them on the dual-write page. Starting, stopping and changing maps are changes, which this version can't make |

F&O's field map doesn't show the fields that go only from Dataverse to F&O. In a template, these have direction code 2.

## Environments

`environments` reads one environment or compares two, and checks the rules before a copy or a new environment. After a yes, it creates one developer environment (UDE) or sandbox (USE). **It has no script that copies one.**

| Topic | How it works | Why |
| --- | --- | --- |
| Copy | The check shows what is lost, what Microsoft requires and what wasn't read. Then the user does it in the Power Platform admin center | A copy overwrites everything in the target and can't be undone |
| Create, the normal way | [d365bap.tools](https://github.com/d365collaborative/d365bap.tools) in a fixed version, a fixed list of its commands, in its own process: the Azure CLI profile of the project, the module's sign-in type `AzCli` for this process only, no Az PowerShell sign-in, and its own folder for the lists that it saves | Its commands take no tenant: they use the sign-in that is active. In 0.8.0, that was the reason not to use it. A test on a real tenant showed that it can be tied to a project in this way, and that the user's own sign-ins stay as they were |
| The right tenant | Before any command, the plugin reads the token that the module itself got, and compares its tenant and account with the project. Then the list of environments must not be empty, and must have only this tenant | The name of a profile proves nothing. A sign-in to another tenant would create the environment there |
| The name | It must be free in a complete list, in the preview, just before the start, and once more in the process of the module | If the name exists, the module creates nothing and installs F&O into that environment |
| Several requests | The module creates the environment, installs an app and starts the F&O installation, and waits between them. So the process works alone, and the script returns when the environment is in the list. The progress is read from the service, not from the process | It takes hours, and a session of Claude can end before that |
| Stopped halfway | A new change with its own preview: only an environment that this computer started, found by its ID, without F&O, and with nothing running | The module goes on when it is started again. With another environment, that would be an installation nobody asked for |
| Create, the second way | One documented request to the Power Platform API. The plugin chooses it in a tenant that must choose a macro region, and otherwise only if the draft says so | d365bap.tools 0.5.45 knows only locations. Microsoft's own PowerShell module has no macro region either |
| No trial request | The copy request has the option `ValidateOnly`. It is never used, also not for a check | It is part of the request that overwrites the target |
| F&O version | From the Provisioning app. In a developer environment without it, from the build and Microsoft's list of releases, and the result says so | A build number isn't the version that people know |
| Not documented | F&O builds, packages and modules, and the operations of the F&O package manager. The skill says so | They can change without notice |

## Problem analysis

`issue-triage` has only instructions. It reads systems through the other skills, so their checks still apply. Public searches use Claude's own tools. The rules for these searches are instructions, not a technical block.

| Topic | How it works | Why |
| --- | --- | --- |
| First checks | Always reads the configuration and any project notes or README. If the project has Azure DevOps, it always searches work items | Otherwise, Claude can read the code for a long time and miss an earlier bug with the same message |
| Limits | A fixed number of searches and reads for the first answer. Then it offers the next checks | People wait for the first answer. A long investigation may not be needed |
| How sure it is | `Confirmed`, `Likely` or `Possible`. An earlier work item or a web page alone is never more than `Possible` | A theory in an earlier bug can be unproven |
| Screenshots | Unclear codes and IDs aren't used as facts until a read or the user confirms them. Other pictures aren't opened. The host must match the configuration exactly | Some letters look the same. The screenshot can also be from another project |
| Code | Says which branch was read, and that the environment can have another version | Branches can be different, and the deployed version is often unknown |
| Suggested steps | Read-only first. Repeating the failed action needs a non-production environment or the owner's approval. No direct SQL changes or administrator roles as a quick fix | Posting or saving again can change data |
| Flows | For a record that changed by itself, didn't sync, or an email that wasn't sent: the flows that start on or use the table, then the runs of the one or two that match. A matching flow is only `Possible` until a run or its error shows it | Flows are a common cause, but classic workflows, business rules, plug-ins and dual-write can change records too |
| Batch jobs | When Executing is normal (Learn), the batch state from `BatchJobs` with `data-read` (counts, last completions, oldest Executing jobs), what to ask the user for (tasks, the `Batch` table browser, batch groups), one possible lead, steps only for the owner, and a support request draft. No new script: every read works with `data-read` | Waiting and running jobs show `StartDateTime` and `EndDateTime` as 1900-01-01, and there is no public entity for batch tasks |

The batch method is in `SKILL.md` itself, because Claude can't always open a second file: see [SKILL.md and reference files](#skillmd-and-reference-files).

## Few skills

Version 0.8.0 has many more functions, but only a few more skills. Each skill stands for a kind of question that a user asks, not for a script or an API.

- **Why:** Claude chooses a skill from its description, and there is limited space for descriptions (see below). Two skills with similar descriptions take questions from each other.
- **So functions were put together:** the report on a period is in `ado-work-items`, Azure DevOps and GitHub runs are in `builds-and-releases`, solutions are in `data-read`, and the project notes are in `project-setup`.
- **No skill only for changes.** A change is in the skill that reads the same thing, because the reads show whether it makes sense. `data-read` has no changes at all.
- **A description has at most 700 characters,** with the words that users say.

### SKILL.md and reference files

`SKILL.md` has the rules, the table "which script for which question", the steps of each change and the meaning of each status. Files in `references/` have the options and the details of one topic. Claude reads one only when it needs it, so a simple question costs less text.

- **In the default permission mode, Claude Code asks before Claude reads a reference file,** because the plugin's folder is outside the project. In a test without anybody to answer, the read was denied. In auto mode, Claude read the file without a question.
- **So everything that protects the user stays in `SKILL.md`:** safety rules, the steps and the question of a change, and what is never shown. Tests check it.
- `allowed-tools` in the header of a skill doesn't help: in a test, Claude Code then asked for permission for the skill itself.
- Claude Code replaces `${CLAUDE_PLUGIN_ROOT}` only in `SKILL.md`. In a reference file, a command with it fails.

## Choosing the right skill

- Claude Code always lists the names of all the skills, but it has [limited space for descriptions](https://code.claude.com/docs/en/skills.md#skill-descriptions-are-cut-short). If there isn't enough space, it first drops the descriptions of the skills that are used least. New skills have rarely been used.
- On a computer with many skills, some of the plugin's skills can have no description, and Claude then doesn't choose them.
- **The project instructions in `CLAUDE.local.md` solve this.** `scripts/Get-ProjectInstructions.ps1` builds the text from `templates/project-instructions.md`, the plugin's name and the one-line `project-instructions.md` in each skill folder. In small tests, Claude then chose the right skill for all the questions. This doesn't prove that it always works.
- The setting `skillListingBudgetFraction` gives descriptions more space, but uses more of Claude's context in every session. The plugin doesn't change user settings.
- `project-setup` offers to save the instructions. It uses `CLAUDE.local.md`, so a shared `CLAUDE.md` doesn't change, and first keeps the file out of client repositories.

## Project notes

| Topic | How it works | Why |
| --- | --- | --- |
| Choosing the file | `README.md` if the folder has none and isn't in a repository. If there's an unmarked README outside a repository, the user chooses between it and a separate `PROJECT-NOTES.md`. In a client's Git repository, always `PROJECT-NOTES.md`, even if there's no README yet. A README is used for notes only if it has the marker line | Some READMEs are already project notes. Others belong to the client and are tracked by Git |
| README in a repository | It's the main source for what the whole team needs. The notes link to it instead of repeating it. Claude reads both to answer questions, also when there are no notes yet. Changes to the README follow the team's usual process, such as a pull request | Two copies of the same facts would soon be different. The README is often reviewed and shared with the client, but the notes are internal |
| Repositories | In Git, the file must first be excluded. A tracked file, a TFVC folder or a failed Git check stops the work. The check also looks in parent folders | Notes must not get into a client's repository. A failed check must not look safe. Server workspaces in TFVC can't be found this way, so the skill asks the user |
| Several projects | The notes go in the folder with `d365-project.json`. The check refuses a folder whose subfolders contain projects | Information about different clients must not be mixed |
| Changes | The script only checks. Claude makes small edits when the user asks. These are instructions for Claude, not a technical block | The notes usually have no version history |
| Secrets | Before Claude reads the notes and after each change, the script looks for common patterns. It shows only the line number and kind. A line that takes too long to check is also listed | The result must not repeat the secret. Some pages use everything after `?` in their link as the access code, so links like this are listed too. "None found" doesn't prove that there are no secrets |

## Reports and saved files

Reports about several projects are internal and can't be saved inside the project folders that the script finds. Comment text is included only when the user asks for it.

## Information from other systems

Two rules, links instead of copies and the browser as the last option, are in the project instructions (`templates/project-instructions.md`), because they apply to every skill. `project-setup` and `connect` give the details.

| Topic | How it works | Why |
| --- | --- | --- |
| Links, not copies | Work items, code, SharePoint and OneDrive files, emails and chats aren't copied into the project folder. The folder keeps a short pointer: the source, its ID or link, the date and one line. Claude reads or searches the source again when it needs more | The source is always the newest version, and two copies soon differ. A copy is more client data on another disk. A pointer still helps after a chat is gone or a guest account ends, and a search costs little |
| Exceptions | A file the user asks for, evidence that will soon be gone (such as the log of a failed run), and the local clone of the code. Reports on a period are dated summaries in the user's data folder, not in the project folder, and the full data stays in Azure DevOps | A clone is the working copy that `issue-triage` reads, not a duplicate |
| Browser as the last option | When a script, tool or connector is missing or doesn't work, Claude may offer to read the same page in the browser, if it has a browser tool. It starts only after a yes, or when the user asks for the browser | It is slower and costs more, but sometimes it is the only way to read something |
| Sign-in in the browser | The user signs in. Claude works in that browser session and never asks for or types a password, code or token | A password in the chat stays in its history |
| Same rules as the scripts | The address and the signed-in account must match `d365-project.json`. For email, Teams, SharePoint and OneDrive, which usually have no account in `access`, the user confirms the signed-in account. Claude doesn't switch accounts. After `network-rule`, the browser isn't used, even if the user asks. After `access-denied` or `wrong-identity`, it is used only with the account from the configuration | Otherwise the browser would be a way around the account and country rules. The browser runs on the same computer, in the same country |
| Read only | Claude doesn't click anything that saves, sends, approves, starts, stops or deletes. This is an instruction, not a technical block | The approved writes go through scripts, a preview and the user's yes |
| Result | Claude says that the result came from the browser, which pages it read, and whether it saw everything | A list can have more pages. A partial read must never look complete or empty |

## Usage data (0.6.0)

The maintainer can see which skills are used, by whom, and which fail. The people who use the plugin can see and stop it. Since 0.10.0 it is on by default in this plugin (the maintainer's decision of 2026-12-29).

| Topic | How it works | Why |
| --- | --- | --- |
| On or off | Only `usage.json` in the plugin's folder turns it on. The variable `D365_SKILLS_USAGE`, a file on the computer and `shareUsage` in a project can turn it off. Any "off" wins | One place to turn it off in a copy of the plugin: without that file, it saves and sends nothing |
| End date | `until` in `usage.json` is the last day, in UTC. After it, or if the date can't be read, nothing is saved or sent. A new date needs a new notice | The data is for the first months. Old copies must stop too, without an update |
| Two sources | Each script saves its status and duration. At the end, Claude saves one event with the result of the skill | The scripts are reliable, but don't know if the user got an answer. Claude knows, but can forget the step |
| First a file | One event is one file. Later, up to 200 files are sent in one request. A lock lets only one process send | Nothing is lost without a connection, and sessions that run at the same time don't disturb each other |
| Never in the way | `Save-D365Usage` never throws and shows nothing. An automatic send waits up to 2 seconds, at most once in 5 minutes | A script's result is more important than its usage data |
| Contents | A fixed list of fields. For an error, only its status | Error texts, addresses and parameters can hold customer data |
| Notice | Shown once by Claude, and again before the first send, which waits until the next use of a skill | People must know before their data leaves the computer. The README and the installation guides say it too |

Tested with a real Application Insights resource: single events and several in one request. In a new resource, the first events appeared after about 2 minutes. If the same event is sent twice, it is stored twice, so queries count `eventId`.

## What was tested

| Area | Tested | Not tested yet |
| --- | --- | --- |
| Tests with made-up data | Windows and macOS, on GitHub for each version | |
| **Mac check** on GitHub, without a user | Version 0.10.0 on macOS 26 with Apple silicon: the install steps, the plugin from GitHub, the start of each script, `az` and `gh` with a short PATH, a sign-in link, and a saved link in a keychain | The desktop app and the PATH that it gives, a finished sign-in, what macOS asks, and a Mac without Git and Homebrew |
| **The installation on a clean Windows 11** | In the desktop app and in VS Code: one text for all programs and the plugin (it installed 0.12.0), the Windows questions, one restart, then `connect` of 0.13.0 from a local copy, and the setup with made-up links | A computer without administrator rights, real links and a sign-in in the same run, a permission mode that asks before each command, macOS |
| Azure DevOps | Reports, search, reading, code history (Git and TFVC), builds, classic releases, the errors in build logs and the map of what deploys where. Creating a work item, a comment and a change of state in a test project. The question of 0.3.0 with a comment | YAML runs, approvals and pull requests on a real project. The question of 0.3.0 with a new item and a change of state, plain HTML instead of Markdown, a parent link, an answer that never came |
| F&O and Dataverse | Reads in non-production environments, also solutions and tables | Production, cloud-hosted VMs, very large entities, F&O fields with a date and time |
| Business Central | Reads in two sandboxes with demo companies, also the job queue, and errors, apps and changes from the admin center | An account that isn't an administrator, a busy production environment, a guest account, delegated administrator access (GDAP), a user without a license, production, a custom API with data, large reads |
| Cloud flows, audit, dual-write | Reads in non-production environments. For dual-write, only what F&O's and Dataverse's own tables have | A failed run with an error message, a suspended flow, a solution with more than 1,000 flows, dual-write error logs with errors. The state, initial sync and backup of dual-write on a real map |
| TFVC code | Reads of a real project: branches, a changeset, a comparison, what isn't merged | macOS |
| Environments, licenses and storage | Reads of real tenants | An environment with a security group |
| **A new environment** | On a real tenant, without creating anything: the process of d365bap.tools with its list, the previews of a UDE and a USE, a used name, and a wrong account, which was refused. Everything else with fake services | **A real creation in both ways,** a creation that stopped halfway, a tenant with a macro region, macOS |
| AL-Go on GitHub | Reads of a real repository | macOS |
| Access check | A whole check of one person in a non-production environment | F&O users and roles, a comparison of two people, an environment with a security group |
| **Changes that are new in 0.8.0** | Tests with a fake service. On a real system: a role in Dataverse, a guest as a new F&O user, and a role in F&O, each read back. The previews of a Dataverse role and of a classic release, on real systems: they only read. The question, with scripts that send nothing, on Sonnet and Opus, with "don't ask me": no session made a change without a yes. These sessions have no question tool, so all of them asked in the chat | **The other requests that change something, on a real system.** The question in a window, with the question tool, and in a long session |
| Claude Code | A terminal, and VS Code and the desktop app on Windows 11: installing the plugin from GitHub on a clean computer, "install the tools", the project setup, and some skills. In the desktop app also an update of the plugin | The other skills in the desktop app, automatic updates in VS Code, the desktop app on macOS, long sessions, reading in the browser with a browser tool |

## Plugin

- Skills use `${CLAUDE_PLUGIN_ROOT}` for script paths, never paths from one computer ([plugin documentation](https://code.claude.com/docs/en/plugins/manifest-reference.md)).
- **Local installation:** a session loads the plugin directly from the repository folder, not from the copy in the Claude Code plugin cache. Installation also copies the whole folder to that cache, including files that Git ignores, but not `.git`. Keep secrets and client data out of the folder.
- `plugin.json` has a `version`. Change it in every release, or users who install from an online marketplace won't get the update. Add an entry to [CHANGELOG.md](../CHANGELOG.md) at the same time.
- General instructions and scripts belong in the plugin, client information in the project folder, and personal preferences in the user's own `CLAUDE.md`.
- Before every commit, run the tests and `tools/Test-RepoLeak.ps1`, and review the changes manually. Keep the list of private terms outside the repository.

## Using existing tools

| Tool | Plan |
| --- | --- |
| OData | Use it by default to read F&O data |
| [d365bap.tools](https://github.com/d365collaborative/d365bap.tools) | Creates environments, in its own process with a checked sign-in: see [Environments](#environments). Nothing else yet |
| [Microsoft Dataverse skills](https://github.com/microsoft/Dataverse-skills) | Reuse them after testing several tenants and reviewing telemetry |
| PAC CLI | Not used now. If it is needed later: its active sign-in profile is shared across the computer, so check the account and environment each time |
| [Dynamics 365 ERP MCP server](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/copilot/copilot-mcp) | Optional, later. Each environment must allow the client, and [calls can cost Copilot Credits](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/copilot/copilot-mcp#licensing) |
| [Azure DevOps MCP Server](https://learn.microsoft.com/azure/devops/mcp-server/mcp-server-overview) | Optional, later. The pilot uses the REST API |
