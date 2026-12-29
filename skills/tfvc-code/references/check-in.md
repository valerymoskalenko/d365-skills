# Prepare a check-in

The user checks in, in Visual Studio. This skill gives them everything for it, and changes nothing.

1. Compare the local folder with the latest version on the server (`-LocalFolder`). Leave out build output, such as `bin` and `XppMetadata`.
2. **Look at each `changed` file before you call it the user's change:** save the server's version (`Save-TfvcCode.ps1`) and compare the two. If the local file only lacks something that the server has, it is an old copy: a check-in would undo a colleague's work. Say so first, and tell the user to get the latest version of that file.
3. For each `missing` file, ask: was it deleted on purpose? For each `extra` file: does it belong in the check-in? Visual Studio lists files that were added or deleted outside it only under **Excluded Changes** > **Detected**: the user selects them there and chooses **Promote**.
4. Find the work item with the `ado-work-items` skill, or ask for its number. Never guess it.
5. Give the user, ready to use:
   - the files by model, as add, edit or delete, with the deletes named one by one, and the files that must stay out;
   - the comment: the number and title of the work item, then what changed and why, in the style of the last changesets;
   - what you noticed in the code: changes that belong to another task, test code, passwords or keys. Don't repeat a secret;
   - the steps: **Team Explorer > Pending Changes**, compare the list with yours, choose **Add Work Item by ID** under **Related Work Items**, set the link to **Associate** and not **Resolve** if it should stay open, enter the comment, then **Check In**.
6. If Visual Studio shows other files than your list, Visual Studio is right: ask the user to send you its list.
7. After the check-in, read the changeset with `-Changeset`, and check the files and the work item.

The steps are from Microsoft's page [Check in your work](https://learn.microsoft.com/azure/devops/repos/tfvc/check-your-work-team-codebase). A policy or a gated build can stop a check-in: never advise to override it.

For a merge between branches, give the changesets of `-NotMerged` with their authors and work items, and say what could come along unasked. The user merges in Visual Studio (**Source Control Explorer**, right-click the folder, **Branching and Merging** > **Merge**), solves the conflicts and builds before the check-in.
