#!/usr/bin/env bash
set -euo pipefail

RESOURCE_GROUP="${RESOURCE_GROUP:-agentlab-rg}"

group_exists="$(az group exists --name "$RESOURCE_GROUP" --output tsv)"
case "$group_exists" in
  false)
    echo "Resource group already deleted: $RESOURCE_GROUP"
    exit 0
    ;;
  true) ;;
  *)
    echo "Unexpected resource group status: $group_exists" >&2
    exit 1
    ;;
esac

echo "Active subscription:"
az account show --query '{Name:name,ID:id}' --output table
echo "Resources in $RESOURCE_GROUP:"
az resource list \
  --resource-group "$RESOURCE_GROUP" \
  --query "[].{Name:name,Type:type}" \
  --output table

echo "Deleting this group permanently removes the AKS cluster, Azure OpenAI account, and all other resources in it."
read -r -p "Type $RESOURCE_GROUP to confirm deletion: " confirmation
if [[ "$confirmation" != "$RESOURCE_GROUP" ]]; then
  echo "Deletion cancelled."
  exit 1
fi

az group delete \
  --name "$RESOURCE_GROUP" \
  --yes \
  --output none

echo "Resource group deleted: $RESOURCE_GROUP"
