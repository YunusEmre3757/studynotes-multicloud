# StudyNotes: a multi-cloud study notes sharing app

Students sign in with Microsoft Entra ID, upload course notes (PDF, text, images), and download notes shared by classmates.
Each upload goes to a private bucket, where an event-triggered function processes it (counts pages or words and records the size) and marks the note as processed in the database.

The app is deliberately small; the focus of the project is the cloud architecture.

- **Live app:** https://jolly-field-0a2c4cc0f.6.azurestaticapps.net (sign-in limited to the project's Entra tenant)
- **Demo video:** _link added after recording_

## Architecture

```mermaid
flowchart LR
    user([Student's browser])

    subgraph Azure
        swa[Static Web Apps<br/>front end HTML/JS]
        entra[Microsoft Entra ID<br/>app registration]
        func[Azure Functions<br/>Flex Consumption<br/>Python API]
        kv[(Key Vault<br/>AWS access key)]
        appi[Application Insights]
        tfstate[(Storage account<br/>Terraform state)]
    end

    subgraph AWS
        s3[(S3 bucket<br/>private)]
        lambda[Lambda<br/>processor]
        ddb[(DynamoDB<br/>notes table)]
    end

    ga[Google Analytics 4]
    gh[GitHub Actions]

    user -->|loads page| swa
    user -->|sign in, gets token| entra
    user -->|"REST + Bearer token"| func
    user -->|events| ga
    func -->|validates JWT with Entra keys| entra
    func -->|Key Vault reference| kv
    func -->|PutObject / presigned GET| s3
    func -->|Put / Scan / Get| ddb
    s3 -->|ObjectCreated event| lambda
    lambda -->|status = processed| ddb
    func --> appi
    gh -->|OIDC, terraform + deploy| Azure
    gh -->|OIDC, terraform| AWS
```

### Request flow

1. The browser loads the static front end from **Azure Static Web Apps**.
2. The user signs in with **Microsoft Entra ID** (MSAL.js). The front end gets an access token for the `api://<client-id>/access_as_user` scope.
3. The front end calls the **Azure Functions** API with the token. The API validates the signature (Entra JWKS), the issuer, the audience and the scope on every request.
4. On upload, the API writes a `pending` record to **DynamoDB** and puts the file into the private **S3** bucket. To reach AWS, it uses an IAM access key that lives only in **Azure Key Vault** and is injected through Key Vault references.
5. The S3 `ObjectCreated` event triggers the **Lambda** function (not HTTP). It reads the file, extracts the metadata and sets the record to `processed`. The front end polls until the status changes.
6. Downloads use short-lived (5 minute) **S3 presigned URLs** created by the API, so the bucket is never public.
7. The front end sends **GA4** events: `upload_note` (custom, with `course` and `file_type`), `download_note`, `filter_notes` and `login`.

### Which component runs on which cloud, and why

| Component | Cloud | Service | Why here |
|---|---|---|---|
| Web interface | Azure | Static Web Apps (Free) | Free static hosting with HTTPS and a global CDN, close to Entra ID. |
| Authentication | Azure | Microsoft Entra ID app registration | Required by the brief; it is native to Azure. |
| Backend API | Azure | Functions, Flex Consumption (Python 3.11) | Scales to zero, generous free grant, managed identity for Key Vault. |
| Secrets | Azure | Key Vault (RBAC) | The API reads the AWS key through Key Vault references and a managed identity: no secret appears in code, the repository or app settings. |
| Monitoring | Azure | Application Insights + Log Analytics | API logs and failures. |
| Terraform state | Azure | Storage account (Entra auth, versioning) | One remote backend for every stack. Shared keys are disabled. |
| Object storage | AWS | S3, private bucket, SSE, all public access blocked | Cheap, durable, and has native event notifications for the function. |
| Serverless function | AWS | Lambda (Python 3.12), triggered by S3 `ObjectCreated` | Event-driven processing; always free tier of 1M requests per month. |
| Database | AWS | DynamoDB on-demand | Serverless, free tier 25 GB, no idle cost. It sits next to the Lambda that updates it. |
| Analytics | Google | GA4 | Required by the brief. |

**Regions:** Azure resources are in North Europe and AWS resources are in eu-north-1 (Stockholm). The Static Web App resource is registered in East US 2. The Free plan is offered in only a few regions, and West Europe does not accept new Free Trial customers. This does not affect users, because Static Web Apps serves content from its global edge network.

