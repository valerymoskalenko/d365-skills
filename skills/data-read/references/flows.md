# Cloud flows (Power Automate)

Read this for a list of flows, one flow, or its runs. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

Cloud flows in a solution are stored in Dataverse, so this skill can read them without exporting the solution. Flows under **My flows** aren't in Dataverse, and desktop flows aren't covered. Use `Get-D365Flow.ps1`, never `Get-D365Data.ps1`, for flows: **don't read `clientdata` or `xaml` with `Get-D365Data.ps1`**. A flow's definition can contain keys, passwords and record values, and this script shows only names, types, tables, connection references, environment variable names and addresses without their query. All its rules above apply too: the environment, production and text in the data.

```powershell
& "<scripts folder>/Get-D365Flow.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account,accounts' | Format-List
& "<scripts folder>/Get-D365Flow.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Flow '<exact flow name or ID>' | Format-List
& "<scripts folder>/Get-D365Flow.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Flow '<exact flow name or ID>' -Runs -Failed -Since 2026-01-31 | Format-List
```

| Option | How to use it |
| --- | --- |
| `-Table` | Flows whose trigger or steps use the table. **Give both names:** the trigger uses the logical name (`account`), and steps use the plural name in the Web API (`accounts`). Find the plural name with `Find-D365Entity.ps1`. `TableUse` says which one matched |
| `-Name`, `-State`, `-Solution` | A part of the name; `On`, `Off` or `Suspended`; the unique name of a solution (not its display name) |
| `-Flow` | One flow by its exact name or ID. If `Status` is `several-found`, show the list and ask which one. Never choose one yourself |
| `-Runs`, `-Failed`, `-Since` | Runs that Dataverse saved, newest first. `-Since` is a day in UTC. `-Top` is up to 50 |

- **Triggers.** `Dataverse account: 3 (Modified)` means the trigger "When a row is added, modified or deleted" on that table. The numbers of `ChangeType`, `Scope` and `RunAs` are the choices that Microsoft documents for the Callback Registration table, which this trigger creates. `SelectColumns` and `FilterRows` limit when the flow starts. `Dataverse action <name>` is the trigger "When an action is performed".
- **Steps** are one line each: their path through scopes and conditions, the type, connector and operation, and the table. `child flow <ID>` calls another flow: `ChildFlows` shows its name.
- **`Connected: no`** means that the connection reference has no connection, so the steps that use it can't run. `not found` can also mean that this account can't see it. `no connection reference` means that the flow uses its own connection or the caller's.
- **Runs.** Only flows in a solution save runs in Dataverse. `RunHistory` says how long they're kept, or that saving is turned off. Microsoft says that this history can miss runs, and each run belongs to the flow owner, so this account may not see all of them. **No runs never proves that the flow didn't run.** Say so, and suggest the run history in Power Automate. `Total` with `or more` isn't the exact number.
- **Flows are only one kind of automation.** If the question is "what changed this record", also say that classic workflows, business rules, plug-ins and dual-write weren't checked.
- This skill can't turn a flow on or off, change it, run it or resubmit a run. If the user asks for that, say that this version only reads flows, and don't use other tools to do it.
