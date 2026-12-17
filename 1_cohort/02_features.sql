-- =====================================================================
-- 02_features.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Sihan Jiang
-- Snapshot (first value) and 24-hour trajectory features
--
-- Run AFTER 01_cohort_outcome.sql. Project: nodal-component-507517-m0.
-- Feature window per stay:  [lab_window_start, pred_time]
--   = [ICU intime - 6 h, ICU intime + 24 h]  (set in script 01)
--
-- Outputs (dataset nodal-component-507517-m0.aki_3nf):
--   feature_map          itemid -> feature name, plausible range (hand to Yunuo for LOINC)
--   feat_events          long table: stay_id, feature, charttime, value
--   feat_agg             long table: first / last / min / max / delta / n per stay x feature
--   uo_24h               urine output features (trajectory set only)
--   features_snapshot    one row per stay: label + demographics + first_* columns
--   features_trajectory  one row per stay: label + demographics + all stats + urine output
-- =====================================================================

-- ---------------------------------------------------------------------
-- STEP 1. Feature dictionary (item -> feature). Verify itemids with:
--   SELECT * FROM `physionet-data.mimiciv_3_1_icu.d_items`     WHERE itemid IN (...)
--   SELECT * FROM `physionet-data.mimiciv_3_1_hosp.d_labitems` WHERE itemid IN (...)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.feature_map` AS
SELECT * FROM UNNEST([
  -- src, itemid, feature, unit, lo, hi, conv
  STRUCT('chart' AS src, 220045 AS itemid, 'hr' AS feature, 'bpm' AS unit, 0.0 AS lo, 300.0 AS hi, CAST(NULL AS STRING) AS conv),
  ('chart', 220050, 'sbp',  'mmHg',   0.0, 400.0, NULL),   -- arterial SBP
  ('chart', 220179, 'sbp',  'mmHg',   0.0, 400.0, NULL),   -- non-invasive SBP
  ('chart', 220051, 'dbp',  'mmHg',   0.0, 300.0, NULL),
  ('chart', 220180, 'dbp',  'mmHg',   0.0, 300.0, NULL),
  ('chart', 220052, 'mbp',  'mmHg',   0.0, 300.0, NULL),
  ('chart', 220181, 'mbp',  'mmHg',   0.0, 300.0, NULL),
  ('chart', 225312, 'mbp',  'mmHg',   0.0, 300.0, NULL),
  ('chart', 220210, 'resp_rate', 'insp/min', 0.0, 70.0, NULL),
  ('chart', 224690, 'resp_rate', 'insp/min', 0.0, 70.0, NULL),
  ('chart', 220277, 'spo2', '%',      0.0, 100.0, NULL),
  ('chart', 223762, 'temp_c', 'C',   25.0,  45.0, NULL),
  ('chart', 223761, 'temp_c', 'C',   25.0,  45.0, 'f_to_c'),
  -- labs (hosp.labevents)
  ('lab', 50912, 'creatinine',      'mg/dL',  0.0,   30.0, NULL),
  ('lab', 51006, 'bun',             'mg/dL',  0.0,  300.0, NULL),
  ('lab', 50971, 'potassium',       'mEq/L',  0.0,   15.0, NULL),
  ('lab', 50983, 'sodium',          'mEq/L',  0.0,  250.0, NULL),
  ('lab', 50902, 'chloride',        'mEq/L',  0.0,  200.0, NULL),
  ('lab', 50882, 'bicarbonate',     'mEq/L',  0.0,   60.0, NULL),
  ('lab', 50868, 'anion_gap',       'mEq/L',  0.0,   60.0, NULL),
  ('lab', 50931, 'glucose',         'mg/dL',  0.0, 2000.0, NULL),
  ('lab', 50893, 'calcium',         'mg/dL',  0.0,   30.0, NULL),
  ('lab', 50960, 'magnesium',       'mg/dL',  0.0,   20.0, NULL),
  ('lab', 50970, 'phosphate',       'mg/dL',  0.0,   30.0, NULL),
  ('lab', 51222, 'hemoglobin',      'g/dL',   0.0,   30.0, NULL),
  ('lab', 51221, 'hematocrit',      '%',      0.0,  100.0, NULL),
  ('lab', 51301, 'wbc',             'K/uL',   0.0, 1000.0, NULL),
  ('lab', 51300, 'wbc',             'K/uL',   0.0, 1000.0, NULL),
  ('lab', 51265, 'platelets',       'K/uL',   0.0, 2000.0, NULL),
  ('lab', 50813, 'lactate',         'mmol/L', 0.0,   50.0, NULL),
  ('lab', 50820, 'ph',              'units',  6.5,    8.0, NULL),
  ('lab', 51237, 'inr',             'ratio',  0.0,   20.0, NULL),
  ('lab', 50885, 'bilirubin_total', 'mg/dL',  0.0,  100.0, NULL),
  ('lab', 50862, 'albumin',         'g/dL',   0.0,   10.0, NULL)
]);

-- ---------------------------------------------------------------------
-- STEP 2. Long event table (all measurements in the feature window)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.feat_events` AS
WITH chart AS (
  SELECT c.stay_id, ce.charttime, m.feature,
         IF(m.conv = 'f_to_c', (ce.valuenum - 32) / 1.8, ce.valuenum) AS value,
         m.lo, m.hi
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_icu.chartevents` ce ON ce.stay_id = c.stay_id
  JOIN `nodal-component-507517-m0.aki_3nf.feature_map` m ON m.src = 'chart' AND m.itemid = ce.itemid
  WHERE ce.valuenum IS NOT NULL
    AND ce.charttime >= c.lab_window_start
    AND ce.charttime <= c.pred_time
),
lab AS (
  SELECT c.stay_id, le.charttime, m.feature, le.valuenum AS value, m.lo, m.hi
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_hosp.labevents` le ON le.subject_id = c.subject_id
  JOIN `nodal-component-507517-m0.aki_3nf.feature_map` m ON m.src = 'lab' AND m.itemid = le.itemid
  WHERE le.valuenum IS NOT NULL
    AND le.charttime >= c.lab_window_start
    AND le.charttime <= c.pred_time
)
SELECT stay_id, feature, charttime, value
FROM (SELECT * FROM chart UNION ALL SELECT * FROM lab)
WHERE value BETWEEN lo AND hi;