**How the two clouds talk to each other:** the Azure Function calls the AWS S3 and DynamoDB APIs (boto3) with a least-privilege IAM user, whose key is stored in Azure Key Vault. The Azure Terraform stack reads the outputs of the AWS stack through `terraform_remote_state` and writes the key into Key Vault, so the key is never handled by hand.

## Repository layout

```
frontend/            static HTML/JS/CSS (MSAL.js, GA4)
api/                 Azure Functions app (Python): function_app.py, auth.py (JWT validation)
lambda/              AWS Lambda triggered by S3 uploads
infra/bootstrap/     state storage, GitHub OIDC identities, budget alerts (run once)
infra/aws/           S3, DynamoDB, Lambda, IAM
infra/azure/         Static Web App, Functions, Key Vault, Entra app, App Insights
.github/workflows/   pr.yml (checks + plan), deploy.yml (apply + deploy), destroy.yml (manual)
```

## CI/CD (GitHub Actions, OIDC only)

- **Pull request to `main`** (`pr.yml`): Python compile and import check, JavaScript syntax check, `terraform fmt -check`, then `terraform init/validate/plan` for both stacks. The plan summary is posted as a PR comment.
- **Merge to `main`** (`deploy.yml`): `terraform apply` for AWS and then Azure; deploy the Function App (remote build); generate `config.js` from Terraform outputs; deploy the Static Web App; run a smoke test against `/api/health`.
- **Manual** (`destroy.yml`): `terraform destroy` for both app stacks.

