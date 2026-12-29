# Contributing

## Report a problem or an idea

In Claude Code, say **"report a problem with this skill"** or **"I have an idea for the plugin"**. Claude prepares the text without client data and gives you a link to the filled-in form. You can also open the [forms](https://github.com/valerymoskalenko/d365-skills/issues/new/choose) yourself. **Never include client names, people, addresses, IDs, record values, passwords or keys.** For a security problem, see [SECURITY.md](SECURITY.md).

## Change something

1. **For anything larger than a small fix, open an issue first,** so that we can agree on it before you spend time.
2. Read [CLAUDE.md](CLAUDE.md). It has the rules for skills, scripts, privacy, and Windows and macOS. Claude Code reads it too.
3. Use only made-up data (Contoso, Fabrikam), also in tests, screenshots and commit messages.
4. For a bug, first write a test that fails because of it.
5. Run the checks under "Before a commit" in [CLAUDE.md](CLAUDE.md). The tests also run on Windows and macOS for each pull request.
6. Add a line to [CHANGELOG.md](CHANGELOG.md). Don't change the version number.

The maintainer may add an accepted change in a new commit instead of merging the pull request.

**Out of scope:** X++ and AL development, and new writes to customer systems without an agreement in an issue first.

By contributing, you agree that your contribution has the [MIT license](LICENSE).
