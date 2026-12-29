# Compare two environments

Read this before you show the result of `Compare-D365Environment.ps1`. The rules in [SKILL.md](../SKILL.md) apply.

Rows are differences. The values are in `First` and `Second`: the summary has the full names of the two environments. **Don't print all rows.** Show one table (Part, Name, the two environments, Difference) with at most 15 rows, then only counts by part, and offer the rest. Start with F&O version, missing apps and missing packages, then versions. When a version is `not compared`, compare the builds. Group differences in Microsoft's solutions: many come from one app with another version. F&O packages have no version there, so "same" means only that the name is in both. Two environments can still have different code: check the builds and deployments.
