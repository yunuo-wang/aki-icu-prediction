# Predicting Acute Kidney Injury in ICU Patients Using Admission Data versus First 24-Hour Data

BIS 638 / CBB 6380 final project, Team 3NF: Sihan Jiang, Yunuo Wang and Luojia Xia

## About the project

Acute kidney injury (AKI) is common in the ICU, but it is usually found only after serum creatinine has gone up.
We ask whether data from the first 24 hours in the ICU predict new-onset AKI better than admission data alone.

- **Data:** MIMIC-IV v3.1 [1] on Google BigQuery
- **Patients:** adults in their first ICU stay, with a stay of at least 24 hours. Patients with end-stage kidney
  disease or AKI before hour 24 are excluded.
- **Outcome:** new AKI of KDIGO stage 2 or higher (creatinine criteria), 24 to 72 hours after ICU admission
- **Comparison:** admission values (snapshot) versus first 24-hour values (trajectory). Both predict at hour 24.
- **Models:** logistic regression and LightGBM

## Repository structure

| Part | Folder | Author |
|---|---|---|
| Cohort, AKI outcome, snapshot and trajectory features | `1_cohort/` | Sihan Jiang |
| Terminology mapping, analytic dataset, Table 1 | `2_terminology_dataset/` | Yunuo Wang |
| Predictive modeling and evaluation | `3_modeling/` | Luojia Xia |

The repository currently contains Parts 1 and 2. Run them in order; Part 2 uses the tables created by Part 1.

## Data access

This repository contains code only. It has no patient data.

MIMIC-IV is available from [PhysioNet](https://physionet.org/content/mimiciv/3.1/) to credentialed users who have
signed the data use agreement. To run the code, you need access to `physionet-data.mimiciv_3_1_hosp` and
`physionet-data.mimiciv_3_1_icu` on BigQuery.

Please do not upload patient-level data here, including rows shown in notebook outputs.

## Part 1: Cohort and features

### Files, in run order

| File | What it does |
|---|---|
| `01_cohort_outcome.sql` | Builds the eligible cohort, creatinine-based KDIGO outcome and cohort flow counts |
| `02_features.sql` | Builds admission snapshot and first-24-hour trajectory features, including urine output |
| `03_integrity_checks.sql` | Checks cohort and feature integrity and prints summary tables |

Run these BigQuery scripts in order. They create tables in `nodal-component-507517-m0.aki_3nf`; edit the project and dataset references in the SQL if you use different names.

## Part 2: Terminology mapping and analytic dataset

### Files, in run order

| File | What it does |
|---|---|
| `04_terminology_maps.sql` | Creates the maps: labs to LOINC, ICD codes to Elixhauser groups, drugs to RxNorm and ATC |
| `05_comorbidity_medication.sql` | Creates comorbidity and medication features for each ICU stay |
| `06_analytic_dataset.sql` | Joins all features into one row per ICU stay and adds missing-value indicators |
| `07_integrity_checks_yw.sql` | Runs 20 data checks and stops if one fails |
| `08_table1.sql` | Calculates the summary statistics for Table 1 |
| `impute_regression.py` | Creates a regression-imputed copy of the dataset, for description only |
| `build_outputs.py` | Writes Table 1, the feature dictionary and the maps as CSV files |

### How to run

1. Run Part 1 first. Part 2 scripts depend on its cohort and feature tables.
2. Replace the BigQuery project and dataset names with your own. The scripts read from
   `nodal-component-507517-m0.aki_3nf` (Part 1) and write to `bis-638-507517.aki_3nf_yw_v2` (Part 2).
3. Run Part 2 SQL files in numeric order in the BigQuery console. Run `impute_regression.py` only if you need
   the descriptive imputed copy; it is not an input to model training. Run `build_outputs.py` to export the CSVs.
4. The Python scripts need the Google Cloud `bq` command line tool (signed in) and Python 3 with `numpy`, `pandas`
   and `scipy`.

### Main methods

- **Labs:** 21 MIMIC lab items are mapped to LOINC, following the guideline of Abhyankar et al. [2]. We started from
  the LOINC map in the MIMIC Code Repository [10]. Two white blood cell items are combined, which gives 20 features.
- **Diagnoses:** ICD-9-CM and ICD-10-CM codes are mapped to 31 Elixhauser groups with the codes of Quan et al. [3].
  Only earlier admissions are used, because codes for the current stay are finalized after discharge [4].
- **Drugs:** drug names are mapped to RxNorm ingredients and ATC classes. The features cover IV vancomycin, NSAIDs,
  loop diuretics, vasopressors [6] and drugs with known kidney risk [5]. We did not map by NDC alone, because some
  of the NDC links in MIMIC are wrong [9].
- **Time limit:** drug orders and infusions count only if they were recorded by ICU hour 24.
- **Missing values:** the main dataset keeps missing values and adds indicators [7]. The imputed copy uses all rows,
  so it should not be used to train models.
- **Table 1:** patients with and without new AKI are compared with standardized mean differences [8].

## References

1. Johnson AEW, et al. MIMIC-IV, a freely accessible electronic health record dataset. Sci Data. 2023;10:1. doi:10.1038/s41597-022-01899-x
2. Abhyankar S, et al. Standardizing clinical laboratory data for secondary use. J Biomed Inform. 2012;45(4):642-650. doi:10.1016/j.jbi.2012.04.012
3. Quan H, et al. Coding algorithms for defining comorbidities in ICD-9-CM and ICD-10 administrative data. Med Care. 2005;43(11):1130-1139. doi:10.1097/01.mlr.0000182534.19832.83
4. Ramadan B, et al. Diagnostic codes in AI prediction models and label leakage of same-admission clinical outcomes. JAMA Netw Open. 2025;8(12):e2550454. doi:10.1001/jamanetworkopen.2025.50454
5. Gray MP, et al. Consensus obtained for the nephrotoxic potential of 167 drugs in adult critically ill patients using a modified Delphi method. Drug Saf. 2022;45(4):389-398. doi:10.1007/s40264-022-01173-4
6. Goradia S, et al. Vasopressor dose equivalence: a scoping review and suggested formula. J Crit Care. 2021;61:233-240. doi:10.1016/j.jcrc.2020.11.002
7. Sisk R, et al. Imputation and missing indicators for handling missing data in the development and deployment of clinical prediction models: a simulation study. Stat Methods Med Res. 2023;32(8):1461-1477. doi:10.1177/09622802231165001
8. Austin PC. An introduction to propensity score methods for reducing the effects of confounding in observational studies. Multivariate Behav Res. 2011;46(3):399-424. doi:10.1080/00273171.2011.568786
9. Paris N, et al. Transformation and evaluation of the MIMIC database in the OMOP common data model: development and usability study. JMIR Med Inform. 2021;9(12):e30970. doi:10.2196/30970
10. Johnson AEW, et al. The MIMIC Code Repository: enabling reproducibility in critical care research. J Am Med Inform Assoc. 2018;25(1):32-39. doi:10.1093/jamia/ocx084
