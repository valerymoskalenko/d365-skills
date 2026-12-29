# Project notes

Read this before you create, change or answer from the project notes. The rules in [SKILL.md](../SKILL.md) apply, above all "What never goes into the notes". SKILL.md says what `<scripts folder>` is.

## Find the file

Always start with this check, and wait for its result before you read the notes. It doesn't change anything:

```powershell
& "<scripts folder>/Get-ProjectNotes.ps1" -ProjectFolder "<project folder>" | Format-List
```

| Status | What to do |
| --- | --- |
| `ready` | Use `File` |
| `new` | Create `File` with the steps below |
| `choose` | Show the user the `Note` in everyday words and ask. If they choose the README, add the line `<!-- d365-skills: project notes -->` within its first 10 lines, below the first heading if possible. Change nothing else in it. If they choose a separate file, create `PROJECT-NOTES.md` in the same folder. If there are two notes files, don't delete or combine them unless the user asks |
| `exclude` | If the file doesn't exist yet, first show the summary in step 3 of "Create the notes", and say that you will add this file name to the local Git exclude list. If the file exists, ask before you add the name. After the user confirms, follow the Git part of "Keep the file out of the client's repository" in SKILL.md, with the name of `File`. Then run this check again. Continue only if the status changes to `new` or `ready` |
| `blocked` | Don't write anything. Tell the user why. **Never add notes to a file in the client's repository** |

- After the user's choice, or after you exclude the file, run the check again before you write.
- **TFVC:** the check finds only local workspaces. If the status isn't `blocked`, and the project uses TFVC or you don't know, ask whether this folder is mapped to TFVC. If it is, or if the user doesn't know, don't write there.
- **`PossibleSecrets`:** read the whole file only if it says `none found`. Otherwise, tell the user the line numbers and kinds, and don't read those lines. The user can correct them, or confirm that they aren't secrets. If **you** just added the text, remove it if it contains a secret. If it doesn't, use clearer words, such as the example in the rules, or tell the user why it was listed. Never rewrite or hide a secret to make the check pass. "None found" doesn't prove that there are no secrets.

## Create the notes

1. Read `d365-project.json` and the project's own notes, if there are any. Don't open files that may contain secrets, such as files with `PAT`, `password`, `secret` or `token` in their names. You can also use what was found in this session.
2. Use the structure of the template `<scripts folder>/../templates/PROJECT-NOTES.md`. Keep the marker line `<!-- d365-skills: project notes -->` within the first 10 lines. **Replace all the Contoso examples.** Add, rename or leave out sections to fit the project, such as ISV solutions, branches or pipelines. Use short tables, explain abbreviations, and give the time zone for each time. Don't repeat all of `d365-project.json`: keep only what helps people.
3. Show a short summary of what you will save and what isn't known. Create the file after the user confirms. Never replace an existing file.
4. Run the check again. Continue only if the status is `ready`. Handle `PossibleSecrets` as described in "Find the file".

## Add or update facts

1. Run the check and read the whole notes file, so that you don't add something twice. Read it again just before you edit, because another session might have changed it.
2. If the user clearly says what to save, save it. If they say something general, such as "save what we found", first show a short list and ask. Never add anything without being asked. At the end of a longer analysis, you can offer once to save the result.
3. Put each fact in the right section. Use the date when it was true or was checked. For a plan, use the date of the source, and put the planned date in the text. A summary of something that stays in its own system looks like this: "Posting fails for intercompany orders: Azure DevOps #123, 2026-01-15". Add important events and decisions to the history in date order, in the same order as the existing rows. Tick or remove an answered question under "To check" only after its answer is saved. Change "Last updated" if the file has it.
4. Run the check again, and handle `PossibleSecrets` as described in "Find the file". Then tell the user exactly what you added or changed.

## Answer from the notes

Read the notes, if there are any, the README and `d365-project.json`. Don't create notes just to answer a question. If there are no notes, say so and answer from the other files. Say which file each important fact comes from, and give its source and date if the file has them. If not, say that there's no date. If the files disagree, show both values. These files can be old or incomplete. Say so, especially about versions, power states, access and contacts, and offer to check again. If they don't have the answer, say so.
