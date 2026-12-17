-- =====================================================================
-- 03_integrity_checks.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Sihan Jiang
-- Run AFTER 01 and 02. Project: nodal-component-507517-m0.
-- ASSERT statements stop the script with a message if a rule is broken.
-- The SELECTs at the end produce summary tables for the report.
-- =====================================================================

-- ---------- A. Hard rules (script fails if any is violated) ----------
ASSERT (SELECT COUNT(*) = COUNT(DISTINCT stay_id)    FROM `nodal-component-507517-m0.aki_3nf.cohort`)
  AS 'Duplicate stay_id in cohort';
ASSERT (SELECT COUNT(*) = COUNT(DISTINCT subject_id) FROM `nodal-component-507517-m0.aki_3nf.cohort`)
  AS 'More than one ICU stay per patient';
ASSERT (SELECT COUNTIF(age < 18 OR icu_los_hr < 24) = 0 FROM `nodal-component-507517-m0.aki_3nf.cohort`)
  AS 'Age or ICU LOS criterion violated';
ASSERT (SELECT COUNTIF(n_cr_pre < 1 OR n_cr_outcome < 1) = 0 FROM `nodal-component-507517-m0.aki_3nf.cohort`)
  AS 'Missing creatinine before landmark or in outcome window';

-- No AKI (any stage) before the landmark
ASSERT (
  SELECT COUNT(*) = 0
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `nodal-component-507517-m0.aki_3nf.cr_kdigo` k ON k.stay_id = c.stay_id
  WHERE k.charttime BETWEEN c.lab_window_start AND c.pred_time
    AND k.kdigo_cr_stage >= 1
) AS 'Early AKI found in cohort';

-- Label consistency: label = 1 <=> AKI time inside (24 h, 72 h]
ASSERT (
  SELECT COUNTIF((aki_label = 1) != (hr_to_aki IS NOT NULL)) = 0
     AND COUNTIF(hr_to_aki IS NOT NULL AND (hr_to_aki <= 24 OR hr_to_aki > 72)) = 0
  FROM `nodal-component-507517-m0.aki_3nf.cohort`
) AS 'aki_label inconsistent with hr_to_aki';

-- Leakage: no feature measured after the prediction landmark
ASSERT (
  SELECT COUNT(*) = 0
  FROM `nodal-component-507517-m0.aki_3nf.feat_events` e
  JOIN `nodal-component-507517-m0.aki_3nf.cohort` c ON c.stay_id = e.stay_id
  WHERE e.charttime > c.pred_time OR e.charttime < c.lab_window_start
) AS 'Feature measured outside [intime-6h, intime+24h]';

-- One row per stay in both feature tables
ASSERT (
  SELECT (SELECT COUNT(*) FROM `nodal-component-507517-m0.aki_3nf.features_snapshot`)
       = (SELECT COUNT(*) FROM `nodal-component-507517-m0.aki_3nf.cohort`)
     AND (SELECT COUNT(*) FROM `nodal-component-507517-m0.aki_3nf.features_trajectory`)
       = (SELECT COUNT(*) FROM `nodal-component-507517-m0.aki_3nf.cohort`)
) AS 'Feature tables are not one row per cohort stay';

-- ---------- B. Summary tables for the report ----------

-- B1. Cohort flow (for the flow diagram)
SELECT * FROM `nodal-component-507517-m0.aki_3nf.cohort_flow` ORDER BY step;

-- B2. Outcome prevalence and max KDIGO stage in (24 h, 72 h]
SELECT max_stage_outcome, aki_label, COUNT(*) AS n,
       ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct
FROM `nodal-component-507517-m0.aki_3nf.cohort`
GROUP BY max_stage_outcome, aki_label
ORDER BY max_stage_outcome;

-- B3. Time to AKI among positives
SELECT COUNT(*) AS n_pos,
       APPROX_QUANTILES(hr_to_aki, 4) AS hr_to_aki_quartiles
FROM `nodal-component-507517-m0.aki_3nf.cohort`
WHERE aki_label = 1;

-- B4. Feature coverage: % of stays with >= 1 value, median count
SELECT m.feature,
       ROUND(100 * COUNT(DISTINCT a.stay_id) / (SELECT COUNT(*) FROM `nodal-component-507517-m0.aki_3nf.cohort`), 1) AS pct_stays_measured,
       APPROX_QUANTILES(a.v_n, 2)[OFFSET(1)] AS median_n
FROM (SELECT DISTINCT feature FROM `nodal-component-507517-m0.aki_3nf.feature_map`) m
LEFT JOIN `nodal-component-507517-m0.aki_3nf.feat_agg` a ON a.feature = m.feature
GROUP BY m.feature
ORDER BY pct_stays_measured;

-- B5. Value distributions (spot implausible values / unit problems)
SELECT feature, COUNT(*) AS n_values,
       APPROX_QUANTILES(value, 100)[OFFSET(1)]  AS p01,
       APPROX_QUANTILES(value, 100)[OFFSET(50)] AS p50,
       APPROX_QUANTILES(value, 100)[OFFSET(99)] AS p99
FROM `nodal-component-507517-m0.aki_3nf.feat_events`
GROUP BY feature
ORDER BY feature;

-- B6. Sanity: creatinine and urine output by label (expect higher cr / lower UO in AKI = 1)
SELECT t.aki_label, COUNT(*) AS n,
       ROUND(AVG(t.first_creatinine), 2) AS mean_first_cr,
       ROUND(AVG(t.delta_creatinine), 3) AS mean_delta_cr,
       ROUND(AVG(t.uo_ml_kg_hr_24h), 2)  AS mean_uo_ml_kg_hr,
       ROUND(100 * COUNTIF(t.uo_ml_24h IS NULL) / COUNT(*), 1) AS pct_uo_missing
FROM `nodal-component-507517-m0.aki_3nf.features_trajectory` t
GROUP BY t.aki_label;

-- B7. Confirm RRT itemids used in script 01
SELECT itemid, label, category
FROM `physionet-data.mimiciv_3_1_icu.d_items`
WHERE itemid IN (225441, 225802, 225803, 225805, 225809, 225955);
