# Lists of environments

Read this for all Power Platform or Business Central environments of the customer, developer environments that Microsoft suspends, or the real type of an environment. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## Power Platform environments

This lists the customer's environments from the Power Platform admin list, and marks two things:

- **An unmanaged developer environment.** [Microsoft suspends these from 15 December 2026 and deletes them from 15 January 2027](https://learn.microsoft.com/power-platform/important-changes-coming#deprecation-of-unmanaged-developer-environments-and-the-power-apps-developer-plan). An administrator can make it a managed environment, or move its solutions, before it is deleted.
- **A type that differs from `d365-project.json`**, such as a `production` entry that the Power Platform calls `Sandbox`. Report it as what the service says. Never suggest changing the type in the configuration: the read rules depend on it. Let the user check it. The tenant's default environment has its own type, `Default`, which is never reported as different: Microsoft says that it isn't meant for production work, but customers use it both ways, so ask the user if it matters.

It uses only the account in `access.environmentAdmin`. If there is none, ask the user which account is a Power Platform administrator, and add it with `project-setup`. Never use another account by yourself.

```powershell
& "<scripts folder>/Get-D365Environment.ps1" -ProjectFolder "<project folder>" | Format-List
```

**The order matters.** The script first reads the account's directory roles from Microsoft Graph, and then the list. Only a Global, Power Platform or Dynamics 365 Administrator sees every environment. Another account sees only some, so "none found" from it means nothing.

- The first row is a summary: `ReadAs`, `Roles`, `Status`, the number of environments, `UnmanagedDeveloper` and `TypeDifferences`. Then comes one row per environment, with `ConfigName` when it's in `d365-project.json`, `Type`, `Managed` (`yes`, `no` or `unknown`), `State`, `Created`, `CreatedBy` and `Finding`.
- `Status: ok` means that the account is an administrator and the whole list was read. Only then say "no unmanaged developer environments".
- `Status: incomplete` means that the roles couldn't be read, the account isn't an administrator, or a later page wasn't read. Show what was found, and say that the list may be partial. A role that is only eligible in Privileged Identity Management must be activated first.
- If the roles are always `not read` for an administrator, the Azure CLI may not be allowed to read directory roles in that tenant. Then the result stays `incomplete`: tell the user to check the list in the Power Platform admin center.
- `Managed: unknown` means that the service sent a value the plugin doesn't know. Tell the user to check that environment in the Power Platform admin center.
- `not-configured`, `sign-in-required`, `access-denied` or `network-rule`: nothing was listed. See "Status" in SKILL.md.

## Business Central environments

For "which BC environments do we have", or to check that `bcEnvironment` and its type are right:

```powershell
& "<scripts folder>/Get-BcEnvironment.ps1" -ProjectFolder "<project folder>" | Format-List
```

- It uses the account in `access.data` and the customer's tenant. It doesn't need an administrator. Microsoft's page doesn't say whether the list has environments that this account can't open.
- `Type` is what Business Central says: `production` or `sandbox`. `InConfig` is the name in `d365-project.json`. `Finding` means that a production environment is marked as non-production there: tell the user, and offer to correct it with `project-setup`, because reads of production need the user's explicit request.
- **The sign-in is the same as for F&O and Dataverse:** one browser sign-in in the customer's tenant is enough. The account must also be a user with a license in the Business Central environment.
