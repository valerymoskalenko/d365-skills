# Business Central: companies, entities, other APIs and the job queue

Read this before you read rows in Business Central (BC, NAV). The options and conditions are in [read-rows.md](read-rows.md). The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

The same two scripts read Business Central (BC), with `-System BusinessCentral`. The environment needs `bcEnvironment` in `d365-project.json`. If it's missing, use `project-setup`.

```powershell
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -System BusinessCentral -Entity companies -Select 'name,displayName,id' -Top 50 | Format-List
& "<scripts folder>/Find-D365Entity.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -System BusinessCentral -Text 'sales invoice' | Format-List
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -System BusinessCentral -Entity customers -Company 'CRONUS USA, Inc.' -Select 'number,displayName,balanceDue' -Where 'balanceDue gt number:0' -OrderBy 'number' -Top 20 | Format-List
```

- **Company:** use the one that the user named, or else `bcCompany` from `d365-project.json`, and say which one you used. If there is neither, list the companies (first command) and ask. A wrong name gives `not-found` with the names. For a name with a quote, use its ID. `-AllCompanies` doesn't work: read each company that the question needs. Only the lists `companies`, `apicategoryroutes` and `entityDefinitions` are read without a company.
- **Entity names** are in the plural and start with a small letter: `customers`, `vendors`, `items`, `salesOrders`, `salesInvoices`, `purchaseInvoices`, `generalLedgerEntries`, `accounts`. Lines have their own entity, such as `salesInvoiceLines`.
- **Not in the standard API?** It has only a part of the data. Look in the other APIs of this environment, in this order, before you say that something can't be read:
  1. **Custom APIs** of extensions and other Microsoft APIs. List them with `-Api 'microsoft/runtime/v1.0' -Entity apicategoryroutes -Select 'route' -Top 50`. Then use the route: `-Api 'contoso/sales/v1.0'`, first with `Find-D365Entity.ps1`.
  2. **Published web services** (pages and queries): `-Api ODataV4`. Their names look like `Chart_of_Accounts`, and their fields like `No` and `Name`.
  3. If it isn't there either, say that no API in this environment has it. A developer can add an API page or query, or publish a page as a web service.
- **Background jobs:** the standard API has the job queue (`jobQueueEntries`) and its log (`jobQueueLogEntries`), for one company. See "Job queue" below.
- **Installed extensions, errors that users got, and updates:** see [business-central-errors.md](business-central-errors.md).
- **Dates:** `date:` works for fields with a date (`postingDate`) and for time fields whose name has `DateTime` or ends with `At`. If `Note` says `Unable to convert value to DateTimeOffset`, use `datetime:` for this field.
- **Values with `_x0020_`** have a space there: `Credit_x0020_Memo` is "Credit Memo". In a condition, use the value as the row shows it.
- **The type of the environment** (Production or Sandbox) is what Business Central says: `Get-BcEnvironment.ps1` lists it (see `environments`). One sign-in works for all environments of the customer, so check the environment name in every answer.
- `not-found` when reading the companies can also mean that `bcEnvironment` is wrong. `sign-in-required` or `access-denied` can mean that the account isn't a user in this environment or has no license.
- The data can be a few seconds old: the script asks for a read-only connection.
- There is no dual-write, and no audit history or flows from this skill, in Business Central. The standard API doesn't have the change log (**Change Log Entries**) or **Error Messages**. They can be read only if a custom API or a published web service has them: search for `change` and `error` with `-Api ODataV4`.

## Job queue

```powershell
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -System BusinessCentral -Entity jobQueueEntries -Company 'CRONUS USA, Inc.' -Where 'status eq text:Error' -Select 'jobQueueEntryId,description,objectTypeToRun,objectIdToRun,objectCaptionToRun,status,errorMessage,earliestStartDateTime,lastReadyState,recurringJob' -Top 20 | Format-List
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'BC UAT' -System BusinessCentral -Entity jobQueueLogEntries -Company 'CRONUS USA, Inc.' -Where 'startDateTime ge date:2026-01-31' -Select 'jobQueueEntryId,startDateTime,endDateTime,status,objectTypeToRun,objectIdToRun,errorMessage' -OrderBy 'startDateTime desc' -Top 20 | Format-List
```

- The entries show how each job is now. The log shows its runs. Match them by `jobQueueEntryId`. Times are in UTC.
- **Statuses** ([Microsoft's list](https://learn.microsoft.com/dynamics365/business-central/admin-job-queues-schedule-tasks#monitor-status-or-errors-in-the-job-queue)): `On Hold` means that nobody set the job to Ready, or that someone paused it. `On Hold Due to Inactivity` is normal for synchronization jobs, and `Waiting` means that another job of the same category is running. In the log, a good run is `Success`.
- `description` can be empty or in the language of the company. The object (`Codeunit 1234`) says which job it is.
- An entry in `Error` without a failed run in the log is possible: old log rows can be deleted, and maintenance or a copy of the environment can stop jobs too.
- **Never restart a job.** This version can't do it. As a step for the owner, setting the entry to Ready is possible, but only after the cause is fixed, and with a warning: the job runs again, and it can post or send something.
