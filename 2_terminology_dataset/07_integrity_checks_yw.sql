-- =====================================================================
-- 07_integrity_checks_yw.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Yunuo Wang
-- Run AFTER 06 and impute_regression.py. ASSERT stops the script if a rule is broken.
-- =====================================================================

-- ---------- A. One row per stay, label unchanged ----------
ASSERT (SELECT COUNT(*) = COUNT(DISTINCT stay_id) AND COUNT(*) = COUNT(DISTINCT subject_id)
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`) AS 'analytic_dataset: duplicate stay or patient';
ASSERT (SELECT COUNT(*) = 0
        FROM `nodal-component-507517-m0.aki_3nf.cohort` c FULL OUTER JOIN `bis-638-507517.aki_3nf_yw_v2.analytic_dataset` a ON a.stay_id = c.stay_id
        WHERE c.stay_id IS NULL OR a.stay_id IS NULL OR c.aki_label != a.aki_label)
  AS 'analytic_dataset does not match cohort (stays or labels)';
ASSERT (SELECT COUNT(*) = COUNT(DISTINCT stay_id)
           AND COUNT(*) = (SELECT COUNT(*) FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`)
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_imputed`) AS 'analytic_imputed row mismatch';

-- ---------- B. No future information ----------
ASSERT (SELECT COUNT(*) = 0 FROM `bis-638-507517.aki_3nf_yw_v2.INFORMATION_SCHEMA.COLUMNS`
        WHERE table_name IN ('analytic_dataset', 'analytic_imputed')
          AND column_name IN ('outtime', 'icu_los_hr', 'max_stage_outcome', 'hr_to_aki', 'n_cr_outcome'))
  AS 'Future-information column in analytic tables';
-- Comorbidity history must come from admissions that ended before this one
ASSERT (SELECT COUNT(*) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.comorbidity_elix` e
        JOIN `nodal-component-507517-m0.aki_3nf.stays_base` b ON b.stay_id = e.stay_id
        WHERE e.n_prior_admissions != (
          SELECT COUNT(*) FROM `physionet-data.mimiciv_3_1_hosp.admissions` a
          WHERE a.subject_id = b.subject_id AND a.hadm_id != b.hadm_id AND a.dischtime <= b.admittime))
  AS 'Prior-admission count mismatch';

