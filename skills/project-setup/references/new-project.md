# Set up a new project

Read this for a new project folder, for steps 3 to 8 when an account or environment is added, and for step 11, 12 or 13 after an update. The rules in [SKILL.md](../SKILL.md) apply. SKILL.md says what `<scripts folder>` is.

**Programs first.** If you didn't come from `connect`, first do step 1 of "Start here" in the `connect` skill. An installation needs a restart, and a new session doesn't know the links from this chat.

1. **Read what's already there:** `d365-project.json`, the README (often with an **Environments** table), `PROJECT-NOTES.md` and other project notes. Don't open files that may contain secrets, such as files with `PAT`, `password`, `secret` or `token` in their names. Values from notes are suggestions until the user confirms them.

2. **Ask only for what's missing,** in one message and without buttons, because the answers are links and an address. Don't ask whether this is a Dynamics 365 project:
   - a link to the project in Azure DevOps;
   - a link to one environment, copied from the browser (F&O, Dataverse or Business Central);
   - the email address they use to open these links. If they use different addresses, ask which one is for which link.

   If the user doesn't have one of the links, continue with the other. Azure DevOps reports need the Azure DevOps link.

3. **Find the technical details.** This doesn't sign in:

   ```powershell
   & "<scripts folder>/Get-D365OnboardingInfo.ps1" -Link "<link 1>","<link 2>" -Email "<email>" | Format-List
   ```

   If the links use different email addresses, run the command once for each address. If only the Bash tool is available, use `-File`, not `-Command`, and give the links as one value with commas: `pwsh -NoProfile -File "<scripts folder>/Get-D365OnboardingInfo.ps1" -Link '<link 1>,<link 2>' -Email '<email>'`. If `pwsh` isn't found, follow "Install the tools" in the `connect` skill, unless the user already chose "Not now".

   - `TenantId` is the tenant of the **link**. Use the environment's tenant as `customerTenant`. **Never use the email's tenant for this:** for a guest, it's the home tenant, not the customer's.
   - If Azure DevOps is in another tenant, ask whether that's expected. If it is, add that `tenantId` to the `azureDevOps` entry. Do the same for an environment in another tenant.
   - If there's no environment link, ask whether Azure DevOps is in the customer's tenant before you use its tenant as `customerTenant`.
   - `AccountType` is only a hint. `member` can be a personal or service account, so ask if it matters. `guest` means the email's home tenant is different. `unknown` means that the tenant of the link or the email wasn't found, so ask the user. Save `EmailTenantId` as `homeTenantId` for guests.
   - **Business Central:** all customers have the same address, `https://businesscentral.dynamics.com/`, so the link must name the tenant and the environment: `.../<tenant ID or domain>/<environment>?company=...`. If `Note` says that something is missing, ask for the customer's domain, such as `contoso.com`, and for the environment name, and run the script again with a link that you put together. Save `BcEnvironment` as `bcEnvironment`, and `BcCompany` as `bcCompany` if the user works mostly in that company. Never use the user's own tenant for a customer's environment.
   - If the script can't find the tenant, or can't read the link, ask the user to check the link. Don't invent a value.

4. **Accounts:** give each account a short, clear name, such as `personal`, `guest` or `service`. Each account needs its own `azProfile`, such as `contoso` or `contoso-service`. Only one account can use the default Azure CLI profile, by leaving out `azProfile`. Before you suggest a new profile name, check that the folder `~/.azure-<name>` doesn't exist, so that it doesn't belong to another project. Use an existing profile only if the user confirms that it's for this account.

5. **Access:** set `access.azureDevOps` to the account used for Azure DevOps. Scripts also read `access.data` (reading F&O, Dataverse and Business Central) and `access.environmentAdmin` (an administrator: the list of environments, and the errors, apps and changes of a Business Central environment) and `access.telemetry` (reading `telemetryResource`, the Application Insights resource of an environment. Never save its key or connection string). If the user mentions other uses, add them with clear names, such as `udeAccess`, `deployment` or `dualWrite`. Use a list when several accounts work. Scripts use only the first one, so put the preferred account first.

