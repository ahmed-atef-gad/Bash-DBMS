# Bash Shell Script DBMS

A modular, menu-driven Database Management System built in pure Bash with flat-file storage, hidden metadata schemas, strict input validation, atomic temp-file rewrites, plus optional **Zenity GUI** and **SQL Mode** front-ends that reuse the exact same core logic.

---

## Features

### 1. CLI Menu (`main.sh`)
* **Main Menu:**
  * **Create Database** — creates a validated database directory under `databases/`.
  * **List Databases** — displays available databases (ignoring symlinks and non-directory entries).
  * **Connect to Database** — opens the connected DB menu and clears active context on return.
  * **Drop Database** — permanently deletes a database directory after explicit `[y/N]` confirmation.
* **Connected Database Menu:**
  * **Create Table** — defines table name, column count, column names (no duplicates, case-insensitive), and types (`int` / `string`). Column 1 is always the Primary Key (`PK`).
  * **List Tables** — lists valid tables while hiding `.<table>.meta` files and skipping symlinks/incomplete tables.
  * **Drop Table** — removes both the data file and its hidden `.meta` file after confirmation.
  * **Insert into Table** — validates every column value against `.meta` and enforces exact, unique PK matching on Column 1, with a repeat loop (`_next_step`).
  * **Select From Table** — displays all rows, selected columns (e.g. `1,3`), or rows filtered by **any column** in an aligned terminal table.
  * **Delete From Table** — filters by **any column**, previews matching row(s), asks for confirmation, and removes them safely via temp-file rewrite.
  * **Update Row** — filters by **any column**, previews matching row(s), validates the new value, protects PK uniqueness (rejects PK updates affecting multiple rows or colliding with an existing PK), and writes atomically via a temp file.

### 2. Bonus: Zenity GUI (`gui.sh`)
* Provides graphical menus and dialogs mirroring `main.sh` (database management, table DDL, insert, select with column/filter selection, delete, and update with preview dialogs).
* Zero duplicated database logic: delegates directly to the shared library functions and core non-interactive operations.
* Safely handles dialog cancellations (including cancelling preview windows) and missing/deleted database directories.

### 3. Bonus: Single-Line SQL Mode (`sql_mode.sh`)
* Supports interactive **REPL** (with arrow-key history), **piped stdin**, and **`-c "<sql>"`** one-shot execution.
* Respects quoted strings (`'...'`, `"..."`) and escapes (`\'`, `\"`, `\\`) without using `eval`.
* Reuses the same validation, schema, storage, and CRUD functions as the CLI and GUI.
* Supported statements (case-insensitive keywords, optional trailing `;`):
  * **Database:** `SHOW DATABASES;`, `CREATE DATABASE <db>;` (`CREATE DB`), `USE <db>;`, `DROP DATABASE <db>;` (`DROP DB`).
  * **Table:** `SHOW TABLES;`, `DESC <table>;` (`DESCRIBE`), `CREATE TABLE <table> (<c1> <int|string> [PRIMARY KEY], <c2> <type>, ...);`, `DROP TABLE <table>;`.
  * **Rows:** `INSERT INTO <table> VALUES (...);`, `SELECT *|c1,c2 FROM <table> [WHERE <col> = <val>];`, `UPDATE <table> SET <col> = <val> WHERE <col> = <val>;`, `DELETE FROM <table> WHERE <col> = <val>;`.
  * **Other:** `HELP;`, `EXIT;` (`QUIT;`, `\q`).
* `DROP` and `DELETE` prompt for confirmation only when running interactively (TTY).

---

## Requirements

* **Linux** (GNU coreutils, required for `chmod --reference` and `mktemp`)
* **Bash 4.0+** (uses `mapfile` and `${var,,}` / `${var^^}`)
* **awk** (POSIX `awk`, `gawk`, or `mawk`)
* **Git** (for cloning and collaborating via feature branches)
* **Zenity** *(optional, only for `gui.sh`)*:
  * Debian / Ubuntu: `sudo apt install zenity`
  * Fedora / CentOS / RHEL: `sudo dnf install zenity`

---

## How to Run

Clone the repository and give execute permissions to all scripts:

```bash
git clone https://github.com/ahmed-atef-gad/Bash-DBMS.git
cd Bash-DBMS
chmod +x main.sh gui.sh sql_mode.sh lib/*.sh
```

All paths are resolved dynamically relative to each script (`SCRIPT_DIR`), so you can run them from **any** working directory (e.g., `/tmp`):

### CLI Mode
```bash
./main.sh
```

### Zenity GUI Mode (requires `$DISPLAY` or `$WAYLAND_DISPLAY`)
```bash
./gui.sh
```

### SQL Mode
```bash
./sql_mode.sh                                            # Interactive REPL
./sql_mode.sh -c "USE school_db; SELECT * FROM users;"   # One-shot command
./sql_mode.sh < queries.sql                              # Script / pipe input
```

The `databases/` directory is created automatically inside the project folder at runtime and is ignored by Git (`.gitignore`).

---

## Storage Format & Metadata Contract

Each table consists of **two files** inside `databases/<db_name>/`:

1. **Data file (`<table>`)** — delimited flat text, one record per line.
   * Default field delimiter: `|` (configurable as a single character via `export DELIM=":"`).
2. **Metadata file (`.<table>.meta`)** — hidden dotfile separated by `:`:
   ```text
   TABLE:users
   COLS:3
   id:int:PK
   name:string:
   age:int:
   ```

### Validation Rules
* **DB, table, and column names:** English letters, digits, and `_` only (`^[A-Za-z0-9_]+$`).
* **Primary Key (Column 1):** required, non-empty, unique. For `int` keys, leading zeros are normalized during comparison (e.g., `007` matches `7`, and `-0` matches `0`), and comparisons are string-exact so `1` never matches `10` or `1e1`.
* **`int` values:** optional leading minus followed by digits (`^-?[0-9]+$`).
* **`string` values:** non-empty, not whitespace-only, cannot contain the active delimiter (`$DELIM`) or line breaks (`\n`, `\r`).

---

## Project Structure & Module Layers

Modules are sourced in strict dependency order from `main.sh`, `gui.sh`, and `sql_mode.sh`:

```text
bash-dbms/
├── main.sh                 # Layer 4: relative path bootstrap, module loading, CLI Main Menu
├── gui.sh                  # Bonus: Zenity GUI front-end
├── sql_mode.sh             # Bonus: Single-line SQL REPL / -c / stdin front-end
├── README.md               # Project documentation
├── .gitignore              # Ignores databases/ runtime data
├── lib/
│   ├── validators.sh       # Layer 1: pure checks (is_valid_name, is_valid_type, is_int, is_valid_string, value_is_valid)
│   ├── formatters.sh       # Layer 2: check_db_dir, table_exists, load_schema, PK helpers, print_table, confirm, _next_step
│   ├── db_ops.sh           # Layer 3: create_db, list_dbs, connect_db, drop_db
│   ├── table_ops.sh        # Layer 3: create_table, list_tables, drop_table, insert_row, insert_into_table
│   ├── crud_ops.sh         # Layer 3: select_rows, delete_row, update_value, _count_matches + CLI prompts
│   └── db_menu.sh          # Layer 4: connected DB menu loop
└── databases/              # Runtime storage (auto-created, gitignored)
```

---
