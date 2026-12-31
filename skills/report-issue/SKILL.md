---
name: report-issue
description: Prepare an issue about this plugin itself for its GitHub repository - a skill or script of the plugin that failed or gave a wrong answer, or an idea for a new feature. Removes client data, shows the whole text and gives a link to the filled-in form, which the user submits. Use when the user says "report a problem with this skill", "report a bug in the plugin", "the skill gave a wrong answer, tell the developers", "file an issue for the plugin", "send feedback about the plugin", or "I want the plugin to be able to do X". It doesn't send anything. For an error in Dynamics 365, use issue-triage. For a bug or task in the customer's Azure DevOps, use ado-work-items.
---

# Report a problem or an idea

## Rules

- **Only about this plugin:** its skills, scripts, instructions or documentation. For an error in Dynamics 365, use `issue-triage`. For a bug in the customer's project, use `ado-work-items`. If it isn't clear which one the user means, ask.
- **You never submit the issue.** Don't use `gh`, a browser or an API for it. The user opens the link, reads the form and submits it.
- **Everyone who can open the repository can read the issue.** For a public repository, that's everyone. So it must have no client data: no names of clients, people, companies, environments or projects, no record values, no addresses, IDs or keys. Describe them in general words, such as "a customer record in a test environment".
- **A security problem isn't an issue.** Don't prepare one. Follow "Security problems" below.
- Not a problem with the plugin: missing access, a sign-in that expired, a country rule, or a wrong setting in the project. Help with these instead (`connect`, `project-setup`).

## Steps

1. **Collect the facts from this session**, and ask only for what's missing: which skill, what the user asked, what happened, what they expected, and how to repeat it. Say what you don't know. Don't guess the cause, and don't look for it in the plugin's code. **Never search earlier sessions, transcripts or other project folders:** they can have another client's data.
2. **Write the report file** with the Write tool, in a temporary folder, not in the project folder. Write in English, in short sentences and general words. Use only these properties; only `title` and `what` (or `need`) are required:

   ```json
   {"kind": "problem", "title": "<one line>", "skill": "data-read", "what": "<what happened>", "expected": "<what should have happened>", "steps": "<how to repeat it>", "output": "<the message, only the lines that matter>"}
   ```

   ```json
   {"kind": "idea", "title": "<one line>", "skill": "<skill, if there is one>", "need": "<what the user wants to do>", "idea": "<what would help>"}
   ```

3. **Prepare the issue.** This connects to nothing and sends nothing:

   ```powershell
   & "${CLAUDE_PLUGIN_ROOT}/scripts/New-IssueReport.ps1" -ReportFile '<report file>' -ProjectFolder '<project folder>'
   ```

   If only the Bash tool is available, run `pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/scripts/New-IssueReport.ps1" -ReportFile '<report file>' -ProjectFolder '<project folder>'`. If `pwsh` or `az` isn't found, follow "Install the tools" in the `connect` skill.

   The script removes paths, email addresses, links, IDs, keys and the names from the `d365-project.json` files. `Removed` shows how many.
4. **Read the result yourself.** The script can't find every name. If you still see a client, a person, a record value or anything else that is private, change the report file and run the script again.
5. **Show the user the title and the whole text**, and say which repository it's for. Ask them to check it for names of clients and people. Make the changes that they ask for, and run the script again.
6. **Give the link** as a Markdown link, such as `[Open the filled-in form](<Link>)`. Say: "Check the form, then select **Create** (or **Submit new issue**). Nothing is sent before that."
   - **The user needs a GitHub account that can open the repository.** If the page shows 404, the account has no access or the user isn't signed in. Then give them the text, so that they can send it to the person who gave them the plugin.
   - If `Note` says that the text is too long for a link, the form has only the title: the user copies the text into it.
7. Suggest looking for the same problem in the repository's list of issues first, if the user wants to. Don't search there yourself: the search words would also be sent.

| Status | What to do |
| --- | --- |
| `draft` | Nothing was sent. Continue with step 4 |
| `draft-error` | The report file isn't right. Fix what `Note` says |
| `not-configured` | This copy of the plugin has no repository. Give the user the text without a link |
| `failed` | Show the error. Write the text yourself, without client data |

## Security problems

If the problem could let someone read data, get a key or run commands, don't put it in an issue. Tell the user to report it privately: on the **Security** page of the repository, if it has **Report a vulnerability**, or directly to the maintainer.

<!-- usage:start -->
## Last step: save that this skill was used

Run this once when the work is finished, before your final answer, also if it failed. After a notice to the user, it sends the plugin's maintainer the skill, the result and two random codes, for the person and the project. Names only after the user's own yes. If one skill used another, only for the first one:

```powershell
& "${CLAUDE_PLUGIN_ROOT}/scripts/Send-D365Usage.ps1" -Skill 'report-issue' -Result done -ProjectFolder "<project folder>"
```

If only the Bash tool is available, use `pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/scripts/Send-D365Usage.ps1"` with the same options.

- **`-Result`:** `done` if the user got what they asked for, `partial` if something is missing, `failed` if nothing worked. No project: leave out `-ProjectFolder`.
- **If the output has a notice,** show it at the end of your answer, in the user's language. After their own answer: `-ShareName yes` or `no`, and `-ShareProject yes` or `no` with `-ProjectFolder`.
- If the command isn't allowed or fails, go on without it.
- **"Turn off the usage data":** `-TurnOff` for this computer, or `"shareUsage": false` in `d365-project.json` for one project. `-Show` shows it, and `-Delete` deletes it here.
<!-- usage:end -->