6. **Environments:** ask whether each one is production. Don't decide from its type in the admin center or LCS: a live production environment can have the Sandbox type. If the user doesn't know, leave out `type`, so it counts as production. For Business Central, after the sign-in, compare the answer with `Get-BcEnvironment.ps1` (see `environments`): there, `production` is always a production environment.

7. **Don't ask a new user about countries.** Add a rule only if the user or a reliable project record gives one. If a sign-in is blocked because of location, suggest adding a rule, but don't guess which countries are allowed. If the user says "only the US", use `{ "countries": { "US": "allowed" } }`. Unlisted countries are always stopped. If only one account has the rule, put it on that account. Remember that it replaces the tenant's rule.

8. **Exceptions:** if the user mentions something that doesn't fit the properties, such as "this account works only with the VPN" or "UAT is refreshed every Monday", save it as a `description` next to what it is about: in `customerTenant`, `network`, one account, one environment or one Azure DevOps entry. For all of them, use `description` in `accounts` or `access`, `environmentsDescription` or `azureDevOpsDescription`. For one purpose, write `"data": { "account": "personal", "description": "..." }`.
   - Write clear, simple English, also if the user speaks another language: other people and other sessions read it. Only what the user said, with a date if it can change. No secrets.
   - Don't use it for what a property can say, such as allowed countries. A description never replaces a rule, chooses an account or gives permission. If it disagrees with a property, ask.
   - Don't ask for exceptions one by one. One question is enough: "Is there anything unusual about these accounts or environments?"

   Also add `"usageId"`, a random code for the project in the [usage data](../../../docs/configuration.md#usage-data), if it isn't there yet. Take it from `& "<scripts folder>/Send-D365Usage.ps1" -NewCode`. Never make it from the name of the project or the customer. Leave it out if the plugin's folder has no `usage.json`, or if the user turned usage data off.

9. **Show a short summary in everyday words and ask the user to confirm it.** For example: "Contoso. Azure DevOps: project D365 Implementation, as a guest with you@partner.example. Environment: UAT, not production." Mention anything that's missing or different from the README.

10. **Keep the file out of the client's repository** before you save it: see that section in SKILL.md, with `d365-project.json` as `<file>`.

11. **Save and check the file** with PowerShell 7:

    ```powershell
    Import-Module "<scripts folder>/D365Skills.psm1" -Force
    Get-D365ProjectConfig -Path "<project folder>" | Select-Object Name, Active, ExtraKeys, Descriptions, Path
    ```

    `ExtraKeys` are properties that scripts don't use. That's fine for notes and extra purposes. Check the list for typos, and fix anything that scripts should use.

12. **Finish with "Check access" in the `connect` skill,** not with its tools or this setup again. If there's no Azure DevOps project, skip the access check, because there's nothing to check. Otherwise, offer to check access, and to help with the sign-in if needed. Then tell the user, in everyday words, what works and what's still missing. If there's an Azure DevOps project, suggest a first question, such as "What changed in this project this week?" You can also offer once to create project notes ([notes.md](notes.md)).

13. **Offer once to help Claude choose the right skill.** With many installed skills, Claude may not see the descriptions of some of them. Explain that this adds a short list of skills to `CLAUDE.local.md` in the project folder. If the user agrees:
    - First do step 10 for `CLAUDE.local.md`. If Git already tracks it, stop. If the project folder itself is mapped to TFVC, don't create or change this file.
    - Get the text: `& '<scripts folder>/Get-ProjectInstructions.ps1'` in PowerShell, or `pwsh -NoProfile -File '<scripts folder>/Get-ProjectInstructions.ps1'` in Bash. It lists this plugin's skills with this plugin's name. If `Status` isn't `ok`, stop and show the `Note`. The text is everything after the line `Text (everything below this line):`. If `pwsh` isn't found, follow "Install the tools" in the `connect` skill.
    - Add the whole text to `CLAUDE.local.md`. If the file doesn't exist, create it. If it already has the start and end markers once each, in this order, replace only the part from the start marker to the end marker. If the markers are incomplete or repeated, stop and ask. Keep all other text, and never change `CLAUDE.md`.
    - Read the file again to check it. Tell the user that it works in new sessions.
