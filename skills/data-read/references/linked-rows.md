# Dataverse rows with linked tables, "any of" conditions and counts by group

Read this when one table isn't enough, for an "or", or for a count by group in Dataverse. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

`Get-D365Data.ps1` reads one table, and all its conditions must match. Use this script for a column of a linked table, an "or", or a count by group: Dataverse only, up to 50 rows.

```powershell
& "<scripts folder>/Get-D365LinkedData.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account' -Select 'name,accountnumber' -Expand 'primarycontactid:fullname,emailaddress1' -Where 'statecode eq number:0' -AnyOf 'name contains text:pump | name contains text:valve' -Top 20 | Format-List
& "<scripts folder>/Get-D365LinkedData.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table 'account' -CountBy 'statuscode' -Where 'statecode eq number:0' | Format-List
```

| Option | How to use it |
| --- | --- |
| `-Table` | The logical name (`account`), not the plural name that `Get-D365Data.ps1` takes |
| `-Select` | Columns separated by commas. A lookup is `_<column>_value` |
| `-Expand` | `'<navigation property>:<columns>'`, up to 5, separated by `;`. Only lookups. For child rows, read the child table and expand its lookup to the parent |
| `-Where` | As in [read-rows.md](read-rows.md): conditions separated by `;`, and all must match |
| `-AnyOf` | Conditions separated by `\|`: one must match. Groups are separated by `;`, and every group must match. A condition on a linked column goes here too: `'<navigation property>/<column> eq text:x'` |
| `-CountBy` | One column: the number of matching rows for each value, with its label. Not together with `-Select` |

- **Every name is checked before rows are read.** `config-error` names similar columns or the navigation properties: correct the name and try **once** more. Then describe the table ([tables.md](tables.md)): don't guess.
- A linked column comes back as `<navigation property>.<column>`, and `<column>@label` is the label of a choice or lookup.
- `MoreRows: yes`: the rows are only a part. A count covers up to 50,000 matching rows; above that the status is `failed`: add a condition and count each part.
- **F&O (Finance and Operations)** isn't read by this script. Microsoft documents for F&O OData: "or" and brackets in a filter, a linked entity only one level deep, and no count by group. With this plugin, run one `Get-D365Data.ps1` read for each alternative, and say that you combined them.