-- Medication orders and infusion records must be stored by hour 24
ASSERT (SELECT COUNTIF(m.first_known_time > c.pred_time OR m.first_known_time IS NULL) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.med_orders_24h` m
        JOIN `nodal-component-507517-m0.aki_3nf.cohort` c ON c.stay_id = m.stay_id)
  AS 'Medication not known by hour 24';
-- Every ordered flag needs a source order that overlaps ICU hours 0-24, is not
-- cancelled or zero-dose, and was entered (POE or pharmacy) by hour 24. This re-reads the source tables.
ASSERT (
  WITH src AS (
    SELECT DISTINCT c.stay_id, m.med_class
    FROM `nodal-component-507517-m0.aki_3nf.cohort` c
    JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p ON p.hadm_id = c.hadm_id
    JOIN `bis-638-507517.aki_3nf_yw_v2.map_medication` m
      ON REGEXP_CONTAINS(LOWER(TRIM(p.drug)), m.drug_regex)
    LEFT JOIN `physionet-data.mimiciv_3_1_hosp.poe` o ON o.poe_id = p.poe_id
    LEFT JOIN `physionet-data.mimiciv_3_1_hosp.pharmacy` h
      ON h.pharmacy_id = p.pharmacy_id AND h.hadm_id = p.hadm_id
    WHERE p.starttime <= c.pred_time
      AND IFNULL(p.stoptime, p.starttime) >= c.intime
      AND IFNULL(p.stoptime, p.starttime) >= p.starttime
      AND IFNULL(SAFE_CAST(TRIM(p.dose_val_rx) AS FLOAT64), 1) != 0
      AND (o.ordertime <= c.pred_time OR h.entertime <= c.pred_time
           OR (o.ordertime IS NULL AND h.entertime IS NULL))
  )
  SELECT COUNT(*) = 0
  FROM `bis-638-507517.aki_3nf_yw_v2.med_orders_24h` f
  LEFT JOIN src s ON s.stay_id = f.stay_id AND s.med_class = f.med_class
  WHERE f.source = 'prescriptions' AND s.stay_id IS NULL
) AS 'Medication flag without a valid order in ICU hours 0-24';

-- ---------- C. Terminology maps ----------
ASSERT (SELECT COUNT(*) = 0
        FROM `nodal-component-507517-m0.aki_3nf.feature_map` f LEFT JOIN `bis-638-507517.aki_3nf_yw_v2.map_lab_loinc` m
          ON m.itemid = f.itemid AND m.feature = f.feature
        WHERE f.src = 'lab' AND m.loinc_code IS NULL) AS 'Lab itemid without LOINC';
ASSERT (SELECT COUNT(*) = COUNT(DISTINCT itemid) FROM `bis-638-507517.aki_3nf_yw_v2.map_lab_loinc`)
  AS 'Duplicate itemid in LOINC map';
ASSERT (SELECT COUNT(DISTINCT category) = 31 FROM `bis-638-507517.aki_3nf_yw_v2.map_elix_icd`)
  AS 'Expected 31 Elixhauser categories';
ASSERT (SELECT COUNTIF(rxcui = '' OR atc_code = '') = 0
           AND COUNT(*) = COUNT(DISTINCT CONCAT(med_class, '|', ingredient)) FROM `bis-638-507517.aki_3nf_yw_v2.map_medication`)
  AS 'Medication map incomplete or duplicated';

-- A drug name must not map to two ingredients
ASSERT (SELECT COUNT(*) = 0 FROM (
          SELECT d.drug FROM (SELECT DISTINCT LOWER(TRIM(drug)) AS drug
                              FROM `physionet-data.mimiciv_3_1_hosp.prescriptions`) d
          JOIN `bis-638-507517.aki_3nf_yw_v2.map_medication` m ON REGEXP_CONTAINS(d.drug, m.drug_regex)
          GROUP BY d.drug HAVING COUNT(DISTINCT m.ingredient) > 1))
  AS 'Drug name maps to more than one ingredient';
-- Quan 2005 map size: 343 ICD-9-CM + 399 ICD-10 prefixes, no duplicates
ASSERT (SELECT COUNTIF(icd_version = 9) = 343 AND COUNTIF(icd_version = 10) = 399
           AND COUNT(*) = COUNT(DISTINCT CONCAT(icd_version, '|', category, '|', icd_prefix))
        FROM `bis-638-507517.aki_3nf_yw_v2.map_elix_icd`)
  AS 'Elixhauser map changed or has duplicates';

-- ---------- D. Feature logic ----------
ASSERT (SELECT COUNTIF(a.has_prior_admission = 0
                       AND REGEXP_CONTAINS(TO_JSON_STRING(a), r'"elix_[a-z]+":1')) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset` AS a) AS 'Comorbidity without a prior admission';
ASSERT (SELECT COUNT(*) = 20 FROM `bis-638-507517.aki_3nf_yw_v2.map_medication` WHERE med_class = 'nephrotoxic_gray')
  AS 'Gray 2022 list must have 20 drugs (rating >= 2.0)';
-- IV vancomycin is one of the 20 drugs, so the second flag must also be 1
ASSERT (SELECT COUNTIF(med_vancomycin_iv = 1 AND med_nephrotoxic_gray = 0) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`) AS 'Vancomycin missing from the Gray 2022 flag';
ASSERT (SELECT COUNTIF(first_creatinine IS NULL) = 0 FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`)
  AS 'Creatinine missing';
ASSERT (SELECT COUNTIF(uo_ml_24h < 0 OR uo_ml_24h > 15000 OR uo_ml_first6h < 0 OR uo_ml_last6h < 0) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`) AS 'Implausible urine output';

-- ---------- E. Imputation ----------
-- No NULL in any column of analytic_imputed
ASSERT (SELECT COUNTIF(REGEXP_CONTAINS(TO_JSON_STRING(t), r':null[,}]')) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_imputed` AS t) AS 'NULL left after imputation';
-- Observed values unchanged (spot check on three columns)
ASSERT (SELECT COUNTIF(a.first_lactate != i.first_lactate OR a.last_bun != i.last_bun
                    OR a.uo_ml_24h != i.uo_ml_24h) = 0
        FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset` a JOIN `bis-638-507517.aki_3nf_yw_v2.analytic_imputed` i ON i.stay_id = a.stay_id)
  AS 'Imputation changed an observed value';

-- ---------- Summary ----------
SELECT COUNT(*) AS n_stays, SUM(aki_label) AS n_aki, SUM(has_prior_admission) AS n_with_prior_admission
FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`;
