"""Build Table 1, the feature dictionary and mapping CSVs (Team 3NF, Yunuo Wang).

Run after 04-06, impute_regression.py, 07 and 08:   python build_outputs.py
Needs: the Google Cloud `bq` command line tool (signed in), pandas, scipy.
Only aggregates, table schemas and terminology maps are downloaded. No
patient-level rows leave BigQuery.
"""
import io
import subprocess
from pathlib import Path

import numpy as np
import pandas as pd
from scipy import stats

JOB_PROJECT = "bis-638-507517"
YW = "bis-638-507517.aki_3nf_yw_v2"
TEAM = "nodal-component-507517-m0.aki_3nf"
OUT = Path(__file__).resolve().parent / "outputs"


def bq(sql, **kw):
    r = subprocess.run(
        ["bq", f"--project_id={JOB_PROJECT}", "--quiet", "--format=csv", "query",
         "--use_legacy_sql=false", "--max_rows=5000", sql],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if r.returncode:
        raise RuntimeError(f"BigQuery query failed:\n{r.stdout}\n{sql}")
    return pd.read_csv(io.StringIO(r.stdout), **kw)


def fmt_p(p):
    return "" if pd.isna(p) else ("<0.001" if p < 0.001 else f"{p:.3f}")


# ------------------------------ labels -------------------------------
elix = bq(f"SELECT category, category_name FROM `{YW}.map_elix_category` "
          "ORDER BY category_name")
ELIX = dict(zip(elix.category, elix.category_name))
MED = {
    "vancomycin_iv": "IV vancomycin", "nsaid": "NSAID (ATC M01A)",
    "loop_diuretic": "Loop diuretic (ATC C03C)", "vasopressor": "Vasopressor",
    "nephrotoxic_gray": "Any of the 20 nephrotoxic drugs rated >= 2.0 in Gray 2022"}
STAT = {"first": "First value", "last": "Last value", "min": "Minimum", "max": "Maximum",
        "delta": "Last minus first value", "n": "Number of measurements"}
BASE = {"hr": "heart rate", "sbp": "systolic BP", "dbp": "diastolic BP", "mbp": "mean BP",
        "resp_rate": "respiratory rate", "spo2": "SpO2", "temp_c": "temperature",
        "bun": "blood urea nitrogen", "wbc": "white blood cells", "ph": "blood pH", "inr": "INR",
        "bilirubin_total": "total bilirubin", "anion_gap": "anion gap"}
SINGLE = {
    "age": ("Age at admission", "years"), "male": ("Male sex", "0/1"),
    "race_group": ("Race/ethnicity, grouped", "category"),
    "admission_group": ("Admission type, grouped", "category"),
    "careunit_group": ("First ICU care unit, grouped", "category"),
    "weight_kg": ("Body weight (admission weight preferred, else first daily weight up to ICU hour 24)", "kg"),
    "has_prior_admission": ("Has an earlier MIMIC admission (comorbidity history available)", "0/1"),
    "adm_vasopressor": ("Vasopressor infusion given (inputevents)", "0/1"),
    "uo_ml_24h": ("Urine output, hours 0-24", "mL"),
    "uo_ml_first6h": ("Urine output, first 6 h", "mL"),
    "uo_ml_last6h": ("Urine output, hours 18-24", "mL"),
    "uo_ml_kg_hr_24h": ("Urine output rate, hours 0-24", "mL/kg/h"),
    "uo_n": ("Number of urine output records", "count")}


def split_stat(c):
    stat, _, base = c.partition("_")
    return (stat, base) if stat in STAT and base else (None, None)


def base_name(b):
    return BASE.get(b, b.replace("_", " "))


def label(c):
    if c == "weight_kg":
        return "Body weight"
    if c in SINGLE:
        return SINGLE[c][0]
    if c.startswith("elix_"):
        return ELIX[c[5:]]
    if c.startswith("med_"):
        return MED[c[4:]] + (" (ordered)" if c == "med_vasopressor" else "")
    if c.startswith("miss_"):
        return f"Missing: {label(c[5:]) if c[5:] in SINGLE else base_name(c[5:])}"
    s, b = split_stat(c)
    return f"{STAT[s]}, {base_name(b)}"


# ------------------------------ Table 1 ------------------------------
def build_table1():
    con = bq(f"SELECT * FROM `{YW}.table1_continuous`")
    cat = bq(f"SELECT * FROM `{YW}.table1_categorical`", dtype={"level": str})
    n = bq(f"SELECT aki_label, COUNT(*) n, SUM(has_prior_admission) p "
           f"FROM `{YW}.analytic_dataset` GROUP BY 1").set_index("aki_label")
    denom = {"all": n.n, "prior_admission": n.p}
    cols = ["Section", "Characteristic", "Overall", "No AKI", "New-onset AKI", "SMD", "p", "Missing, n (%)"]
    rows = []

    def num(x):
        return f"{x:.0f}" if abs(x) >= 100 else f"{x:.1f}" if abs(x) >= 10 else f"{x:.2f}"

    def continuous(section, v, pop="all"):
        d = con[(con.population == pop) & (con.variable == v)].set_index("aki_label")
        a, b = d.loc[0], d.loc[1]
        n0, n1 = a.n, b.n
        N = n0 + n1
        # Mann-Whitney U, normal approximation with tie + continuity correction
        u = b.rank_sum - n1 * (n1 + 1) / 2
        sd = np.sqrt(n0 * n1 / 12 * ((N + 1) - a.tie_term / (N * (N - 1))))
        z = max(abs(u - n0 * n1 / 2) - 0.5, 0) / sd if sd > 0 else 0
        p = 2 * stats.norm.sf(z)
        smd = (b["mean"] - a["mean"]) / np.sqrt((a.variance + b.variance) / 2)
        tot = denom[pop].sum()
        iqr = lambda m, l, h: f"{num(m)} [{num(l)}, {num(h)}]"
        rows.append([section, f"{label(v)}, median [IQR]", iqr(a.all_median, a.all_q1, a.all_q3),
                     iqr(a["median"], a.q1, a.q3), iqr(b["median"], b.q1, b.q3),
                     f"{smd:.2f}", fmt_p(p), f"{int(tot - N):,} ({100 * (tot - N) / tot:.1f})"])

    def categorical(section, v, pop="all"):
        d = (cat[(cat.population == pop) & (cat.variable == v)]
             .pivot(index="level", columns="aki_label", values="n")
             .reindex(columns=[0, 1]).fillna(0))
        tot = d.sum()
        assert (tot == denom[pop].reindex([0, 1])).all(), v
        dd = d[d.sum(axis=1) > 0]
        p = stats.chi2_contingency(dd, correction=False)[1] if len(dd) > 1 else np.nan
        if len(dd) == 2 and stats.contingency.expected_freq(dd).min() < 5:
            p = stats.fisher_exact(dd)[1]
        pct = lambda k, t: f"{int(k):,} ({100 * k / t:.1f})"
        binary = set(d.index) <= {"0", "1"}
        levels = ["1"] if binary else d.sum(axis=1).sort_values(ascending=False).index
        for i, lv in enumerate(levels):
            r = d.loc[lv] if lv in d.index else pd.Series({0: 0, 1: 0})
            p0, p1 = r[0] / tot[0], r[1] / tot[1]
            s = np.sqrt((p0 * (1 - p0) + p1 * (1 - p1)) / 2)
            name = f"{label(v)}, n (%)" if binary else f"{label(v)}: {lv}, n (%)"
            rows.append([section, name, pct(r.sum(), tot.sum()), pct(r[0], tot[0]), pct(r[1], tot[1]),
                         f"{(p1 - p0) / s:.2f}" if s > 0 else "", fmt_p(p) if i == 0 else "", "0 (0.0)"])

    rows.append(["", "ICU stays, n"] + [f"{k:,}" for k in (n.n.sum(), n.n[0], n.n[1])] + ["", "", ""])
    demo = ["age", "weight_kg"]
    for v in demo:
        continuous("Demographics", v)
    for v in ["male", "race_group", "admission_group", "careunit_group"]:
        categorical("Demographics", v)
    order = ("first_creatinine last_creatinine delta_creatinine n_creatinine first_bun first_potassium "
             "first_sodium first_bicarbonate first_anion_gap first_glucose first_hemoglobin first_wbc "
             "first_platelets first_lactate max_lactate first_ph first_inr first_bilirubin_total "
             "first_albumin").split()
    for v in order:
        continuous("Laboratory values", v)
    for v in "first_hr first_mbp min_mbp first_resp_rate first_spo2 first_temp_c".split():
        continuous("Vital signs", v)
    for v in ["uo_ml_24h", "uo_ml_kg_hr_24h"]:
        continuous("Urine output", v)
    sec = "Medications, ICU hours 0-24"
    for m in MED:
        categorical(sec, "med_" + m)
    categorical(sec, "adm_vasopressor")
    categorical("Comorbidity history", "has_prior_admission")
    sec = (f"Comorbidities (patients with a prior admission only: no AKI n={n.p[0]:,}, "
           f"AKI n={n.p[1]:,})")
    for c in ELIX:
        categorical(sec, "elix_" + c, "prior_admission")
    return pd.DataFrame(rows, columns=cols)


# ------------------------- Feature dictionary ------------------------
def reference(c, group, source):
    """Basis for each column. Numbers match the reference list in the README."""
    if group == "identifier":
        return "MIMIC-IV [1]"
    if group == "laboratory":
        return "Feature: Sihan 02. LOINC mapping: Abhyankar 2012 [2]"
    if group == "comorbidity":
        if c == "has_prior_admission":
            return "Proposal; Ramadan 2025 [4]"
        return "Codes: Quan 2005 [3]. Prior admissions only: proposal; Ramadan 2025 [4]"
    if group == "medication":
        cls = {"med_nephrotoxic_gray": "Gray 2022 [5]", "med_vasopressor": "proposal; Goradia 2021 [6]",
               "adm_vasopressor": "proposal; Goradia 2021 [6]",
               "med_nsaid": "proposal; WHO ATC M01A", "med_loop_diuretic": "proposal; WHO ATC C03C",
               "med_vancomycin_iv": "proposal; WHO ATC J01XA01"}[c]
        return f"Drugs: {cls}. Stored by hour 24: Ramadan 2025 [4]. Ingredient level: Abhyankar 2012 [2]"
    if group == "missingness indicator":
        return "Proposal; Sisk 2023 [7]"
    if c in ("race_group", "admission_group", "careunit_group"):
        return "Sihan 01; grouping is a project choice (no paper)"
    if c.startswith("uo_ml"):
        return "Sihan 02; 0-15,000 mL limit is a project choice (no paper)"
    return source.split(":")[0]


def build_dictionary():
    cols = bq(f"SELECT column_name, data_type FROM `{YW}.INFORMATION_SCHEMA.COLUMNS` "
              "WHERE table_name = 'analytic_dataset' ORDER BY ordinal_position")
    nulls = bq("SELECT " + ", ".join(f"COUNTIF({c} IS NULL) AS {c}" for c in cols.column_name)
               + f" FROM `{YW}.analytic_dataset`").iloc[0]
    N = int(bq(f"SELECT COUNT(*) n FROM `{YW}.analytic_dataset`").n[0])
    fmap = bq(f"SELECT src, itemid, feature, unit FROM `{TEAM}.feature_map`")
    loinc = bq(f"SELECT feature, loinc_code, ANY_VALUE(loinc_name) loinc_name "
               f"FROM `{YW}.map_lab_loinc` GROUP BY 1, 2").set_index("feature")
    meds = bq(f"SELECT * FROM `{YW}.map_medication`", dtype=str)
    rows = []
    for c, t in zip(cols.column_name, cols.data_type):
        r = dict(feature=c, description="", data_type=t, unit="0/1", group="", source="",
                 in_snapshot=1, in_trajectory=1, creatinine_trajectory=0, itemids="",
                 standard_vocabulary="", standard_codes="", reference="", notes="",
                 n_missing=int(nulls[c]), pct_missing=round(100 * nulls[c] / N, 2))
        stat, base = split_stat(c)
        if c in ("stay_id", "subject_id", "aki_label"):
            r.update(group="identifier" if c != "aki_label" else "outcome", unit="",
                     description={"stay_id": "ICU stay ID (not a feature)",
                                  "subject_id": "Patient ID (not a feature)",
                                  "aki_label": "Outcome: new KDIGO stage >= 2 AKI (creatinine), ICU hours 24-72"}[c],
                     source="Sihan 01: cohort", in_snapshot=0, in_trajectory=0)
        elif c.startswith("miss_"):
            uo = c.startswith("miss_uo_")
            r.update(description=label(c), group="missingness indicator", source="06",
                     in_snapshot=int(not uo))
        elif c.startswith("elix_") and c[5:] in ELIX:
            r.update(description=f"{label(c)} (prior admissions only)",
                     group="comorbidity", source="05: diagnoses_icd",
                     standard_vocabulary="Elixhauser (Quan 2005, Table 2)",
                     standard_codes=f"map_elixhauser_icd.csv, category = {c[5:]}")
        elif c.startswith("med_") or c == "adm_vasopressor":
            k = c[4:]
            m = meds[meds.med_class == k]
            given = c == "adm_vasopressor"
            r.update(description=label(c) + (", ICU hours 0-24" if given else
                                             ", active in ICU hours 0-24 and entered by hour 24"),
                     group="medication",
                     source="05: inputevents" if given else "05: prescriptions, poe, pharmacy",
                     standard_vocabulary="RxNorm ingredient | ATC",
                     standard_codes="; ".join(f"{a}: {b} | {d}" for a, b, d in
                                              zip(m.ingredient, m.rxcui, m.atc_code)))
        elif c in SINGLE:
            d, u = SINGLE[c]
            uo, hist = c.startswith("uo_"), c.startswith("elix_") or "prior" in c
            r.update(description=d, unit=u,
                     group="urine output" if uo else "comorbidity" if hist else "demographic/admission",
                     source="05: admissions, diagnoses_icd" if hist else
                            "Sihan 02: uo_24h" if uo or c == "weight_kg" else "Sihan 01: cohort",
                     in_snapshot=int(not uo))
        elif stat:
            f = fmap[fmap.feature == base]
            assert len(f), c
            lab = f.src.iloc[0] == "lab"
            r.update(description=label(c), unit="count" if stat == "n" else f.unit.iloc[0],
                     group="laboratory" if lab else "vital sign",
                     source="Sihan 02: " + ("labevents" if lab else "chartevents"),
                     in_snapshot=int(stat == "first"),
                     creatinine_trajectory=int(base == "creatinine" and stat != "first"),
                     itemids="; ".join(map(str, f.itemid)))
            if lab:
                r.update(standard_vocabulary="LOINC",
                         standard_codes=f"{loinc.loinc_code[base]} ({loinc.loinc_name[base]})")
                if base == "anion_gap" and stat != "n":
                    r["notes"] = ("Formula changed over time: mostly with potassium for 2008-2016 patients, "
                                  "mostly without it from 2017 on. Values are not adjusted.")
        else:
            raise ValueError(f"No dictionary rule for column {c}")
        r["reference"] = reference(c, r["group"], r["source"])
        if c.startswith("miss_"):
            r["notes"] = "1 = missing"
        if base in ("hematocrit", "inr") and stat:
            r["notes"] = "LOINC match type: ambiguous but likely (see map_lab_loinc.csv)"
        rows.append(r)
    return pd.DataFrame(rows)


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    t1 = build_table1()
    t1.to_csv(OUT / "table1.csv", index=False, encoding="utf-8-sig")
    fd = build_dictionary()
    fd.to_csv(OUT / "feature_dictionary.csv", index=False, encoding="utf-8-sig")
    for table, name in [("map_lab_loinc", "map_lab_loinc"), ("map_medication", "map_medication_rxnorm_atc"),
                        ("map_elix_icd", "map_elixhauser_icd"), ("map_elix_category", "map_elixhauser_category")]:
        order = {"map_elix_icd": "icd_version, category, icd_prefix", "map_elix_category": "category",
                 "map_lab_loinc": "feature, itemid", "map_medication": "med_class, ingredient"}[table]
        bq(f"SELECT * FROM `{YW}.{table}` ORDER BY {order}", dtype=str).to_csv(
            OUT / f"{name}.csv", index=False, encoding="utf-8-sig")
    # Abhyankar 2012, step 6: units and result statistics for each lab item
    bq(f"""SELECT m.feature, m.itemid, d.label, d.fluid, d.category, m.loinc_code, m.loinc_name,
             m.match_type, m.match_note, COUNT(*) AS n_results,
             STRING_AGG(DISTINCT IFNULL(le.valueuom, 'none')) AS units,
             ROUND(AVG(le.valuenum), 2) AS mean,
             ROUND(APPROX_QUANTILES(le.valuenum, 100)[OFFSET(1)], 2) AS p01,
             ROUND(APPROX_QUANTILES(le.valuenum, 100)[OFFSET(50)], 2) AS median,
             ROUND(APPROX_QUANTILES(le.valuenum, 100)[OFFSET(99)], 2) AS p99
           FROM `{TEAM}.cohort` c
           JOIN `physionet-data.mimiciv_3_1_hosp.labevents` le ON le.subject_id = c.subject_id
            AND le.charttime BETWEEN c.lab_window_start AND c.pred_time
           JOIN `{YW}.map_lab_loinc` m ON m.itemid = le.itemid
           JOIN `physionet-data.mimiciv_3_1_hosp.d_labitems` d ON d.itemid = le.itemid
           WHERE le.valuenum IS NOT NULL
           GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9 ORDER BY 1, 2""").to_csv(
        OUT / "lab_mapping_evidence.csv", index=False, encoding="utf-8-sig")
    print(f"Table 1: {len(t1)} rows. Dictionary: {len(fd)} columns "
          f"({fd.in_snapshot.sum()} snapshot, {fd.in_trajectory.sum()} trajectory, "
          f"{fd.creatinine_trajectory.sum()} creatinine-trajectory). Saved to {OUT}")
