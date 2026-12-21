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

## Services

Each service has its own folder and is designed to run on its own machine
(all of them can also run on one PC for local testing):

| Folder       | Service                                 | Machine                    | Local port |
|--------------|-----------------------------------------|----------------------------|------------|
| `app/`       | API server (FastAPI)                    | Auto Scaling Group         | 8000       |
| `llm/`       | vLLM, OpenAI-compatible chat API        | GPU box, can be shut down  | 8001       |
| `embedding/` | TEI serving bge-m3, `/v1/embeddings` (only with `EMBEDDING_MODE=remote`) | small CPU box, always on | 8002 |
| `client/`    | CLI test shell (web client later)       | your PC                    | –          |

The database (PostgreSQL + pgvector, port 5432) belongs to the ingestion repo, `ai-assistant-ingest`:
start it there with `bash start-db.sh`. Start the rest with `bash llm/start-vllm.sh` and, for remote
embedding, `bash embedding/start-embedding.sh` (Docker required; vLLM also needs an NVIDIA GPU).

## LLM: third-party API or our own vLLM

The provider is chosen by configuration only (copy `.env.example` to `.env`):

| Setting        | Third-party API            | Own vLLM machine                    |
|----------------|----------------------------|-------------------------------------|
| `LLM_PROVIDER` | `openai`                   | `vllm`                              |
| `LLM_BASE_URL` | – for OpenAI; the provider's OpenAI-compatible URL otherwise (e.g. Gemini) | `http://<vllm host>:8001/v1` |
| `LLM_MODEL`    | the provider's model name  | model vLLM serves                   |
| `LLM_API_KEY`  | the provider's key         | the machine's `VLLM_API_KEY`        |

## Retrieval (RAG)

For each question the server embeds it with `BAAI/bge-m3` (1024 dimensions), finds the
`RETRIEVAL_TOP_K` most similar chunks in pgvector, and drops those below `RETRIEVAL_MIN_SCORE`.
If nothing is left, the LLM still answers, told that no company documents matched, and the
response has `"grounded": false`.

- `EMBEDDING_MODE=local` (default) runs bge-m3 inside the server; `remote` calls the TEI service.
- The model is fixed and pinned to one version (`EMBEDDING_REVISION`); the ingestion repo pins
  the same model, version and library versions, so questions and documents get matching vectors.
- The `chunks` table is defined by `schema.sql` in the ingestion repo, which writes the rows;
  this server only reads them. With `DATABASE_URL` empty, retrieval is skipped.

## CI/CD (AWS CodePipeline, us-east-2)

Every push to `main` runs the `ai-assistant-pipeline` pipeline:

1. **Source** – pulls the commit from GitHub through a CodeConnections connection.
2. **Build** – CodeBuild runs `buildspec.yml`: runs `pytest` inside the Dockerfile's `test` stage
   (same environment as the production image), then builds the image and pushes it to ECR
   as `ai-assistant:<commit>`.
3. **Deploy** – CodeDeploy runs `appspec.yml` on the Auto Scaling Group, one instance at a time:
   `scripts/stop.sh` → `scripts/start.sh` (pull the image, read the app settings from SSM Parameter
   Store `/ai-assistant/*`, run it) → `scripts/validate.sh` (health check, up to 10 minutes while the
   embedding model loads; a failure rolls the deployment back). Once every instance is done, CodeBuild
   runs `tests/smoke` against the site from outside through the load balancer, the same path a
   user takes (run it yourself with `WEBSITE_URL=http://<address> python -m pytest -q tests/smoke`).

The site is served at the load balancer's address (`website_url` output), not an instance IP.

## Infrastructure (`infra/`)

All AWS resources are defined with Terraform. It reads every `.tf` file in the folder as one
configuration; the files only group what usually changes together:

| File           | What's in it                                                                 |
|----------------|------------------------------------------------------------------------------|
| `providers.tf` | Terraform version, state backend, AWS credentials                            |
| `network.tf`   | VPC, two public and two private subnets, all firewalls (security groups)     |
| `servers.tf`   | load balancer, launch template, Auto Scaling Group (1–2 c7i-flex.large, scales on 70% CPU), the instances' IAM role |
| `database.tf`  | RDS PostgreSQL 17 with pgvector, private subnets, reachable only from the instances |
| `settings.tf`  | app settings in SSM Parameter Store (`/ai-assistant/*`): database URL, LLM provider and model |
| `pipeline.tf`  | ECR, CodeBuild, CodeDeploy, CodePipeline and their IAM roles                 |
| `outputs.tf`   | site address, database address, GitHub connection                            |

State is stored in the S3 bucket `ai-assistant-tfstate-665651551684` (created once by hand).

```bash
cd infra
terraform init      # first time only
terraform plan      # preview changes
terraform apply     # create or update
terraform destroy   # delete everything (except the two things made by hand, below)
```

The GitHub connection `ai-assistant` is made by hand once and kept: Terraform only looks it
up by name, so `destroy` leaves it in place and it never has to be approved again. (A pipeline created
with a connection that isn't approved yet doesn't react to pushes.) To make it in a new account:
Developer Tools → Settings → Connections → Create connection → GitHub, name `ai-assistant`, and in the
GitHub step choose **Install a new app**: the "AWS Connector for GitHub" app on this repo is what sends
push events to AWS. Without it the pipeline can still read a public repo, but pushes never start it.

The LLM key is the one setting Terraform doesn't create (so it never enters the state and survives a
destroy): create it once in Systems Manager → Parameter Store as `/ai-assistant/LLM_API_KEY`,
type **SecureString**. The database starts empty: run the ingestion repo to create the table and fill it.
