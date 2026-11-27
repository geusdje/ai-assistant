# ai-assistant

## Local development

```bash
python -m venv .venv
.venv/Scripts/pip install -r requirements-dev.txt   # Linux/macOS: .venv/bin/pip
python -m pytest -q
uvicorn app.main:app --reload
```

Chat with the server from another terminal (`client/` is a CLI test shell until the web client exists):

```bash
python client/main.py                    # default http://localhost:8000
python client/main.py http://<server>    # any other address
```

## LLM: third-party API or our own vLLM

The provider is chosen by configuration only (copy `.env.example` to `.env`):

| Setting        | Third-party API            | Own vLLM machine                    |
|----------------|----------------------------|-------------------------------------|
| `LLM_PROVIDER` | `openai`                   | `vllm`                              |
| `LLM_BASE_URL` | –                          | `http://<vllm private IP>:8000/v1`  |
| `LLM_MODEL`    | OpenAI model name          | model vLLM serves                   |
| `LLM_API_KEY`  | OpenAI key                 | the machine's `VLLM_API_KEY`        |

The vLLM server runs on its own GPU machine; `llm/start-vllm.sh` starts it there.

## CI/CD (AWS CodePipeline, us-east-2)

Every push to `main` runs the `ai-assistant-pipeline` pipeline:

1. **Source** – pulls the commit from GitHub through a CodeConnections connection.
2. **Build** – CodeBuild runs `buildspec.yml`: installs dependencies, runs `pytest`,
   builds the Docker image and pushes it to ECR as `ai-assistant:<commit>`.
3. **Deploy** – CodeDeploy runs `appspec.yml` on the Auto Scaling Group, one instance at a time:
   `scripts/stop.sh` → `scripts/start.sh` (pull and run the image) → `scripts/validate.sh`
   (health check; a failure rolls the deployment back).

The site is served at the load balancer's address (`website_url` output), not an instance IP.

## Infrastructure (`infra/main.tf`)

All AWS resources are defined in one Terraform file: VPC, load balancer, launch template,
Auto Scaling Group (1–4 instances, scales on 70% average CPU), ECR, CodeDeploy, CodeBuild,
CodePipeline and the IAM roles they use. State is stored in the S3 bucket
`ai-assistant-tfstate-665651551684` (created once by hand).

```bash
cd infra
terraform init      # first time only
terraform plan      # preview changes
terraform apply     # create or update
terraform destroy   # delete everything
```

After the first apply, approve the GitHub connection once
(Developer Tools → Settings → Connections → `ai-assistant-github` → Update pending connection),
then click **Release change** on the pipeline.
