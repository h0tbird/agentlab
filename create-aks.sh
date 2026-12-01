#!/usr/bin/env bash
set -euo pipefail

# Keep the lab in one resource group so delete-lab.sh can remove it later.
RESOURCE_GROUP="${RESOURCE_GROUP:-agentlab-rg}"
CLUSTER_NAME="${CLUSTER_NAME:-agentlab}"
LOCATION="${LOCATION:-spaincentral}"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-1.37.1}"
OPENAI_ACCOUNT_NAME="${OPENAI_ACCOUNT_NAME:-${CLUSTER_NAME}-openai}"
OPENAI_DEPLOYMENT_CAPACITY="${OPENAI_DEPLOYMENT_CAPACITY:-1}"
SUBSTRATE_VERSION="${SUBSTRATE_VERSION:-1.0.1}"

# Check local tools before making any changes in Azure.
for tool in az kubectl helm kagent; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Missing required command: $tool" >&2
    exit 1
  fi
done

# The subscription must opt in to the services behind Azure OpenAI and AKS.
# Registration is a one-time operation; wait until it completes.
# UI: Subscriptions → your subscription → Settings → Resource providers
for provider in Microsoft.CognitiveServices Microsoft.ContainerService; do
  if [[ "$(az provider show \
    --namespace "$provider" \
    --query registrationState \
    --output tsv)" != "Registered" ]]; then

    echo "Registering Azure resource provider: $provider"
    az provider register \
      --namespace "$provider" \
      --wait \
      --output none
  fi
done

# GPT-5 mini needs Global Standard quota. Check before creating billable
# resources rather than failing after the account or cluster already exists.
default_model_quota="$(az cognitiveservices usage list \
  --location "$LOCATION" \
  --query "[?name.value=='OpenAI.GlobalStandard.gpt-5-mini'].limit | [0]" \
  --output tsv)"
if [[ -z "$default_model_quota" || "$default_model_quota" == "0" || "$default_model_quota" == "0.0" ]]; then
  echo "No Global Standard quota for gpt-5-mini in $LOCATION; request quota before creating the lab" >&2
  exit 1
fi

# Put the lab resources in a dedicated group for easy cleanup.
# UI: Subscriptions → your subscription → Resource groups
az group create \
  --name "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --output none

# This account hosts the GPT models; it does not support Anthropic models.
# UI: Subscriptions → your subscription → Resource groups → your resource group → Cognitive Services accounts
if [[ "$(az cognitiveservices account list \
  --resource-group "$RESOURCE_GROUP" \
  --query "[?name=='${OPENAI_ACCOUNT_NAME}'] | length(@)" \
  --output tsv)" == "0" ]]; then

  echo "Creating Azure OpenAI account: $OPENAI_ACCOUNT_NAME"

  az cognitiveservices account create \
    --resource-group "$RESOURCE_GROUP" \
    --name "$OPENAI_ACCOUNT_NAME" \
    --location "$LOCATION" \
    --kind OpenAI \
    --sku S0 \
    --yes \
    --output none
else
  echo "Azure OpenAI account already exists: $OPENAI_ACCOUNT_NAME"
fi

# Each model needs a deployment with its own Global Standard capacity. Skip
# names that already exist so rerunning the script does not recreate them.
# UI: Subscriptions → your subscription → Resource groups → your resource group → Cognitive Services accounts → your Azure OpenAI account → Deployments
for model_spec in gpt-4.1-mini:2025-04-14 gpt-5-mini:2025-08-07; do
  IFS=: read -r model model_version <<< "$model_spec"
  if [[ "$(az cognitiveservices account deployment list \
    --resource-group "$RESOURCE_GROUP" \
    --name "$OPENAI_ACCOUNT_NAME" \
    --query "[?name=='${model}'] | length(@)" \
    --output tsv)" == "0" ]]; then

    echo "Deploying Azure OpenAI model: $model"

    az cognitiveservices account deployment create \
      --resource-group "$RESOURCE_GROUP" \
      --name "$OPENAI_ACCOUNT_NAME" \
      --deployment-name "$model" \
      --model-format OpenAI \
      --model-name "$model" \
      --model-version "$model_version" \
      --sku-name GlobalStandard \
      --sku-capacity "$OPENAI_DEPLOYMENT_CAPACITY" \
      --output none
  else
    echo "Azure OpenAI deployment already exists: $model"
  fi
