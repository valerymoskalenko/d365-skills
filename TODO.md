# To do

What is planned, and what isn't tested yet. [docs/design.md](docs/design.md) has the decisions and [what was tested](docs/design.md#what-was-tested).

## New environments: not tested on a real system

- [ ] Create a UDE and a USE with d365bap.tools, up to the state `ready`, and look at the time and the states in between
- [ ] Microsoft's request in a tenant that must choose a macro region
- [ ] Stop the process halfway, and go on with `environmentContinue`
- [ ] The process after Claude is closed, in the desktop app and in VS Code
- [ ] All of it on macOS

## New in 0.8.0: not tested on a real system

- [ ] Each change, first in a test project or environment: create a pull request, update one (also its draft state), start a YAML run and a classic build, create a release, assign a role in Dataverse and in F&O, add a user in Dataverse and in F&O
- [ ] The question before these changes in a window, with the question tool, and in a long session
- [ ] Dual-write: the state, initial sync errors, the check of a field and a backup, on a real map
- [ ] YAML runs with stages and approvals, pull requests with policies, and what is in one branch and not in another
- [ ] `access-check`: users and roles in F&O, and an environment with a security group
- [ ] All new scripts on macOS, also the tests with made-up data

## Not tested yet

- [ ] **macOS:** the desktop app, "install the tools", sign-in with Browser and Link mode, the saved files, and which PATH the Bash tool gets. The tests with made-up data ran on macOS on GitHub
- [ ] The Claude desktop app on Windows: all skills except `ado-work-items`, `connect` and `data-read`, and the installation with **+ > Add plugins**
- [ ] The installation on a clean Windows computer, also "install the tools" without PowerShell 7 or the Azure CLI
- [ ] The guided setup with a person without technical knowledge, and every step of the user guide
- [ ] Tenants that allow some countries and block others, from both kinds of country
- [ ] Two sessions that use different tenants at the same time
- [ ] Projects with a custom, Scrum or Basic process
- [ ] The question before a write in a long session, and for a write that Claude proposes itself
- [ ] Work items: a parent link, the fallback to plain HTML, a rejected write, and an answer that never came
- [ ] F&O and Dataverse: production, cloud-hosted VMs, very large entities, and a real HTTP 429 with a long wait
- [ ] Business Central: a guest account, delegated administrator access (GDAP), a user without a license, production, a custom API of an extension with data, and large reads
- [ ] Business Central errors from the admin center: an account that isn't an administrator, GDAP, a busy production environment, how long Microsoft keeps the events, and whether a long answer is cut
- [ ] Flows: a failed run with an error message, a suspended flow, and a solution with more than 1,000 flows
- [ ] Dual-write: error logs on an environment with errors, and an inactive or duplicate setup in Dataverse
- [ ] `issue-triage` on more problems with proven causes, and on an environment where batch jobs are stuck
- [ ] Reading in the browser with a browser tool
- [ ] [Usage data](docs/configuration.md#usage-data): saving and sending on a Mac

## Known limits

- Projects without Azure DevOps: setup accepts them, but reports, search and the access check have nothing to read
- TFVC: a check-in, a merge and "get latest" need Visual Studio. What isn't merged yet is an estimate, because the REST API has no list of merge candidates. The check for folders mapped with server workspaces needs the user's answer
- Production stages of a pipeline are found by their names only
- Dual-write: the state of the maps comes from a service that Microsoft doesn't document. A backup can't be put back, and the activity log isn't read
- Canvas apps: Microsoft documents no way to read who an app is shared with
- GitHub: only AL-Go projects are read, and nothing is changed there
- Reports for past periods read everything that changed since the start date, so in busy projects they can be `incomplete`
- When the Azure DevOps search service isn't available, the slower search can miss items, so the result is always `incomplete`
- Column requirements: plug-in steps for `CreateMultiple`, `UpdateMultiple` and all tables aren't read, and a script that names the column through a variable is only "may set it"
- Flows: compressed definitions aren't read
- `report-issue` finds the names of clients only in `d365-project.json` files. Read the text before you submit it
- Scripts that run with `pwsh -File` can have color codes around the names in their output when `NO_COLOR` isn't set. The values are right

## Planned

### Setup and sign-in

- [ ] Rewrite the [user guide](docs/guide/README.md) for the desktop app, with new pictures, also for Business Central
- [ ] A new picture of the list of skills for the user guide. The old one (`docs/guide/images/04-skills-list.png`) has the old names, so the guide doesn't show it now
- [ ] A check of the access to F&O, Dataverse and the Power Platform admin center in `connect`
- [ ] Setup: links to cloud-hosted VMs, and a customer with several tenants
- [ ] A last resort for sign-in: a PAT that the user enters in their own terminal, never in the chat

### Azure DevOps

- [ ] The project's process and the current sprint
- [ ] Download an attachment or image when the user asks for it, with a limit on size and type
- [ ] Reports: filter by area, and read the history of several items at the same time
- [ ] The logs of classic releases, and checks on service connections and agent pools
- [ ] Assign work items and edit fields. Ask separately before an assignment, because it can notify people

### Data and problem analysis

- [ ] F&O: find entity fields and enum types without reading a row
- [ ] Dataverse: search table labels
- [ ] Business Central in `issue-triage`: the change log and error messages, if an API has them
- [ ] Application Insights for F&O and Dataverse, as for Business Central: find where an environment sends its telemetry, or ask the user, and query it with KQL
- [ ] Audit history: related records and the impact of a change
- [ ] Dual-write: the activity log and catch-up errors
- [ ] Local copies of Git code and solutions, without overwriting local changes

### Later, after the pilot

- [ ] Dual-write maps: start, stop, and add a field. First the reads must work on a real map
- [ ] Copy an environment with d365bap.tools. It overwrites the target, so the creation must work on real systems first
- [ ] More of d365bap.tools where it is better than the plugin's own reads
- [ ] Updates of apps and F&O versions. Each new change needs a preview and a question every time
- [ ] LCS support. The Power Platform admin center comes first
- [ ] Sovereign clouds and Azure DevOps Server
- [ ] Compare with the Dynamics 365 ERP MCP and Azure DevOps MCP servers

### The plugin itself

- [ ] Shorten `issue-triage` and its description, as the other skills
- [ ] Save the test prompts for the choice of skills as repeatable tests
- [ ] A short guide for each role
