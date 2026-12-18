"""Download the analytic dataset from BigQuery to a local parquet file.

Usage:
    python download_data.py --project YOUR_GCP_PROJECT_ID

YOUR_GCP_PROJECT_ID is the project you normally run BigQuery queries in
(the one billed for the query), not bis-638-507517.
The first run opens a browser window to sign in with your Google account.
"""
import argparse
from pathlib import Path

import pandas_gbq

TABLE = "bis-638-507517.aki_3nf_yw_v2.analytic_dataset"
OUT = Path(__file__).parent / "data" / "analytic_dataset.parquet"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--project", required=True, help="Your own GCP billing project id")
    args = ap.parse_args()

    df = pandas_gbq.read_gbq(
        f"SELECT * FROM `{TABLE}`",
        project_id=args.project,
        dialect="standard",
        use_bqstorage_api=False,
        progress_bar_type=None,
    )
    OUT.parent.mkdir(exist_ok=True)
    df.to_parquet(OUT, index=False)
    print(f"Saved {df.shape[0]:,} rows x {df.shape[1]} cols -> {OUT}")
    print(f"aki_label = 1: {int(df['aki_label'].sum()):,} ({df['aki_label'].mean():.2%})")


if __name__ == "__main__":
    main()
