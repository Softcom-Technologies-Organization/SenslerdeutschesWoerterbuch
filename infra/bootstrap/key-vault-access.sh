#!/usr/bin/env bash
# Grants access to the Key Vault kv-woerterbuech-prod once Terraform has
# created it. Terraform's apply identity can't grant roles, so an administrator
# runs this once with Owner rights on the resource group:
#
#   az login
#   ADMIN_OBJECT_ID=<your Entra ID object id> bash infra/bootstrap/key-vault-access.sh
#
# Your object ID: Microsoft Entra ID > Users > (you) > Object ID in the portal.
#
# Roles, all scoped to the vault only:
#   ADMIN_OBJECT_ID               Key Vault Secrets Officer: read and write secret values.
#   id-woerterbuech-github-plan   Key Vault Reader: vault settings only, no secret values.
#   id-woerterbuech-github-apply  Key Vault Reader: vault settings only, no secret values.
# Terraform reads some vault settings through the Key Vault API when it
# refreshes the state, which needs Key Vault Reader. Neither GitHub identity can
# read secret values. Safe to run again.
set -euo pipefail

: "${ADMIN_OBJECT_ID:?Set ADMIN_OBJECT_ID to the object ID of the person managing the secrets}"

RG="rg-SeislerdeutschesWoerterbuech-prod"
VAULT="kv-woerterbuech-prod"

VAULT_ID=$(az keyvault show -g "$RG" -n "$VAULT" --query id -o tsv)

has_role() {
  # Filters by principal ID instead of --assignee, which needs a Microsoft
  # Graph lookup that Softcom's device policy can block.
  local principal_id="$1" role="$2"
  az role assignment list --scope "$VAULT_ID" --fill-principal-name false \
    --query "[?principalId=='${principal_id}' && roleDefinitionName=='${role}'].id | [0]" \
    -o tsv | grep -q .
}

assign_role() {
  local principal_id="$1" principal_type="$2" role="$3" label="$4"
  if has_role "$principal_id" "$role"; then
    echo "  $label: $role (already assigned)"; return 0
  fi
  az role assignment create --assignee-object-id "$principal_id" \
    --assignee-principal-type "$principal_type" --role "$role" --scope "$VAULT_ID" -o none
  echo "  $label: $role"
}

echo "== Access to $VAULT"
assign_role "$ADMIN_OBJECT_ID" User "Key Vault Secrets Officer" "administrator"
for identity in id-woerterbuech-github-plan id-woerterbuech-github-apply; do
  principal_id=$(az identity show -g "$RG" -n "$identity" --query principalId -o tsv)
  assign_role "$principal_id" ServicePrincipal "Key Vault Reader" "$identity"
done
echo "Done. Role assignments can take a few minutes to apply."
