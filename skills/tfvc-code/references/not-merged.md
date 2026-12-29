# Reading the result of -NotMerged

The REST API of Azure DevOps has no list of merge candidates. `Get-TfvcCode.ps1 -NotMerged` reads two other facts for each of the newest changesets of the source folder. Only `tf merge /candidate` (Visual Studio's tools, Windows) gives the exact list.

## MergeRecord: what the target's changesets say

Each change of a merge in the target can name its source file and a range of source versions. Microsoft documents this field (`mergeSources`) only for renames and new branches, so the script checks whether merges without it exist.

| Value | Fact |
| --- | --- |
| `merged` | Every item of the changeset is in a merge record of the target. `MergedIn` names the target's changesets |
| `partly merged` | Some items are. For the others, no record was found |
| `no merge record` | No merge of these items was found in the target since the changeset |
| `unknown` | The target has merges that don't name their source, so a missing record proves nothing. Or a file was rolled back in the target after the merge: the note names these changesets, and they may have to be merged again |
| `not read` | A changeset, or a part of the target's history, couldn't be read. The note says which |

## DifferentNow: the content of the files now

`2 of 5` means: 2 of the changeset's 5 files have different content in the two folders now, or are in one folder only. `0 of 5` means that the content is the same in both. It compares the MD5 that Azure DevOps keeps for each file. A later change of the same file by another changeset counts too.

## Reading them together

These are conclusions, not facts. Say what they are based on.

| MergeRecord | DifferentNow | Likely meaning |
| --- | --- | --- |
| `no merge record` | some files differ | Not merged yet |
| `no merge record` | `0 of N` | The content is already in the target: typed in again, merged in a way that left no record, or changed back. Visual Studio can still list it as a candidate |
| `merged` | some files differ | Merged, and one side changed later |
| `merged` | `0 of N` | Merged, and nothing changed since |
| `partly merged` | any | Look at the changeset (`-Changeset`) and compare its files |
| `unknown`, `not read` | any | Only the content says something. Ask the user to check in Visual Studio |

## Where it can be wrong

- An item that was renamed or moved after the changeset has no record under its old path.
- Only the newest changesets of the source are checked (`-First`, up to 100). The note names the range. An older changeset that was never merged isn't shown.
- Merge records are read from at most 200 changesets of the target. Older source changesets are then `not read`.
- A changeset that the team left out on purpose (`tf merge /discard`) may or may not show as `merged`.
- A changeset with more than 5,000 changes is read only in part.

## The exact list

The user opens Visual Studio > Source Control Explorer, right-clicks the source folder > Branching and Merging > Merge, and chooses "Selected changesets": the list shows the candidates. Or, in a Developer Command Prompt: `tf merge /candidate /recursive "<source>" "<target>"`. This skill doesn't run `tf.exe`.
