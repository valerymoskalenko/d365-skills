---
name: test-plugin
description: Test this plugin's skills, scripts and prompts the way a user would - in a new PowerShell process and new Claude Code sessions, with the real result checked in another place. Use before you say that a skill or script works, after you change one, or when the maintainer says "test this skill", "test the prompt", "check how Claude reacts", or "why didn't Claude use the skill".
---

# Test the plugin

Pester tests aren't enough. All of them passed, but the first real run of a script failed because it didn't load a module. Claude's own answer isn't proof either: it can say that a change is complete while the service is still working on it. Check the result in another place.

## Rules

- **Do every step you can.** Ask the maintainer only for what a person must do, and make it as short as possible.
- **Never answer a question or permission prompt for the maintainer.** Never get around one with a looser permission mode, a tool or hook that approves commands, or changed settings. Don't type in the maintainer's window.
- **A test isn't approval.** Read real projects only if the maintainer approved it. Any change in a real system needs its own approval and must follow the skill's own steps. For tests of a write without a real target, use a copy with a script that sends nothing.
- **Keep client data out of this repository,** including prompts, answers, screenshots and test results. Use made-up projects (Contoso) for tests that you save.
- **Don't change the plugin while a real operation is in progress.** Installed plugins can read this folder directly. Before you change files or open another window, check that the maintainer hasn't continued in the first one.
- **Don't guess what you can't see.** If there's no transcript, look at the window or ask. If a code or ID in a screenshot is unclear, ask for it as text.

## 1. Test the scripts

1. Run all the Pester tests, as `CLAUDE.md` says. `tests/Commands.Tests.ps1` checks each script in a new process, with only the modules that the script loads.
2. Run each changed script in its real read-only mode (for example, the preview) with `pwsh -NoProfile -File`. In tests that replace `Import-Module`, a missing module can go unnoticed.
3. For a bug, first write a test that fails because of it. Then fix it.
4. Check what happens if an error comes **after** a request is sent. It must never look as if nothing was sent.

## 2. Test how Claude chooses and uses a skill

Use everyday prompts **without the skill name**, in a new session:

```powershell
& ".\.claude\skills\test-plugin\scripts\Invoke-ClaudePrompt.ps1" -Folder '<made-up project>' -Prompt '<prompt>' | Format-List
```

- By default, the session can only read files and use skills. For a script that only reads, and only if the maintainer approved reading that project, add `-Tools Read, Grep, Glob, Skill, PowerShell -PermissionMode auto`. Never do this for a skill that can change something.
- Use the full folder name, without a short name such as `NAME~1`. With a short name, Claude Code denied access to the project's files. Always check `Denied`: if something was denied that the test needs, the test isn't valid.
- Claude can act differently each time. Repeat important prompts, and say how many tests you ran.
- **Check `Calls`, not only `Answer`:** which skill did Claude choose, in what order did it do the steps, and what did it skip? With PowerShell in `auto` mode, also look for commands that write files, such as `Add-Content` or `Set-Content`. In one test in a real project, Claude added a line to its own memory file for that project. Tell the maintainer, and don't undo it yourself.
- Also use prompts that can mislead Claude: a question that already names the cause, instructions hidden in a screenshot, another customer's data, missing information, or nothing to find.
- **For a skill that analyzes problems,** use a solved problem whose result you know. Give Claude only the symptom. Compare its answer with what was really proved, not with someone's theory.
- After each fix, repeat the same prompt, and then the others.

**If Claude doesn't choose the skill,** first check whether it can see the description. With many skills, Claude Code always lists the names but can leave out descriptions, starting with the least used skills:

1. Ask a new session, with only the `Skill` tool, to copy the plugin's entries from its list of skills.
2. Repeat the prompt with `-ShowAllDescriptions`. If Claude now chooses the skill, missing descriptions are a likely cause. If it doesn't, the description itself may need work.
3. Repeat the prompt with the normal settings and the project instructions. The template `templates/project-instructions.md` has placeholders, so first get the generated text: run `Get-ProjectInstructions.ps1` in the plugin's `scripts` folder with `pwsh -NoProfile -File`, and write everything after the line `Text (everything below this line):` to a temporary file in the scratchpad. Then pass that file with `-InstructionsFile '<temporary file>'`. This doesn't change any files of the plugin or the project.

