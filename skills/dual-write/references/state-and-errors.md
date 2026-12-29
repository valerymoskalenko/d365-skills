# State of the maps, initial sync errors and live sync errors

Read this before you explain a state, an initial sync or an error log. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## State of the maps

```powershell
& "<scripts folder>/Get-D365DualWriteState.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' | Format-List
```

- Maps that don't run come first. Maps that were never started are only counted: `-All` or `-Table` lists them.
- **`State`:** `Running`, `Stopped` (someone stopped it, or an initial sync ended with errors), `Paused` (changes wait in a queue, for [one day at most](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/pause-for-maintenance)), `Initial sync running`, `Catching up` (after a pause) and `Not running`. A stopped map can be a decision of the project, not an error.
- **`Problem`** is the text of the last request, if it failed. For "completed with Errors", read the initial sync.
- `Custom: yes` means that the version is from another publisher than Microsoft.
- `FinOpsStatus` is what F&O's own table says. With `State: not read`, the rows show only this: don't say whether a map runs.

## Initial sync errors

```powershell
& "<scripts folder>/Get-D365DualWriteState.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -InitialSync -Table 'accounts - Customers V3' | Format-List
```

- It shows the newest run: one row per company and direction, and then the errors, grouped by their text.
- **`FailedRows` and `ListedErrors` differ.** The service lists only some errors. Say "326 rows failed, and the service lists 25 errors", never "25 errors".
- `The run is waiting` isn't "no errors". `Export was skipped. Max lookup count ...` is [a limit of Microsoft](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/initial-sync-guidance): this direction wasn't copied, but live sync can work.
- **Catch-up errors aren't read:** the user finds them on the map's tab **Catch-up errors**, for one day only.

## Errors of live sync

```powershell
& "<scripts folder>/Get-D365DualWrite.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Errors | Format-List
```

- It counts the rows of the F&O dual-write logs (`Logs`), and shows the newest dual-write exceptions in the plug-in trace log of Dataverse.
- That log has rows only if plug-in tracing is on. No rows doesn't prove that there were no errors.
- The activity log of the dual-write page isn't read. The user finds it there.
