# Configuration reference

Each project folder has one `d365-project.json` file. You don't need to write it yourself: say **"set up this project"**, and the `project-setup` skill asks for a few links and your email address.

Two readers use this file:

- **Scripts** read only a few properties. They check strictly what protects you: the tenant, account, Azure CLI profile, network rules, and where requests go.
- **Claude** reads the whole file. For something that doesn't fit the form, add a [`description`](#description-exceptions-in-your-own-words). You can also add **any other properties, notes and purposes**, as long as they contain no secrets. Scripts ignore them, and the access check lists them.

Scripts look for the file in the current folder and then in its parent folders. A report with `-Root` checks only the folders directly under the root folder. An **Environments** table in the README is still useful for people, but scripts don't read it.

**Never store passwords, tokens, personal access tokens (PATs) or other secrets in this file.** Don't commit it to a client's repository. Don't add links that work without a sign-in, such as a link with an access code, because other people may get this file.

For contacts, history and open questions, use the [project notes](guide/README.md#keep-project-notes). Scripts don't use the notes as settings.

## Example

This is a shortened version of the [template](../templates/d365-project.json):

```json
{
  "schemaVersion": 1,
  "name": "Contoso",
  "customerTenant": {
    "tenantId": "00000000-0000-0000-0000-000000000001",
    "domain": "contoso.com",
    "network": { "countries": { "US": "allowed", "CA": "blocked" } }
  },
  "accounts": {
    "personal": { "account": "consultant@contoso.com", "azProfile": "contoso" },
    "guest": { "account": "consultant@partner.example", "type": "guest", "azProfile": "contoso-guest" },
    "service": {
      "account": "d365-service@contoso.com",
      "azProfile": "contoso-service",
      "owner": "Contoso IT"
    }
  },
  "access": {
    "azureDevOps": "guest",
    "data": ["personal", "guest"],
    "deployment": "service"
  },
  "environments": [
    { "name": "UAT", "type": "non-production", "foUrl": "https://contoso-uat.operations.dynamics.com" }
  ],
  "azureDevOps": [
    { "organization": "contoso", "project": "D365 Implementation" }
  ]
}
```

## Project

| Property | Required | Description |
| --- | --- | --- |
| `schemaVersion` | Yes | Always `1` |
| `name` | Yes | Name shown in reports |
| `active` | No | `true` (default) or `false`. Reports about all projects skip inactive ones, but you can still ask for them by name |
| `shareUsage` | No | `true` (default) or `false`. See [Usage data](#usage-data) |
| `usageId` | No | The random code of the project in the usage data: 5 capital letters and digits, such as `K7M2P`. `project-setup` makes it |
| `customerTenant` | Yes | The customer's Microsoft 365 tenant |
| `accounts` | Yes | The accounts that you use for this project |
| `access` | No | Which account to use for what |
| `environments` | No | F&O, Dataverse and Business Central environments |
| `azureDevOps` | No | Azure DevOps projects |
| `description`, `environmentsDescription`, `azureDevOpsDescription` | No | [Exceptions in your own words](#description-exceptions-in-your-own-words) about the project, all environments and all Azure DevOps projects |

## `description`: exceptions in your own words

Every project has something that doesn't fit the form. Write it as a `description`, in plain English, for people and for Claude:

```json
"accounts": {
  "description": "Contoso IT renews all guest accounts every 90 days. Ask them a week before.",
  "guest": {
    "account": "consultant@partner.example",
    "azProfile": "contoso-guest",
    "description": "Reads F&O in UAT, but not in PROD. Works only with the Contoso VPN."
  }
},
"access": {
  "data": { "account": ["personal", "guest"], "description": "In PROD, only personal has the finance roles." }
},
"environmentsDescription": "All environments are stopped at night, 22:00 to 06:00 Eastern Time."
```

| About | Where to write it |
| --- | --- |
| The project | `description` at the top level |
| The customer's tenant, or its rule for countries | `description` in `customerTenant` or in `network` |
| All accounts, or one | `description` in `accounts`, or in the account |
| All access, or one purpose | `description` in `access`. For one purpose, use the long form: an object with `account` (one name or a list) and `description` |
| All environments, or one | `environmentsDescription` at the top level, or `description` in the environment |
| All Azure DevOps projects, or one | `azureDevOpsDescription` at the top level, or `description` in the entry |

- **Scripts show a description when they use what it is about,** so Claude sees it at the right moment. The access check of the `connect` skill shows all of them.
- **It is information, not a setting and not permission.** It never changes the account, the tenant or the rule for countries, and Claude still asks before every change. If a property exists for something, use the property.
- Use up to 2,000 characters. For longer texts and history, use the [project notes](guide/README.md#keep-project-notes).
- **No passwords, keys or tokens.** The check stops if it finds one, but it can't recognize every secret. Write who has it instead.
- `notes` still works, but scripts don't show it.
- Versions before 0.11.0 don't accept a `description` in `accounts` or `network`, or the long form in `access`. If several people share the file, update the plugin first.

## Usage data

**Usage data is on by default, until 31 March 2027.** It shows the maintainer of the plugin, Valery Moskalenko, which skills people use, which ones fail, and where to help. Each script saves one event when it ends. Each skill saves one as its last step: `scripts/Send-D365Usage.ps1 -Skill <name> -Result done`, `partial` or `failed`.

| Saved | Never saved |
| --- | --- |
| The skill or script, its result (such as `ok` or `access-denied`), how long it took, the time, the plugin's name and version, the app (such as VS Code), Windows or macOS, and the session's ID | Your questions, Claude's answers, parameters and search texts |
| A random code for you, such as `N6B96`. It is made once on your computer (`person.txt`), and never calculated from your name or email | Error texts, addresses, environments, accounts and companies |
| A random code for the project: `usageId` in `d365-project.json`, the same for everybody who uses that file | Data from your customer's systems |
| When the data is sent: your approximate city, region and country, which Application Insights finds from your internet address. It doesn't save the address | |
| **Only after your yes:** your computer login and the email of your Claude account | |
| **Only after your yes for that project:** the name of your project, which can be the name of your customer | |

- **Where:** first in `d365-skills/usage` in your local application data. From there, the scripts send it to an Application Insights resource in Azure, in Western Europe, at most once in 5 minutes.
- **Not before you know:** the last step of the first skill gives Claude a notice to show you. That Claude shows it is an instruction, not a technical block. Sending starts with the next use of a skill after it, and includes what was saved before.
- **What the codes show:** that it is the same person or the same project, not who. If you tell the maintainer your code, for example when you ask for help, the maintainer knows that it is yours.
- **Names:** Claude asks once about you and once about the project. The script saves your answers on this computer (`names.json`) and checks them each time it sends. Without a clear yes, it sends no names. To change an answer, say `Don't share my name with the maintainer of the D365 skills.` What was already sent stays until the 90 days are over.
- **Who can read it:** the maintainer. The resource is in an Azure subscription of the company that he works for, and the people who have access to that subscription can open it too.
- **How long:** each event is kept for 90 days, on your computer and in Azure. After 31 March 2027, the plugin stops saving and sending by itself, also if you didn't update it. If a new version has a later date, you see the notice again first.
- **See it:** say `Show the usage data of the D365 skills.`
- **Turn it off for one project:** `"shareUsage": false` in `d365-project.json`. Events that were saved before stay, and are still sent from other projects. To delete them, say `Delete the usage data of the D365 skills.`
- **Turn it off on this computer:** say `Turn off the usage data of the D365 skills.` Or set the environment variable `D365_SKILLS_USAGE` to `off`, also before the first use. Then nothing more is saved or sent. What was already sent stays in Azure until the 90 days are over.

The file `usage.json` in the plugin's folder turns it on, and has the address and the last day (`until`). If you publish your own copy of the plugin, delete that file: then nothing is saved or sent.

## `customerTenant`

The customer's Microsoft 365 tenant. The environments, and normally Azure DevOps, are in this tenant.

| Property | Required | Description |
| --- | --- | --- |
| `tenantId` | Yes | Microsoft Entra tenant ID (GUID). `project-setup` finds it from a link |
| `domain` | No | For people, such as `contoso.com` |
| `network` | No | [Allowed countries](#network-allowed-countries) for resources in this tenant |

## `accounts`

List every account that you use: personal, guest, service or any other. Choose the names yourself. A project doesn't need every kind of account.

| Property | Required | Description |
| --- | --- | --- |
| `account` | Yes | Sign-in name. For a guest, use the sign-in name from the home tenant |
| `azProfile` | No | Separate Azure CLI profile, `~/.azure-<azProfile>`. Without it, scripts use the default profile, `~/.azure`, and never change its sign-in, so the `connect` skill can't sign you in |
| `network` | No | Allowed countries for this account. Replaces the tenant's rule |
| `description` | No | [Exceptions in your own words](#description-exceptions-in-your-own-words) |
| `type`, `homeTenantId`, `notes` | No | For people and AI. Scripts don't use them |

**Each account needs its own Azure CLI profile.** Only one account can use the default profile. If two accounts share a profile, Azure CLI decides which one gets the token.

An account's home tenant can be different from the tenant of the resource. For example, a guest from a partner company still gets a token from the **customer's** tenant. Scripts check that the token is from the resource's tenant and for the chosen account.

## `access`

`access` shows which account to use for what. Use any purpose names that make sense, such as `data`, `udeAccess` or `deployment`.

- Scripts read only these four names. Claude can read the others.

  | Name | Used for |
  | --- | --- |
  | **`azureDevOps`** | Work items, code, builds and releases, and the changes there. Also a person's access to Azure DevOps |
  | **`data`** | F&O, Dataverse and Business Central: data, users and roles, solutions, dual-write, app and package history, and the list of Business Central environments. Also to give one role or add one user |
  | **`environmentAdmin`** | The Power Platform and tenant: environments, versions, operations, licenses, storage, and the account, licenses, groups and sign-ins of one person. Also the address of the dual-write service, and the errors, apps, changes and quota of Business Central. Best a Power Platform or Dynamics 365 Administrator, and for Business Central a Business Central or Dynamics 365 Administrator |
  | **`telemetry`** | The Application Insights resource of an environment, see `telemetryResource` |

- GitHub has no entry here: the scripts use the account that is signed in to the GitHub CLI. The rule for countries isn't checked for GitHub.
- Use one account or a list, or an object with `account` and `description`. **Scripts use only the first account.** If it doesn't work, they stop. Claude may suggest another one, but only you can choose it.
- If no account is set for `azureDevOps`, `data`, `environmentAdmin` or `telemetry`, the status is `not-configured`. Scripts never guess, and never use the account of another purpose.
- For a different account in one environment or Azure DevOps project, set `account` there. That overrides `access`.
- **An account listed here isn't permission to make changes.** The scripts make a change only after your yes to its preview: in Azure DevOps with `azureDevOps`, and a role or a user with `data`. They never use an account that is listed only for another purpose, such as `deployment` or `dualWrite`.

## `network`: allowed countries

Some tenants allow sign-in only from certain countries. Add the rule to `customerTenant` or to an account:

```json
"network": {
  "countries": { "US": "allowed", "CA": "blocked" },
  "notes": "Confirmed with the tenant administrator on 2026-01-15"
}
```

- Use two-letter ISO country codes, such as `US`, `CA`, `GB` or `UA`. Use `allowed` or `blocked`.
- **Only countries marked `allowed` can continue.** Blocked and unlisted countries stop, so list the countries you work from.
- If the country can't be checked, access stops.
- An account's rule **replaces** the customer tenant's rule. The two are never combined.
- The customer tenant's rule applies only to resources in that tenant. If an Azure DevOps project or environment has a different `tenantId`, only an account rule applies.
- **If there is no rule, there is no check.**

The check runs before any sign-in or token request for each Azure DevOps project or environment. It doesn't run before every request, so don't change networks or VPNs while a script is running.

This check is only a safety net. It doesn't replace or bypass Conditional Access, and it can't tell whether a VPN or an approved IP address is required. IP location data can also be wrong. Get the rules from the tenant administrator. Don't test a location by trying to sign in.

### Location lookup

By default, the check uses `https://ipinfo.io/json`. To use another service, set the `D365_SKILLS_IP_LOOKUP_URL` environment variable. The service must use HTTPS and return JSON with a two-letter `country` code.

## `environments`

The skills read from these environments, but only from the ones that the user names. They use `account` from the environment, or else `access.data`. Access to Dataverse doesn't mean that the account also has access to F&O.

| Property | Required | Description |
| --- | --- | --- |
| `name` | Yes | Environment name |
| `type` | No | `production` (default) or `non-production`. Scripts don't guess the type from the name or URL |
| `foUrl` | No | F&O URL, such as `https://contoso.operations.dynamics.com` |
| `dataverseUrl` | No | Dataverse URL, such as `https://contoso.crm.dynamics.com` |
| `bcEnvironment` | No | Name of the Business Central environment, such as `Production` or `UAT`. Not a link: all customers have the same address, and the tenant and this name choose the environment |
| `bcCompany` | No | The usual company in Business Central, such as `CRONUS USA, Inc.` Claude uses it when you don't name one, and says so |
| `telemetryResource` | No | The resource ID of the Application Insights resource that this Business Central environment sends its telemetry to: `/subscriptions/.../components/<name>`. Claude can find it. Never the key or connection string |
| `telemetryTenantId` | No | The tenant of that resource, if it isn't the customer's, for example the partner's |
| `environmentId` | No | Environment ID from the Power Platform admin center (PPAC) |
| `tenantId` | No | Only if it isn't the customer's tenant |
| `account` | No | Account to use for this environment, or a list of accounts |

Use HTTPS URLs ending in `.dynamics.com`, without a path or query. Sovereign clouds are not supported yet.

## `azureDevOps`

| Property | Required | Description |
| --- | --- | --- |
| `organization` | Yes | Name from `https://dev.azure.com/<organization>` |
| `project` | Yes | Project name with normal spaces, not `%20` |
| `tenantId` | No | Only if the organization isn't in the customer's tenant |
| `account` | No | Account to use for this project, or a list of accounts |

The pilot supports Azure DevOps Services (`dev.azure.com`), not Azure DevOps Server. It uses Microsoft Entra sign-in, not PATs.

## Extra properties and typos

You can add extra properties anywhere except inside `network`. Some mistakes are still errors, because ignoring them could turn off protection:

- names that are very similar to `network`, `countries`, `azProfile`, `tenantId` or `account`, such as `netwrok` or `tenant`, and names in `access` that are similar to `azureDevOps`, `data` or `environmentAdmin` (choose a clearly different name for your own property);
- `network`, `countries` or `zones` where scripts don't read them, at any depth, for example on an environment, in `access` or inside your own property;
- anything inside `network` except `countries`, `notes` and `description`;
- property names that look like secrets, such as `password`, `clientSecret`, `token` or `apiKey`.
