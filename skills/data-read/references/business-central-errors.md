# Business Central: errors, apps, changes and telemetry

Read this for errors that users got, installed extensions, updates, or slow operations in Business Central. The table under "Telemetry" says which script to use for errors. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## Errors, apps and changes of an environment

These come from the environment's admin center, not from a company. So `Get-BcDiagnostic.ps1` uses the account in `access.environmentAdmin`. It must have the role Dynamics 365 Business Central Administrator, Dynamics 365 Administrator or Global Administrator, in the customer's tenant or through GDAP.

```powershell
& "<scripts folder>/Get-BcDiagnostic.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -Show Errors -Since '2026-01-31 14:00' -Until '2026-01-31 15:00' | Format-List
& "<scripts folder>/Get-BcDiagnostic.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -Show Apps | Format-List
& "<scripts folder>/Get-BcDiagnostic.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -Show Changes | Format-List
```

- **`-Show Errors`** shows the errors that users, jobs and web services got, grouped, newest first: the message, how many times, and the AL call stack. It doesn't need Application Insights.
  - **Times are in UTC.** Convert the user's time first, and ask for the time zone if you don't know it. Read a short period around the problem, up to an hour in production. Without `-Since`, it reads the last hour. The limit is 7 days.
  - `-Text` finds a part of the message, an object or an extension. Follow the rule about values.
  - It covers **all companies**, and doesn't say which company or user had the error.
  - `Connection` shows where it came from: `WebClient` is a person in the browser, `WebServiceClient` an API or integration, and `Background` a job. **Reads by this plugin can cause `WebServiceClient` errors too.** Don't take them for the user's problem.
  - `FirstOtherCode` is the first line of the call stack that isn't Microsoft's code.
  - **`Events: 0` isn't "no errors":** nothing was recorded for this period, or it's no longer kept. Microsoft doesn't say how long it keeps these events, or whether a long answer is cut. Compare `EventsUtc` with `PeriodUtc`, and use a shorter period if they don't fit. Very new errors can be missing.
- **`-Show Apps`** lists the installed extensions of other publishers with their versions. Microsoft's are only counted: use `-Text 'base application'` to see one.
- **`-Show Changes`** lists what was done to the environment: updates, installed apps, copies, restores, restarts and changed settings. It doesn't show who did it.
- **More than 7 days, one company, slow operations, or how many users had an error:** see "Telemetry in Application Insights" below.
- `not-configured`: `access.environmentAdmin` or `bcEnvironment` is missing: use `project-setup`. `access-denied`: say which role is needed. `not-found`: the name in `bcEnvironment` is wrong, or this account can't administer the environment, which then isn't visible to it. Never use another account instead. The user can see the same pages in the Business Central admin center: **Telemetry**, **Apps** and **Operations**.

## Telemetry in Application Insights

An environment can also send its telemetry to an Azure Application Insights resource, of the customer or of the partner. `Get-D365Telemetry.ps1` reads it with KQL, the query language of Azure. It needs `telemetryResource` for the environment and `access.telemetry` in `d365-project.json`: an account with a role that can read the resource, such as Monitoring Reader.

```powershell
& "<scripts folder>/Get-D365Telemetry.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -Show Errors -Since '2026-01-15' -Until '2026-01-31' | Format-List
& "<scripts folder>/Get-D365Telemetry.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -Kql 'pageViews | summarize Count=count() by name | order by Count desc' -Since '2026-01-31' | Format-List
```

| Question | Use |
| --- | --- |
| Errors in a short time, with the **full text** | `Get-BcDiagnostic.ps1 -Show Errors` (admin center, up to 7 days). It doesn't name the company |
| Errors over weeks, in one company, or how many users had them | `-Show Errors` here. Parts of the texts are hidden: `<redacted>`, or "Use ERROR with a text constant ...". Use the call stack, or the admin center for the text |
| Failed jobs with their call stack | `-Show Jobs` |
| "What is slow?" | `-Show Slow`: SQL queries, AL methods and reports of a second or longer |
| Which events are there at all? | `-Show Overview`. [Microsoft's list of event IDs](https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/telemetry-event-ids) says what they mean |
| Anything else | `-Kql` with your own query |

- **Where does the telemetry go?** If the status is `not-configured` because of `telemetryResource`, run the script with `-Find`. It asks the admin center (`access.environmentAdmin`) and then Azure (`access.telemetry`). Show the user what it found, and save it with `project-setup` after their yes. `no-telemetry`: it isn't turned on. `not-found`: the resource is somewhere that this account can't see. Then ask the user: "Who set up the telemetry of this environment, and what is the resource ID of the Application Insights resource?" They can copy it in the Azure portal, under **Properties** or **JSON View**.
- **Times are in UTC.** Without `-Since`, it reads the last 24 hours. The limit is 90 days. Start with a short period.
- `-Text` finds whole words in the events. `-Top` can be up to 50. `MoreRows: yes` means that the rows are only a part.
- **Your own KQL:**
  - The tables are `traces`, `pageViews` and `exceptions`. Details are in `customDimensions`: `eventId`, `companyName`, `extensionName`, `alObjectId`, `alStackTrace` and others. First look at a few rows (`| take 3`).
  - Leave out the environment and the period: the script adds both, and a query can't get around them. `search`, `find`, `union *`, other resources and comments are refused.
  - Count and group first, then read a few rows. Put the query in single quotes, and use double quotes inside it.
  - `user_Id` is a random ID, not a name. Don't try to find out who it is unless the user asks for it.
- **No rows doesn't mean that nothing happened.** Telemetry can arrive minutes later, and may have been off at that time. Check with `-Show Overview` that there are events in this period.
