# agentlab
An agentic platform just for fun.

## Create an AKS cluster, Azure OpenAI deployments, and kagent

Install the Azure CLI, `kubectl`, Helm 3, and the [kagent 1.0 CLI](https://kagent.dev/docs/kagent/latest/setup/installation/#install-kagent).
Sign in with `az login`, and select the desired subscription with
`az account set --subscription <subscription-id>`. The subscription must allow
you to register the `Microsoft.CognitiveServices` and `Microsoft.ContainerService`
resource providers; the script registers them if needed and waits for
registration to finish. Then run:

```bash
./create-aks.sh
```

This creates a billable, single-node test cluster, an Azure OpenAI account with
`gpt-4.1-mini` (version `2025-04-14`) and `gpt-5-mini` (version `2025-08-07`)
Global Standard deployments, and
kagent 1.0 with Agent Substrate and a development PostgreSQL database in the
active subscription. The installer configures the default kagent model to use
Azure OpenAI `gpt-5-mini` through the Responses API. By default, the script
uses resource group `agentlab-rg`, cluster name `agentlab`, region `spaincentral`
(Madrid), and OpenAI account name `agentlab-openai`. Account names must be
globally unique; override these settings as needed:

```bash
RESOURCE_GROUP=my-rg CLUSTER_NAME=my-aks LOCATION=francecentral \
  OPENAI_ACCOUNT_NAME=my-unique-openai ./create-aks.sh
```

The script skips Azure resources and deployments that already exist and reruns
the kagent installer to reconcile its installation. Deployment creation requires
access to the models and sufficient Global Standard quota in the selected region;
`OPENAI_DEPLOYMENT_CAPACITY` sets the capacity of each new deployment in
thousands of tokens per minute (default `1`). The script checks for
`gpt-5-mini` quota before creating resources. The subscription currently has
Global Standard quota for this model in Spain Central; request quota in Foundry
under **Manage → Quota** if it is unavailable in your subscription. kagent 1.0 requires Kubernetes
1.37 or later (the script defaults to `1.37.1`) and installs a development
database that is not intended for production. The script pins the Substrate
charts to `1.0.1` (`SUBSTRATE_VERSION` overrides this) because some kagent CLI
builds report the Substrate chart version as `dev`.

The installer reads the account key from Azure and stores it in the kagent
namespace as a Kubernetes Secret. The script does not print or persist the key;
the kagent CLI uses a temporary private Helm values file during installation.
To use another deployment, create another `ModelConfig` with provider
`AzureOpenAI`, `model` and `azureOpenAI.azureDeployment` set to `gpt-4.1-mini`,
the printed endpoint, and the installed Secret
`kagent-azure-openai` with key `AZUREOPENAI_API_KEY`. The default GPT-5 mini
configuration uses `azureOpenAI.apiFormat: responses` without an API version.
See the [kagent Azure OpenAI guide](https://kagent.dev/docs/kagent/latest/setup/model-providers/azure-openai/)
for `ModelConfig` details.

## Shut down the lab

To stop ongoing lab resource charges, delete the entire resource group:

```bash
./delete-lab.sh
```

The script shows the active subscription and resources, then asks you to type
the resource group name before deleting it. **This permanently deletes the AKS
cluster, kagent and its database, the Azure OpenAI account and deployments,
and any other resources in that group.** If you used a different group, run
`RESOURCE_GROUP=my-rg ./delete-lab.sh`. The AKS-managed resource group is
normally removed when the AKS cluster is deleted. Azure billing may still show
charges incurred before deletion after the group is gone. To recreate the lab,
run `./create-aks.sh` again.