-- ---------------------------------------------------------------------
-- STEP 3. Aggregate: first (= snapshot), last, min, max, delta, count
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.feat_agg` AS
WITH a AS (
  SELECT
    stay_id, feature,
    ARRAY_AGG(value ORDER BY charttime ASC  LIMIT 1)[OFFSET(0)] AS v_first,
    ARRAY_AGG(value ORDER BY charttime DESC LIMIT 1)[OFFSET(0)] AS v_last,
    MIN(value) AS v_min,
    MAX(value) AS v_max,
    COUNT(*)   AS v_n
  FROM `nodal-component-507517-m0.aki_3nf.feat_events`
  GROUP BY stay_id, feature
)
SELECT *, v_last - v_first AS v_delta FROM a;

-- ---------------------------------------------------------------------
-- STEP 4. Weight + urine output (outputevents), ICU intime -> hour 24
--   NULL urine output = not documented (not zero); keep a missing flag.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.uo_24h` AS
WITH wt AS (
  SELECT c.stay_id,
         ARRAY_AGG(ce.valuenum ORDER BY IF(ce.itemid = 226512, 0, 1), ce.charttime LIMIT 1)[OFFSET(0)] AS weight_kg
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_icu.chartevents` ce ON ce.stay_id = c.stay_id
  WHERE ce.itemid IN (226512, 224639)          -- admission weight, daily weight (kg)
    AND ce.valuenum BETWEEN 20 AND 400
    AND ce.charttime <= c.pred_time
  GROUP BY c.stay_id
),
uo AS (
  SELECT c.stay_id, oe.charttime, c.intime,
         IF(oe.itemid = 227488 AND oe.value > 0, -1 * oe.value, oe.value) AS uo_ml  -- GU irrigant in is subtracted
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_icu.outputevents` oe ON oe.stay_id = c.stay_id
  WHERE oe.itemid IN (226559, 226560, 226561, 226584, 226563, 226564,
                      226565, 226567, 226557, 226558, 227488, 227489)
    AND oe.charttime > c.intime
    AND oe.charttime <= c.pred_time
)
SELECT
  c.stay_id,
  wt.weight_kg,
  SUM(uo.uo_ml) AS uo_ml_24h,
  SUM(IF(uo.charttime <= DATETIME_ADD(uo.intime, INTERVAL 6 HOUR), uo.uo_ml, NULL)) AS uo_ml_first6h,
  SUM(IF(uo.charttime >  DATETIME_ADD(uo.intime, INTERVAL 18 HOUR), uo.uo_ml, NULL)) AS uo_ml_last6h,
  SAFE_DIVIDE(SUM(uo.uo_ml), wt.weight_kg * 24) AS uo_ml_kg_hr_24h,
  COUNT(uo.uo_ml) AS uo_n