Examples in this repository: [PR #1](../../pull/1) (sign-in fix) and [PR #2](../../pull/2) (download fix). On each, the checks and the plan ran on the pull request, the plan summary was posted as a comment ("No changes" on both clouds), and the merge triggered the deploy.

Cloud access uses **OIDC** only: the Entra app `github-studynotes-ci` has federated credentials for `main` and for pull requests, and the AWS IAM role `github-studynotes-ci` trusts GitHub's OIDC provider for this repository. GitHub sends the *immutable* subject format for this repository (`repo:owner@<id>/name@<id>:...`), so both the immutable and the classic formats are trusted. The repository contains no cloud credentials. The GitHub repository *variables* are identifiers, not secrets. Even the Static Web Apps deployment token is fetched at run time with `az` and masked.

## How to deploy

Prerequisites: Terraform >= 1.6, Azure CLI, AWS CLI v2, GitHub CLI, an Azure subscription, an AWS account.

```bash
# 0. Sign in
az login
aws login            # or aws configure
gh auth login

# 1. Bootstrap (once): state storage, OIDC identities, budgets
cd infra/bootstrap
cp terraform.tfvars.example terraform.tfvars    # fill in subscription id and alert e-mail
terraform init && terraform apply
#    then move the bootstrap state into the new storage account:
#    create backend.tf (see the comment in infra/bootstrap/backend.tf.example) and run
terraform init -migrate-state

# 2. Store the bootstrap outputs as GitHub repository variables
gh variable set AZURE_CLIENT_ID       --body "$(terraform output -raw azure_client_id)"
gh variable set AZURE_TENANT_ID       --body "$(terraform output -raw azure_tenant_id)"
gh variable set AZURE_SUBSCRIPTION_ID --body "$(terraform output -raw azure_subscription_id)"
gh variable set AWS_ROLE_ARN          --body "$(terraform output -raw aws_role_arn)"
gh variable set TFSTATE_RG            --body "$(terraform output -raw tfstate_resource_group)"
gh variable set TFSTATE_SA            --body "$(terraform output -raw tfstate_storage_account)"
gh variable set CI_OBJECT_ID          --body "$(terraform output -raw azure_ci_object_id)"
gh variable set ADMIN_OBJECT_ID       --body "$(terraform output -raw admin_object_id)"
gh variable set GA_MEASUREMENT_ID     --body "G-XXXXXXXXXX"

# 3. Push to main: the Deploy workflow creates everything else and deploys the app.
```

To run the app stacks by hand, use the same backend arguments as CI:
`terraform init -backend-config=resource_group_name=<TFSTATE_RG> -backend-config=storage_account_name=<TFSTATE_SA>`
with `TF_VAR_*` values in a local `terraform.tfvars` (git-ignored). Apply `infra/aws` first, then `infra/azure`.

**Tear down:** run the *Destroy (manual)* workflow, or `terraform destroy` in `infra/azure` and then `infra/aws`.

## What was created by hand, and why

| Item | Why it is not in Terraform |
|---|---|
| Azure subscription, AWS account, GitHub repository | They must exist before any Terraform can run. |
| The **bootstrap stack is applied from a laptop**, not CI | It creates the CI identities and the state storage that the pipeline needs to start: a chicken-and-egg problem. It is still Terraform code, and its state was migrated to the remote backend afterwards. The Azure part was applied first (`-target`), and the AWS part followed once the AWS account was ready. |
| First apply of the app stacks from a laptop | Done once, for faster debugging, with the same code and the same remote state. Every change after that went through the pipeline: PR, plan, merge, apply. |
| GitHub repository variables (`gh variable set`) | Configuration of GitHub itself, not a cloud resource. The values come from the bootstrap outputs. |
| Google Analytics 4 property | GA4 is not on Azure or AWS, and the Terraform GA provider needs a separate Google Cloud project. Only the measurement id (public) is used. |

## Security notes

- No secrets in the code, the repository or the Git history. `*.tfvars`, `config.js` and Terraform state are git-ignored.
- The S3 bucket blocks all public access; files are reached only through 5 minute presigned URLs.
- The API validates the Entra access token on every call, including the signature, issuer, audience and `access_as_user` scope. Only the owner can delete a note.
- The AWS key used by Azure is scoped to one bucket prefix and one table, and is stored only in Key Vault (RBAC; only the Function's managed identity can read it).
- The Function App and the state storage use Entra ID / managed identity; storage shared keys are disabled.

## Cost

Budget alerts of **USD 5 per month** were created on both accounts by Terraform (`infra/bootstrap`) in the first apply on each account, before any application resource, with alerts at 80 % actual and 100 % forecasted.

| Service | Pricing used | Expected monthly cost |
|---|---|---|
| Static Web Apps | Free plan | $0 |
| Azure Functions Flex Consumption | Free grant of 100k GB-s and 250k executions | $0 |
| Key Vault | $0.03 per 10k operations | < $0.01 |
| Storage (state + function package) | a few MB, LRS | < $0.05 |
| Application Insights / Log Analytics | 5 GB free | $0 |
| S3 | a few MB; free tier | $0 |
| Lambda | always free tier of 1M requests | $0 |
| DynamoDB on-demand | free tier of 25 GB | $0 |
| **Total** | | **≈ $0, under $1 in the worst case** |

Actual cost (Azure Cost Management and AWS Billing):

![Azure cost](docs/cost-azure.png)

![AWS cost](docs/cost-aws.png)

## Problems met and how they were solved

| Problem | Cause | Fix |
|---|---|---|
| `RequestDisallowedByAzure` creating storage | West Europe does not accept new Free Trial customers | Azure resources moved to North Europe; the Static Web App to East US 2 (served from the global edge anyway) |
| AWS sign-in refused in eu-central-1 | The AWS account is set up for eu-north-1 | AWS stack moved to eu-north-1 (Stockholm) |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` in CI | GitHub uses the immutable OIDC subject for this repository | Trust both subject formats on AWS and Azure |
| Sign-in popup showed the app again and never finished | The app loaded inside the MSAL popup and consumed the response | Switched to the redirect flow (PR #1) |
| Download returned `SignatureDoesNotMatch` | Presigned URLs were signed for the global S3 host, then redirected to the regional host | S3 client uses the regional endpoint with SigV4 (PR #2) |
| Perpetual Terraform diff | The Entra identifier URI and the SWA repository fields are set outside the main resource | `lifecycle { ignore_changes }` on those fields |

## What I would improve

- Replace the static AWS access key with **workload identity federation**: the Function's managed identity token exchanged for AWS credentials with `AssumeRoleWithWebIdentity`, so no long-lived key exists at all.
- Thumbnails or PDF previews in the Lambda (Pillow / pdf parsing layer).
- Upload straight from the browser to S3 with presigned POST, to support files larger than 5 MB.
- Separate `dev` and `prod` environments with Terraform workspaces and GitHub environments with approval.

## Contribution

| Member | Contribution |
|---|---|
| Yunus Emre | Everything: architecture, application code, Terraform, CI/CD, README and demo. Built with the help of an AI coding assistant (Claude Code). |
