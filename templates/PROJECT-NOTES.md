# Contoso

<!-- d365-skills: project notes -->

This file collects what we know about the Contoso project. Add new facts with their source and date. **Don't add passwords, access codes, keys or tokens.**

Last updated: 2026-01-15

## Overview

- **Customer:** Contoso makes and sells furniture (kickoff meeting, 2026-01-12).
- **Our work:** F&O support and monthly updates (kickoff meeting, 2026-01-12).

## Where to find things

| What you need | Where to look |
| --- | --- |
| Open work items | Azure DevOps project `contoso / D365 Implementation` |
| How to build and deploy | `README.md` in the code repository |
| Is my change deployed? | [Code and deployments](#code-and-deployments) |

## Environments

**Purpose and admin center type are different things.** A production environment can have the Sandbox type in the admin center, so always check the purpose. Versions and power states change, so check them before you use an environment.

| Environment | Purpose | Production? | Type | F&O version | Links | Used by |
| --- | --- | --- | --- | --- | --- | --- |
| UAT | User acceptance testing | No | Unified sandbox | Not checked | [F&O](https://contoso-uat.operations.dynamics.com), [Dataverse](https://contoso-uat.crm.dynamics.com) | Key users |
| PROD | Live business data | **Yes** | Sandbox in the admin center | Not checked | [F&O](https://contoso.operations.dynamics.com), [Dataverse](https://contoso.crm.dynamics.com) | Everyone |

Source: email from Alex, 2026-01-12.

For Business Central, use the environment name, its type and version, the companies, and the installed extensions instead of the F&O columns.

## Tenants, subscriptions, LCS and Power Platform

- **LCS:** not checked.
- **Power Platform admin center:** Alex confirmed the environment types (email, 2026-01-12). Nothing else was checked.

## Code and deployments

- **Azure DevOps project:** `contoso / D365 Implementation` (link from Alex, 2026-01-12).
- **Code:** not found. Only the Git repositories in this project were checked, not TFVC (2026-01-15).
- **ISV solutions:** not checked.

| Environment | Code comes from | When it's deployed | Who approves | Expected downtime |
| --- | --- | --- | --- | --- |
| UAT | `release` branch | Every night at 03:00 UTC, if the branch changed | No approval | 1 to 2 hours |
| PROD | `release` branch | Only on request | A team lead | Not known |

Source: kickoff meeting, 2026-01-12.

## Contacts

| Person | Role | Work email | Source and date |
| --- | --- | --- | --- |
| Alex | Contoso IT | alex@contoso.com | Kickoff meeting, 2026-01-12 |

## History

| Date | What happened | Source |
| --- | --- | --- |
| 2026-01-12 | Project started | Kickoff meeting |

## Related work items

- #123 Set up the build pipeline (Azure DevOps, 2026-01-15)

## To check

- [ ] Which F&O version is each environment on?