FROM `nodal-component-507517-m0.aki_3nf.cohort` c
LEFT JOIN wt ON wt.stay_id = c.stay_id
LEFT JOIN uo ON uo.stay_id = c.stay_id
GROUP BY c.stay_id, wt.weight_kg;

-- ---------------------------------------------------------------------
-- STEP 5. Wide tables
--   PIVOT column names are <stat>_<feature>, e.g. first_creatinine, max_hr.
--   n_<feature> is NULL when never measured -> treat as 0 in Python.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.features_snapshot` AS
WITH p AS (
  SELECT * FROM (SELECT stay_id, feature, v_first FROM `nodal-component-507517-m0.aki_3nf.feat_agg`)
  PIVOT (ANY_VALUE(v_first) AS first FOR feature IN (
    'hr','sbp','dbp','mbp','resp_rate','spo2','temp_c',
    'creatinine','bun','potassium','sodium','chloride','bicarbonate','anion_gap',
    'glucose','calcium','magnesium','phosphate','hemoglobin','hematocrit','wbc',
    'platelets','lactate','ph','inr','bilirubin_total','albumin'))
)
SELECT c.stay_id, c.subject_id, c.aki_label, c.age, c.gender, c.race,
       c.admission_type, c.first_careunit, u.weight_kg,
       p.* EXCEPT (stay_id)
FROM `nodal-component-507517-m0.aki_3nf.cohort` c
LEFT JOIN p ON p.stay_id = c.stay_id
LEFT JOIN `nodal-component-507517-m0.aki_3nf.uo_24h` u ON u.stay_id = c.stay_id;

CREATE OR REPLACE TABLE `nodal-component-507517-m0.aki_3nf.features_trajectory` AS
WITH p AS (
  SELECT * FROM (SELECT stay_id, feature, v_first, v_last, v_min, v_max, v_delta, v_n
                 FROM `nodal-component-507517-m0.aki_3nf.feat_agg`)
  PIVOT (
    ANY_VALUE(v_first) AS first, ANY_VALUE(v_last) AS last,
    ANY_VALUE(v_min)   AS min,   ANY_VALUE(v_max)  AS max,
    ANY_VALUE(v_delta) AS delta, ANY_VALUE(v_n)    AS n
    FOR feature IN (
    'hr','sbp','dbp','mbp','resp_rate','spo2','temp_c',
    'creatinine','bun','potassium','sodium','chloride','bicarbonate','anion_gap',
    'glucose','calcium','magnesium','phosphate','hemoglobin','hematocrit','wbc',
    'platelets','lactate','ph','inr','bilirubin_total','albumin'))
)
SELECT c.stay_id, c.subject_id, c.aki_label, c.age, c.gender, c.race,
       c.admission_type, c.first_careunit,
       u.* EXCEPT (stay_id),
       p.* EXCEPT (stay_id)
FROM `nodal-component-507517-m0.aki_3nf.cohort` c
LEFT JOIN p ON p.stay_id = c.stay_id
LEFT JOIN `nodal-component-507517-m0.aki_3nf.uo_24h` u ON u.stay_id = c.stay_id;
