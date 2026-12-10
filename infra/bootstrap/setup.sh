#!/usr/bin/env bash
# Sets up everything Terraform can't do itself:
#   1. the storage account that holds the Terraform state,
#   2. the two identities GitHub Actions signs in with, and their roles,
#   3. the "production" GitHub environment and the repository secrets,
#   4. access to the Key Vault (skipped until Terraform has created it).
#
# Run it by someone with Owner rights on the resource group and admin rights on
# the GitHub repository. It is safe to run again: it checks what exists and
# only adds or fixes what's missing.
#
#   az login
#   gh auth login
#   bash infra/bootstrap/setup.sh
#
# Inputs, each read from the Azure session unless set in the environment:
#   SUBSCRIPTION_ID  the subscription named in SUBSCRIPTION_NAME below
#   APPROVER         the resource group's Approver tag
#   ALERT_EMAIL      the Teams channel's email address for alerts (required)
#   ADMIN_OBJECT_ID  the signed-in Azure user
set -euo pipefail

SUBSCRIPTION_NAME="SeislerdeutschesWoerterbuech"
RG="rg-SeislerdeutschesWoerterbuech-prod"
LOCATION="switzerlandnorth"
# Keep in sync with the backend block in versions.tf.
STATE_ACCOUNT="stwoerterbuechtfstate"
STATE_CONTAINER="tfstate"
STATE_LOCK="lock-tfstate-nodelete"
VAULT="kv-woerterbuech-prod"   # keep in sync with key-vault.tf
PLAN_IDENTITY="id-woerterbuech-github-plan"
APPLY_IDENTITY="id-woerterbuech-github-apply"
REPO="Softcom-Technologies-Organization/SenslerdeutschesWoerterbuch"
REVIEWER_TEAM="sftcm-intern-egov-gurten"   # must approve every production apply

# --- Helpers ------------------------------------------------------------------

fail() { echo "ERROR: $*" >&2; exit 1; }

tags() { # tags <purpose>: sets the TAGS array for resources created here
  local purpose="$1"
  TAGS=(Env=prod "Approver=${APPROVER}" "CostCenter=Infrastructure Softcom" "Purpose=${purpose}")
}

# Role lookups filter by principal ID instead of using --assignee, which needs a
# Microsoft Graph lookup that Softcom's device policy can block.
has_role() { # has_role <principal-id> <role> <scope>
  # A failed lookup stops the script: it must never pass for "no role", since
  # callers rely on the answer (e.g. the plan identity must not write the state).
  local principal_id="$1" role="$2" scope="$3" ids
  ids=$(az role assignment list --scope "$scope" --fill-principal-name false \
    --query "[?principalId=='${principal_id}' && roleDefinitionName=='${role}' && scope=='${scope}'].id | [0]" \
    -o tsv) || fail "could not read the role assignments on ${scope##*/}."
  [[ -n "$ids" ]]
}

assign_role() { # assign_role <principal-id> <User|ServicePrincipal> <role> <scope> <label>
  local principal_id="$1" type="$2" role="$3" scope="$4" label="$5" attempt error
  if has_role "$principal_id" "$role" "$scope"; then
    echo "  $label: $role (already assigned)"; return 0
  fi
  for attempt in 1 2 3 4 5 6; do
    if error=$(az role assignment create --assignee-object-id "$principal_id" \
         --assignee-principal-type "$type" --role "$role" --scope "$scope" -o none 2>&1); then
      echo "  $label: $role"; return 0
    fi
    # A new identity takes a moment to become visible; retry only that.
    case "$error" in
      *PrincipalNotFound*|*"does not exist in the directory"*)
        echo "  waiting for $label to be visible ($attempt)..."; sleep 15 ;;
      *) fail "$label: $role: $error" ;;
    esac
  done
  fail "$label: $role: identity still not visible"
}

create_identity() { # create_identity <name>: creates or updates the managed identity
  local name="$1"
  tags "GitHub Actions Terraform"
  az identity create -g "$RG" -n "$name" -l "$LOCATION" -o none --tags "${TAGS[@]}"
}

