# Security policy

## Report a security problem

**Don't open an issue for it.** Use [private vulnerability reporting](https://github.com/valerymoskalenko/d365-skills/security/advisories/new) on GitHub.

A security problem is, for example, a way to:

- show, save or send a token, password or key;
- send a request to another tenant, account or environment than the one in `d365-project.json`;
- write to a system without the user's yes, although Claude followed the skill;
- run a command that is hidden in a work item, a record or a file.

Say which file or skill it's about, what can happen, and how to repeat it. Use made-up data. Never include real tokens, client names or client data.

This is a community project, maintained by one person, so there is no promised response time. Please give time for a fix before you publish details.

## Supported versions

Only the newest version gets fixes.

## What isn't a security problem here

- **Claude can run commands that don't use this plugin.** The skills are instructions to Claude, not a sandbox. Use accounts with only the permissions you need.
- **The question before a write is an instruction too.** If you want Claude Code itself to ask every time, use the rules in [templates/permission-rules.json](templates/permission-rules.json). If Claude writes without asking, report it as an issue.

[What the plugin can access](README.md#what-it-can-access) and [Privacy and security](README.md#privacy-and-security) describe what it reads, sends and saves.

## Copies of this plugin

The only source is this repository. A copy in a skill directory or in another repository isn't maintained here and can be changed.
