# GitHub: AL-Go for Business Central

Run the scripts with the full path in SKILL.md. A report can need more than 50 small requests. The account must be able to read the repository. Listing secrets and variables needs a collaborator. For `-Show Deployments`, `-Top` is the number of runs of each workflow (default 5).

## Why a run failed

`Job` rows show the failed job, step and runner. `Error` rows show the errors from the log or GitHub's own notes on the job:

- **AL compiler** (`AL0118`) and **code analyzer** (`AA`, `AS`, `AW`, `PTE`, `LC`): show the code, file, line and message. `Warning` rows appear only when the log has no real error, because `failOn` can make a build fail on warnings.
- **missing secret**, **sign-in to Business Central or Azure**: continue with `-Show Secrets`. A secret with the right name can still have an expired value: device-code sign-ins of AL-Go end after some time.
- **runner**: no runner took the job, or the runner can't do the work. Compare `RunnerLabels` with the settings.

## Deployments

`Outcome` is what the log of the deployment job shows, not the color of the run:

| Outcome | Meaning |
| --- | --- |
| `published` | The log confirms at least one app. `Apps` has the result of each one, and the version is in its name |
| `green, but nothing was deployed` | The run succeeded, but installed nothing. `Evidence` says why: usually AL-Go found no authentication secret for this environment (CI/CD then only writes a notice) |
| `already installed` | Nothing new: this or a newer version was there |
| `skipped` | No deployment job ran, for example because the build failed or the branch isn't allowed |
| `not known` | The job is green, but the log doesn't confirm any app, or the project has its own deployment script. Check the installed version |
| `not read` | The log couldn't be read. GitHub deletes old logs |
| `failed`, `not finished` | A waiting job can need an approval |

The texts in the log can change with a new version of AL-Go. Then `not known` is possible.

**What is really installed** comes from Business Central, not from GitHub: read it with `Get-BcDiagnostic.ps1 -Show Apps`, as in "Run" in SKILL.md. `Release` rows show the versions that were released on GitHub. A release alone isn't a deployment.

## Secrets

AL-Go looks for the sign-in of an environment in this order: `<name>-AuthContext` (only possible in an Azure Key Vault), `<name>_AuthContext`, `AuthContext` ([Microsoft](https://github.com/microsoft/AL-Go/blob/main/Scenarios/secrets.md)). `<name>` is the **first word of the environment's name in GitHub**, not its name in Business Central (`EnvironmentName` in the settings). Capital letters don't matter.

| State | Meaning |
| --- | --- |
| `found` | The name exists where the job can read it. Its value isn't checked |
| `named differently` | A secret with a similar name exists. Show both names |
| `missing` | All lists were read, and it isn't there |
| `only the general one` | The environment uses the shared `AUTHCONTEXT`. With several customers or tenants, check that this is intended |
| `not in GitHub` | It can be in an Azure Key Vault, which isn't read |
| `not read` | The account can't list these secrets. Somebody with more rights on the repository can look under **Settings > Secrets and variables > Actions** |

Describe a change with the exact name, and let the user do it.

## Settings

`Finding` rows are settings that don't fit together. Not every finding is a mistake: say what follows from it, and ask. Settings are read from the default branch only. The report names what it doesn't evaluate, such as `ConditionalSettings`.
