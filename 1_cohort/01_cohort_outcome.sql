-- =====================================================================
-- 01_cohort_outcome.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Sihan Jiang
-- Cohort + KDIGO (creatinine) outcome, MIMIC-IV v3.1 on BigQuery
--
-- HOW TO RUN: BigQuery console -> paste whole file -> Run (it is a script).
--   1. Project id already set to nodal-component-507517-m0.
--   2. Edit the parameters below if needed. All downstream scripts read
--      the tables created here, so parameters only live in this file.
--
-- Outputs (dataset nodal-component-507517-m0.aki_3nf):
--   stays_base   all ICU stays + demographics + ESKD / early RRT / death flags
--   cr_kdigo     every creatinine value with its KDIGO creatinine stage
--   stay_flags   stays_base + creatinine summaries + inclusion booleans
--   cohort       FINAL cohort, one row per ICU stay, with aki_label
--   cohort_flow  counts for the cohort flow diagram
-- =====================================================================

-- --------------------------- PARAMETERS ------------------------------
DECLARE p_min_age             INT64 DEFAULT 18;
DECLARE p_min_icu_los_hr      INT64 DEFAULT 24;   -- minimum ICU length of stay
DECLARE p_pred_hr             INT64 DEFAULT 24;   -- prediction landmark (hours after ICU intime)
DECLARE p_outcome_end_hr      INT64 DEFAULT 72;   -- outcome window = (p_pred_hr, p_outcome_end_hr]
DECLARE p_pre_icu_hr          INT64 DEFAULT 6;    -- labs drawn up to 6 h before ICU intime count as "early"
DECLARE p_outcome_min_stage   INT64 DEFAULT 2;    -- label = KDIGO stage >= this
DECLARE p_require_outcome_cr  BOOL  DEFAULT TRUE; -- require >=1 creatinine in outcome window

CREATE SCHEMA IF NOT EXISTS `nodal-component-507517-m0.aki_3nf` OPTIONS (location = 'US');

