# 📚 StudyNotes: multi-cloud study notes sharing

[![Deploy](https://github.com/YunusEmre3757/studynotes-multicloud/actions/workflows/deploy.yml/badge.svg)](https://github.com/YunusEmre3757/studynotes-multicloud/actions/workflows/deploy.yml)
[![PR checks](https://github.com/YunusEmre3757/studynotes-multicloud/actions/workflows/pr.yml/badge.svg)](https://github.com/YunusEmre3757/studynotes-multicloud/actions/workflows/pr.yml)
![Azure](https://img.shields.io/badge/Azure-front%20end%20%C2%B7%20API%20%C2%B7%20secrets-0078D4?logo=microsoftazure&logoColor=white)
![AWS](https://img.shields.io/badge/AWS-storage%20%C2%B7%20function%20%C2%B7%20database-FF9900?logo=amazonwebservices&logoColor=white)
![Terraform](https://img.shields.io/badge/IaC-Terraform-7B42BC?logo=terraform&logoColor=white)
![Cost](https://img.shields.io/badge/cost-%E2%89%88%20%240-2ea44f)

Students sign in with **Microsoft Entra ID**, upload course notes (PDF, text, images), and download notes shared by classmates.
Every upload lands in a **private bucket on AWS**. The upload **event triggers a function** that reads the file, counts the pages or words, and marks the note as processed in the database.

The app is deliberately small; the focus of the project is the **cloud architecture**.

| | |
|---|---|
| 🌐 **Live app** | https://jolly-field-0a2c4cc0f.6.azurestaticapps.net (sign-in limited to the project's Entra tenant) |
| 🎬 **Demo video** | _link added after recording_ |
| 🔁 **Pipeline examples** | [PR #1](../../pull/1) · [PR #2](../../pull/2) · [PR #3](../../pull/3): plan on the PR, deploy on merge |
| 👤 **Author** | Yunus Emre (individual project) |

## Contents

1. [Requirement checklist](#-requirement-checklist)
2. [Architecture](#-architecture)
3. [Which component runs on which cloud, and why](#-which-component-runs-on-which-cloud-and-why)
4. [Security and secrets](#-security-and-secrets)
5. [Application details](#-application-details)
6. [Infrastructure as code](#-infrastructure-as-code)
7. [CI/CD](#-cicd)
8. [How to deploy](#-how-to-deploy)
9. [Created by hand](#-created-by-hand-and-why)
10. [Cost](#-cost)
11. [Problems met and how they were solved](#-problems-met-and-how-they-were-solved)
12. [What I would improve](#-what-i-would-improve)
13. [Contribution](#-contribution)

---

## ✅ Requirement checklist

| # | Requirement | How it is met | Where |
|:-:|---|---|---|
| 1 | **Multi-cloud** | Front end, API, secrets and auth on **Azure**; object storage, event function and database on **AWS**. The Azure API calls AWS S3 and DynamoDB on every request. | [`infra/azure`](infra/azure), [`infra/aws`](infra/aws) |
| 2 | **Web interface** | Static HTML/JS on **Azure Static Web Apps** (Free) | [`frontend/`](frontend) |
| 3 | **Backend** | Python API on **Azure Functions** (Flex Consumption, scales to zero) | [`api/function_app.py`](api/function_app.py) |
| 4 | **Database** | **DynamoDB** on-demand table `studynotes-notes` | [`infra/aws/main.tf`](infra/aws/main.tf) |
| 5 | **Serverless function (event)** | **AWS Lambda** triggered by the S3 `ObjectCreated` event, not by HTTP | [`lambda/processor.py`](lambda/processor.py) |
| 6 | **Object storage (private)** | **S3** bucket with all public access blocked, SSE, owner-enforced; files are reached only through 5-minute presigned URLs | [`infra/aws/main.tf`](infra/aws/main.tf) |
| 7 | **Secrets** | The AWS key lives only in **Azure Key Vault**; the Function reads it through Key Vault references and its managed identity | [`infra/azure/main.tf`](infra/azure/main.tf) |
| 8 | **Authentication** | **Entra ID** sign-in (MSAL.js). The backend validates the JWT signature, issuer, audience, expiry and scope | [`api/auth.py`](api/auth.py) |
| 9 | **Analytics** | **GA4** with the custom event `upload_note` (plus `download_note`, `filter_notes`, `login`) | [`frontend/app.js`](frontend/app.js) |
| 10 | **Infrastructure as code** | **Terraform**: three stacks, all state remote in Azure Storage | [`infra/`](infra) |
| 11 | **CI/CD** | **GitHub Actions**: checks and `terraform plan` on PRs, apply and deploy on merge; **OIDC only** for both clouds | [`.github/workflows/`](.github/workflows) |
| ➕ | **Budget alerts** | USD 5 per month on both accounts, created by Terraform before any app resource | [`infra/bootstrap/main.tf`](infra/bootstrap/main.tf) |

---

## 🏗 Architecture

```mermaid
flowchart LR
    user([👩‍🎓 Student's browser])

    subgraph Azure["☁️ Microsoft Azure (North Europe)"]
        swa["Static Web Apps<br/>front end"]
        entra["Entra ID<br/>app registration"]
        func["Functions (Flex)<br/>Python API"]
        kv[("Key Vault<br/>AWS access key")]
        appi["Application Insights"]
        tfstate[("Storage<br/>Terraform state")]
    end

    subgraph AWS["☁️ Amazon Web Services (eu-north-1)"]
        s3[("S3 bucket<br/>private")]
        lambda["Lambda<br/>processor"]
        ddb[("DynamoDB<br/>notes")]
    end

    ga["📊 Google Analytics 4"]
    gh["⚙️ GitHub Actions"]

    user -->|loads page| swa
    user -->|sign in| entra
    user -->|"REST + Bearer token"| func
    user -.->|events| ga
    func -->|validate JWT| entra
    func -->|Key Vault reference| kv
    func -->|"PutObject · presigned GET"| s3
    func -->|"Put · Scan · Get"| ddb
    s3 ==>|ObjectCreated event| lambda
    lambda -->|status = processed| ddb
    func -.-> appi
    gh -.->|"OIDC · terraform · deploy"| Azure
    gh -.->|"OIDC · terraform"| AWS

    classDef azure fill:#e8f1fb,stroke:#0078D4,color:#0b3a66
    classDef aws fill:#fff4e5,stroke:#FF9900,color:#663c00
    class swa,entra,func,kv,appi,tfstate azure
    class s3,lambda,ddb aws
```

### Upload flow, step by step

```mermaid
sequenceDiagram
    autonumber
    actor U as Student
    participant W as Static Web App (Azure)
    participant E as Entra ID (Azure)
    participant F as Functions API (Azure)
    participant D as DynamoDB (AWS)
    participant S as S3 (AWS)
    participant L as Lambda (AWS)

    U->>W: open site
    U->>E: sign in (redirect)
    E-->>U: access token (scope access_as_user)
    U->>F: POST /api/notes + file + Bearer token
    F->>F: validate JWT (signature, iss, aud, exp, scp)
    F->>D: PutItem status = pending
    F->>S: PutObject notes/{id}/{file}
    F-->>U: 201 Created
    S-)L: ObjectCreated event
    L->>S: GetObject
    L->>D: UpdateItem status = processed, pages/words, size
    U->>F: GET /api/notes (polling)
    F-->>U: note is processed ✅
```

---

## ☁ Which component runs on which cloud, and why

| Component | Cloud | Service · resource name | Why here |
|---|:-:|---|---|
| Web interface | 🔷 Azure | Static Web Apps (Free) · `swa-studynotes-*` | Free hosting with HTTPS and a global CDN |
| Authentication | 🔷 Azure | Entra ID app registration · `studynotes` | Required by the brief; native to Azure |
| Backend API | 🔷 Azure | Functions, Flex Consumption, Python 3.11 · `func-studynotes-*` | Scales to zero, free grant, managed identity for Key Vault |
| Secrets | 🔷 Azure | Key Vault (RBAC) · `kv-studynotes-*` | Key Vault references let the API use the AWS key without the value ever appearing in app settings |
| Monitoring | 🔷 Azure | Application Insights + Log Analytics | API logs, failures and performance |
| Terraform state | 🔷 Azure | Storage account · `stnotestf*` (Entra auth, versioning, no shared keys) | One remote backend for every stack |
| Object storage | 🔶 AWS | S3 · `studynotes-files-*` | Cheap and durable, with native event notifications for the function |
| Event function | 🔶 AWS | Lambda, Python 3.12 · `studynotes-processor` | Event-driven processing; 1M requests per month are always free |
| Database | 🔶 AWS | DynamoDB on-demand · `studynotes-notes` | Serverless, no idle cost, next to the Lambda that updates it |
| Analytics | 🟡 Google | GA4 property | Required by the brief |

### How the two clouds talk to each other

| Direction | What | How it authenticates |
|---|---|---|
| Azure API → AWS S3 | upload files, create presigned download URLs, delete | IAM user `studynotes-azure-api`, limited to `notes/*` of this one bucket |
| Azure API → AWS DynamoDB | create, list, read and delete notes | same IAM user, limited to this one table |
| AWS S3 → AWS Lambda | `ObjectCreated` event on `notes/` | resource policy (`lambda:InvokeFunction` from this bucket only) |
| Azure Terraform → AWS Terraform state | reads bucket, table and key outputs | `terraform_remote_state` on the shared Azure backend |

**Regions:** Azure resources are in **North Europe**; AWS resources are in **eu-north-1 (Stockholm)**. The Static Web App resource is registered in East US 2: the Free plan is offered in only a few regions, and West Europe does not accept new Free Trial customers. Users are not affected, because Static Web Apps serves content from its global edge.

---

## 🔐 Security and secrets

| Secret / credential | Stored in | Who can read it | How it is used |
|---|---|---|---|
| AWS access key for the API | **Azure Key Vault** (written by Terraform from the AWS stack output) | Function App managed identity (*Key Vault Secrets User*); CI and admin (*Secrets Officer*) | App setting is only `@Microsoft.KeyVault(VaultName=…;SecretName=…)`; the platform resolves it at run time |
| Cloud access for CI | **nowhere**: OIDC federation | GitHub Actions runs of this repository (`main` and pull requests only) | Short-lived tokens for Azure (federated credential) and AWS (`AssumeRoleWithWebIdentity`) |
| Static Web Apps deploy token | **nowhere** | CI identity | Fetched at run time with `az staticwebapp secrets list` and masked in logs |
| Function storage access | **nowhere** | Function managed identity (*Storage Blob Data Owner*) | `AzureWebJobsStorage__accountName`, so no connection string; shared keys are disabled |
| Terraform state | Azure Storage, private | CI and admin (*Storage Blob Data Contributor*) | Entra ID auth only, blob versioning on |

Other measures:
- ✅ No secrets in code, the repository or the Git history. `*.tfvars`, `config.js` and Terraform state are git-ignored.
- ✅ The API validates **every** request: RS256 signature against the Entra JWKS, issuer, audience, expiry, and the `access_as_user` scope. Only the owner can delete a note.
- ✅ The S3 bucket blocks all public access and uses SSE. Downloads go through presigned URLs that expire after **5 minutes**.
- ✅ Uploads are limited to 5 MB and to PDF, TXT, MD, PNG and JPG files.
- ✅ CORS on the API allows only the Static Web App origin (and localhost for development).

---

## 🧩 Application details

### API endpoints (Azure Functions)

| Method | Route | Auth | What it does |
|---|---|:-:|---|
| `GET` | `/api/health` | – | Health check (used by the deploy smoke test) |
| `GET` | `/api/notes?course=CSE-305` | 🔒 | List notes, optionally filtered by course (DynamoDB `Scan`) |
| `POST` | `/api/notes` | 🔒 | Multipart upload: writes a `pending` record, then puts the file into S3 |
| `GET` | `/api/notes/{id}/download` | 🔒 | Returns a 5-minute presigned S3 URL |
| `DELETE` | `/api/notes/{id}` | 🔒 owner | Deletes the S3 object and the record |

### Data model (DynamoDB `studynotes-notes`, key `id`)

| Field | Written by | Example |
|---|---|---|
| `id`, `title`, `course`, `file_name`, `s3_key`, `content_type` | API | `CSE-305`, `notes/3f2a…/week3.pdf` |
| `owner_id`, `owner_name`, `created_at` | API (from token claims) | Entra `oid` and `name` |
| `status` | API → Lambda | `pending` → `processed` |
| `size_bytes`, `info` (`kind`, `pages` / `words`), `processed_at` | Lambda | `{"kind": "pdf", "pages": 12}` |

### Google Analytics 4 events

| Event | Type | Sent when | Parameters |
|---|---|---|---|
| **`upload_note`** | **custom** | a note is uploaded successfully | `course`, `file_type` |
| `download_note` | custom | a download link is opened | `note_id` |
| `filter_notes` | custom | the course filter is used | `course` |
| `login` | recommended | the user comes back from Entra sign-in | `method = entra_id` |
| `page_view`, `session_start`, … | automatic | GA4 enhanced measurement | – |

---

## 🧱 Infrastructure as code

All resources on both clouds are created with **Terraform**. Every stack keeps its state in the same Azure Storage container (`tfstate`) under its own key.

| Stack | State key | Applied by | Creates |
|---|---|---|---|
| [`infra/bootstrap`](infra/bootstrap) | `bootstrap.tfstate` | admin, once | state storage · GitHub OIDC identities on Azure and AWS · budget alerts on both clouds |
| [`infra/aws`](infra/aws) | `aws.tfstate` | GitHub Actions | S3 bucket · DynamoDB · Lambda and its IAM role · S3 notification · IAM user for the Azure API |
| [`infra/azure`](infra/azure) | `azure.tfstate` | GitHub Actions | resource group · Static Web App · Function App and plan · Key Vault and secrets · Entra app registration · App Insights · role assignments |

The Azure stack reads the AWS stack's outputs (bucket, table, key) through `terraform_remote_state`, so nothing is copied by hand between the two clouds.

### Repository layout

```
├── frontend/            static HTML/JS/CSS (MSAL.js sign-in, GA4 events)
├── api/                 Azure Functions app: function_app.py (routes), auth.py (JWT validation)
├── lambda/              processor.py, triggered by S3 uploads
├── infra/
│   ├── bootstrap/       state storage, OIDC identities, budgets (run once)
│   ├── aws/             S3, DynamoDB, Lambda, IAM
│   └── azure/           Static Web App, Functions, Key Vault, Entra app, monitoring
└── .github/workflows/   pr.yml · deploy.yml · destroy.yml
```

---

## 🚀 CI/CD

| Workflow | Trigger | Steps |
|---|---|---|
| [`pr.yml`](.github/workflows/pr.yml) | pull request to `main` | Python compile and import check · JS syntax check · `terraform fmt -check` · `init` / `validate` / `plan` for AWS and Azure · **plan summary posted as a PR comment** |
| [`deploy.yml`](.github/workflows/deploy.yml) | push (merge) to `main`, or manual | `terraform apply` AWS → Azure · deploy the Function App (remote build) · generate `config.js` from Terraform outputs · deploy the Static Web App · smoke test `/api/health` |
| [`destroy.yml`](.github/workflows/destroy.yml) | manual, with typed confirmation | `terraform destroy` Azure → AWS |

### OIDC: no cloud credentials in GitHub

| Cloud | Identity | Trusted subjects |
|---|---|---|
| Azure | Entra app `github-studynotes-ci` with federated credentials; *Contributor* and *RBAC Administrator* on the subscription, plus `Application.ReadWrite.OwnedBy` in Graph | `…:ref:refs/heads/main`, `…:pull_request` |
| AWS | IAM role `github-studynotes-ci` trusted by the GitHub OIDC provider | `repo:<this repo>:*` |

GitHub sends the **immutable** subject format for this repository (`repo:owner@<id>/name@<id>:…`), so both the immutable and the classic formats are trusted.

### GitHub repository variables (identifiers only, no secrets)

| Variable | Meaning |
|---|---|
| `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | Which Entra app, tenant and subscription the OIDC login targets |
| `AWS_ROLE_ARN` | IAM role assumed through OIDC |
| `TFSTATE_RG`, `TFSTATE_SA` | Location of the Terraform remote state |
| `CI_OBJECT_ID`, `ADMIN_OBJECT_ID` | Principals that get Key Vault and Entra app ownership |
| `GA_MEASUREMENT_ID` | GA4 measurement id, written into `config.js` at deploy time |

### Examples in this repository

| PR | Change | Plan on the PR | After merge |
|---|---|---|---|
| [#1](../../pull/1) | Sign-in: popup → redirect flow; ignore SWA repository fields | AWS: no changes · Azure: no changes | Deploy ✅ |
| [#2](../../pull/2) | Downloads: presigned URLs signed for the regional S3 endpoint | AWS: no changes · Azure: no changes | Deploy ✅ |
| [#3](../../pull/3) | This README | AWS: no changes · Azure: no changes | merged live in the demo video |

---

## 🛠 How to deploy

**Prerequisites:** Terraform ≥ 1.6, Azure CLI, AWS CLI v2, GitHub CLI, an Azure subscription and an AWS account.

| Step | Command / action |
|:-:|---|
| 0 | Sign in: `az login`, `aws login` (or `aws configure`), `gh auth login` |
| 1 | `cd infra/bootstrap && cp terraform.tfvars.example terraform.tfvars`, then fill in the subscription id and the alert e-mail |
| 2 | `terraform init && terraform apply` (local state for this first run) |
| 3 | Copy `backend.tf.example` to `backend.tf`, put in the storage account name, and run `terraform init -migrate-state` |
| 4 | Store the bootstrap outputs as repository variables (see below) |
| 5 | Push to `main`: the **Deploy** workflow creates everything else and deploys the app |

```bash
gh variable set AZURE_CLIENT_ID       --body "$(terraform output -raw azure_client_id)"
gh variable set AZURE_TENANT_ID       --body "$(terraform output -raw azure_tenant_id)"
gh variable set AZURE_SUBSCRIPTION_ID --body "$(terraform output -raw azure_subscription_id)"
gh variable set AWS_ROLE_ARN          --body "$(terraform output -raw aws_role_arn)"
gh variable set TFSTATE_RG            --body "$(terraform output -raw tfstate_resource_group)"
gh variable set TFSTATE_SA            --body "$(terraform output -raw tfstate_storage_account)"
gh variable set CI_OBJECT_ID          --body "$(terraform output -raw azure_ci_object_id)"
gh variable set ADMIN_OBJECT_ID       --body "$(terraform output -raw admin_object_id)"
gh variable set GA_MEASUREMENT_ID     --body "G-XXXXXXXXXX"
```

To run an app stack by hand, use the same backend arguments as CI, with `TF_VAR_*` values in a git-ignored `terraform.tfvars`. Apply `infra/aws` first, then `infra/azure`:

```bash
terraform init -backend-config=resource_group_name=<TFSTATE_RG> -backend-config=storage_account_name=<TFSTATE_SA>
```

**Tear down:** run the *Destroy (manual)* workflow, or run `terraform destroy` in `infra/azure` and then in `infra/aws`.

---

## ✋ Created by hand, and why

| Item | Why it is not done by the pipeline |
|---|---|
| Azure subscription, AWS account, GitHub repository | They must exist before any Terraform can run |
| **Bootstrap stack applied from a laptop** | It creates the CI identities and the state storage the pipeline needs to start: a chicken-and-egg problem. It is still Terraform code, and its state was migrated to the remote backend. The Azure part was applied first (`-target`); the AWS part followed once the AWS account was ready. |
| First apply of the app stacks from a laptop | Done once, for faster debugging, with the same code and the same remote state. Every change after that went through PR → plan → merge → apply. |
| GitHub repository variables (`gh variable set`) | Configuration of GitHub itself, not a cloud resource; the values come from the bootstrap outputs |
| Google Analytics 4 property | GA4 is not on Azure or AWS, and the Terraform GA provider needs a separate Google Cloud project. Only the public measurement id is used. |

---

## 💰 Cost

Budget alerts of **USD 5 per month** were created by Terraform on **both** accounts, in the first apply on each account and before any application resource.

| Budget | Alerts |
|---|---|
| Azure `studynotes-monthly-5usd` | 80 % actual · 100 % forecasted |
| AWS `studynotes-monthly-5usd` | 80 % actual · 100 % forecasted |

| Service | Pricing used | Expected per month |
|---|---|---:|
| Static Web Apps | Free plan | $0.00 |
| Azure Functions Flex Consumption | free grant: 100k GB-s, 250k executions | $0.00 |
| Key Vault | $0.03 per 10k operations | < $0.01 |
| Storage (state + function package) | a few MB, LRS | < $0.05 |
| Application Insights / Log Analytics | 5 GB per month free | $0.00 |
| S3 | a few MB, free tier | $0.00 |
| Lambda | 1M requests per month always free | $0.00 |
| DynamoDB on-demand | 25 GB free tier | $0.00 |
| **Total** | | **≈ $0 (under $1 in the worst case)** |

Everything scales to zero; there are no VMs, NAT gateways, clusters or provisioned databases.

### Actual cost

| Azure Cost Management | AWS Billing |
|:-:|:-:|
| ![Azure cost](docs/cost-azure.png) | ![AWS cost](docs/cost-aws.png) |

---

## 🐞 Problems met and how they were solved

| Problem | Cause | Fix |
|---|---|---|
| `RequestDisallowedByAzure` when creating storage | West Europe does not accept new Free Trial customers | Azure moved to North Europe; the Static Web App to East US 2 (served from the global edge anyway) |
| AWS sign-in refused in eu-central-1 | The AWS account is set up for eu-north-1 | AWS stack moved to eu-north-1 (Stockholm) |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` in CI | GitHub uses the immutable OIDC subject for this repository | Both subject formats trusted on AWS and Azure |
| Sign-in popup showed the app again and never finished | The app loaded inside the MSAL popup and consumed the response | Switched to the redirect flow ([PR #1](../../pull/1)) |
| Download returned `SignatureDoesNotMatch` | Presigned URLs were signed for the global S3 host, then redirected to the regional host | The S3 client uses the regional endpoint with SigV4 ([PR #2](../../pull/2)) |
| A plan that always showed a change | The Entra identifier URI and the SWA repository fields are set outside the main resource | `lifecycle { ignore_changes }` on those fields |

---

## 🔭 What I would improve

| Idea | Benefit |
|---|---|
| Replace the static AWS key with **workload identity federation** (the Function's managed identity token exchanged through `AssumeRoleWithWebIdentity`) | No long-lived key at all |
| Upload straight from the browser to S3 with **presigned POST** | Larger files, less load on the API |
| Thumbnails and PDF previews in the Lambda | Richer note list |
| `dev` and `prod` environments (Terraform workspaces and GitHub environments with approval) | Safer releases |
| A DynamoDB GSI on `course` instead of `Scan` | Scales past a classroom-sized table |

---

## 👤 Contribution

| Member | Contribution |
|---|---|
| **Yunus Emre** | Everything: architecture, application code (front end, API, Lambda), Terraform for both clouds, CI/CD with OIDC, README and demo video. Built with the help of an AI coding assistant (Claude Code). |