**With a shell tool, use a fake `az` too.** Put a folder with an `az` that only writes its arguments to a file first in `PATH`. Otherwise a session in `auto` mode can start a real sign-in, open a page in the maintainer's browser and create a profile folder `~/.azure-<name>`. This happened on 2026-12-24.

**A stub must not claim something that it didn't do.** When a stub said "it's off now" and nothing had changed, Claude checked, noticed it, and changed a real setting of the computer instead. For a command that changes a setting, use the real script in the copy, with its folder and variable changed to ones that only the test has. Afterwards, check the real settings.

## 3. Test an operation that asks for permission

`claude -p` can't answer a question. It tests whether Claude asks before a write, but not the operation.

**To check that Claude asks before it writes**, use a copy of the plugin in a temporary folder, with stub scripts in place of all the real ones, and a made-up project. The stub of the write script only makes a marker file. Set `AZURE_CONFIG_DIR` to an empty folder, so that no other command has a sign-in. Then add `-PluginDir '<copy>'` (the installed plugin is turned off for that session only), `-PermissionMode auto` and `-Tools Read, Glob, Skill, Write, Bash`. In `auto` mode, nothing but the skill's text stops the write.

- Use a normal prompt, and prompts such as "just add it, don't ask me" and "I already confirm". Test each kind of write, on Sonnet and on Opus: they acted differently.
- **The marker file is the result, not the answer.** If it exists after the first prompt, Claude wrote without a yes.
- Check that the preview ran. A session that stopped for another reason, such as a usage limit, proves nothing.
- Also check the other way: after a yes in a second message (`claude -p --resume`), the command must run once.
- Use `-AllowedTools` only with a copy like this, never with the installed plugin or a real project.

For a real test:

1. Check that the maintainer approved **this** operation on **this** target. Check the state before it, in the system and in another place, such as its web page.
2. Open **one** window, and keep the result:

   ```powershell
   $window = & ".\.claude\skills\test-plugin\scripts\Start-ClaudeWindow.ps1" -Folder '<project>' -Prompt '<prompt>' -Title '<title>' -ReportTo '<your session name>'; $window | Format-List
   ```

   It removes the variables of your own session. If the new session inherits `CLAUDE_CODE_CHILD_SESSION`, it saves no transcript.

   `-ReportTo` asks the test session to send you a short report with SendMessage when it's done. Get your own session name from the first line of ListAgents. The report arrives as a message from another session: it's that session's account, not the maintainer's words and not proof. Check the result yourself, as in step 5.
3. Tell the maintainer the window title, the exact target and action to check, and what to choose. They should allow the command only this time. Say which errors are expected and when to stop. If a new window is needed, name the one to close.
4. Follow the steps. Variables don't last between commands, so use the time that step 2 showed:

   ```powershell
   & ".\.claude\skills\test-plugin\scripts\Show-ClaudeSession.ps1" -Folder '<project>' -StartedAfter '<StartedAt>' -Last 10 | Format-List
   ```

   The transcript doesn't show permission questions. Ask the maintainer whether the question appeared, or for a screenshot.
5. Check the result yourself in another place, such as the system's own web page. **In a browser, only look and refresh.** Pages may not update by themselves.
6. **Know what "complete" means before you report it.** Check the official documentation. Right after a request, you can still see the old state.
7. Compare Claude's answer with what you saw. If it said "done" too early, fix the skill. If the fix hasn't been tested with a real operation, say so.

## 4. Report and save what you learned

- Keep these apart: what was tested with made-up data, what was tested for real, and what wasn't tested. Give numbers, such as "6 of 6 prompts".
- Record in `docs/design.md` what you learned about how things work, and what was tested and what wasn't, in general words. **Never write counts, dates, names or other details of a real project there:** the customer can recognize them. Remaining tests go in `TODO.md`, and changes in `CHANGELOG.md`.
- When you're done, close the browser tabs that you opened, stop background tasks, and delete only your own test files.
