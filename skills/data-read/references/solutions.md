# Dataverse solutions

Read this for the list of solutions, what is in one, what blocks its import or removal, or the same solution in two environments. The rules in [SKILL.md](../SKILL.md) apply. The account in `access.data` needs a role that can read customizations, such as System Customizer. With less, a read gives `access-denied` or fewer rows. `<scripts folder>` is the folder of the scripts in SKILL.md.

```powershell
& "<scripts folder>/Get-D365Solution.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Name 'contoso' | Format-List
& "<scripts folder>/Get-D365Solution.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Solution 'contoso_core' | Format-List
& "<scripts folder>/Get-D365Solution.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Solution 'contoso_core' -Blockers | Format-List
& "<scripts folder>/Get-D365Solution.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Solution 'contoso_core' -CompareWith 'QA' | Format-List
```

- **The list** has the visible solutions; `-Name` finds a part of either name. `Installed`: when it was installed or upgraded. `CreatedBy`: who created it here. `Modified`, `ModifiedBy`: its last change. Who ran an import: solution history in Power Apps.
- **`-Solution` needs the unique name** (`contoso_core`) from the list, not the display name.
- **One solution:** `ComponentTypes` counts all components by type. The rows name tables, forms, views, processes (flows, business rules, workflows: `Detail` has the kind and the state), web resources, canvas apps, roles, plug-in steps, variables and connection references. `name not read` is another type, such as a column: to see columns, describe the table ([tables.md](tables.md)). `type 10088`: numbers from 10000 up differ in each environment and have no documented names, so don't guess. `-Type 60` shows one type (60 forms, 26 views, 29 processes, 61 web resources).
- **`connected: no`** is a connection reference without a connection: its flows can't run. **Environment variables** show only whether there is a value or a default value: a value can be a key, so it is never read.
- **`-Blockers`** are facts of this environment:
  - `MissingDependencies`: components that the solution needs and doesn't contain. They block an import only if the target doesn't have them either: check it.
  - `UninstallBlockers`: components outside the solution that need it. They block its removal.
  - `Shared`: components that another solution also holds. `unmanaged layer: yes`: the component is also in the system solution `Active` (`not listed` is no proof that there is none), so an unmanaged change here can hide what an update brings. What differs: **Solution layers** in Power Apps.
- **`-CompareWith`** compares the version, and the components by ID and by type and name. The same component can differ inside. `NotCompared` counts components that may be on both sides: never call them missing.
- For the triggers, steps and runs of a flow, see [flows.md](flows.md). For the list of environments, or to compare whole environments, use the `environments` skill.

Keep facts apart from conclusions: "the solution needs web resource X" is a fact; "the import will fail" depends on the target.