-- ---------------------------------------------------------------------
-- STEP 1. All ICU stays with demographics and exclusion flags
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.stays_base` AS
WITH base AS (
  SELECT
    ie.subject_id, ie.hadm_id, ie.stay_id, ie.first_careunit,
    ie.intime, ie.outtime,
    DATETIME_DIFF(ie.outtime, ie.intime, MINUTE) / 60.0 AS icu_los_hr,
    adm.admittime, adm.dischtime, adm.deathtime, adm.admission_type, adm.race,
    pat.gender, pat.dod,
    pat.anchor_age + (EXTRACT(YEAR FROM adm.admittime) - pat.anchor_year) AS age,
    ROW_NUMBER() OVER (PARTITION BY ie.subject_id ORDER BY ie.intime, ie.stay_id) AS icu_seq
  FROM `physionet-data.mimiciv_3_1_icu.icustays` ie
  JOIN `physionet-data.mimiciv_3_1_hosp.admissions` adm ON adm.hadm_id = ie.hadm_id
  JOIN `physionet-data.mimiciv_3_1_hosp.patients`   pat ON pat.subject_id = ie.subject_id
),
-- ESKD: codes on the current or any earlier admission
-- (current-admission codes are assigned at discharge; acceptable for an exclusion rule)
eskd AS (
  SELECT DISTINCT b.stay_id
  FROM base b
  JOIN `physionet-data.mimiciv_3_1_hosp.admissions` a
    ON a.subject_id = b.subject_id AND a.admittime <= b.admittime
  JOIN `physionet-data.mimiciv_3_1_hosp.diagnoses_icd` dx
    ON dx.hadm_id = a.hadm_id
  WHERE (dx.icd_version = 9
         AND (TRIM(dx.icd_code) IN ('5856', 'V4511', 'V4512')      -- ESRD, renal dialysis status
              OR TRIM(dx.icd_code) LIKE 'V56%'))                    -- encounter for dialysis
     OR (dx.icd_version = 10
         AND (TRIM(dx.icd_code) IN ('N186', 'Z992')                  -- ESRD, dependence on dialysis
              OR TRIM(dx.icd_code) LIKE 'Z49%'                       -- encounter for dialysis
              OR TRIM(dx.icd_code) LIKE 'Z9115%'))                   -- noncompliance with dialysis
),
-- Renal replacement therapy started before the prediction landmark
rrt_early AS (
  SELECT DISTINCT b.stay_id
  FROM base b
  JOIN `physionet-data.mimiciv_3_1_icu.procedureevents` pe ON pe.stay_id = b.stay_id
  WHERE pe.itemid IN (225441,   -- Hemodialysis
                      225802,   -- Dialysis - CRRT
                      225803,   -- Dialysis - CVVHD
                      225805,   -- Peritoneal Dialysis
                      225809,   -- Dialysis - CVVHDF
                      225955)   -- Dialysis - SCUF
    AND pe.starttime <= DATETIME_ADD(b.intime, INTERVAL p_pred_hr HOUR)
)
SELECT
  b.*,
  DATETIME_ADD(b.intime, INTERVAL p_pred_hr HOUR) AS pred_time,
  (b.deathtime IS NOT NULL AND b.deathtime <= DATETIME_ADD(b.intime, INTERVAL p_pred_hr HOUR))
    OR (b.dod IS NOT NULL AND b.dod < DATE(DATETIME_ADD(b.intime, INTERVAL p_pred_hr HOUR)))
    AS died_before_pred,
  e.stay_id IS NOT NULL AS has_eskd,
  r.stay_id IS NOT NULL AS rrt_before_pred
FROM base b
LEFT JOIN eskd      e ON e.stay_id = b.stay_id
LEFT JOIN rrt_early r ON r.stay_id = b.stay_id;

-- ---------------------------------------------------------------------
-- STEP 2. Creatinine + KDIGO creatinine stage (window functions)
--   For each creatinine value:
--     cr_min_48h = lowest value in the preceding 48 h (excluding itself)
--     cr_min_7d  = lowest value in the preceding 7 days (baseline)
--   Stage 3: cr >= 3x baseline, or cr >= 4.0 with an acute rise
--   Stage 2: cr >= 2x baseline
--   Stage 1: cr >= 1.5x baseline, or rise >= 0.3 mg/dL within 48 h
--   (same logic as mimic-code kdigo_creatinine / kdigo_stages)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.cr_kdigo` AS
WITH cand AS (                      -- only stays that can still be in the cohort
  SELECT stay_id, subject_id, intime
  FROM `nodal-component-507517-m0.aki_3nf.stays_base`
  WHERE icu_seq = 1 AND age >= p_min_age AND icu_los_hr >= p_min_icu_los_hr
),
cr_raw AS (
  SELECT c.stay_id, c.intime, le.charttime, AVG(le.valuenum) AS cr   -- collapse duplicates at same time
  FROM cand c
  JOIN `physionet-data.mimiciv_3_1_hosp.labevents` le ON le.subject_id = c.subject_id
  WHERE le.itemid = 50912                                             -- Creatinine, blood, mg/dL
    AND le.valuenum > 0 AND le.valuenum <= 30
    AND le.charttime >= DATETIME_SUB(c.intime, INTERVAL (7 * 24 + p_pre_icu_hr) HOUR)
    AND le.charttime <= DATETIME_ADD(c.intime, INTERVAL p_outcome_end_hr HOUR)
  GROUP BY c.stay_id, c.intime, le.charttime
),
cr_win AS (
  SELECT
    stay_id, intime, charttime, cr,
    MIN(cr) OVER (PARTITION BY stay_id ORDER BY UNIX_SECONDS(TIMESTAMP(charttime))
                  RANGE BETWEEN 172800 PRECEDING AND 1 PRECEDING) AS cr_min_48h,
    MIN(cr) OVER (PARTITION BY stay_id ORDER BY UNIX_SECONDS(TIMESTAMP(charttime))
                  RANGE BETWEEN 604800 PRECEDING AND 1 PRECEDING) AS cr_min_7d
  FROM cr_raw
)
SELECT
  stay_id, charttime, cr, cr_min_48h, cr_min_7d,
  DATETIME_DIFF(charttime, intime, MINUTE) / 60.0 AS hr_from_intime,
  CASE
    WHEN cr >= 3.0 * cr_min_7d                                         THEN 3
    WHEN cr >= 4.0 AND (cr_min_48h <= 3.7 OR cr >= 1.5 * cr_min_7d)     THEN 3
    WHEN cr >= 2.0 * cr_min_7d                                         THEN 2
    WHEN cr >= 1.5 * cr_min_7d OR cr >= cr_min_48h + 0.3               THEN 1
    ELSE 0                                    -- includes "no prior value to compare"
  END AS kdigo_cr_stage
FROM cr_win;

