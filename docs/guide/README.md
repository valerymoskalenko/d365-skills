# User guide

**First install the plugin and connect a project.** Choose the guide for the app that you use:

| You use | Guide |
| --- | --- |
| The Claude desktop app. Choose this one if you aren't sure | **[Claude desktop app](claude-desktop.md)** |
| VS Code or a terminal | **[VS Code](vs-code.md)** |

The rest of this page is the same for both apps. It shows what you can ask.

## Use the plugin

This guide is for people who work on Dynamics 365 projects (F&O, Dataverse and Business Central today). You don't need technical knowledge. It shows how to work with several projects, ask about Azure DevOps (ADO), keep project notes, look up data in F&O, Dataverse and Business Central, look for the cause of a problem, and check builds, code, access and environments.

**You don't need to remember skill names.** Ask in your own words, and mention ADO when your question is about Azure DevOps. Contoso and Fabrikam are made-up examples: use your own project names. Some names in the pictures are hidden.

This version mostly **reads**. It doesn't change data or settings in F&O, Dataverse or Business Central. When you ask, it can change files on your computer, such as the project setup and notes, and it can make these changes, one at a time:

- in Azure DevOps: create a work item, add a comment, change a state, create or update a pull request, start a run, or create a release;
- in Dataverse and F&O: give one person one security role, or add one user;
- in the Power Platform: create one F&O developer environment (UDE) or sandbox (USE).

**Claude shows a preview and asks you before each of these changes, every time,** also if you wrote "don't ask me". Read the preview first: the plugin can't delete a work item, pull request or release, or take a role back.

