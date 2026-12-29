# Backup of all maps, comparison and templates

Read this before you back up or compare all maps, or read the templates. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## Backup of all maps

```powershell
& "<scripts folder>/Save-D365DualWriteBackup.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -MaxMinutes 60 | Format-List
```

- **It takes long:** about 5 minutes for 60 started maps, and 20 minutes for 200. Say so, and run it in the background. Without `-MaxMinutes`, it stops after 8 minutes. `-Quick` takes about a minute, but leaves out the Dataverse filters and the fields of stopped maps.
- The new folder is in `d365-skills/data/dual-write` in the user's local application data, or in `-OutFolder`. Give its path.
- **`Status: incomplete` isn't a full backup.** The rows name the maps that are missing. Run it again before a change.
- The folder has the customer's setup, but no keys and no records. This version can't put a backup back: a person does that on the dual-write page.

## Compare all maps

Make one backup for each side, both in the same way (both full, or both `-Quick`). For "what changed since", make a new backup and compare it with the old folder. The comparison reads only local files:

```powershell
& "<scripts folder>/Compare-D365DualWriteBackup.ps1" -Backup '<folder 1>' -CompareWith '<folder 2>' | Format-List
& "<scripts folder>/Compare-D365DualWriteBackup.ps1" -Backup '<folder 1>' -CompareWith '<folder 2>' -Table 'accounts - Customers V3' | Format-List
```

- `Kind` is the type of difference: `map` (only on one side), `state`, `version`, `integration key`, `filter`, `fields`. Last come `not compared` and `custom version` (the same custom version on both sides).
- `Here` is `-Backup`, and `There` is `-CompareWith`. With `-Table`, all fields that differ are listed.
- `other transform` means that default values or value maps differ. The values are in the files in `maps`: show them only if the user asks.
- **`Status: incomplete` means that there can be more differences.** Name what wasn't compared (`NotCompared`, `DataverseFilters`).
- A difference isn't an error. Check the project notes and work items before you give a reason.

## Templates

```powershell
& "<scripts folder>/Get-D365DualWrite.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -Templates -CompareWith 'QA' | Format-List
```

- These are the map templates in Dataverse, with their versions. A name can have several versions. `-Table` finds a part of the name.
- With `-CompareWith`, only the maps whose versions differ are listed.
- **A template isn't a running map,** and a version number doesn't show which fields differ. For the version that runs, use the state script.
