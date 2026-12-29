# Product names: what people say, and which system it is

People use official names, short names and names from twenty years ago for the same product. The skills must understand all of them. This page is for people and for Claude. The short version is in the `data-read` skill.

| What people say | System | `-System` in the scripts |
| --- | --- | --- |
| **Dynamics 365 Finance**, **Dynamics 365 Supply Chain Management** (SCM), Dynamics 365 Commerce, Dynamics 365 Human Resources, finance and operations apps, Dynamics 365 Finance and Operations, **F&O**, FnO, FinOps, FO, D365FO, FSC, FSCM, D365 F&SCM, **AX**, Axapta, Dynamics AX | Finance & Operations | `FinanceOperations` |
| **Business Central**, **BC**, D365BC, Dynamics 365 Business Central, **NAV**, Dynamics NAV, Navision | Business Central | `BusinessCentral` |
| **Dataverse**, CDS, Common Data Service, **CRM**, Dynamics CRM, CE, customer engagement apps, Dynamics 365 Sales, Customer Service, Field Service, model-driven app | Dataverse | `Dataverse` |
| **Dynamics 365 Project Operations** | F&O, Dataverse or both. With Finance ("integrated with ERP"), projects and time are in Dataverse, and project accounting is in F&O. "Core" is only in Dataverse, and the version for manufacturing only in F&O ([Microsoft](https://learn.microsoft.com/dynamics365/project-operations/whats-new/project-operations-updates)) | What the environment has. If it has both, use the question: accounting or projects |

## How to use the names

- **Use the user's word** in the answer, and the system name from the middle column if there can be a doubt. In the world of Business Central, people say "Business Central" or "BC", not "Dynamics 365 Business Central".
- **An old name usually means the new product.** "Our AX" is mostly F&O, and "NAV" is mostly Business Central, because people keep the old name. `d365-project.json` shows what the project has.
- **But the old products still exist.** Dynamics AX 2012, AX 2009 and earlier, and Dynamics NAV on the customer's own server, can't be read by these skills. If the user names a version, such as "AX 2012 R3" or "NAV 2017", or the project has no address for the system, ask which one they mean. Business Central on-premises can't be read either.
- **"Finance" alone** can be the product, a department or the name of an Azure DevOps project. Use the rest of the question.
- **"Company"** is a legal entity in F&O with a short ID, such as `usmf`. In Business Central, it's a separate set of data with a full name, such as `CRONUS USA, Inc.`
- **"Environment"** in Business Central has a name, not its own address: all environments of all customers are at `businesscentral.dynamics.com`.
- **"Entity", "table", "page":** F&O has data entities, Dataverse has tables, and Business Central has API entities, which its developers call API pages and API queries.

Microsoft's own list: [finance and operations apps](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/get-started/service-description).
