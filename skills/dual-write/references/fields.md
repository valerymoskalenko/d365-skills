# Fields and filter of one map, and the check before a field is added

Read this for the field mapping or the filter of a map, for one map in two environments, and before somebody adds a field. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## Fields of one map

```powershell
& "<scripts folder>/Get-D365DualWrite.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Fields -Table 'Customers V3' | Format-List
& "<scripts folder>/Get-D365DualWrite.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Fields -Table 'Customers V3 <-> accounts' -CompareWith 'QA' | Format-List
```

- It shows each F&O field and Dataverse column, the direction (`F&O to Dataverse`, `both ways` or `Dataverse to F&O`) and the type of its transforms. F&O's field map has the first two directions. The Dataverse runtime setup of the same map has the fields from Dataverse to F&O.
- `(none)` means that a value is set without a field on that side, such as a default value.
- **`DataverseSide`** says whether the Dataverse side was read. If it says `not read`, the fields from Dataverse to F&O are missing.
- `DeleteFields: no F&O row` is a map that F&O doesn't have, but Dataverse does.
- **`not-found` can mean that the map is stopped:** the tables have only the maps that run. Its fields are in the files of a full backup ([backup-and-compare.md](backup-and-compare.md)).
- If `-Table` matches several maps, the status is `several-found`: ask which one, and use both names.
- **Transform values** (default values and value maps) are the customer's setup: they're shown only for the field in `-Field`.
- **`-CompareWith`** lists only the fields that differ. The order of value map entries is ignored. A difference counts only if `DataverseSide` and `OtherDataverseSide` were both read.

## Filter, mode and deletes

```powershell
& "<scripts folder>/Get-D365DualWrite.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Table customer | Format-List
```

One row per map that F&O runs, with `Status` for writes and `DeleteStatus` for deletes from F&O to Dataverse, the mode and the filter. The Dataverse to F&O side isn't shown: the filter of that direction is in a full backup. It needs only the F&O address of the environment. For whether the map runs, use the state script.

## Before a field is added to a map

Dual-write keeps its own copy of the tables. If a new field isn't in it, the map would be stopped for nothing:

```powershell
& "<scripts folder>/Get-D365DualWriteState.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -CheckField -Table 'accounts - Customers V3' -FoField 'NameAlias' -DataverseField 'contoso_alias' | Format-List
```

- `InDualWrite: yes` on both sides means that the field can be mapped. Compare both `FieldType` values too.
- `InDualWrite: no` with `InProduct: yes` means that a refresh is needed: follow `Next`. **For F&O, refresh the entity list while the map still runs:** it can take [more than 30 minutes](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/dual-write-troubleshooting#how-to-ensure-data-integration-uses-the-most-current-finance-and-operations-schema). Then stop the map, refresh its tables, and check again.
- `InProduct: no` means that the field isn't deployed in this environment. A refresh doesn't help.
- If `InProduct` asks for `-PublicEntity`, find the public name with `Find-D365Entity.ps1` (`data-read`).
- The user makes the change: a map must be [stopped before it's changed](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/customizing-mappings). Suggest a backup first.