trust_github() { # trust_github <identity> <credential-name> <subject>
  local identity="$1" credential="$2" subject="$3"
  az identity federated-credential create -g "$RG" --identity-name "$identity" -n "$credential" -o none \
    --issuer "https://token.actions.githubusercontent.com" \
    --audiences "api://AzureADTokenExchange" --subject "$subject"
  echo "  $identity trusted for $subject"
}

# The plan identity may hold read roles only, at any scope (subscription,
# resource group, state account, vault). Anything else could let it write the
# state, directly or inherited, e.g. Storage Blob Data Contributor on the
# resource group, or Contributor, which can re-enable the account's access keys.
# Roles granted through an Entra ID group aren't covered (that needs Microsoft
# Graph); the identities must never be added to groups. See the README.
# Azure only returns the assignments the caller may read, so the check needs
# read access to role assignments at subscription scope, or it would pass on a
# partial list.
assert_plan_identity_read_only() {
  local other_roles
  az rest --method get -o json \
    --url "https://management.azure.com${RG_ID%/resourceGroups/*}/providers/Microsoft.Authorization/permissions?api-version=2022-04-01" \
    | python3 -c '
import fnmatch, json, sys
want = "Microsoft.Authorization/roleAssignments/read"
for entry in json.load(sys.stdin)["value"]:
    if any(fnmatch.fnmatch(want.lower(), a.lower()) for a in entry["actions"]) \
       and not any(fnmatch.fnmatch(want.lower(), n.lower()) for n in entry["notActions"]):
        sys.exit(0)
sys.exit(1)' \
    || fail "you can't read role assignments at subscription scope, so $PLAN_IDENTITY's roles can't all be checked. Run this with Reader (or more) on the subscription."
  other_roles=$(az role assignment list --all --fill-principal-name false \
    --query "[?principalId=='${PLAN_PRINCIPAL}' && !contains(['Reader', 'Storage Blob Data Reader', 'Key Vault Reader'], roleDefinitionName)].[roleDefinitionName, scope]" \
    -o tsv) || fail "could not read the role assignments of $PLAN_IDENTITY."
  if [[ -n "$other_roles" ]]; then
    echo "$other_roles" | sed 's/^/  /' >&2
    fail "$PLAN_IDENTITY has roles beyond read access (listed above). Remove them and run this again. A role on $STATE_ACCOUNT needs its lock $STATE_LOCK lifted to be removed."
  fi
}

# --- Checks and inputs --------------------------------------------------------

echo "== Checks"
command -v az >/dev/null || fail "the Azure CLI (az) isn't installed."
command -v gh >/dev/null || fail "the GitHub CLI (gh) isn't installed."
command -v python3 >/dev/null || fail "python3 is needed to read your user ID from the Azure login."
az account show -o none 2>/dev/null || fail "not signed in to Azure: run 'az login'."
gh auth status >/dev/null 2>&1 || fail "not signed in to GitHub: run 'gh auth login'."
[[ "$(gh api "repos/${REPO}" --jq .permissions.admin)" == true ]] || fail "you need admin rights on ${REPO}."

if [[ -z "${SUBSCRIPTION_ID:-}" ]]; then
  SUBSCRIPTION_ID=$(az account list --query "[?name=='${SUBSCRIPTION_NAME}'].id | [0]" -o tsv 2>/dev/null)
  [[ -n "$SUBSCRIPTION_ID" ]] || fail "no access to the subscription ${SUBSCRIPTION_NAME}."
fi
az account set --subscription "$SUBSCRIPTION_ID"
RG_ID=$(az group show -n "$RG" --query id -o tsv 2>/dev/null) || fail "resource group ${RG} not found."
TENANT_ID=$(az account show --query tenantId -o tsv)

APPROVER=${APPROVER:-$(az group show -n "$RG" --query tags.Approver -o tsv)}
[[ "$APPROVER" == *@* ]] || fail "APPROVER must be an email address (got '${APPROVER}')."
[[ "${ALERT_EMAIL:-}" == *@* ]] || fail "ALERT_EMAIL must be set to the Teams channel's email address."

