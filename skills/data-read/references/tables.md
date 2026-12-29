# A Dataverse table: its design, where a column is used, and why it is required

Read this for columns, choice values, relationships, forms, views or apps of a table, or for one column. The rules in [SKILL.md](../SKILL.md) apply. The account in `access.data` needs a role that can read customizations, such as System Customizer. With less, a read gives `access-denied` or fewer rows. `<scripts folder>` is the folder of the scripts in SKILL.md.

Use logical names in lowercase (`account`, `accountnumber`), not display names.

## Describe a table

```powershell
& "<scripts folder>/Get-D365Table.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account' -Show 'Columns,Choices' | Format-List
& "<scripts folder>/Get-D365Table.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account' -Show 'Forms,Views,Apps' | Format-List
```

- `-Show` takes `Columns`, `Choices`, `Keys`, `Relationships`, `Forms`, `Views` and `Apps`. Ask only for what the question needs. `-Column 'statuscode'` limits columns, choices and lookups to one column.
- **All columns are too long as a list.** Use `$rows = & ...` without `| Format-List`, then `$rows[0] | Format-List; $rows | Select-Object -Skip 1 | Format-Table Column, Label, Type, Required, ReadAs -AutoSize`. With Bash, use `-Column`.
- **Columns:** label, type, length, required level, audit and lookup targets. **`ReadAs` is the name for reading rows:** a lookup is `_<column>_value`. For why a column is required, see below.
- **Audit** needs three settings: `EnvironmentAudit`, `TableAudit` and the column's own `Audit`.
- **Choices:** every number with its label, also for status, status reason and yes/no. **In a condition, use the number** (`statuscode eq number:1`); in the answer, show the label.
- **Relationships:** `NavigationProperty` of a lookup is the name for `-Expand` in [linked-rows.md](linked-rows.md). It is case-sensitive and can differ from the column name: `parentcustomerid_account`.
- **Forms and views are the published version**, which users see. `Unpublished: yes`: a saved change isn't published, so the designer shows something else than users see. Say so. `not checked` isn't "no".
- **Links** open an app, a view, or a new row with one main form. **Apps** are only those that have the table as a component: an app can also show it in a subgrid or a custom page.

## Where a column is used

```powershell
& "<scripts folder>/Get-D365Table.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account' -Column 'accountnumber' -Usage | Format-List
```

It lists the forms (tab and section), views (column, filter or sort), business rules, cloud flows, plug-in steps on Update and solutions that use the column, and counts what Dataverse records as depending on it (`Dependencies`). `names the column in a step or an expression` is a text match in a flow that uses the table: say "probably". **An empty part doesn't prove that nothing uses the column:** `NotChecked` lists what this read can't see, such as scripts and canvas apps. Name it before anyone deletes the column.

## Why a column is required

`Get-D365ColumnRequirement.ps1` reads the column's required level, the alternate keys, the active business rules that make it required or show an error on it, and the plug-in steps on Create and Update. Use logical names (`accountnumber`, not "Account Number"): find them with `Find-D365Entity.ps1` or ask.

```powershell
& "<scripts folder>/Get-D365ColumnRequirement.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table account -Column accountnumber | Format-List
```

- Without `-Column`, it lists all columns of the table that have a required level.
- **`SystemRequired`** stops every save: forms, the API, imports, flows and integrations. **`ApplicationRequired`** (business required) stops only forms: the API and imports can save without it. Say which one it is, because "required" often means only the form.
- **Business rules** set "Business Required" only on forms: on the server, Dataverse ignores that action. A rule with scope `Entity (forms and server)` can still refuse an API save with an error message (`shows an error on`). `makes required` and `makes optional` together mean that the rule switches it on a condition: name the condition columns.
- **Alternate keys** make a value unique, not required, but a key can cause "duplicate" errors on import.
- **Plug-in steps:** `columns: yes` means that an Update step watches this column. A step can refuse a save for any reason in its code, which isn't read. A step is a possible cause until its error message or trace log shows it.
- **Form scripts** (`FormScripts`): the JavaScript libraries of the table's active main and quick create forms, with their dependencies. Their code is read inside the script and never shown. `sets the required level of <column> (required)` is a direct call for that column: name the library and the forms. `it may set it` means that the library names the column and calls `setRequiredLevel`, but not in the same statement: say "possible", not "proved". `runs when <column> changes` is a handler on that column. `FormScriptsRead` says how many libraries were read and which weren't: "none found" counts only for the libraries that were read.
- Every part has its own result. `not read: ...` means that the part failed, never that nothing was found. `NotChecked` lists what this read can't see, such as ribbon commands: say it in the answer.
- Changing a required level or a rule is a change: this skill doesn't do it, even when the user asks. Tell them where to do it (Power Apps, table columns or business rules).
