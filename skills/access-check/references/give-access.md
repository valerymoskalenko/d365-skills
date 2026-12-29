# Give access: steps by hand, and what the preview can't see

For "Give access" in SKILL.md.

## Steps by hand

The plugin doesn't do these. Give the steps to the user:

- **Security group of the environment:** an owner of the group adds the person in the Microsoft Entra admin center: Groups, the group, Members. <https://learn.microsoft.com/power-platform/admin/control-user-access>
- **License:** Microsoft 365 admin center, Users, Active users, the person, Licenses and apps. <https://learn.microsoft.com/microsoft-365/admin/manage/assign-licenses-to-users>
- **A Dataverse user, or removing a Dataverse role:** Power Platform admin center, Manage, Environments, the environment, Settings, Users + permissions, Users; then Add user, or the person and Manage security roles. <https://learn.microsoft.com/power-platform/admin/add-users-to-environment>
- **F&O:** removing a role, limiting it to some companies, a role that no user has yet (the plugin can't read its identifier), a new user whose account can't be read: System administration, Users, Users. Microsoft's steps for roles start at System administration, Security, Assign users to roles. <https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/assign-users-security-roles>
- **A new account or a guest invitation:** an administrator of the tenant, in Microsoft Entra.

## What to know about a preview

- **Business unit.** A Dataverse role is assigned as the copy of the person's own business unit, which the preview names.
- **A new Dataverse user.** Microsoft decides whether it adds the person: normally only with a license, and only a member of the security group of the environment. [Administrators of the tenant are an exception](https://learn.microsoft.com/power-platform/admin/create-users#requirements-for-successfully-adding-users-in-dataverse). It chooses the root business unit, the roles that come by license or for every user, and the teams of the person's groups. The preview checks neither license nor group.
- **Two checks use `access.environmentAdmin`.** The Power Platform: the type of the environment, and that the addresses of the entry belong to it. If the ID and an address are of two environments, nothing is changed. Microsoft Entra: the account of the user, in Dataverse by its object ID, in F&O by the sign-in name only. A deleted or disabled account gets no role. If a check can't be made, a role change goes on, with a line `NOT CHECKED` in `Warning`. A new user is never made without the account in Microsoft Entra.
- **F&O is not documented.** Every answer other than the expected one is `unknown`. A new F&O user gets the language `en-us` and no role, and the request can take minutes. Guests, and members of the tenant who come from another organization, need the provider of the home organization (`homeDomain`): <https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/create-new-users>
- **Segregation of duties in F&O.** F&O checks these rules when an administrator assigns a role on its pages: <https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/identify-resolve-conflicts-segregation-duties>. The plugin doesn't check them, and Microsoft doesn't say what happens with a role that comes through OData with the status `Enabled`. If the customer uses these rules, an F&O administrator assigns the role by hand.
- **Warnings** come for System Administrator and System Customizer in Dataverse (by Microsoft's [role template](https://learn.microsoft.com/power-apps/developer/data-platform/security-roles), so also in another language, or by the English name), for System administrator (identifier `-SYSADMIN-` or name) and Security administrator (name) in F&O, for every environment that isn't non-production in `d365-project.json`, and when the person is the signed-in account. The lines come in this order: the Power Platform says Production where the project says non-production; the own account; production in the project; what wasn't checked, or an old sign-in name in the user row; the administrator role. A copy of an administrator role, and an F&O role under another name, get no warning: `RoleAllows` then says `Not checked`.
- **Rights of the account** (`access.data`). In Dataverse, it needs Read and Assign on security roles, and it can't give a role with more rights than its own: <https://learn.microsoft.com/power-platform/admin/assign-security-roles>. Then the status is `rejected`.