if [[ -z "${ADMIN_OBJECT_ID:-}" ]]; then
  # Read from the Azure login token: looking yourself up in the directory needs
  # Microsoft Graph, which Softcom's device policy can block.
  ADMIN_OBJECT_ID=$(az account get-access-token --query accessToken -o tsv | python3 -c '
import base64, json, sys
payload = sys.stdin.read().split(".")[1]
payload += "=" * (-len(payload) % 4)
print(json.loads(base64.urlsafe_b64decode(payload))["oid"])')
fi

echo "  subscription  ${SUBSCRIPTION_NAME}"
echo "  approver      ${APPROVER}"
echo "  administrator $(az account show --query user.name -o tsv)"
if [[ -t 0 ]]; then
  read -r -p "Continue? [y/N] " answer
  [[ "$answer" == [yY]* ]] || { echo "Stopped, nothing changed."; exit 0; }
fi

# --- 1. Terraform state storage -----------------------------------------------
# Terraform can't keep its state in an account it would have to create first.

echo "== Terraform state storage"
if az storage account show -g "$RG" -n "$STATE_ACCOUNT" -o none 2>/dev/null; then
  az storage account update -g "$RG" -n "$STATE_ACCOUNT" -o none \
    --min-tls-version TLS1_2 --allow-blob-public-access false \
    --allow-shared-key-access false --https-only true
  echo "  $STATE_ACCOUNT (exists, settings checked)"
else
  tags "Terraform state"
  az storage account create -g "$RG" -n "$STATE_ACCOUNT" -l "$LOCATION" -o none \
    --sku Standard_ZRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false --https-only true \
    --tags "${TAGS[@]}"
  echo "  $STATE_ACCOUNT (created)"
fi
STATE_ID=$(az storage account show -g "$RG" -n "$STATE_ACCOUNT" --query id -o tsv)

# Versioning and soft delete: a damaged or deleted state can be restored.
az storage account blob-service-properties update -g "$RG" -n "$STATE_ACCOUNT" -o none \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 30 \
  --enable-container-delete-retention true --container-delete-retention-days 30
echo "  versioning and 30-day soft delete on"

if [[ "$(az storage container-rm exists -g "$RG" --storage-account "$STATE_ACCOUNT" \
        -n "$STATE_CONTAINER" --query exists -o tsv)" != true ]]; then
  az storage container-rm create -g "$RG" --storage-account "$STATE_ACCOUNT" \
    -n "$STATE_CONTAINER" --public-access off -o none
fi
echo "  private container $STATE_CONTAINER"

# Creating a lock that already exists just updates it.
az lock create -n "$STATE_LOCK" --lock-type CanNotDelete -g "$RG" -o none \
  --resource "$STATE_ACCOUNT" --resource-type Microsoft.Storage/storageAccounts \
  --notes "Holds the Terraform state for ${RG}. Approver: ${APPROVER}"
echo "  delete lock $STATE_LOCK"

assign_role "$ADMIN_OBJECT_ID" User "Storage Blob Data Contributor" "$STATE_ID" "administrator"

# --- 2. GitHub Actions identities ----------------------------------------------
# Plan identity: read-only, trusted for pull requests. Anyone who can open a PR
# here could use it, so it must not be able to change anything.
# Apply identity: can change the resource group and the state, trusted only for
# the "production" environment (main only, approval required).

echo "== GitHub plan identity"
create_identity "$PLAN_IDENTITY"
PLAN_PRINCIPAL=$(az identity show -g "$RG" -n "$PLAN_IDENTITY" --query principalId -o tsv)
PLAN_CLIENT=$(az identity show -g "$RG" -n "$PLAN_IDENTITY" --query clientId -o tsv)
assign_role "$PLAN_PRINCIPAL" ServicePrincipal "Reader" "$RG_ID" "$PLAN_IDENTITY"
assign_role "$PLAN_PRINCIPAL" ServicePrincipal "Storage Blob Data Reader" "$STATE_ID" "$PLAN_IDENTITY"
assert_plan_identity_read_only
echo "  $PLAN_IDENTITY: read roles only"
trust_github "$PLAN_IDENTITY" github-pull-request "repo:${REPO}:pull_request"

echo "== GitHub apply identity"
create_identity "$APPLY_IDENTITY"
APPLY_PRINCIPAL=$(az identity show -g "$RG" -n "$APPLY_IDENTITY" --query principalId -o tsv)
APPLY_CLIENT=$(az identity show -g "$RG" -n "$APPLY_IDENTITY" --query clientId -o tsv)
assign_role "$APPLY_PRINCIPAL" ServicePrincipal "Contributor" "$RG_ID" "$APPLY_IDENTITY"
assign_role "$APPLY_PRINCIPAL" ServicePrincipal "Storage Blob Data Contributor" "$STATE_ID" "$APPLY_IDENTITY"
trust_github "$APPLY_IDENTITY" github-production "repo:${REPO}:environment:production"

# --- 3. GitHub environment and secrets ----------------------------------------

echo "== GitHub environment 'production'"
# This request sets every protection rule of the environment: anything left out
# here would be removed on a re-run. Every apply waits for an approval from any
# member of the reviewer team, and admins can't bypass that. Self-approval is
# allowed on purpose: main's ruleset already requires a second person to approve
# the pull request before it can be merged.
REVIEWER_TEAM_ID=$(gh api "orgs/${REPO%%/*}/teams/${REVIEWER_TEAM}" --jq .id)
gh api -X PUT "repos/${REPO}/environments/production" --input - >/dev/null <<JSON
{
  "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true},
  "reviewers": [{"type": "Team", "id": ${REVIEWER_TEAM_ID}}],
  "prevent_self_review": false,
  "can_admins_bypass": false,
  "wait_timer": 0
}
JSON
echo "  approval by any member of ${REVIEWER_TEAM}, no admin bypass"

# Only the "main" branch may deploy. Collect the other policies first: deleting
# while paging through the list would shift pages and could skip some.
POLICIES="repos/${REPO}/environments/production/deployment-branch-policies"
EXTRA_POLICY_IDS=$(gh api --paginate "$POLICIES" \
  --jq '.branch_policies[] | select(.name != "main" or .type != "branch") | .id')
for policy_id in $EXTRA_POLICY_IDS; do
  gh api -X DELETE "${POLICIES}/${policy_id}" >/dev/null
  echo "  removed extra deployment policy ${policy_id}"
done
gh api --paginate "$POLICIES" --jq '.branch_policies[] | select(.name == "main" and .type == "branch") | .id' \
  | grep -q . || gh api -X POST "$POLICIES" -f name=main -f type=branch >/dev/null
echo "  only main can deploy"

echo "== GitHub secrets (masked in the public workflow logs)"
gh secret set AZURE_TENANT_ID       --repo "$REPO" --body "$TENANT_ID"
gh secret set AZURE_SUBSCRIPTION_ID --repo "$REPO" --body "$SUBSCRIPTION_ID"
gh secret set AZURE_CLIENT_ID_PLAN  --repo "$REPO" --body "$PLAN_CLIENT"
gh secret set AZURE_CLIENT_ID_APPLY --repo "$REPO" --body "$APPLY_CLIENT"
gh secret set TF_APPROVER           --repo "$REPO" --body "$APPROVER"
gh secret set TF_ALERT_EMAIL        --repo "$REPO" --body "$ALERT_EMAIL"

# --- 4. Key Vault access ------------------------------------------------------
# The apply identity can't grant roles, so vault access is set here. The GitHub
# identities get Key Vault Reader: vault settings only, no secret values.
# Terraform needs it to read some vault settings when it refreshes the state.

echo "== Key Vault access"
# Listing returns nothing when the vault doesn't exist, and fails on real errors
# (sign-in, permissions, network), which must stop the script.
VAULT_ID=$(az keyvault list -g "$RG" --query "[?name=='${VAULT}'].id | [0]" -o tsv) \
  || fail "could not check whether ${VAULT} exists."
if [[ -n "$VAULT_ID" ]]; then
  assign_role "$ADMIN_OBJECT_ID" User "Key Vault Secrets Officer" "$VAULT_ID" "administrator"
  assign_role "$PLAN_PRINCIPAL" ServicePrincipal "Key Vault Reader" "$VAULT_ID" "$PLAN_IDENTITY"
  assign_role "$APPLY_PRINCIPAL" ServicePrincipal "Key Vault Reader" "$VAULT_ID" "$APPLY_IDENTITY"
  echo "  role assignments can take a few minutes to apply"
else
  echo "  skipped: $VAULT doesn't exist yet. Run this again after Terraform creates it."
fi

echo "Done."
