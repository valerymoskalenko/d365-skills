# Search work items

Run `Find-AdoWorkItem.ps1` with the full path in SKILL.md, and follow "Values in commands" there. Use at least one filter. All filters must match.

## Filters

| The user says | Use |
| --- | --- |
| "about sales invoices" | `-Text 'sales invoice'` |
| "bugs", "bugs and tasks" | `-Type 'Bug'`, `-Type 'Bug,Task'` |
| "open", "closed", "active or new" | `-State open`, `-State closed`, `-State 'Active,New'` |
| "my", "Alex's", "unassigned" | `-AssignedTo me`, `-AssignedTo 'Alex'`, `-AssignedTo nobody` |
| "tagged urgent" | `-Tag 'urgent'` |
| "changed / created since January 1" | `-ChangedSince 2026-01-01`, `-CreatedSince 2026-01-01` |
| "in this sprint / area" | `-Iteration '<full path>'`, `-Area '<full path>'` |
| "the tasks under 123" | `-Parent 123`, with `-Type 'Task'` if needed |
| one of several Azure DevOps projects | `-AdoProject '<organization>/<project>'` |

- **`-Text`** uses the Azure DevOps search service. It finds items with all the words, in any order, in titles, descriptions, comments, repro steps, test steps and other text fields. `MatchedIn` shows where. The script also looks for the text as part of titles and tags, for example a part of a class name. It doesn't search inside attachments or images. The service ignores most special characters.
- **Whole words:** outside titles and tags, only whole words are found. For the beginning of a word, put `*` at the end: `invoic*`. Very recent changes can be missing from the search service. For something new, also search with `-ChangedSince` and without `-Text`.
- If the search service isn't available, the script uses slower queries, and the words must be next to each other. These queries can miss matches, so the status is always `incomplete`. `Note` says why.
- **`-State closed`** also includes removed items. A type or state that the project doesn't have gives `failed` and a list of the valid names: choose the right one and search again. A wrong person or tag can't be checked and gives 0 matches, so check the spelling before you say that nothing was found.
- **Text can have up to 100 characters.** For an error, don't search for the whole message. Use its most specific part, such as an error code or a class, table or field name. Leave out values that change, such as IDs, dates, amounts and names. If that finds nothing, try 1 or 2 shorter or different searches. Tell the user which searches you tried.
- `me` is the account that reads Azure DevOps (`ReadAs`). It might not be the account that the user's tasks are assigned to, so mention `ReadAs` in the answer. If they differ, search by the user's name.

## Read the result

- The output starts with a summary of each Azure DevOps project, followed by the newest 20 matches. The saved file has all the matches and their snippets. If there are more than 20, search that file instead of using a larger `-First`.
- **`Snippets`** shows up to 3 short parts of the item with the search words, for example `[Comments] ...`. Use them to choose which items to read. They come from the search index: they don't show every match, and they can be cut or out of date. Read the item before you use a snippet as a fact. An item without snippets can still be relevant, for example if it was found only by a part of a word in its title.

## Has this been reported before?

People wait for this answer, so give a useful one quickly and then offer to look further:

1. **Run one search** with the most specific words. If you know only the topic, add a word for the problem, such as `-Text 'batch error*'` instead of `'batch*'`. Then the snippets show the problem too, not only the topic. Run another one only if it finds nothing relevant.
2. **Use the titles and `Snippets`** to choose the most relevant items. If there are more than 20 matches, check the saved file too, because older items can be more relevant. Don't read an item just to find where the words are.
3. **Read up to 5 items, all in one command** (`Get-AdoWorkItem.ps1 -Id 123,124,130`). If the titles and snippets show that none of them is relevant, don't read any.
4. **Answer.** Separate the items you read from those you know only from their title and snippets. Say how many matches there were and how many items you read. Offer to check the rest.
5. If the question is general, such as "a batch error", also ask for the exact error text, job name or class name. Don't wait for it before you give the first answer.

Read more than 5 items only if the user asks for a complete check.

## Before a change

When the user is about to change a configuration, a dual-write map, an integration or code, look for the decision behind the current setup first. The reasons for a filter or a switched-off feature are often only in work item comments.

1. Search by the name of the thing (map, entity, feature, class) and by its tag, if the project uses tags.
2. Read the most relevant items, up to 5, in one command. Start with the newest comments.
3. **If a work item and the live system disagree**, for example the design says one value and the system has another, tell the user. Don't silently follow either one.
4. Say what you searched, also if nothing was found.

## Work items under a parent

`-Parent 123` finds the direct children only, not their children. Add other filters if needed.

The names of work item types depend on the project's process. The backlog items under a Feature are User Stories in Agile, Product Backlog Items in Scrum and Requirements in CMMI. Basic has no Features: its Issues are under Epics. See [the default processes](https://learn.microsoft.com/azure/devops/boards/work-items/guidance/choose-process#main-distinctions-among-the-default-processes). A wrong type gives `failed` and a list of the valid ones.
