# Audit history of a record (Dataverse audit)

Read this for the history of a record, or the changes of one user. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

If the user asks who changed a record or why it changed, use `issue-triage`: it also checks work items and proves the mechanism. This section is for reading the history itself.

Use `Get-D365RecordHistory.ps1`, never `Get-D365Data.ps1`, for the `audits` table: it always sends the old and new values of every changed column, and they can be personal data. The script shows only the names of changed columns, and old and new values only for the columns in `-Column`.

```powershell
& "<scripts folder>/Get-D365RecordHistory.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Id '<record ID>' -Table account -Column 'name,customertypecode' | Format-List
& "<scripts folder>/Get-D365RecordHistory.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -User '<systemuserid>' -From 2026-01-31T10:00:00Z -To 2026-01-31T10:15:00Z | Format-List
```

- Find the record ID first with `Get-D365Data.ps1` by its business key, and the user ID in `systemusers`. `-Table` is the logical name.
- Name in `-Column` only the columns the question needs.
- **A row under a person's name doesn't mean that the person typed the change.** It can be a form edit, an Excel or data import, a flow, a plug-in or an integration. `OnBehalfOf` shows another identity that acted for them, and `Action` can be `Merge` or other operations. Before you name a person, find the mechanism: the user's other changes in the same minute (`-User` with a short window: many records at the same second mean a bulk operation), the flows on the table, and dual-write. If it isn't proved, say "under the account of", not "changed".
- `Auditing` says whether auditing is on for the environment and how long rows are kept. Tables and columns have their own setting. **No rows never proves that nobody changed the record.**
