# Bookcase catalog prototype — Phase 4.2.2

Independent implementation using Open Library bulk data, Python and SQLite. No Supabase credentials or iOS changes required.

## Setup on macOS
From the repository root, copy this `backend` folder into your repository (merge rather than overwrite any existing backend). Then:

```sh
cd backend
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python -m pytest -q
python -c "import sqlite3; c=sqlite3.connect(':memory:'); c.execute('CREATE VIRTUAL TABLE test USING fts5(x)'); print(sqlite3.sqlite_version)"
```

Python 3.10+ with FTS5 is required. Tests use synthetic gzip fixtures and do not contact Open Library. 

## Real data
Check free space (`df -h .`). Download the authors, works and editions gzip files from https://openlibrary.org/developers/dumps to `data/raw/`. For a consistent snapshot use dated files from the same release; rename local files to `ol_dump_authors_latest.txt.gz`, `ol_dump_works_latest.txt.gz` and `ol_dump_editions_latest.txt.gz`. Keep the original snapshot date noted separately. Do not decompress. Do not commit data files.

```sh
mkdir -p data/raw
# Place the three compressed files here first.
python -m catalog.build --limit 100000 --output data/sample.sqlite
python -m catalog.benchmark data/sample.sqlite
CATALOG_DB=data/sample.sqlite python -m uvicorn catalog.api:app --host 127.0.0.1 --port 8000
```

The limit selects the first 100,000 valid edition source rows, not a random sample. It still scans complete works and authors dumps to resolve references; it does not limit download size. For a full build later, use `--limit 0 --output data/catalog.sqlite`. Do not start full build before reviewing disk benchmarks. No overwrite: a failed build can leave a `.building` file, which can be removed after confirming no importer is running. Temporary journals, index builds and temporary tables need extra free space. The final file is published only after a successful integrity check.

## API
Open http://127.0.0.1:8000/docs locally. Try:

```sh
curl http://127.0.0.1:8000/health
curl http://127.0.0.1:8000/v1/books/isbn/9780547928227
curl 'http://127.0.0.1:8000/v1/books/search?q=Hobbit&limit=10'
```

A sample may not include a particular title. Search is token-prefix matching, not typo correction. ISBN lookup returns up to 50 matching editions, normalized to ISBN-13. The API opens the database read-only and binds only to localhost in the recommended command. No public hosting or iOS integration yet.

## Design and limitations
- Integer IDs encode Open Library numeric IDs; suffix restored in API. Work/edition author links and publisher names normalized. First publisher, first language and first work retained; other metadata omitted for prototype. Work descriptions and subjects compressed with zlib. Contentless FTS5 avoids a separate stored copy of title/author search content. ISBNs use dedicated indexes.
- Missing relationships are tolerated; redirects, deleted records, alternate titles, edition-level descriptions, fuzzy search, and incremental updates are not yet handled. Actual cover images are not included. No live Open Library metadata calls during serving.
- Benchmark reports actual on-disk size including related tables and indexes, plus single-query timings, not production load tests. Sample is not representative by construction; full-size projections are provisional. Full import, real-data parsing and performance have not been verified yet.
- Data source: Open Library (https://openlibrary.org/developers/dumps). This implementation does not incorporate the previously discussed GitHub repository's code.
