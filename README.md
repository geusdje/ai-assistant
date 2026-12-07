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
| `db/`        | PostgreSQL + pgvector, `chunks` table   | its own box or RDS (later) | 5432       |
| `client/`    | CLI test shell (web client later)       | your PC                    | –          |

Start the backing services with `bash db/start-db.sh`, `bash llm/start-vllm.sh` and, for remote
embedding, `bash embedding/start-embedding.sh` (Docker required; vLLM also needs an NVIDIA GPU).

## LLM: third-party API or our own vLLM

The provider is chosen by configuration only (copy `.env.example` to `.env`):

| Setting        | Third-party API            | Own vLLM machine                    |
|----------------|----------------------------|-------------------------------------|
| `LLM_PROVIDER` | `openai`                   | `vllm`                              |
| `LLM_BASE_URL` | –                          | `http://<vllm host>:8001/v1`        |
| `LLM_MODEL`    | OpenAI model name          | model vLLM serves                   |
| `LLM_API_KEY`  | OpenAI key                 | the machine's `VLLM_API_KEY`        |

## Retrieval (RAG)

For each question the server embeds it with `BAAI/bge-m3` (1024 dimensions), finds the
`RETRIEVAL_TOP_K` most similar chunks in pgvector, and drops those below `RETRIEVAL_MIN_SCORE`.
If nothing is left, the LLM still answers, but with a general prompt (general knowledge, small talk
and follow-ups only, no guessed company facts) and the response has `"grounded": false`.

- `EMBEDDING_MODE=local` (default) runs bge-m3 inside the server; `remote` calls the TEI service.
- The model itself is fixed: the ingestion job (separate repo) must use the same one.
- `db/schema.sql` is the table contract with the ingestion job, which writes the rows;
  this server only reads them. With `DATABASE_URL` empty, retrieval is skipped.

## CI/CD (AWS CodePipeline, us-east-2)

Every push to `main` runs the `ai-assistant-pipeline` pipeline:

1. **Source** – pulls the commit from GitHub through a CodeConnections connection.
2. **Build** – CodeBuild runs `buildspec.yml`: runs `pytest` inside the Dockerfile's `test` stage
   (same environment as the production image), then builds the image and pushes it to ECR
   as `ai-assistant:<commit>`.
3. **Deploy** – CodeDeploy runs `appspec.yml` on the Auto Scaling Group, one instance at a time:
   `scripts/stop.sh` → `scripts/start.sh` (pull and run the image) → `scripts/validate.sh`
   (health check; a failure rolls the deployment back). Once every instance is done, CodeBuild
   runs `tests/smoke` against the site from outside through the load balancer, the same path a
   user takes (run it yourself with `WEBSITE_URL=http://<address> python -m pytest -q tests/smoke`).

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