-- ---------------------------------------------------------------------
-- STEP 3. Per-stay creatinine summaries + inclusion flags
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.stay_flags` AS
WITH cr_sum AS (
  SELECT
    stay_id,
    COUNTIF(hr_from_intime >= -p_pre_icu_hr AND hr_from_intime <= p_pred_hr) AS n_cr_pre,
    MAX(IF(hr_from_intime >= -p_pre_icu_hr AND hr_from_intime <= p_pred_hr,
           kdigo_cr_stage, NULL)) AS max_stage_pre,
    COUNTIF(hr_from_intime > p_pred_hr AND hr_from_intime <= p_outcome_end_hr) AS n_cr_outcome,
    MAX(IF(hr_from_intime > p_pred_hr AND hr_from_intime <= p_outcome_end_hr,
           kdigo_cr_stage, NULL)) AS max_stage_outcome,
    MIN(IF(hr_from_intime > p_pred_hr AND hr_from_intime <= p_outcome_end_hr
           AND kdigo_cr_stage >= p_outcome_min_stage, hr_from_intime, NULL)) AS hr_to_aki
  FROM `nodal-component-507517-m0.aki_3nf.cr_kdigo`
  GROUP BY stay_id
)
SELECT
  b.*,
  cs.n_cr_pre, cs.max_stage_pre, cs.n_cr_outcome, cs.max_stage_outcome, cs.hr_to_aki,
  b.icu_seq = 1                                   AS inc_first_stay,
  b.age >= p_min_age                              AS inc_adult,
  b.icu_los_hr >= p_min_icu_los_hr                AS inc_los,
  NOT b.died_before_pred                          AS inc_alive_at_pred,
  NOT b.has_eskd                                  AS inc_no_eskd,
  NOT b.rrt_before_pred                           AS inc_no_early_rrt,
  COALESCE(cs.n_cr_pre, 0) >= 1                   AS inc_cr_pre,
  COALESCE(cs.max_stage_pre, 0) = 0               AS inc_no_early_aki,
  (NOT p_require_outcome_cr) OR COALESCE(cs.n_cr_outcome, 0) >= 1 AS inc_cr_outcome
FROM `nodal-component-507517-m0.aki_3nf.stays_base` b
LEFT JOIN cr_sum cs ON cs.stay_id = b.stay_id;

-- ---------------------------------------------------------------------
-- STEP 4. Final cohort (one row per ICU stay) with outcome label
--   NOTE: icu_los_hr, outtime, max_stage_outcome, hr_to_aki are FUTURE
--   information -> never use them as model features.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.cohort` AS
SELECT
  subject_id, hadm_id, stay_id,
  age, gender, race, admission_type, first_careunit,
  intime, pred_time,
  DATETIME_SUB(intime, INTERVAL p_pre_icu_hr HOUR) AS lab_window_start,
  outtime, icu_los_hr,
  n_cr_pre, n_cr_outcome, max_stage_outcome, hr_to_aki,
  IF(COALESCE(max_stage_outcome, 0) >= p_outcome_min_stage, 1, 0) AS aki_label
FROM `nodal-component-507517-m0.aki_3nf.stay_flags`
WHERE inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred
  AND inc_no_eskd AND inc_no_early_rrt AND inc_cr_pre AND inc_no_early_aki
  AND inc_cr_outcome;

-- ---------------------------------------------------------------------
-- STEP 5. Cohort flow diagram counts (sequential exclusions)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.cohort_flow` AS
WITH f AS (SELECT * FROM `nodal-component-507517-m0.aki_3nf.stay_flags`),
steps AS (
  SELECT 0 AS step, 'All ICU stays, MIMIC-IV v3.1' AS label, COUNT(*) AS n FROM f
  UNION ALL SELECT 1, 'First ICU stay per patient',
    COUNTIF(inc_first_stay) FROM f
  UNION ALL SELECT 2, FORMAT('Age >= %d', p_min_age),
    COUNTIF(inc_first_stay AND inc_adult) FROM f
  UNION ALL SELECT 3, FORMAT('ICU LOS >= %d h', p_min_icu_los_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los) FROM f
  UNION ALL SELECT 4, FORMAT('Alive at hour %d', p_pred_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred) FROM f
  UNION ALL SELECT 5, 'No end-stage kidney disease',
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred AND inc_no_eskd) FROM f
  UNION ALL SELECT 6, FORMAT('No RRT before hour %d', p_pred_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred AND inc_no_eskd
            AND inc_no_early_rrt) FROM f
  UNION ALL SELECT 7, FORMAT('>= 1 creatinine in [-%d h, %d h]', p_pre_icu_hr, p_pred_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred AND inc_no_eskd
            AND inc_no_early_rrt AND inc_cr_pre) FROM f
  UNION ALL SELECT 8, FORMAT('No AKI (KDIGO >= 1) before hour %d', p_pred_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred AND inc_no_eskd
            AND inc_no_early_rrt AND inc_cr_pre AND inc_no_early_aki) FROM f
  UNION ALL SELECT 9, FORMAT('>= 1 creatinine in (%d h, %d h] (final cohort)', p_pred_hr, p_outcome_end_hr),
    COUNTIF(inc_first_stay AND inc_adult AND inc_los AND inc_alive_at_pred AND inc_no_eskd
            AND inc_no_early_rrt AND inc_cr_pre AND inc_no_early_aki AND inc_cr_outcome) FROM f
)
SELECT step, label, n, LAG(n) OVER (ORDER BY step) - n AS n_excluded
FROM steps;

-- View results
SELECT * FROM `nodal-component-507517-m0.aki_3nf.cohort_flow` ORDER BY step;
SELECT aki_label, COUNT(*) AS n, ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct
FROM `nodal-component-507517-m0.aki_3nf.cohort` GROUP BY aki_label ORDER BY aki_label;
