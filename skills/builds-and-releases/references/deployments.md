# Azure DevOps: what deploys where

Run the scripts with the full path in SKILL.md.

`Get-AdoDeploymentMap.ps1` has rows by `Kind`:

| Kind | What it shows |
| --- | --- |
| `Release` | What creates a release, and its schedule |
| `Source` | Which build feeds it |
| `Stage` | When it starts, its schedule, approvers, disabled tasks, the newest deployment and the newest one that succeeded, each with the release ID, the build and its branch |
| `Build` | The triggers and schedules of the build |
| `Environment` | An environment of YAML pipelines, with its checks and newest deployment |

- **The tasks, not the name:** a stage named after four environments deploys to one if the other tasks are in `DisabledTasks`.
- **A green deployment can mean only that the package was accepted.** Say that the environment itself must be checked.
- A schedule shows its own time zone. All other times are UTC.
- A YAML pipeline keeps triggers and schedules in its YAML file, which isn't read: `Latest` shows why the last runs started.
- Without `-ReleaseDefinitionId`, only the first 5 release pipelines are read with details. `-Name` shows only release pipelines and environments with this text in their name, and `-MaxDetails` (up to 20) reads more of them. The checks of an environment come from a preview API; checks on service connections or agent pools aren't read.
- Microsoft documents only the kind of a trigger, not its branches or schedule. Say so if a value looks wrong; `not decoded` and `not in the answer` mean that it isn't known.

## Classic releases, with `Get-AdoPipeline.ps1`

YAML pipelines appear as builds, not here.

- `-Releases` lists the classic release pipelines: which builds feed each one, and its stages with their IDs.
- `-ReleaseDefinitionId 5 -Top 20` lists the latest attempt of each deployment, newest first, with stage, status, release ID, build version and who started it. A stage that isn't listed may have older deployments.
- `-ReleaseId 123` shows the status of each stage, and the tasks and jobs that failed or approvals that were rejected, with their messages. The logs of a classic release aren't read: give the user the release to open.
