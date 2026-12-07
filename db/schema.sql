-- Contract shared with the ingestion repo: it writes these rows, this API only reads them.
-- Vectors come from BAAI/bge-m3 (1024 dimensions) on both sides; changing the model means
-- re-embedding every row.
CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS chunks (
    id         bigserial    PRIMARY KEY,
    source     text         NOT NULL,          -- where the text came from, e.g. guide.md
    domain     text,                           -- optional grouping, e.g. hr or engineering
    content    text         NOT NULL,          -- the chunk's text
    embedding  vector(1024) NOT NULL,          -- bge-m3 vector of content
    updated_at timestamptz  NOT NULL DEFAULT now()
);

-- Fast nearest-neighbour search by cosine distance (the <=> operator)
CREATE INDEX IF NOT EXISTS chunks_embedding_idx ON chunks USING hnsw (embedding vector_cosine_ops);
-- The ingestion job replaces a document's chunks by source
CREATE INDEX IF NOT EXISTS chunks_source_idx ON chunks (source);
