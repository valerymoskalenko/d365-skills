# F&O version, apps, and what runs in an environment

Read this for the version, the apps, or a copy, restore, install or update that runs or failed. The rules in [SKILL.md](../SKILL.md) apply.

## F&O version

- **`FnoVersion` is the version that people know**, such as `10.0.49.4`: service update 10.0.49, and the last number grows with each quality update. Give this one first.
- `FnoAppBuild` (`10.0.2790.105`) and `FnoPlatformBuild` (`7.0.8199.63`) are for developers and for Microsoft support. Never give a build as the version, and never guess the version from it. [Microsoft's schedule](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/get-started/quality-updates-schedule) has both numbers.
- `10.0.49 (from the application build)`: the Provisioning app isn't in the list, as in a developer environment (UDE). The script took the release from Microsoft's list of releases. Say that, and that the quality update wasn't read: `FnoVersionSource` has the source and where to look.
- `DataverseVersion` (`9.2...`) isn't the F&O version.
- `FnoNewerVersions` can be installed now. Installing one changes F&O itself, and there is no way back.
- `see Lifecycle Services`: the environment is managed there. Its page in LCS shows the version.

## Apps

`NewerVersion` is empty when the installed version is the newest one. `State` shows an installation that runs or failed, with the error text. The app **Dynamics 365 Finance and Operations Provisioning App** is F&O itself: its update is an F&O update, so never call it a small app update.

## Operations

What runs comes first, with `Duration`, `Stage`, `LastActivityUtc`, `By` and `Hint`. Times are in UTC.

- **An operation that looks frozen can be healthy.** A stage can show no change for hours. Microsoft gives [up to 8 hours for a copy or restore, and up to 24 hours with a lot of data](https://learn.microsoft.com/power-platform/admin/copy-environment), and about an hour for an F&O update. It gives no time for a new environment or an app. In practice, both can take several hours.
- **Look at `LastImport`:** if the solution or its percentage changes between two reads, the installation works. Read again after 15 to 30 minutes, not every minute.
- **Never advise to start it again while it runs.** A second installation at the same time makes both fail ("another import blocking the operation"). Suggest a Microsoft support request with the `OperationId` when a copy takes more than 24 hours, or an installation shows no new import for hours.
- **It doesn't depend on this session.** Give the user the `OperationId`, and say that they can ask "is the copy of UAT finished?" at any time, also in a new session: `-Show Operations -OperationId '<ID>'`.
- After a copy, the F&O history of the copy is in the **source** environment, and the target has the history of the source. A failed `UpdateImage` directly after a copy can be harmless: check that F&O opens and which version it has.
- `F&O error` rows come from Microsoft's list of recent F&O errors. Show the text as it is.
