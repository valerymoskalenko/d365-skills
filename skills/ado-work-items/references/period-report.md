# What changed in a period, for one or several projects

`Get-AdoReport.ps1` reports the open work items, and what is new, closed, reopened, reassigned or commented in a period. It can take several minutes when there are many projects or changes.

## Choose the projects and the period

| The user says | Use |
| --- | --- |
| "this project" | `-ProjectFolder "<folder>"` |
| "all my projects in C:\CodeRepo" | `-Root "C:\CodeRepo"`: every folder directly in it that has a `d365-project.json`, except those with `"active": false` |
| "Contoso and Fabrikam" | `-Root "<root>" -Project "Contoso","Fabrikam"`. From Bash, one value with commas: `-Project 'Contoso,Fabrikam'` |
| "last 7 days", or no period | No period option (exactly the last 7 x 24 hours) |
| "last 30 days" | `-Days 30` |
| "this week" | `-ThisWeek` (starts on Monday; add `-WeekStart Sunday` if needed) |
| Specific dates | `-Since 2026-01-01 -Until 2026-01-31` (both days are included) |

Dates use this computer's time zone. Use `-TimeZoneId "Eastern Standard Time"` for another one.

If the root folder isn't clear, ask for it; don't search the whole disk. If the user wants "the 5 active projects" but doesn't name them, and more than 5 are active, show the active ones and ask which 5 to use. To list them, run the command below. It reads only local files. `<scripts folder>` is the folder of the scripts in SKILL.md:

```powershell
Import-Module "<scripts folder>/D365Skills.psm1" -Force
Find-D365Project -Root "<root>" | Select-Object FolderName, @{ n = 'Name'; e = { $_.Config?.Name } }, @{ n = 'Active'; e = { $_.Config?.Active } }, Error
```

## Read the result

The script shows a summary, the path of the full Markdown report, and the line where its list of open items starts. For each project, the summary shows `ReadAs` (the account used) and `OpenSummary` (open items by type and state). If the first account doesn't work, the script never tries another one.

Read the report only up to the line where the list of open items starts. That list can have hundreds of rows.

After `network-rule`, the current country isn't allowed, or it couldn't be checked. Suggest running the report again for only these projects from an allowed country. If projects need different countries, use separate runs.

## Answer

1. **Start with the exact period, how many projects were read, and which projects weren't read or are incomplete.**
2. Summarize each project: new, closed, reopened, and the most important changes. Use the full report for details, and give work item IDs with links.
3. **Open items depend on the question:**
   - A general question: use `OpenSummary`.
   - A specific question, such as "open bugs assigned to Alex", "tagged urgent", "in this sprint" or "not changed for 90 days": search the list at the end of the report. Its columns are ID, type, title, state, priority, assigned to, iteration, tags, created and changed. Show only the matching items, and say how many there are.
   - "List all open items": if there are more than about 30, give the summary and the report path, and offer to filter the list. Never paste the whole list into the chat.
   - If the project is `incomplete`, say that some matching items may be missing.
4. Give the path of the full report. If it covers several projects, remind the user that it is internal.

Say "no changes" only for a project with status `ok` and 0 changes.

**What the numbers mean:**

- **Open** means open when the report was made. It includes every state except those in the Completed and Removed categories, so items in the Resolved category count as open.
- **New, closed and reopened** are about the chosen period. "Closed" also includes items moved to a Removed state.
- Not included, also with the status `ok`: test items, code reviews, feedback requests, deleted items, items moved to another project, and link-only changes without a date.
