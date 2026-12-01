#!/usr/bin/env bash
# One-time setup that lets GitHub Actions run Terraform against Azure without
# any stored password. Run it once, by someone with Owner rights on the
# resource group and admin rights on the GitHub repository:
#
#   az login
#   gh auth login
#   SUBSCRIPTION_ID=<subscription id> APPROVER=<approver email> \
#     bash infra/bootstrap/github-oidc.sh
#
# The subscription ID and approver email are passed in, not kept here,
# because this repository is public.
#
# It creates two user-assigned managed identities:
#   id-woerterbuech-github-plan   Reader on the resource group. Trusted for pull requests.
#   id-woerterbuech-github-apply  Contributor on the resource group. Trusted only for the
#                                 "production" GitHub environment, which only main can use.
# Both can read and write the Terraform state. Safe to run again.
set -euo pipefail

: "${SUBSCRIPTION_ID:?Set SUBSCRIPTION_ID to the Azure subscription ID}"
: "${APPROVER:?Set APPROVER to the approver email address}"

RG="rg-SeislerdeutschesWoerterbuech-prod"
LOCATION="switzerlandnorth"
STATE_ACCOUNT="stwoerterbuechtfstate"
REPO="Softcom-Technologies-Organization/SenslerdeutschesWoerterbuch"
ISSUER="https://token.actions.githubusercontent.com"
AUDIENCE="api://AzureADTokenExchange"

az account set --subscription "$SUBSCRIPTION_ID"
TENANT_ID=$(az account show --query tenantId -o tsv)
RG_ID=$(az group show -n "$RG" --query id -o tsv)
STATE_ID=$(az storage account show -g "$RG" -n "$STATE_ACCOUNT" --query id -o tsv)

create_identity() {
  local name="$1"
  az identity create -g "$RG" -n "$name" -l "$LOCATION" -o none \
    --tags Env=prod "Approver=${APPROVER}" "CostCenter=Infrastructure Softcom" \
           "Purpose=GitHub Actions Terraform"
}

assign_role() {
  local principal_id="$1" role="$2" scope="$3"
  local attempt
  for attempt in 1 2 3 4 5 6; do
    if az role assignment create --assignee-object-id "$principal_id" --assignee-principal-type ServicePrincipal \
         --role "$role" --scope "$scope" -o none 2>/dev/null; then
      echo "  $role on ${scope##*/}"; return 0
    fi
    echo "  waiting for the identity to be visible ($attempt)..."; sleep 15
  done
  echo "  FAILED: $role on ${scope##*/}" >&2; return 1
}

trust_github() {
  local identity="$1" credential="$2" subject="$3"
  az identity federated-credential create -g "$RG" --identity-name "$identity" -n "$credential" \
    --issuer "$ISSUER" --audiences "$AUDIENCE" --subject "$subject" -o none
  echo "  trusts $subject"
}

echo "== Plan identity"
create_identity id-woerterbuech-github-plan
PLAN_PRINCIPAL=$(az identity show -g "$RG" -n id-woerterbuech-github-plan --query principalId -o tsv)
PLAN_CLIENT=$(az identity show -g "$RG" -n id-woerterbuech-github-plan --query clientId -o tsv)
assign_role "$PLAN_PRINCIPAL" "Reader" "$RG_ID"
assign_role "$PLAN_PRINCIPAL" "Storage Blob Data Contributor" "$STATE_ID"
trust_github id-woerterbuech-github-plan github-pull-request "repo:${REPO}:pull_request"

echo "== Apply identity"
create_identity id-woerterbuech-github-apply
APPLY_PRINCIPAL=$(az identity show -g "$RG" -n id-woerterbuech-github-apply --query principalId -o tsv)
APPLY_CLIENT=$(az identity show -g "$RG" -n id-woerterbuech-github-apply --query clientId -o tsv)
assign_role "$APPLY_PRINCIPAL" "Contributor" "$RG_ID"
assign_role "$APPLY_PRINCIPAL" "Storage Blob Data Contributor" "$STATE_ID"
trust_github id-woerterbuech-github-apply github-production "repo:${REPO}:environment:production"

echo "== GitHub environment 'production' (main branch only)"
gh api -X PUT "repos/${REPO}/environments/production" --input - >/dev/null <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
POLICIES="repos/${REPO}/environments/production/deployment-branch-policies"
# Remove every policy other than the "main" branch policy (other branches,
# patterns or tags would be extra ways into production).
# Collect every ID first: deleting while paging through the list would shift
# later pages and could skip policies.
EXTRA_POLICY_IDS=$(gh api --paginate "$POLICIES" \
  --jq '.branch_policies[] | select(.name != "main" or .type != "branch") | .id')
for policy_id in $EXTRA_POLICY_IDS; do
  gh api -X DELETE "${POLICIES}/${policy_id}" >/dev/null
  echo "  removed extra deployment policy ${policy_id}"
done
gh api --paginate "$POLICIES" --jq '.branch_policies[] | select(.name == "main" and .type == "branch") | .id' \
  | grep -q . \
  || gh api -X POST "$POLICIES" -f name=main -f type=branch >/dev/null
echo "  only main can deploy"

echo "== GitHub secrets (masked in the public workflow logs)"
gh secret set AZURE_TENANT_ID       --repo "$REPO" --body "$TENANT_ID"
gh secret set AZURE_SUBSCRIPTION_ID --repo "$REPO" --body "$SUBSCRIPTION_ID"
gh secret set AZURE_CLIENT_ID_PLAN  --repo "$REPO" --body "$PLAN_CLIENT"
gh secret set AZURE_CLIENT_ID_APPLY --repo "$REPO" --body "$APPLY_CLIENT"
gh secret set TF_APPROVER           --repo "$REPO" --body "$APPROVER"

echo "Done."