- [Work with several projects](#work-with-several-projects)
- [Find and read work items](#find-and-read-work-items)
- [Keep project notes](#keep-project-notes)
- [Look up data in F&O, Dataverse and Business Central](#look-up-data-in-fo-dataverse-and-business-central)
- [Find the cause of a problem](#find-the-cause-of-a-problem)
- [Builds, releases and code](#builds-releases-and-code)
- [Check or give access](#check-or-give-access)
- [Environments and dual-write](#environments-and-dual-write)
- [If something doesn't work](#if-something-doesnt-work)
- [Protect client data](#protect-client-data)

## Work with several projects

| You want to | Open |
| --- | --- |
| Set up one project, check its access, or find and read its work items | The project folder, for example `C:\CodeRepo\Contoso` |
| Compare changes or open items in several projects | The main folder, for example `C:\CodeRepo` |

When you open another folder, start a new Claude Code session. If VS Code or Claude Code asks, check that you trust it.

### See which projects are connected

Open the main folder and send:

```text
Which projects in this folder are set up? Only list them. Don't connect to ADO.
```

The list includes projects that have their own setup file. It doesn't show whether you are signed in.

### Ask about several projects

**Name the projects**, so that Claude doesn't read others:

```text
What changed in ADO in Contoso and Fabrikam in the last 30 days?
```

You can use the folder name or the name from the project setup. Then ask for details in the same session:

```text
Show the open bugs in Contoso that haven't changed for more than 90 days.
```

To include all active projects, send:

```text
What changed in ADO in all my active projects this week?
```

**Before you ask about all projects,** check that your current location is right for every one of them. The plugin checks your country only for projects and accounts that have a country rule. If projects need different countries or VPNs, ask about them separately, and don't change the VPN while Claude is working.

### Check whether the answer is complete

The answer shows the period and the status of each project:

- **`ok`:** the report is complete. It doesn't include some things, such as deleted items and test items. The answer lists them.
- **`incomplete`:** some information is missing, and the numbers can be too low.
- **Any other status:** usually, the project wasn't read. **This doesn't mean that nothing changed.** Ask Claude why. `duplicate` means that the same Azure DevOps project is already in the report under another folder.

### Use different accounts

Each project can use a different account, and one project can have several. The plugin never switches accounts by itself. If one doesn't work, Claude tells you, and you decide what to do. To change the account, open the project folder and send:

```text
Use my guest account for ADO in this project.
```

If Claude needs the email address, it asks for it. Check the summary before you confirm, and then check your access again.

### Pause a project

When you don't need a project in reports about all your projects, open its folder and send:

```text
Pause this project.
```

Confirm the change. Your files and sign-in stay as they are, and you can still ask about the project by name. To include it in these reports again, send `Make this project active again.`

## Find and read work items

Open the **project folder** and start a new session, so that Claude searches only this project:

```text
Check ADO: has a batch error been reported before?
```

If you have the exact error text, or the name of the batch job, add it to your question. The answer will be faster and more useful.

Claude reads up to 5 of the most relevant work items and tells you how many matches it found. The other matches aren't read, so they can still include your problem. If the answer isn't there, send more details or ask for a complete check, which can take a few minutes:

```text
Check all the other matches too.
```

A match doesn't prove that it's the same problem, so read the work item before you decide. If Claude says that the search was incomplete, matching items may be missing.

To read one of them, replace `123` with its number:

```text
Show me the full description and all comments of ADO work item 123.
```

You can also paste a link to the work item. Claude can't read the content of attachments or pictures, so open them in Azure DevOps.

You can also ask Claude to create a work item, add a comment or close an item. Claude shows what it will write and asks you every time. Check the work item, the account and the text before you choose Yes. Claude can't assign a work item or delete it.

## Keep project notes

Keep what you know about a project in one file: environments, contacts, history, decisions and questions. This also works for projects without Azure DevOps. Open the **project folder** and send:

```text
Create project notes for this project.
```

- If the folder already has a README, Claude may ask whether to use it. **If you aren't sure, choose a separate file.**
- If a README in the client's repository already describes the project well, Claude uses it as a source and doesn't copy it. Use the notes only for internal information, such as history and open questions. You can ask about the project even without notes.
- Claude never adds notes to files in a client's repository. If it asks whether the folder is connected (mapped) to TFVC and you don't know, say so. Claude then won't create the notes there.
- Check the summary, and confirm it only if it's correct.

Later, tell Claude what to save. Say where the information comes from and its date:

```text
Add this to the project notes: UAT will be updated on January 20, 2027. Source: email from Alex, January 15, 2027.
```

To use the notes, ask:

```text
What do we know about this project, and what still needs checking?
```

Notes can be out of date, so check important facts again. **Don't save passwords, codes, or links that work without a sign-in.** Claude checks the notes for common types of secrets, but it can miss some. The notes can also contain client and personal data, so don't send the file to anyone without permission.

## Look up data in F&O, Dataverse and Business Central

Claude can find records in one environment. It only reads them. It sees only what your account can see there. This is new, so compare the first results with what you see in the system. The first F&O question can take a minute or two.

Use the names that you are used to: Finance, Supply Chain, F&O, FSCM or AX, Business Central, BC or NAV, Dataverse or CRM. Say which **environment** to use. For F&O and Business Central, also say which **company**. For example:

```text
Find customer US-001 in UAT, company USMF. Show the name, group and currency.
```

```text
How many active accounts are in Dataverse in UAT?
```

```text
Compare customer US-001 in F&O and Dataverse in UAT, company USMF.
```

```text
What is in the Dataverse solution contoso_core in UAT?
```

For Business Central:

```text
Which companies are in BC UAT?
```

```text
Show the customers with an overdue balance in BC UAT, company CRONUS USA, Inc.
```

```text
Which jobs in the job queue have an error in BC UAT, company CRONUS USA, Inc.?
```

```text
Which errors did users get in BC UAT today between 2 and 3 PM, Toronto time?
```

The last question needs an administrator account for Business Central. The answer doesn't say which user had the error.

If the environment sends its telemetry to Application Insights, Claude can also look back up to 90 days:

```text
Find the telemetry of BC UAT and save it in the project.
```

```text
What was slow in BC UAT last week?
```

- **You don't need to know table or entity names.** Claude finds them. If there are several, it says which one it used.
- **Check the environment and company in the answer.** Claude reads production only if you ask for it.
- **"No rows" doesn't prove that a record doesn't exist.** Your account might not be allowed to see it, or it might be in another company.
- **If there are more rows**, the answer shows only a part. Ask for the total number, or add more details to your question. For Dataverse, "or more" means that the total isn't exact.
- **For a list**, ask Claude to save it in a file. The file contains client data and is in JSON format, which Excel doesn't open directly as a table.

If Claude says that no account is set for data, send this with your email address:

```text
Use alex@contoso.com to read data in this project.
```

## Find the cause of a problem

Open the project folder. Paste a screenshot or the full error text, and say what you were doing. For example:

```text
What's wrong here? I was posting a vendor invoice in UAT, company USMF.
```

```text
This customer isn't in Dataverse, but it's in F&O. Why? Customer US-001 in UAT, company USMF.
```

Claude can check work items, project notes, code in the project folder, data and Microsoft documentation. **It only looks for the cause, and doesn't fix anything.**

- **Check how sure it is.** `Confirmed` means that there's direct evidence for this case. `Likely` means that something hasn't been checked. `Possible` is only an idea: an earlier bug with the same message can have another cause.
- **Read "Not known or not checked".** Claude may not have access to a system, or know which version is deployed.
- **Don't repeat the action that failed in production** only to test an idea. It can change data.
- **Paste important codes and IDs as text.** In a screenshot, some letters look the same.
- **Hide personal data and passwords in screenshots, but not the environment address.** Claude uses it to check that the screenshot is from this project.

You can also ask for text that you can copy into a bug:

```text
Draft a bug for this problem. Mark anything that isn't confirmed.
```

## Builds, releases and code

These questions are for Azure DevOps. The first two also work for Business Central projects on GitHub that use AL-Go. Open the project folder:

```text
Why did the last build fail?
```

```text
What was deployed to UAT, and when?
```

```text
Why can't pull request 35 be completed?
```

- **A green build or deployment doesn't prove that the environment has the new version.** Check the environment too, for example with `Which version is UAT on?`
- **For GitHub,** the plugin uses the GitHub CLI. If it's missing, send `connect`. Sign in to GitHub yourself: Claude gives you the command.

If the F&O code is in TFVC, you can also ask about the code itself:

```text
What isn't merged from DEV to MAIN yet?
```

```text
Prepare my check-in.
```

You make the check-in and the merge yourself, in Visual Studio. The list of what isn't merged is an estimate. Before you decide about a release, compare it with the list in Visual Studio.

### Create a pull request, start a run or create a release

This works only in Azure DevOps:

```text
Create a draft pull request from feature/posting-fix to main.
```

```text
Start the build Contoso-CI on main.
```

**Before you choose Yes, check the branch, the build, and which environments it deploys to.** A run or a release can start other deployments by itself. The preview shows what Claude found, and `NotRead` names what it couldn't check. Claude recognizes production only by its name. It never approves anything, and it can't stop a run that has started.

## Check or give access

When a colleague can't open an environment, an app or Azure DevOps, ask with the person's email address:

```text
Why can't alex@contoso.com get into UAT?
```

Claude checks the account, sign-ins, license, security group, user and roles, in this order. It names the first thing that is missing, and who can fix it. **"Nothing is missing" doesn't mean that the person has access:** Claude doesn't see everything, and says what it couldn't read. Many of these checks need an administrator account.

You can also ask Claude to give **one** security role, or to add **one** user, in Dataverse or F&O:

```text
Give megan@contoso.com the role Salesperson in Dataverse in UAT.
```

- **Check the person, the role and the environment before you choose Yes.** The plugin can't take a role back. An administrator has to do it by hand.
- Several roles are several changes. Claude asks for each one.
- For F&O, Microsoft doesn't document the requests that the plugin uses. Claude says so. Check the result in F&O.
- Claude never gives licenses, changes security groups or removes access. It tells you where an administrator does that.

These results are personal data. Don't share more than the question needs.

## Environments and dual-write

```text
Which environments do we have?
```

```text
Which version is UAT on, and is an update running?
```

```text
What is different between UAT and PROD?
```

```text
Can we copy PROD to UAT? What should we check first?
```

For a copy, Claude only checks. **You copy an environment yourself,** in the Power Platform admin center. A copy overwrites everything in the target, and that can't be undone. Many of these questions need a Power Platform administrator.

```text
Which dual-write maps are stopped in UAT?
```

```text
Back up the dual-write maps of UAT.
```

A stopped map can be a decision of the project, so ask before you start it. Claude doesn't start, stop or change maps, and it can't put a backup back. A backup of many maps can take 20 minutes or more.

## If something doesn't work

For problems with the installation, see the guide for the [Claude desktop app](claude-desktop.md#7-if-something-doesnt-work) or for [VS Code](vs-code.md#8-if-something-doesnt-work).

| Problem | What to do |
| --- | --- |
| Claude uses another skill or tool | If you have many skills, Claude may not see all their descriptions. Open the project folder, send `Help Claude choose the right skill in this project.`, confirm the change and start a new session. Or type `/d365-skills`, choose a skill, and then add your question. The [README](../../README.md#skills) says what each skill does |
| Claude Code asks whether Claude may read a file in the plugin's folder | Some instructions of a skill are in separate files. Check that the path is in the plugin's folder, in `skills` and `references`, and allow it. Without the file, Claude knows less about the results |
| `not-configured` (ADO) or `config-error` | Open the project folder and send `Check the setup of this project.` |
| `sign-in-required` (ADO) | Check that you are in an allowed country, then send `Help me sign in to ADO for this project.` |
| `wrong-identity` | Check which account you should use, then tell Claude. Don't change the account just to make the check pass |
| `network-rule` | Your country isn't allowed or couldn't be checked. Don't try to sign in. Follow the client's access rules |
| `access-denied` or `not-found` (ADO) | Check the project name and account. If they are right, ask the Azure DevOps administrator for access |
| `sign-in-required` (F&O, Dataverse or Business Central) | Check that you are in an allowed country, then send `Help me sign in to read data in <environment>.` If it still doesn't work in F&O or Business Central, check that your account is a user there |
| `access-denied` or `not-found` (F&O, Dataverse or Business Central) | Ask Claude which environment, account and entity it used. If they are right, ask the administrator for access. Access to Dataverse doesn't include F&O |
| `sign-in-required` (GitHub) | Sign in to the GitHub CLI yourself, in a terminal, with the account for this customer. Claude gives you the command |
| `unknown` after a change | It isn't clear whether the change was made. **Don't ask for it again.** Ask Claude to check first |
| `failed` or `incomplete` | Ask Claude why, and what wasn't read. Don't treat the result as complete |

If you ask someone for help, send the status and the error text. **First remove passwords, codes, tokens and client data.**

**If the plugin itself is wrong, or you miss something,** tell Claude in the same session:

```text
Report a problem with this skill.
```

Claude writes a short text without client data and shows it to you. **Read it and look for names of clients and people**, because Claude can miss some. Then open the link, check the form and submit it. You need a GitHub account that can open the repository. Nothing is sent before you submit.

## Protect client data

- **Reports about several projects are internal.** Don't send them to a client. Ask for a separate report about only that client's project.
- **Usage data:** the plugin tells its maintainer which skills you use, with random codes for you and the project. It sends your login, your email and the project's name only after your yes. If a client doesn't allow that, send `Turn off the usage data of the D365 skills.` [Details](../configuration.md#usage-data).
- **Delete old files:** reports, search results and work items stay on your computer. On Windows, press `Win+R`, enter `%LOCALAPPDATA%\d365-skills` and delete the files in `reports`, `work-items`, `ado-drafts`, `access-drafts` and `data` that you no longer need. `data` also has the backups of dual-write maps (`dual-write`) and the copies of TFVC code (`tfvc`). On macOS, the folder is `~/Library/Application Support/d365-skills`.
- **Be careful with screenshots:** they can show clients, people, work items and links. Before you share one, crop it or cover this information with a solid color. Don't use blur, because blurred text can sometimes be recovered.
