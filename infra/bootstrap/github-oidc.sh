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
#   id-woerterbuech-github-plan   Reader on the resource group, read-only on the Terraform
#                                 state. Trusted for pull requests, so anyone who can open
#                                 a PR in this repository could use it: it can't change
#                                 anything.
#   id-woerterbuech-github-apply  Contributor on the resource group, read/write on the
#                                 state. Trusted only for the "production" GitHub
#                                 environment, which only main can use and which
#                                 needs an approval from the reviewer team.
# Safe to run again.
set -euo pipefail

: "${SUBSCRIPTION_ID:?Set SUBSCRIPTION_ID to the Azure subscription ID}"
: "${APPROVER:?Set APPROVER to the approver email address}"

RG="rg-SeislerdeutschesWoerterbuech-prod"
LOCATION="switzerlandnorth"
STATE_ACCOUNT="stwoerterbuechtfstate"
REPO="Softcom-Technologies-Organization/SenslerdeutschesWoerterbuch"
# GitHub team that must approve every production apply.
REVIEWER_TEAM="sftcm-intern-egov-gurten"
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

has_role() {
  # Filters by principal ID instead of --assignee, which needs a Microsoft
  # Graph lookup that Softcom's device policy can block.
  local principal_id="$1" role="$2" scope="$3"
  az role assignment list --scope "$scope" --fill-principal-name false \
    --query "[?principalId=='${principal_id}' && roleDefinitionName=='${role}' && scope=='${scope}'].id | [0]" \
    -o tsv | grep -q .
}

assign_role() {
  local principal_id="$1" role="$2" scope="$3"
  if has_role "$principal_id" "$role" "$scope"; then
    echo "  $role on ${scope##*/} (already assigned)"; return 0
  fi
  local attempt error
  for attempt in 1 2 3 4 5 6; do
    if error=$(az role assignment create --assignee-object-id "$principal_id" \
         --assignee-principal-type ServicePrincipal --role "$role" --scope "$scope" -o none 2>&1); then
      echo "  $role on ${scope##*/}"; return 0
    fi
    # A new identity can take a moment to become visible; retry only that.
    case "$error" in
      *PrincipalNotFound*|*"does not exist in the directory"*)
        echo "  waiting for the identity to be visible ($attempt)..."; sleep 15 ;;
      *) echo "  FAILED: $role on ${scope##*/}: $error" >&2; return 1 ;;
    esac
  done
  echo "  FAILED: $role on ${scope##*/}: identity still not visible" >&2; return 1
}

STATE_LOCK="lock-tfstate-nodelete"
STATE_LOCK_NOTES="Holds the Terraform state for ${RG}. Approver: ${APPROVER}"
STATE_LOCK_LIFTED=0

ensure_state_lock() {
  # Creates the state account's delete lock, or confirms it. Creating a lock
  # that already exists just updates it, so this is safe to call any time.
  local attempt
  for attempt in 1 2 3; do
    if az lock create -n "$STATE_LOCK" --lock-type CanNotDelete -g "$RG" --resource "$STATE_ACCOUNT" \
         --resource-type Microsoft.Storage/storageAccounts --notes "$STATE_LOCK_NOTES" -o none; then
      STATE_LOCK_LIFTED=0; return 0
    fi
    echo "  retrying the state lock ($attempt)..." >&2; sleep 5
  done
  echo "  FAILED to create ${STATE_LOCK} on ${STATE_ACCOUNT}: add it by hand" >&2; return 1
}

# If the script stops while the lock is lifted, put it back on the way out.
trap '[ "$STATE_LOCK_LIFTED" = 1 ] && ensure_state_lock' EXIT

remove_state_role() {
  # Removes a role assignment on the state storage account. That account has a
  # delete lock, which also blocks deleting role assignments on it, so the lock
  # is lifted for the deletion and always put back.
  local principal_id="$1" role="$2"
  local assignment_id
  # Filter by principal ID instead of --assignee, which needs a Microsoft Graph
  # lookup that Softcom's device policy can block.
  assignment_id=$(az role assignment list --scope "$STATE_ID" --fill-principal-name false \
    --query "[?principalId=='${principal_id}' && roleDefinitionName=='${role}'].id | [0]" -o tsv)
  [ -n "$assignment_id" ] || return 0

  STATE_LOCK_LIFTED=1
  az lock delete -n "$STATE_LOCK" -g "$RG" --resource "$STATE_ACCOUNT" \
    --resource-type Microsoft.Storage/storageAccounts
  local status=0
  az role assignment delete --ids "$assignment_id" -o none || status=$?
  ensure_state_lock
  if [ "$status" -ne 0 ]; then
    echo "  FAILED to remove $role on ${STATE_ACCOUNT} (lock restored)" >&2; return "$status"
  fi
  echo "  removed $role on ${STATE_ACCOUNT} (lock restored)"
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
assign_role "$PLAN_PRINCIPAL" "Storage Blob Data Reader" "$STATE_ID"
# Earlier versions of this script gave the plan identity write access.
remove_state_role "$PLAN_PRINCIPAL" "Storage Blob Data Contributor"
# Also on runs where nothing was removed, in case an earlier run lost the lock.
ensure_state_lock
echo "  state account delete lock in place"
trust_github id-woerterbuech-github-plan github-pull-request "repo:${REPO}:pull_request"

echo "== Apply identity"
create_identity id-woerterbuech-github-apply
APPLY_PRINCIPAL=$(az identity show -g "$RG" -n id-woerterbuech-github-apply --query principalId -o tsv)
APPLY_CLIENT=$(az identity show -g "$RG" -n id-woerterbuech-github-apply --query clientId -o tsv)
assign_role "$APPLY_PRINCIPAL" "Contributor" "$RG_ID"
assign_role "$APPLY_PRINCIPAL" "Storage Blob Data Contributor" "$STATE_ID"
trust_github id-woerterbuech-github-apply github-production "repo:${REPO}:environment:production"

echo "== GitHub environment 'production' (main only, approval required)"
# This request sets every protection rule of the environment: anything left
# out here would be removed on a re-run. Every apply waits for an approval
# from the reviewer team, by someone other than whoever triggered it (usually
# whoever merged), and admins can't bypass that.
REVIEWER_TEAM_ID=$(gh api "orgs/${REPO%%/*}/teams/${REVIEWER_TEAM}" --jq .id)
gh api -X PUT "repos/${REPO}/environments/production" --input - >/dev/null <<JSON
{
  "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true},
  "reviewers": [{"type": "Team", "id": ${REVIEWER_TEAM_ID}}],
  "prevent_self_review": true,
  "can_admins_bypass": false,
  "wait_timer": 0
}
JSON
echo "  approval by ${REVIEWER_TEAM}, no self-review, no admin bypass"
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
