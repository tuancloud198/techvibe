"""Load one batch of raw CSV files into the bronze layer, as is.

    python ingestion/load_bronze.py --batch 1

- Every source column is stored as text exactly as it appears in the file
  (an empty field stays ''). Typing and cleaning happen in silver.
- Each row gets `batch_id`, `_source_file` and `_loaded_at`.
- Tables are partitioned by `batch_id` and sorted by (batch_id, id), so
  `WHERE batch_id = N` reads only that batch's data.
- Reloading a batch replaces its partition, so a rerun never duplicates rows.
- A column that appears in a later file (e.g. payments.gateway) is added to
  the table. Rows from files without it get NULL, so "column absent" stays
  distinguishable from "empty value".
"""

import argparse
import csv
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

import clickhouse_connect

DATA_DIR = Path(__file__).resolve().parent.parent / "take-home-test" / "data"
DATABASE = os.environ.get("BRONZE_DATABASE", "jaffle_bronze")

# bronze table -> file name inside each batch folder
TABLES = {
    "cdc_orders": "cdc_orders.csv",
    "cdc_payments": "cdc_payments.csv",
    "customers": "customers.csv",
}

METADATA_COLUMNS = "batch_id UInt32, _source_file String, _loaded_at DateTime64(3, 'UTC')"


def get_client():
    return clickhouse_connect.get_client(
        host=os.environ["CLICKHOUSE_HOST"],
        port=int(os.environ["CLICKHOUSE_PORT"]),
        username=os.environ["CLICKHOUSE_USER"],
        password=os.environ["CLICKHOUSE_PASSWORD"],
    )


def source_column_ddl(name):
    # `id` is in the sort key, so it cannot be Nullable. It is present on every row, deletes included.
    return f"`{name}` String" if name == "id" else f"`{name}` Nullable(String)"


def ensure_table(client, table, header):
    """Create the table from the file header, or add any columns the table does not have yet."""
    if "id" not in header:
        sys.exit(f"{table}: file has no `id` column")

    client.command(
        f"""
        CREATE TABLE IF NOT EXISTS {DATABASE}.{table} (
            {", ".join(source_column_ddl(c) for c in header)},
            {METADATA_COLUMNS}
        )
        ENGINE = MergeTree
        PARTITION BY batch_id
        ORDER BY (batch_id, id)
        """
    )

    existing = client.query(
        "SELECT name FROM system.columns WHERE database = %(db)s AND table = %(t)s ORDER BY position",
        parameters={"db": DATABASE, "t": table},
    ).result_columns[0]
    added = []
    # Keep source columns together, before the metadata columns.
    after = existing[existing.index("batch_id") - 1]
    for column in header:
        if column not in existing:
            client.command(f"ALTER TABLE {DATABASE}.{table} ADD COLUMN `{column}` Nullable(String) AFTER `{after}`")
            after = column
            added.append(column)
    return added


def load_table(client, batch_id, table, path, loaded_at):
    with path.open(newline="") as f:
        reader = csv.reader(f)
        header = next(reader)
        rows = [row + [batch_id, path.name, loaded_at] for row in reader]

    added = ensure_table(client, table, header)

    # Replace the batch: drop its partition (a no-op on first load), then insert.
    client.command(f"ALTER TABLE {DATABASE}.{table} DROP PARTITION {batch_id}")
    client.insert(
        f"{DATABASE}.{table}",
        rows,
        column_names=header + ["batch_id", "_source_file", "_loaded_at"],
    )

    loaded = client.query(
        f"SELECT count() FROM {DATABASE}.{table} WHERE batch_id = %(b)s", parameters={"b": batch_id}
    ).result_rows[0][0]
    if loaded != len(rows):
        sys.exit(f"{table}: read {len(rows)} rows from {path.name} but batch {batch_id} has {loaded}")

    note = f"  (new columns: {', '.join(added)})" if added else ""
    print(f"  {DATABASE}.{table:<13} batch {batch_id}: {loaded:>5} rows{note}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--batch", type=int, required=True, help="batch number, e.g. 1 for data/batch_1")
    parser.add_argument("--data-dir", type=Path, default=DATA_DIR)
    args = parser.parse_args()

    batch_dir = args.data_dir / f"batch_{args.batch}"
    if not batch_dir.is_dir():
        sys.exit(f"No such batch folder: {batch_dir}")

    client = get_client()
    client.command(f"CREATE DATABASE IF NOT EXISTS {DATABASE}")
    loaded_at = datetime.now(timezone.utc)

    print(f"Loading {batch_dir} into {DATABASE}")
    for table, file_name in TABLES.items():
        load_table(client, args.batch, table, batch_dir / file_name, loaded_at)


if __name__ == "__main__":
    main()
