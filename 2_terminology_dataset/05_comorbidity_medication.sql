-- =====================================================================
-- 05_comorbidity_medication.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Yunuo Wang
-- Prior-admission Elixhauser comorbidities + first-24-hour medications
--
-- Run AFTER 04, and after Sihan's 01. Reads (never writes) nodal-component-507517-m0.aki_3nf.
-- Outputs (dataset bis-638-507517.aki_3nf_yw_v2):
--   comorbidity_elix   one row per stay: has_prior_admission, elix_*
--   med_orders_24h     long table: stay_id, med_class, ingredient, source, first_known_time
--   medication_24h     one row per stay: med_* (ordered), adm_vasopressor (given)
-- =====================================================================

-- ---------------------------------------------------------------------
-- STEP 1. Elixhauser comorbidities from PRIOR hospital admissions only
--   Codes: Quan et al. 2005, Table 2, as published. The categories are not
--   exclusive: Quan's paper gives no rule that one replaces another, so none
--   is applied. No summary score is calculated.
--   Why prior admissions only: the proposal, and Ramadan et al. 2025 (codes of
--   the current MIMIC admission are finalized only after discharge).
--   Leakage rule: a prior admission must be discharged on or before the
--   index hospital admission. Codes of the index admission are assigned
--   after discharge and are never used. There is no lookback limit.
--   Patients with no prior admission in MIMIC get 0 for every category,
--   which means "no history available", NOT "no disease". Always use
--   has_prior_admission together with elix_*.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.comorbidity_elix` AS
WITH prior_adm AS (
  SELECT c.stay_id, a.hadm_id
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `nodal-component-507517-m0.aki_3nf.stays_base` b ON b.stay_id = c.stay_id
  JOIN `physionet-data.mimiciv_3_1_hosp.admissions` a
    ON a.subject_id = c.subject_id
   AND a.hadm_id != c.hadm_id
   AND a.dischtime <= b.admittime
),
n_prior AS (
  SELECT stay_id, COUNT(DISTINCT hadm_id) AS n_prior_admissions
  FROM prior_adm GROUP BY stay_id
),
dx AS (
  SELECT DISTINCT p.stay_id, m.category
  FROM prior_adm p
  JOIN `physionet-data.mimiciv_3_1_hosp.diagnoses_icd` d ON d.hadm_id = p.hadm_id
  JOIN `bis-638-507517.aki_3nf_yw_v2.map_elix_icd` m
    ON m.icd_version = d.icd_version
   AND STARTS_WITH(TRIM(d.icd_code), m.icd_prefix)
),
wide AS (
  SELECT stay_id,
    MAX(IF(category = 'chf', 1, 0)) AS chf,
    MAX(IF(category = 'carit', 1, 0)) AS carit,
    MAX(IF(category = 'valv', 1, 0)) AS valv,
    MAX(IF(category = 'pcd', 1, 0)) AS pcd,
    MAX(IF(category = 'pvd', 1, 0)) AS pvd,
    MAX(IF(category = 'hypunc', 1, 0)) AS hypunc,
    MAX(IF(category = 'hypc', 1, 0)) AS hypc,
    MAX(IF(category = 'para', 1, 0)) AS para,
    MAX(IF(category = 'ond', 1, 0)) AS ond,
    MAX(IF(category = 'cpd', 1, 0)) AS cpd,
    MAX(IF(category = 'diabunc', 1, 0)) AS diabunc,
    MAX(IF(category = 'diabc', 1, 0)) AS diabc,
    MAX(IF(category = 'hypothy', 1, 0)) AS hypothy,
    MAX(IF(category = 'rf', 1, 0)) AS rf,
    MAX(IF(category = 'ld', 1, 0)) AS ld,
    MAX(IF(category = 'pud', 1, 0)) AS pud,
    MAX(IF(category = 'aids', 1, 0)) AS aids,
    MAX(IF(category = 'lymph', 1, 0)) AS lymph,
    MAX(IF(category = 'metacanc', 1, 0)) AS metacanc,
    MAX(IF(category = 'solidtum', 1, 0)) AS solidtum,
    MAX(IF(category = 'rheumd', 1, 0)) AS rheumd,
    MAX(IF(category = 'coag', 1, 0)) AS coag,
    MAX(IF(category = 'obes', 1, 0)) AS obes,
    MAX(IF(category = 'wloss', 1, 0)) AS wloss,
    MAX(IF(category = 'fed', 1, 0)) AS fed,
    MAX(IF(category = 'blane', 1, 0)) AS blane,
    MAX(IF(category = 'dane', 1, 0)) AS dane,
    MAX(IF(category = 'alcohol', 1, 0)) AS alcohol,
    MAX(IF(category = 'drug', 1, 0)) AS drug,
    MAX(IF(category = 'psycho', 1, 0)) AS psycho,
    MAX(IF(category = 'depre', 1, 0)) AS depre
  FROM dx GROUP BY stay_id
)
SELECT
  c.stay_id,
  IF(n.stay_id IS NULL, 0, 1)         AS has_prior_admission,
  COALESCE(n.n_prior_admissions, 0)   AS n_prior_admissions,
  COALESCE(r.chf, 0) AS elix_chf,
  COALESCE(r.carit, 0) AS elix_carit,
  COALESCE(r.valv, 0) AS elix_valv,
  COALESCE(r.pcd, 0) AS elix_pcd,
  COALESCE(r.pvd, 0) AS elix_pvd,
  COALESCE(r.hypunc, 0) AS elix_hypunc,
  COALESCE(r.hypc, 0) AS elix_hypc,
  COALESCE(r.para, 0) AS elix_para,
  COALESCE(r.ond, 0) AS elix_ond,
  COALESCE(r.cpd, 0) AS elix_cpd,
  COALESCE(r.diabunc, 0) AS elix_diabunc,
  COALESCE(r.diabc, 0) AS elix_diabc,
  COALESCE(r.hypothy, 0) AS elix_hypothy,
  COALESCE(r.rf, 0) AS elix_rf,
  COALESCE(r.ld, 0) AS elix_ld,
  COALESCE(r.pud, 0) AS elix_pud,
  COALESCE(r.aids, 0) AS elix_aids,
  COALESCE(r.lymph, 0) AS elix_lymph,
  COALESCE(r.metacanc, 0) AS elix_metacanc,
  COALESCE(r.solidtum, 0) AS elix_solidtum,
  COALESCE(r.rheumd, 0) AS elix_rheumd,
  COALESCE(r.coag, 0) AS elix_coag,
  COALESCE(r.obes, 0) AS elix_obes,
  COALESCE(r.wloss, 0) AS elix_wloss,
  COALESCE(r.fed, 0) AS elix_fed,
  COALESCE(r.blane, 0) AS elix_blane,
  COALESCE(r.dane, 0) AS elix_dane,
  COALESCE(r.alcohol, 0) AS elix_alcohol,
  COALESCE(r.drug, 0) AS elix_drug,
  COALESCE(r.psycho, 0) AS elix_psycho,
  COALESCE(r.depre, 0) AS elix_depre
FROM `nodal-component-507517-m0.aki_3nf.cohort` c
LEFT JOIN n_prior n ON n.stay_id = c.stay_id
LEFT JOIN wide    r ON r.stay_id = c.stay_id;

-- ---------------------------------------------------------------------
-- STEP 2. Medications in the first 24 h in the ICU: [intime, pred_time]
--   Ordered (prescriptions): the order is active at any time in the window
--   AND was already in the system by hour 24 (Ramadan et al. 2025: decide
--   availability by the time data were stored in the EHR):
--     - known_time = the earlier of POE ordertime and pharmacy entertime
--       (starttime if both are missing), and it must be <= pred_time.
--     - starttime alone is not enough: some orders are entered after hour 24
--       with an earlier starttime.
--     - POE ordertime alone is not enough either: for many orders it is later
--       than the first eMAR administration, so it is not always the first
--       time the order was entered.
--     - orders with stoptime < starttime are dropped (treated as cancelled:
--       6.8% have a recorded eMAR dose vs 38.8% of normal orders)
--     - orders with dose 0 are dropped (placeholders such as "MD to order
--       daily dose"; only 5.7% of stays with just a vancomycin placeholder got
--       ICU vancomycin in hours 0-24, vs 86.0% of stays with a real dose)
--     - missing stoptime: counted at starttime only
--     - pharmacy-to-dose consult entries are dropped
--   Given (inputevents, vasopressors only): an infusion with rate > 0 that
--   overlaps ICU hours 0-24 and whose record was stored by hour 24
--   (storetime). Items with the same drug name in d_items are combined
--   (Abhyankar et al. 2012, step 5).
--   No paper found (project data-cleaning rules): dropping orders with
--   stoptime < starttime, dropping dose 0, and using the start time when
--   the stop time or both entry times are missing.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.med_orders_24h` AS
WITH orders AS (
  SELECT c.stay_id, c.pred_time,
         LOWER(TRIM(p.drug)) AS drug, UPPER(TRIM(p.route)) AS route,
         LEAST(COALESCE(poe.ordertime, ph.entertime, p.starttime),
               COALESCE(ph.entertime, poe.ordertime, p.starttime)) AS known_time
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p ON p.hadm_id = c.hadm_id
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.poe` poe ON poe.poe_id = p.poe_id
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.pharmacy` ph
    ON ph.pharmacy_id = p.pharmacy_id AND ph.hadm_id = p.hadm_id
  WHERE p.drug_type = 'MAIN'
    AND COALESCE(SAFE_CAST(TRIM(p.dose_val_rx) AS FLOAT64), 1) != 0
    AND p.starttime <= c.pred_time
    AND COALESCE(p.stoptime, p.starttime) >= p.starttime
    AND COALESCE(p.stoptime, p.starttime) >= c.intime
),
ordered AS (
  SELECT o.stay_id, m.med_class, m.ingredient, 'prescriptions' AS source,
         MIN(o.known_time) AS first_known_time
  FROM orders o
  JOIN `bis-638-507517.aki_3nf_yw_v2.map_medication` m ON REGEXP_CONTAINS(o.drug, m.drug_regex)
  WHERE o.known_time <= o.pred_time
    AND NOT REGEXP_CONTAINS(o.drug, r'ophth|topical|nasal|enema')
    AND (
      o.route IN ('IV', 'IV DRIP', 'IV BOLUS', 'PB')
      OR (m.route_rule = 'SYS'
          AND o.route IN ('IM', 'SC', 'PO', 'PO/NG', 'ORAL', 'NG', 'SL', 'PR'))
      OR (m.route_rule = 'PRESSOR' AND (o.route IS NULL OR o.route = ''))
    )
  GROUP BY 1, 2, 3
),
pressor_item AS (
  SELECT * FROM UNNEST([
    STRUCT<itemid INT64, ingredient STRING>
    (221906, 'norepinephrine'),
    (221289, 'epinephrine'),    (229617, 'epinephrine'),
    (221749, 'phenylephrine'),  (229630, 'phenylephrine'),
    (229631, 'phenylephrine'),  (229632, 'phenylephrine'),
    (221662, 'dopamine'),
    (222315, 'vasopressin'),
    (229709, 'angiotensin II'), (229764, 'angiotensin II')
  ])
),
given AS (
  SELECT c.stay_id, 'vasopressor' AS med_class, pi.ingredient, 'inputevents' AS source,
         MIN(ie.storetime) AS first_known_time
  FROM `nodal-component-507517-m0.aki_3nf.cohort` c
  JOIN `physionet-data.mimiciv_3_1_icu.inputevents` ie ON ie.stay_id = c.stay_id
  JOIN pressor_item pi ON pi.itemid = ie.itemid
  WHERE ie.rate > 0
    AND ie.storetime <= c.pred_time
    AND ie.starttime <= c.pred_time
    AND ie.endtime   >= c.intime
  GROUP BY 1, 2, 3
)
SELECT * FROM ordered UNION ALL SELECT * FROM given;

CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.medication_24h` AS
SELECT
  c.stay_id,
  MAX(IF(e.source = 'prescriptions' AND e.med_class = 'vancomycin_iv', 1, 0)) AS med_vancomycin_iv,
  MAX(IF(e.source = 'prescriptions' AND e.med_class = 'nsaid', 1, 0)) AS med_nsaid,
  MAX(IF(e.source = 'prescriptions' AND e.med_class = 'loop_diuretic', 1, 0)) AS med_loop_diuretic,
  MAX(IF(e.source = 'prescriptions' AND e.med_class = 'vasopressor', 1, 0)) AS med_vasopressor,
  MAX(IF(e.source = 'prescriptions' AND e.med_class = 'nephrotoxic_gray', 1, 0)) AS med_nephrotoxic_gray,
  MAX(IF(e.source = 'inputevents' AND e.med_class = 'vasopressor', 1, 0)) AS adm_vasopressor
FROM `nodal-component-507517-m0.aki_3nf.cohort` c
LEFT JOIN `bis-638-507517.aki_3nf_yw_v2.med_orders_24h` e ON e.stay_id = c.stay_id
GROUP BY c.stay_id;