done

# kagent will use this URL to send requests to the deployed GPT model.
openai_endpoint="$(az cognitiveservices account show \
  --resource-group "$RESOURCE_GROUP" \
  --name "$OPENAI_ACCOUNT_NAME" \
  --query properties.endpoint \
  --output tsv)"
echo "Azure OpenAI endpoint: $openai_endpoint"

# AKS runs kagent and its dependencies on a single test node.
# UI: Subscriptions → your subscription → Resource groups → your resource group → Kubernetes services
if [[ "$(az aks list \
  --resource-group "$RESOURCE_GROUP" \
  --query "[?name=='${CLUSTER_NAME}'] | length(@)" \
  --output tsv)" == "0" ]]; then

  echo "Creating AKS cluster: $CLUSTER_NAME"

  az aks create \
    --resource-group "$RESOURCE_GROUP" \
    --name "$CLUSTER_NAME" \
    --node-count 1 \
    --kubernetes-version "$KUBERNETES_VERSION" \
    --generate-ssh-keys \
    --output none
else
  echo "AKS cluster already exists: $CLUSTER_NAME"
fi

# Make kubectl and the kagent installer point at the cluster just created.
# UI: Subscriptions → your subscription → Resource groups → your resource group → Kubernetes services → your AKS cluster → Connect
az aks get-credentials \
  --resource-group "$RESOURCE_GROUP" \
  --name "$CLUSTER_NAME" \
  --overwrite-existing

kubectl --context "$CLUSTER_NAME" get nodes

# The installer and Helm use the current context, not the explicit --context
# used above. Stop rather than install into some other cluster.
current_context="$(kubectl config current-context)"
if [[ "$current_context" != "$CLUSTER_NAME" ]]; then
  echo "Expected Kubernetes context $CLUSTER_NAME, got $current_context" >&2
  exit 1
fi

# The kagent CLI installs its CRDs, Agent Substrate, a development database,
# and the controller in dependency order. Its config and values are temporary.
kagent_config_dir="$(mktemp -d)"
trap 'rm -f "$kagent_config_dir/config.yaml" "$kagent_config_dir/values.yaml"; rmdir "$kagent_config_dir"' EXIT

cat > "$kagent_config_dir/config.yaml" <<EOF
install:
  defaultModelProvider: AzureOpenAI
  kagent:
    valuesFiles: [values.yaml]
  substrate:
    version: "$SUBSTRATE_VERSION"
EOF

cat > "$kagent_config_dir/values.yaml" <<EOF
providers:
  azureOpenAI:
    model: gpt-5-mini
    config:
      apiFormat: responses
      apiVersion: ""
      azureDeployment: gpt-5-mini
      azureEndpoint: "$openai_endpoint"
EOF

# Pass the account key only through the installer environment; its Helm chart
# stores the key in a Kubernetes Secret for the default model.
azure_openai_api_key="$(az cognitiveservices account keys list \
  --resource-group "$RESOURCE_GROUP" \
  --name "$OPENAI_ACCOUNT_NAME" \
  --query key1 \
  --output tsv)"
if [[ -z "$azure_openai_api_key" ]]; then
  echo "Azure OpenAI account key is empty: $OPENAI_ACCOUNT_NAME" >&2
  exit 1
fi

AZURE_OPENAI_API_KEY="$azure_openai_api_key" \
  kagent --config "$kagent_config_dir/config.yaml" install --namespace kagent
unset azure_openai_api_key

kubectl --context "$CLUSTER_NAME" rollout status \
  deployment/kagent-controller --namespace kagent --timeout=300s
