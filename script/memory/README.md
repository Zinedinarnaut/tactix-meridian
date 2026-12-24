# Local memory dependencies for macOS

With Xcode command-line tools and [uv](https://docs.astral.sh/uv/) installed, run `script/memory/install.sh` as the current user. Setup downloads a managed Python 3.12.16 and installs hash-pinned packages including Mem0, Psycopg and pgvector in `~/.local/share/atlas/dot-memory-45/venv`. It verifies the PostgreSQL source archive and pgvector commit before building PostgreSQL 17.12 and pgvector 0.8.7 in the sibling `pgsql` directory.

Use `script/memory/install.sh --python-only` to refresh just the Python environment. The full installer reuses a matching database installation and stops if it detects a different or incomplete installation. Neither mode initializes or starts a database, edits browser profiles or changes memory preferences.
