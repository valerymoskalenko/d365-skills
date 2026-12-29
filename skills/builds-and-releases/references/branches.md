# Azure DevOps: pull requests and branches

Run the scripts with the full path in SKILL.md.

## Pull requests

- `Get-AdoPullRequest.ps1` lists the active pull requests. `-State completed`, `-TargetBranch main`, `-Repository <name>` and `-Top` narrow the list.
- With `-PullRequestId 35`, `Blockers` has what blocks completion: a draft, merge conflicts, a required reviewer who hasn't approved, a vote against it, and each required policy that isn't fulfilled. The rows are the reviewers and the policies.
- **The policies come from a preview API of Azure DevOps.** `PoliciesRead` is `yes`, `in part`, `0 evaluations` or `not read`.
- A failed build policy names its build ID: read it with `Get-AdoRun.ps1 -BuildId <id> -Errors`.

## What is in one branch and not in another

`Get-AdoBranchDifference.ps1 -Source main -Target release/2026.1`: each row is a commit or a completed pull request of the source whose **commit ID** is not in the target. That doesn't prove that the change isn't there. `Finding` says whether a commit with the same title is only in the target.

- For "same title found there", say that the change is probably there under another ID. If it matters, compare the two commits.
- Microsoft doesn't document which side this comparison returns. The script checks the answer against the newest commit of each branch.
- With several Git repositories, add `-Repository <name>`. `-Top` shows more commits (up to 200).
- For TFVC, branches are folders: this script reads Git only.
