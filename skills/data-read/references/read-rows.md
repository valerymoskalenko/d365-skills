# Find names, read and count rows, and compare two systems

Read this before the first `Find-D365Entity.ps1` or `Get-D365Data.ps1` of a chat, and for large reads, conditions or files. The rules in [SKILL.md](../SKILL.md) apply. `<scripts folder>` is the folder of the scripts in SKILL.md.

## Find the name

Names are different in each system, so don't guess them. The user's words often don't match the name: for example, customers can be `CustomersV3`.

```powershell
& "<scripts folder>/Find-D365Entity.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -System FinanceOperations -Text 'sales order' | Format-List
```

- For Dataverse, use `-System Dataverse`, and for Business Central, `-System BusinessCentral`. Dataverse can take about 20 seconds. The first F&O search can take more than a minute, so set the tool timeout to 4 minutes.
- All the words must be in the name. It searches names only, not labels or descriptions. If nothing is found, try one shorter or different word. `Shown` can be lower than `Found`.
- In F&O, the list has only public entities. Not every F&O table has one. If several versions match, such as `V2` and `V3`, check their fields before you choose. Say which one you used.
- If a project has F&O and Dataverse and the user didn't say which: use F&O for finance and supply chain data, and Dataverse for customer engagement apps and dual-write data on the Dataverse side. If it isn't clear, ask.

## Find the fields

Read one row without `-Select`. It shows only the names in `Fields`, not the values:

```powershell
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -System FinanceOperations -Entity CustomersV3 -Company 'usmf' -Top 1 | Format-List
```

If there are no rows, there are no names either. Field names are case-sensitive. If one is wrong, the service usually says so in `Note`.

## Read rows

```powershell
& "<scripts folder>/Get-D365Data.ps1" -ProjectFolder "<project folder>" -Environment 'UAT' -System FinanceOperations -Entity CustomersV3 -Company 'usmf' -Select 'CustomerAccount,OrganizationName' -Where 'OrganizationName contains text:pump' -OrderBy 'CustomerAccount' -Top 20 | Format-List
```

The output is a summary, followed by one line of JSON for each row. Values are exactly as the service sent them.

| Option | How to use it |
| --- | --- |
| `-Company` or `-AllCompanies` | **F&O needs one of them.** Use the company that the user named, or ask. `-AllCompanies` means all the companies that the account can read, not all that exist. If `Note` says that there's no property named `dataAreaId`, the entity is shared: use `-AllCompanies`, and say that its data isn't separated by company. **Business Central needs `-Company`** with the exact name or ID: see [business-central.md](business-central.md). Don't use either one for Dataverse |
| `-Api` | Only Business Central: another API than Microsoft's standard one. See [business-central.md](business-central.md) |
| `-Select` | Fields separated by commas. With `-Company`, the script adds `dataAreaId` and checks it in every row |
| `-Where` | See "Conditions" |
| `-OrderBy` | For example, `'CreatedOn desc'`. Without it, "the first rows" has no meaning. Don't say "the newest" |
| `-Top` | 20 by default, up to 50. With `-Save`, up to 50,000 |
| `-Count` | Shows the number of matching rows in `Total`. It can be slow for large entities, so use a filter. Dataverse stops counting at 5,000 (500 for elastic tables), so `5000 or more` or `500 or more` isn't the exact number |
| `-Save` | Saves the rows in a file and shows only the summary. Use it only if the user needs a file or more than 50 rows. A saved file keeps long values, but on the screen they become `[Cut here: ... characters]` |
| `-PageSize` | Rows in one request, 1000 by default. The script reads page after page until it has `-Top` rows, and `Pages` says how many. Each request has 2 minutes. If one fails, use a smaller page or a narrower filter |

**Large reads.** For more than 1000 rows, set the tool timeout to 10 minutes. The script starts no new page after 6 minutes, so that it usually ends with a status. Pages are read one after another, so rows that change in between can be missed or read twice: use `-OrderBy` on a key field, such as `'dataAreaId,ItemNumber'`. **The first read after a quiet time can take a minute or more** in F&O, and the same read is fast again right after it.

**`Status: incomplete`:** a later page failed, the time for pages was over, or the count differs from the rows read in pages. The rows already read are shown or saved, and `Note` says why.

**Saved files** are in `d365-skills/data` in the user's local application data: `%LOCALAPPDATA%` on Windows, `~/Library/Application Support` on macOS.

## Conditions

`-Where` is one value. Separate conditions with `;`. **All of them must match:** there is no "or", so use separate reads for that. In Dataverse, [linked-rows.md](linked-rows.md) has an "or". Each condition is `<field> <operator> <type>:<value>`:

| To find | Condition |
| --- | --- |
| Exact text, part of the text, or its beginning | `Name eq text:Pump`, `Name contains text:pump`, `Name startswith text:Pu` |
| A number | `Quantity gt number:10.5` |
| A day, or from a day | `OrderDate eq date:2026-01-31`, `createdon ge date:2026-01-01` |
| An exact time in UTC | `createdon ge datetime:2026-01-31T10:00:00Z` |
| No value at all (`null`), or any value | `Name eq null`, `Name ne null` |
| Empty text, or text that isn't empty | `Name eq text:`, `Name ne text:`, with nothing after the colon |
| Yes or no, or an ID (GUID) | `isdisabled eq bool:true`, `_parentaccountid_value eq guid:<ID>` |
| An F&O enum | `Blocked eq enum:NoYes.Yes`: the enum type, a dot, and the value name |
| A Dataverse choice | Its number: `statecode eq number:0` |
| A Business Central option or enum | Its text, as in the rows: `status eq text:Open`. Not `enum:` |

- Operators: `eq`, `ne`, `gt`, `ge`, `lt`, `le`, `contains` and `startswith`. The last two work only with `text`. `guid`, `bool` and `enum` work only with `eq` and `ne`. `date` doesn't work with `ne`.
- **Empty text and `null` are different, and each system uses another one.** `null` means that the field has no value at all. Empty text is a value without characters. In F&O and Business Central, a text field that looks empty holds empty text, so `Name eq null` usually finds nothing: use `Name eq text:`. In Dataverse, a column that looks empty is usually `null`: use `Name eq null`. If the answer matters, read with both, and say which one found the rows. An empty value works only as `text:` with `eq` and `ne`.
- **A date is a whole day in UTC**, not in the user's time zone. Say so if the time matters.
- If you don't know the type of an F&O enum, read once with a `text` condition on this field. The error in `Note` names the type, for example `Microsoft.Dynamics.DataEntities.NoYes`. In the condition, use only its last part: `enum:NoYes.Yes`. Don't guess it.
- **A wrong enum member or type gives only HTTP 400.** `Note` then says so. Don't try other spellings. Read a few rows with this field in `-Select` and without the condition: the rows usually show the member names, which aren't the labels on the screen. Microsoft documents the full list only in `EnumType` in the environment's `/data/$metadata`, a very large file that this skill doesn't read.
- **`<field>@label`** in Dataverse results is the name of a choice or linked row, or a formatted date or number. Use the value without `@label` for exact amounts and dates.

## Compare F&O and Dataverse

Use the same environment in both systems and find the record by its business key, such as the account number and company, not by its name. Check that both reads are `ok`. Compare only fields with the same meaning, and show both values. A difference doesn't prove that dual-write has a problem: the fields may not be mapped, the values may be converted, or the sync may not have finished. To check the mapping, use the `dual-write` skill.
