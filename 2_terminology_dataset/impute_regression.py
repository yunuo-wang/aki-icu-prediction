"""Regression imputation for analytic_imputed (Team 3NF, Yunuo Wang).

Run after 06 and before 07:   python impute_regression.py
Needs: the `bq` command line tool (signed in) and numpy.

Method: Sisk et al. 2023 (Stat Methods Med Res 32:1461-1477).
  - Each missing value is replaced by its predicted value from a linear
    regression, without added random error.
  - The outcome (aki_label) is never used.
  - The miss_* indicators from script 06 are kept.

How this differs from the paper:
  - Sisk et al. fit the models on development data and apply them to the test
    data. This table uses ALL rows, so it is for description only. For
    modeling, use analytic_dataset and fit the imputer on training data.
  - Sisk et al. fit one model per missingness pattern with every observed
    predictor. With this many variables that is not practical, so every model
    uses the same predictors: the age, sex, lab and vital sign values that are
    observed for everyone. These are age, sex and creatinine (first, last, min,
    max). delta_creatinine is left out because it is last minus first.

BigQuery computes the regression sums. Only these aggregates are downloaded,
never patient rows. The coefficients are applied inside BigQuery.
"""
import csv
import io
import subprocess
from pathlib import Path

import numpy as np

JOB_PROJECT = "bis-638-507517"
YW = "bis-638-507517.aki_3nf_yw_v2"
OUT = Path(__file__).resolve().parent / "outputs"
PRED = ["age", "male", "first_creatinine", "last_creatinine", "min_creatinine", "max_creatinine"]


def bq(sql, rows=10000):
    r = subprocess.run(
        ["bq", f"--project_id={JOB_PROJECT}", "--quiet", "--format=csv", "query",
         "--use_legacy_sql=false", f"--max_rows={rows}"],
        input=sql, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if r.returncode:
        raise RuntimeError("BigQuery query failed:\n" + r.stdout[:1500])
    return list(csv.DictReader(io.StringIO(r.stdout)))


targets = [r["column_name"] for r in bq(
    f"SELECT column_name FROM `{YW}.INFORMATION_SCHEMA.COLUMNS` "
    "WHERE table_name = 'analytic_dataset' "
    "AND (REGEXP_CONTAINS(column_name, r'^(first|last|min|max|delta)_') "
    "     OR column_name = 'weight_kg' OR STARTS_WITH(column_name, 'uo_ml_')) "
    "AND NOT ENDS_WITH(column_name, '_creatinine') ORDER BY ordinal_position")]

# The predictors must be complete, otherwise the predictions would be NULL
miss = bq("SELECT " + ", ".join(f"COUNTIF({p} IS NULL) AS {p}" for p in PRED)
          + f" FROM `{YW}.analytic_dataset`")[0]
assert all(int(v) == 0 for v in miss.values()), miss

# X'X and X'y for each target, using only rows where that target is observed
x = ["1.0"] + [f"CAST({p} AS FLOAT64)" for p in PRED]
k = len(x)
names = [f"x{i}" for i in range(k)]
xx = [(i, j) for i in range(k) for j in range(i, k)]
rows = bq(f"""
WITH d AS (
  SELECT {', '.join(f'{e} AS {n}' for e, n in zip(x, names))},
         {', '.join(f'CAST({t} AS FLOAT64) AS {t}' for t in targets)}
  FROM `{YW}.analytic_dataset`
)
SELECT target, COUNT(*) AS n,
  {', '.join(f'SUM(x{i} * x{j}) AS a_{i}_{j}' for i, j in xx)},
  {', '.join(f'SUM(x{i} * y) AS b_{i}' for i in range(k))}
FROM d UNPIVOT (y FOR target IN ({', '.join(targets)}))
GROUP BY target""")
assert len(rows) == len(targets)

coef = {}
for r in rows:
    A = np.empty((k, k))
    for i, j in xx:
        A[i, j] = A[j, i] = float(r[f"a_{i}_{j}"])
    b = np.array([float(r[f"b_{i}"]) for i in range(k)])
    s = np.sqrt(np.diag(A))                       # scale before solving
    coef[r["target"]] = (int(r["n"]), np.linalg.solve(A / np.outer(s, s), b / s) / s)


def expr(t):
    c = coef[t][1]
    terms = [repr(float(c[0]))] + [f"({float(v)!r}) * a.{p}" for v, p in zip(c[1:], PRED)]
    return f"COALESCE(a.{t}, {' + '.join(terms)}) AS {t}"


bq(f"CREATE OR REPLACE TABLE `{YW}.analytic_imputed` AS\nSELECT a.* REPLACE (\n  "
   + ",\n  ".join(expr(t) for t in targets)
   + f"\n)\nFROM `{YW}.analytic_dataset` AS a")

OUT.mkdir(exist_ok=True)
with open(OUT / "imputation_coefficients.csv", "w", newline="", encoding="utf-8-sig") as f:
    w = csv.writer(f)
    w.writerow(["variable", "n_observed", "intercept"] + PRED)
    for t in targets:
        w.writerow([t, coef[t][0]] + [f"{v:.8g}" for v in coef[t][1]])
print(f"analytic_imputed created. {len(targets)} variables, predictors: {', '.join(PRED)}")
