# Azure DevOps: runs, errors and builds

Run the scripts with the full path in SKILL.md.

## Find a build

- `Get-AdoPipeline.ps1 -Builds` lists recent builds, newest first. `-DefinitionId`, `-Name`, `-Failed` and `-Top` (up to 50) narrow the list. YAML runs are in it too.
- **`-Builds -Name '<part of the pipeline name>'`** reads the builds of every pipeline whose name has this text, and `Note` names them. If several match, `-Top` counts their builds together: say which pipelines the rows are from (`Pipeline`), or read one with `-DefinitionId`.

## One run

`Get-AdoRun.ps1 -BuildId <id>` shows the pipeline, branch, commit, parameters, and a row for each stage and job with state, result, times, errors and warnings. Tasks are listed only if they failed, run now or have a message.

- `WaitsFor` names each approval with its approvers, and each check that isn't finished. Microsoft doesn't document the kinds of checks in a timeline, so a check is named only by what the timeline has.
- **Wait for a run:** add `-WaitSeconds 480`, with the tool timeout of 10 minutes. The script stops when the run is finished, when the time is over, or at once when it waits for an approval. If `Finished` is `no`, run the same command again, or run it in the background. If the run waits for a person, tell the user who must approve.

## Why a build failed

The timeline of a failed build often says only "Check the build log file". `Get-AdoRun.ps1 -BuildId <id> -Errors` reads the log of each failed task and returns the error lines: X++ compiler errors, errors such as `error AL0132`, MSBuild, npm, Git and the agent's own. The same error is shown once, with its count, line number and a few lines around it.

- `Kind = Log` rows say how much of each log was read. `in part`: only the last 20,000 lines were read. If no clear error is shown, run again with a larger `-MaxLogLines` (up to 200,000). Only the first 3 failed tasks are read.
- The most useful error comes first: errors of a compiler, then other error lines, then the messages of the timeline.
- `FailedRunsInARow`, `FirstFailedRun` and `LastGoodRun` are about the same pipeline and branch. `Kind = Change` rows are the commits or changesets between the last good run and the first failed run. Run `-Errors` for the first failed run too, to compare the errors.
- `VersionsInLog` has package versions that the log names, for example of the F&O platform.

**A run without a timeline** failed before it started, or hasn't started. `Get-AdoPipeline.ps1 -BuildId <id>` then shows what Azure DevOps found when it checked the build ("Check before the build started"). For every other failed build, `Get-AdoRun.ps1 -Errors` shows more: `Get-AdoPipeline.ps1` reads only the messages of the timeline, not the log.
