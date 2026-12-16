#!/usr/bin/env bash
# Run inside the dbt container:  docker compose run --rm dbt bash ../scripts/run_batches.sh
# Loads each batch into bronze and runs the models on it, then loads Finance's numbers.
# The output of each batch is saved to output/batch_<n>.log.
set -euo pipefail
cd "$(dirname "$0")/../jaffle"
mkdir -p ../output

dbt deps   # install dbt_utils

for batch in 1 2; do
    {
        python3 ../ingestion/load_bronze.py --batch "$batch"
        dbt run --select customers_history orders payments finance_daily_revenue
    } 2>&1 | tee "../output/batch_$batch.log"
done

dbt seed --select finance_daily_revenue_reference
