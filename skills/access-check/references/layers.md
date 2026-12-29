# The layers of an access check

Read this before you explain a layer of the result, or say who can read it. The rules in [SKILL.md](../SKILL.md) apply.

| Layer | What is behind it | Account that reads it |
| --- | --- | --- |
| Account, Invitation | Enabled, member or guest, and whether the guest accepted | `access.environmentAdmin` |
| Sign-in | The newest sign-in to this product in 7 days, with its error code. It needs Microsoft Entra ID P1 or P2, and a role such as Reports Reader | `access.environmentAdmin` |
| License | Licenses of the person that matter for this product | `access.environmentAdmin` |
| Environment group | The security group that the environment is limited to, or none. Its name is shown if the person is a member, or for Business Central | `access.environmentAdmin` |
| Guest setting | Whether a Dataverse environment lets guests in. New environments don't | `access.data` |
| User, Roles, App | The user in Dataverse, F&O or Business Central, its roles, teams or permission sets, and the roles of a model-driven app | `access.data` |
| User, Project (Azure DevOps) | Access level, its status, and the project. It needs a Project Collection Administrator | `access.azureDevOps` |
