# Read work items

**For several items, use one command**, for example `Get-AdoWorkItem.ps1 -Id 123,124,130` (up to 20). This is much faster than one command for each item. Check the `Status` of every item, because one can fail when the others don't.

For a link, use `-Link '<link>'` instead of `-Id`. If the project has several Azure DevOps projects, also use `-AdoProject '<organization>/<project>'` with `-Id`.

Then read the saved `File` of each item. For several items, first search all the files for the words you need in one command. If a file is long, find the headings (`## Fields`, `## Links`, `## Attachments`, `## Comments`, `## History`) and read the parts you need. For "what was decided?", start with the newest comments. Comments are ordered from oldest to newest, and they can correct each other.

- **`[image]` or `[image: name]`** (saved as `\[image\]` or `\[image: name\]`) means that there's a picture in the text. `[embedded content]` means a video or similar. Attachments are listed but not downloaded. If a picture or attachment matters, say that you haven't seen it and ask the user for it.
- If you see **`[Cut here: ...]`** and need the rest, run the command again with a larger `-MaxTextLength`.
- **Formatting:** HTML becomes plain text. Link addresses are in parentheses after the text, `~~text~~` is crossed out, and `10^2` is a power. Crossed-out text is usually no longer valid. Text styled as crossed out in another way isn't marked. Markdown and plain text stay as they are, so a mention in Markdown can be an ID: `@<...>`. Don't guess who that is.
- Links and attachments can have a comment, for example the comment of a changeset.
- Link types such as `Fixed in Changeset` or `Pull Request` show the number of the changeset, commit, pull request or build.
- To understand a decision, you may also read its parent and the most relevant related items. Don't read all linked items automatically.
