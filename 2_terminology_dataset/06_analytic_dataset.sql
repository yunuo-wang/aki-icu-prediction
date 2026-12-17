-- =====================================================================
-- 06_analytic_dataset.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Yunuo Wang
-- One row per ICU stay: label + all features, before and after imputation
--
-- Run AFTER 05, and after Sihan's 01 and 02.
-- Outputs (dataset bis-638-507517.aki_3nf_yw_v2):
--   analytic_dataset   NULLs kept + miss_* indicators  <- USE FOR MODELING
--   (analytic_imputed is created afterwards by impute_regression.py)
--
-- For modeling use analytic_dataset. Imputation models must be fitted on
-- development (training) data only and must leave out the outcome
-- (Sisk et al. 2023). miss_* are the missing indicators.
-- No paper found (project choices): the race, admission and care unit groups,
-- and the 0-15,000 mL limit for 24 h urine output.
--
-- Future information (outtime, icu_los_hr, max_stage_outcome, hr_to_aki,
-- n_cr_outcome) is deliberately not carried into these tables.
-- =====================================================================

-- ---------------------------------------------------------------------
-- STEP 1. Join + cleaning + missingness indicators
--   - n_<feature> NULL -> 0 (never measured is a true count of zero)
--   - urine output: if the 24 h total is outside 0-15,000 mL (net-negative
--     or extreme totals, likely irrigation), all four UO values -> NULL.
--     A negative 6 h part -> NULL for that part only.
--   - miss_<feature> = 1 if never measured in [intime - 6 h, intime + 24 h].
--     One flag per lab/vital, because all its statistics are missing together.
--     There is no miss_creatinine: the cohort requires a creatinine value.
--   - race, admission type and care unit are grouped to avoid tiny levels
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.analytic_dataset` AS
WITH t AS (
  SELECT * EXCEPT (uo_ml_24h, uo_ml_first6h, uo_ml_last6h, uo_ml_kg_hr_24h),
    IF(uo_ml_24h BETWEEN 0 AND 15000, uo_ml_24h, NULL)                              AS uo_ml_24h,
    IF(uo_ml_24h BETWEEN 0 AND 15000 AND uo_ml_first6h >= 0, uo_ml_first6h, NULL)   AS uo_ml_first6h,
    IF(uo_ml_24h BETWEEN 0 AND 15000 AND uo_ml_last6h  >= 0, uo_ml_last6h,  NULL)   AS uo_ml_last6h,
    IF(uo_ml_24h BETWEEN 0 AND 15000, uo_ml_kg_hr_24h, NULL)                        AS uo_ml_kg_hr_24h
  FROM `nodal-component-507517-m0.aki_3nf.features_trajectory`
)
SELECT
  -- identifiers (never features) and label
  t.stay_id, t.subject_id, t.aki_label,
  -- demographics and admission context
  t.age,
  IF(t.gender = 'M', 1, 0) AS male,
  CASE
    WHEN t.race LIKE 'WHITE%'    THEN 'WHITE'
    WHEN t.race LIKE 'BLACK%'    THEN 'BLACK'
    WHEN t.race LIKE 'ASIAN%'    THEN 'ASIAN'
    WHEN t.race LIKE 'HISPANIC%' THEN 'HISPANIC'
    WHEN t.race IS NULL OR t.race IN ('UNKNOWN', 'UNABLE TO OBTAIN', 'PATIENT DECLINED TO ANSWER')
                                 THEN 'UNKNOWN'
    ELSE 'OTHER'
  END AS race_group,
  CASE
    WHEN t.admission_type IN ('EW EMER.', 'DIRECT EMER.')                 THEN 'EMERGENCY'
    WHEN t.admission_type = 'URGENT'                                      THEN 'URGENT'
    WHEN t.admission_type IN ('ELECTIVE', 'SURGICAL SAME DAY ADMISSION')  THEN 'SCHEDULED'
    WHEN t.admission_type LIKE '%OBSERVATION%'                            THEN 'OBSERVATION'
    ELSE 'OTHER'
  END AS admission_group,
  CASE
    WHEN t.first_careunit LIKE '%(CVICU)%'     THEN 'CVICU'
    WHEN t.first_careunit LIKE '%(MICU/SICU)%' THEN 'MICU_SICU'
    WHEN t.first_careunit LIKE '%(MICU)%'      THEN 'MICU'
    WHEN t.first_careunit LIKE '%(TSICU)%'     THEN 'TSICU'
    WHEN t.first_careunit LIKE '%(CCU)%'       THEN 'CCU'
    WHEN t.first_careunit LIKE 'Neuro%'        THEN 'NEURO'
    WHEN t.first_careunit LIKE '%(SICU)%'      THEN 'SICU'
    ELSE 'OTHER'
  END AS careunit_group,
  -- prior-admission comorbidities and first-24-hour medications (script 05)
  e.* EXCEPT (stay_id, n_prior_admissions),
  m.* EXCEPT (stay_id),
  -- vitals, labs, weight and urine output (Sihan, script 02)
  t.* EXCEPT (stay_id, subject_id, aki_label, age, gender, race, admission_type, first_careunit)
    REPLACE (
      COALESCE(t.n_hr, 0) AS n_hr,
      COALESCE(t.n_sbp, 0) AS n_sbp,
      COALESCE(t.n_dbp, 0) AS n_dbp,
      COALESCE(t.n_mbp, 0) AS n_mbp,
      COALESCE(t.n_resp_rate, 0) AS n_resp_rate,
      COALESCE(t.n_spo2, 0) AS n_spo2,
      COALESCE(t.n_temp_c, 0) AS n_temp_c,
      COALESCE(t.n_creatinine, 0) AS n_creatinine,
      COALESCE(t.n_bun, 0) AS n_bun,
      COALESCE(t.n_potassium, 0) AS n_potassium,
      COALESCE(t.n_sodium, 0) AS n_sodium,
      COALESCE(t.n_chloride, 0) AS n_chloride,
      COALESCE(t.n_bicarbonate, 0) AS n_bicarbonate,
      COALESCE(t.n_anion_gap, 0) AS n_anion_gap,
      COALESCE(t.n_glucose, 0) AS n_glucose,
      COALESCE(t.n_calcium, 0) AS n_calcium,
      COALESCE(t.n_magnesium, 0) AS n_magnesium,
      COALESCE(t.n_phosphate, 0) AS n_phosphate,
      COALESCE(t.n_hemoglobin, 0) AS n_hemoglobin,
      COALESCE(t.n_hematocrit, 0) AS n_hematocrit,
      COALESCE(t.n_wbc, 0) AS n_wbc,
      COALESCE(t.n_platelets, 0) AS n_platelets,
      COALESCE(t.n_lactate, 0) AS n_lactate,
      COALESCE(t.n_ph, 0) AS n_ph,
      COALESCE(t.n_inr, 0) AS n_inr,
      COALESCE(t.n_bilirubin_total, 0) AS n_bilirubin_total,
      COALESCE(t.n_albumin, 0) AS n_albumin
    ),
  -- missingness indicators
  IF(t.first_hr IS NULL, 1, 0) AS miss_hr,
  IF(t.first_sbp IS NULL, 1, 0) AS miss_sbp,
  IF(t.first_dbp IS NULL, 1, 0) AS miss_dbp,
  IF(t.first_mbp IS NULL, 1, 0) AS miss_mbp,
  IF(t.first_resp_rate IS NULL, 1, 0) AS miss_resp_rate,
  IF(t.first_spo2 IS NULL, 1, 0) AS miss_spo2,
  IF(t.first_temp_c IS NULL, 1, 0) AS miss_temp_c,
  IF(t.first_bun IS NULL, 1, 0) AS miss_bun,
  IF(t.first_potassium IS NULL, 1, 0) AS miss_potassium,
  IF(t.first_sodium IS NULL, 1, 0) AS miss_sodium,
  IF(t.first_chloride IS NULL, 1, 0) AS miss_chloride,
  IF(t.first_bicarbonate IS NULL, 1, 0) AS miss_bicarbonate,
  IF(t.first_anion_gap IS NULL, 1, 0) AS miss_anion_gap,
  IF(t.first_glucose IS NULL, 1, 0) AS miss_glucose,
  IF(t.first_calcium IS NULL, 1, 0) AS miss_calcium,
  IF(t.first_magnesium IS NULL, 1, 0) AS miss_magnesium,
  IF(t.first_phosphate IS NULL, 1, 0) AS miss_phosphate,
  IF(t.first_hemoglobin IS NULL, 1, 0) AS miss_hemoglobin,
  IF(t.first_hematocrit IS NULL, 1, 0) AS miss_hematocrit,
  IF(t.first_wbc IS NULL, 1, 0) AS miss_wbc,
  IF(t.first_platelets IS NULL, 1, 0) AS miss_platelets,
  IF(t.first_lactate IS NULL, 1, 0) AS miss_lactate,
  IF(t.first_ph IS NULL, 1, 0) AS miss_ph,
  IF(t.first_inr IS NULL, 1, 0) AS miss_inr,
  IF(t.first_bilirubin_total IS NULL, 1, 0) AS miss_bilirubin_total,
  IF(t.first_albumin IS NULL, 1, 0) AS miss_albumin,
  IF(t.weight_kg     IS NULL, 1, 0) AS miss_weight_kg,
  IF(t.uo_ml_24h     IS NULL, 1, 0) AS miss_uo_ml_24h,
  IF(t.uo_ml_first6h IS NULL, 1, 0) AS miss_uo_ml_first6h,
  IF(t.uo_ml_last6h  IS NULL, 1, 0) AS miss_uo_ml_last6h
FROM t
JOIN `bis-638-507517.aki_3nf_yw_v2.comorbidity_elix` e ON e.stay_id = t.stay_id
JOIN `bis-638-507517.aki_3nf_yw_v2.medication_24h`   m ON m.stay_id = t.stay_id;
