# Infrastructure (Terraform)

Terraform code for the production Azure resources of the Senslerdeutsches Wörterbuch.

| | |
|---|---|
| Subscription | `SeislerdeutschesWoerterbuech` (ID in the `AZURE_SUBSCRIPTION_ID` secret) |
| Resource group | `rg-SeislerdeutschesWoerterbuech-prod` (Switzerland North) |
| State | Blob `prod.terraform.tfstate` in container `tfstate` of storage account `stwoerterbuechtfstate` |

## Rules

- **Change Azure through this folder.** Create or change resources with a pull request here, not in the portal. Something changed by hand will show up as drift in the next `terraform plan`.
- **No secrets in Terraform.** Secret values (passwords, keys) go into Key Vault with the Azure CLI. Terraform only creates the vault. Anything Terraform manages is written to the state in plain text.
- **Naming** follows [Microsoft's abbreviations](https://learn.microsoft.com/azure/cloud-adoption-framework/ready/azure-best-practices/resource-abbreviations): `<type>-woerterbuech-prod`, e.g. `nsg-woerterbuech-prod`.
- **Tags:** every resource gets `local.tags` from `main.tf`.
- **No IDs or personal data in this repository.** It is public. Subscription and tenant IDs, client IDs and the approver email are GitHub secrets, passed to Terraform as environment variables.

## How changes are applied

Terraform runs in GitHub Actions ([`.github/workflows/terraform.yml`](../.github/workflows/terraform.yml)) whenever `infra/` changes:

1. **Pull request:** checks formatting, validates, and runs `terraform plan`. Only the plan's one-line summary (e.g. `Plan: 1 to add, 0 to change, 0 to destroy.`) is posted on the pull request; the full plan is in the workflow run. This job signs in as `id-woerterbuech-github-plan`, which can only read the resource group and the state. Anyone who can open a pull request here could use that identity, so it can't change anything. Because it can't take the state lock, the plan runs with `-lock=false`; it only predicts changes. Pull requests from forks and from Dependabot are skipped, since they get no Actions secrets.
2. **Merge to `main`:** runs `terraform apply` in the GitHub environment `production`. This job signs in as `id-woerterbuech-github-apply`, which has Contributor on the resource group. Azure only trusts it for the `production` environment, and only `main` can deploy there.

   **Every apply needs an approval.** After the merge, the job waits before it starts ("Waiting for review"). Any member of the `sftcm-intern-egov-gurten` team approves or rejects it, including the person who merged: a second person has already approved the pull request, which `main`'s ruleset requires before merging. Admins can't skip the apply approval. The approval comes before the job runs, so the plan to review is the one from the pull request's `plan` run. The apply job then plans again from the current state and applies that; it only differs from the PR plan if something else changed in between.

Sign-in uses GitHub OIDC with federated credentials, so there's no password in GitHub. These repository secrets hold the values that shouldn't be public:

| Secret | Used as |
|---|---|
| `AZURE_TENANT_ID` | `ARM_TENANT_ID` |
| `AZURE_SUBSCRIPTION_ID` | `ARM_SUBSCRIPTION_ID` |
| `AZURE_CLIENT_ID_PLAN` / `AZURE_CLIENT_ID_APPLY` | `ARM_CLIENT_ID` in the plan / apply job |
| `TF_APPROVER` | `TF_VAR_approver`, the `Approver` tag |
| `TF_ALERT_EMAIL` | `TF_VAR_alert_email`, the Teams channel's email address that receives Azure alerts |

The workflow logs are public in this repository. GitHub masks the exact secret values in them, but **the full plan is in the log**, so everything Terraform manages (names, IP addresses, firewall rules, resource IDs) is readable by anyone. That's the price of reviewable plans in a public repository; it's one more reason Terraform must never hold secret values.

### Running it locally

Softcom's Conditional Access policy blocks the Microsoft Graph token the Azure provider needs on devices that aren't Intune-compliant (`AADSTS53000`), so `terraform plan` doesn't work from WSL or personal machines. `terraform init`, `fmt` and `validate` do work:

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
cd infra
terraform init
terraform fmt -recursive
terraform validate
```

Commit `.terraform.lock.hcl` when providers change.

## Monitoring

[`monitoring.tf`](monitoring.tf) sends alerts to the team's Teams channel (action group `ag-woerterbuech-prod-teams`). The two VM alerts post a message when they fire and another when they resolve. The stop alerts and backup alerts only post when they fire:

| Alert | Fires when | Severity |
|---|---|---|
| `alert-woerterbuech-prod-vm-unavailable` | The production VM was unavailable at some point in the last 5 minutes | Error |
| `alert-woerterbuech-prod-vm-stopped`, `alert-woerterbuech-prod-vm-deallocated` | The production VM is stopped or deallocated from the portal, CLI or API | None (activity log) |
| `alert-woerterbuech-prod-vm-cpu-high` | CPU averages above 90% for 15 minutes | Warning |
| Azure Backup alerts (routed by `apr-woerterbuech-prod-backup-teams`) | A backup job of the vault `defaultVault140` fails | Set by Azure Backup |

Backup job failures only raise alerts if the vault has them enabled. The vault isn't managed by Terraform yet, so that's a one-off setting:

```bash
az backup vault update --name defaultVault140 --resource-group rg-SeislerdeutschesWoerterbuech-prod --job-failure-alerts Enable
```

To check the whole chain, open the action group in the Azure portal and use **Test action group**.

## Network

[`network.tf`](network.tf) creates `nsg-woerterbuech-prod` with Softcom's standard rules ([Standardization des NSG](https://softcomtechnologies.atlassian.net/wiki/spaces/SUP/pages/2915074065/Standardization+des+NSG)) and attaches it to the subnet `snet-switzerlandnorth-1`. Inbound allows only 443, 80 (Let's Encrypt HTTP-01 and the redirect) and SSH from inside the subnet (`172.16.0.0/24`, where the Bastion connects from); outbound allows only HTTP(S), NTP and DNS (no ICMP until there is a ping monitoring system). Everything else is denied.

The old `qa-nsg` stays on the VM's network interface until the new rules are checked, then it is removed by hand (`az network nic update --remove networkSecurityGroup`) and deleted. While both exist, traffic must pass both.

## Key Vault

`kv-woerterbuech-prod` ([`key-vault.tf`](key-vault.tf)) holds the production secrets, starting with the values from the VM's `.env`.

- **Terraform creates the vault, never the secrets.** Secret values are added with the Azure CLI, so they never end up in the Terraform state.
- **Access is through Azure RBAC.** The apply identity can't grant roles, so after the vault is created an administrator runs [`bootstrap/setup.sh`](#bootstrap) again. It gives the administrator *Key Vault Secrets Officer* and both GitHub identities *Key Vault Reader* (vault settings only, no secret values).
- **Reads and writes are logged.** The `AuditEvent` category goes to the Log Analytics workspace `log-woerterbuech-prod` (90 days), which the Activity Log doesn't cover. Query it in the portal under the workspace's **Logs**.
- **Deletion is recoverable:** 90-day soft delete with purge protection. Purge protection can't be turned off, and a deleted vault's name stays reserved for 90 days.

Adding or updating a secret:

```bash
az keyvault secret set --vault-name kv-woerterbuech-prod --name DB-PASSWORD --file <(printf %s "$VALUE") -o none
```

Secret names allow letters, digits and hyphens only, so `.env` keys use hyphens (`DB_PASSWORD` → `DB-PASSWORD`).

### If the vault was deleted

A deleted vault is kept for 90 days, and its name stays reserved: Terraform can't create a new `kv-woerterbuech-prod` in that time, and the apply fails. The apply identity can't recover it either (that needs subscription-level rights), so an administrator does:

1. Recover the vault and its secrets:

   ```bash
   az keyvault recover --name kv-woerterbuech-prod --resource-group rg-SeislerdeutschesWoerterbuech-prod
   ```

2. If it was deleted outside Terraform (portal, CLI), the state still lists it, and the next plan shows no changes.

3. If it was removed with Terraform (`terraform destroy`, or its block deleted from the code), the state no longer lists it. Re-adopt it with a pull request that has the `azurerm_key_vault "prod"` block in `key-vault.tf` (restore it if it was deleted; an import needs it) plus this import block. Remove the import block again after the apply:

   ```hcl
   import {
     to = azurerm_key_vault.prod
     id = "${data.azurerm_resource_group.prod.id}/providers/Microsoft.KeyVault/vaults/kv-woerterbuech-prod"
   }
   ```

4. In every case, run `bash infra/bootstrap/setup.sh` again once the vault is back (after step 2, or after the apply in step 3). Deleting a vault removes its role assignments, and recovering it doesn't bring them back. The rerun restores Secrets Officer for the administrator and Reader for the GitHub identities. It needs the same rights as the first run: Owner on the resource group and admin on the GitHub repository.

## Bootstrap

Some things can't be done by Terraform itself: the storage account that holds its state, the identities GitHub Actions signs in with, and role assignments (the apply identity can't grant roles). One script, [`bootstrap/setup.sh`](bootstrap/setup.sh), sets them all up:

```bash
az login
gh auth login
ALERT_EMAIL=<teams-channel-email> bash infra/bootstrap/setup.sh
```

Run it with Owner rights on the resource group, at least Reader on the subscription (to check the plan identity's roles at every scope), and admin rights on the GitHub repository. It shows the subscription, approver and administrator it found, asks to continue, then sets up:

| Section | What it sets up |
|---|---|
| 1. Terraform state storage | Storage account `stwoerterbuechtfstate`: zone-redundant, Entra ID only, blob versioning and 30-day soft delete, private `tfstate` container, delete lock. The administrator can read the state. |
| 2. GitHub Actions identities | The plan identity (read-only, trusted for pull requests) and the apply identity (Contributor, trusted for `production` only), with their roles. |
| 3. GitHub environment and secrets | `production`: main only, approval by any member of `sftcm-intern-egov-gurten`, no admin bypass. The repository secrets with the IDs. |
| 4. Key Vault access | Key Vault roles. Skipped until Terraform has created the vault. |

It's safe to run again: it checks what exists and only adds or fixes what's missing. Run it again whenever the script changes, and once after the merge that creates the Key Vault. If the plan identity holds any role other than *Reader*, *Storage Blob Data Reader* or *Key Vault Reader*, at any scope (subscription, resource group or resource), it stops and lists those roles. That covers write access inherited from a higher scope too.

**Never add the GitHub identities to an Entra ID group.** The check only sees roles assigned to the identity itself, not roles it would get through a group: listing group memberships needs Microsoft Graph, which Softcom's device policy blocks on most machines. The script never adds them to groups, so this only happens through a manual change in Entra ID.

Inputs are read from the Azure session unless set in the environment: `SUBSCRIPTION_ID` (the subscription named `SeislerdeutschesWoerterbuech`), `APPROVER` (the resource group's `Approver` tag) and `ADMIN_OBJECT_ID` (the signed-in user). `ALERT_EMAIL` (the Teams channel's email address, stored as the `TF_ALERT_EMAIL` secret) has no source in the session and must always be set.
