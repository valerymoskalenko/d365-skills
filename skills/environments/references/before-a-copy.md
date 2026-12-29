# Before a copy or a new environment

Read this when somebody wants to copy or refresh an environment, or only to check the rules for a new one. The rules in [SKILL.md](../SKILL.md) apply. The user copies in the Power Platform admin center. The plugin can create a UDE or USE: see [create.md](create.md).

This is only a check. Show all rows with `problem`, `not read` and `warning`, with the rule and its page, and then the important `info` rows. Never say "you can start": say what was checked and what wasn't.

**For a copy,** always say these three things:

1. **The target is overwritten**, with its full name. Its data and customizations can't be recovered. Ask who still uses it, and whether its logs or unmanaged changes must be saved first.
2. **Recommend a full copy: "Everything", with transactions.** The admin center has "Transactionless Copy" already set to **Yes**, so the user must set it to **No**. Without transactions, the F&O transactions are missing in the target. It saves storage, for example for a developer environment.
3. **Afterwards, the target is in administration mode**, with background operations off, and has the version, code and users of the source. Flows, connections, email and dual-write need work before people use it.

**For a new environment,** ask for what is missing: name, address, location, type, template. If the check says that the tenant chooses a macro region, use `-MacroRegion '<ID>'` instead of `-Location`: the check lists the IDs, and it can't read the templates there. The address can't be changed later when F&O is linked, so avoid "prod" or "test" in it if the purpose can change. The check can't see addresses of other customers. A template always gets the newest F&O version. To get an older one, copy an environment that has it, or name the version when the plugin creates it with d365bap.tools. A developer environment (UDE) has the type `Sandbox`, and can't become a normal sandbox later.
