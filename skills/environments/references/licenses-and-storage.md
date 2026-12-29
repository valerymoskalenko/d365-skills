# Licenses, storage and quota

Read this for the result of `Get-D365License.ps1`. The rules in [SKILL.md](../SKILL.md) apply.

- `Active` is what was bought and works. `Expired` still works for a limited time ([usually 30 days](https://learn.microsoft.com/microsoft-365/commerce/subscriptions/what-if-my-subscription-expires)). `Suspended` can't be used.
- The date of a subscription is when it goes to its next state **if it isn't renewed**. The service doesn't say whether it renews by itself: tell the user to ask who buys the licenses.
- Storage: below 1 GB free in one kind (database, files or log), Microsoft blocks a new environment and a copy, also when the admin center shows no deficit. The F&O rows are for information: the report doesn't count every license. `none in the report` and `not known` mean that the report has no total for F&O. That is no shortage: give `Message`, the service's own text, and not the status of the row.
- BC: over the number of environments or the storage, no environment can be created, copied or restored. The existing ones keep working.
