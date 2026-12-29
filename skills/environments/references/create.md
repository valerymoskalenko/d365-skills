# Create a UDE or USE

Read this before you write the draft file. The steps, the question and the rules are in [SKILL.md](../SKILL.md), which also has the full path of the scripts.

## Which kind

- **UDE:** a developer environment. A developer connects Visual Studio to it and deploys X++ code. One for each developer. It can't become a normal sandbox later.
- **USE:** a normal sandbox for tests, without developer tools.

If the user says "environment for a developer", "for X++", "instead of the VM" or "dev box", it's a UDE. "For testing", "UAT" or "demo" is a USE. If it isn't clear, ask.

## The draft file

| Property | What to write |
| --- | --- |
| `name` | 1 to 19 characters. People see it in the admin center. It can be changed later |
| `domain` | 1 to 19 small letters, digits or hyphens: the start of the address, such as `contoso-dev2`. **It can't be changed later** |
| `kind` | `UDE` or `USE` |
| `location` | Such as `unitedstates` or `europe`. Use the location of the environment that it will be copied from or compared with: a copy works only in the same region |
| `macroRegion` | Instead of `location`, only if the preview says that the tenant must choose one, such as `north-america`. The preview lists the possible ones |
| `demoData` | `true` or `false`. Always ask: an environment with demo data can't be emptied by the plugin |
| `template` | **A USE needs it, a UDE doesn't:** `D365_FinOps_Finance`, `D365_FinOps_SCM` or `D365_FinOps_ProjOps`. It works with both ways, so it is no reason to write `method`. Only Microsoft's request needs a template for a UDE too. It must fit the [license of the customer](https://learn.microsoft.com/power-platform/admin/unified-experience/tutorial-deploy-new-environment-with-erp-template#knowing-which-template-to-provision) |
| `language`, `currency` | `1033` and `USD`, for example. Without them, d365bap.tools takes the defaults of the tenant, and the preview shows them. Microsoft's request needs both. They can't be changed later |
| `version` | Such as `10.0.49`, only with d365bap.tools. Without it, the newest. If the version isn't offered, the creation stops halfway, so leave it out if nobody needs it. A copy brings the version of its source anyway |
| `securityGroupId` | The object ID of a group in Microsoft Entra. Without it, no group limits who can be added |
| `method` | Leave it out. `Microsoft` only if d365bap.tools can't be used, see below |

The same settings as an existing environment: read it with `Get-D365EnvironmentDetail.ps1`, and take over the location or region, the security group and the kind. Ask for the rest.

## The two ways

| | d365bap.tools (normal) | Microsoft's request |
| --- | --- | --- |
| How | [New-UnifiedEnvironmentV2](https://github.com/d365collaborative/d365bap.tools) in its own process, with the sign-in of the project. The plugin checks the tenant and the account of the module's own token first | [One documented request](https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environment-provisioning/provision-new-environment) |
| Needs | PowerShell 7.6 and d365bap.tools 0.5.45 | Nothing more |
| This computer | Must stay on, awake and connected until F&O is being installed | Can be switched off |
| Tenant with a macro region | Not possible | The plugin chooses it by itself |
| F&O version | Can be chosen | The newest |

**After `not-installed` or `wrong-identity` from d365bap.tools,** tell the user the reason and both choices: install the module or sign in with the `connect` skill, or `"method":"Microsoft"`. Don't switch by yourself.

`wrong-identity` often comes from an account without its own `azProfile`: the default Azure CLI sign-in belongs to whoever signed in last. `project-setup` can add a profile.

## Progress

`State` in the answer of `-Run`:

| State | What to do |
| --- | --- |
| `working` | Say what runs. Read it again in 15 to 30 minutes, if the user wants that |
| `ready` | F&O is installed. Offer the next steps below |
| `stopped` | The process of d365bap.tools is gone, for example because the computer was switched off, and F&O isn't being installed. `Note` has the draft for `environmentContinue`. It is a change of its own: preview, question, start |
| `failed` | Show the error. Never start again by yourself. After a failed creation, Microsoft removes the environment, and the name can be blocked for about an hour |
| `not-visible` | The environment isn't in the list. In the first minutes, that is normal |
| `not-known` | A part wasn't read. Say which one |

An installed app alone doesn't mean "ready", and neither does an environment with the state `Ready`: the script looks at both and at the running operations.

## When it is ready

Each of these is separate, and only if the user wants it:

1. Add it to `d365-project.json` with `project-setup`: name, `non-production`, both addresses and the ID.
2. Give people access with `access-check`: one role or user at a time. A developer needs System Administrator in Dataverse of their own UDE, to deploy from Visual Studio.
   **A guest** (an account of another organization, such as a consultant's) needs two more things, so ask if the developer is one:
   - A new environment [doesn't let guests use Dataverse](https://learn.microsoft.com/power-platform/admin/security/guest-access), and Visual Studio connects through Dataverse. So the role alone isn't enough. The plugin doesn't change this setting. An administrator decides, because it then counts for all guests of this environment: Power Platform admin center, Security, Identity and access, Guest access, the environment, **Off**, Save. `access-check` shows the present state.
   - In Visual Studio: Tools, Options, Power Platform Tools, [Skip Discovery when connecting to Dataverse](https://learn.microsoft.com/power-platform/developer/unified-experience/finance-operations-install-config-tools). Then clear all the boxes in the sign-in window, and enter the Dataverse address of the environment.
3. A copy of another environment into it: the user does it in the admin center. Read [before-a-copy.md](before-a-copy.md) first.
