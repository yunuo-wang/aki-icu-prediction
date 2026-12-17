-- =====================================================================
-- 08_table1.sql
-- BIS 638 / CBB 6380 Final Project (Team 3NF) -- Owner: Yunuo Wang
-- Table 1 statistics: new-onset AKI vs no AKI (NON-imputed data)
--
-- Run AFTER 07. build_outputs.py then formats the results and adds p-values.
-- Outputs (aggregates only, dataset bis-638-507517.aki_3nf_yw_v2):
--   table1_continuous    n, quartiles, mean/variance, rank sum (Mann-Whitney)
--   table1_categorical   counts per level
-- Comorbidity rows use only patients with a prior admission
-- (population = 'prior_admission'), because history is unknown for others.
-- =====================================================================

CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.table1_continuous` AS
WITH src AS (
  SELECT 'all' AS population, aki_label, variable, value
  FROM (
    SELECT aki_label,
           CAST(age AS FLOAT64) AS age,
           CAST(weight_kg AS FLOAT64) AS weight_kg,
           CAST(first_creatinine AS FLOAT64) AS first_creatinine,
           CAST(last_creatinine AS FLOAT64) AS last_creatinine,
           CAST(delta_creatinine AS FLOAT64) AS delta_creatinine,
           CAST(n_creatinine AS FLOAT64) AS n_creatinine,
           CAST(first_bun AS FLOAT64) AS first_bun,
           CAST(first_potassium AS FLOAT64) AS first_potassium,
           CAST(first_sodium AS FLOAT64) AS first_sodium,
           CAST(first_bicarbonate AS FLOAT64) AS first_bicarbonate,
           CAST(first_anion_gap AS FLOAT64) AS first_anion_gap,
           CAST(first_glucose AS FLOAT64) AS first_glucose,
           CAST(first_hemoglobin AS FLOAT64) AS first_hemoglobin,
           CAST(first_wbc AS FLOAT64) AS first_wbc,
           CAST(first_platelets AS FLOAT64) AS first_platelets,
           CAST(first_lactate AS FLOAT64) AS first_lactate,
           CAST(first_ph AS FLOAT64) AS first_ph,
           CAST(first_inr AS FLOAT64) AS first_inr,
           CAST(first_bilirubin_total AS FLOAT64) AS first_bilirubin_total,
           CAST(first_albumin AS FLOAT64) AS first_albumin,
           CAST(first_hr AS FLOAT64) AS first_hr,
           CAST(first_mbp AS FLOAT64) AS first_mbp,
           CAST(first_resp_rate AS FLOAT64) AS first_resp_rate,
           CAST(first_spo2 AS FLOAT64) AS first_spo2,
           CAST(first_temp_c AS FLOAT64) AS first_temp_c,
           CAST(min_mbp AS FLOAT64) AS min_mbp,
           CAST(max_lactate AS FLOAT64) AS max_lactate,
           CAST(uo_ml_24h AS FLOAT64) AS uo_ml_24h,
           CAST(uo_ml_kg_hr_24h AS FLOAT64) AS uo_ml_kg_hr_24h
    FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`
  ) UNPIVOT (value FOR variable IN (age, weight_kg, first_creatinine, last_creatinine, delta_creatinine, n_creatinine, first_bun, first_potassium, first_sodium, first_bicarbonate, first_anion_gap, first_glucose, first_hemoglobin, first_wbc, first_platelets, first_lactate, first_ph, first_inr, first_bilirubin_total, first_albumin, first_hr, first_mbp, first_resp_rate, first_spo2, first_temp_c, min_mbp, max_lactate, uo_ml_24h, uo_ml_kg_hr_24h))
),
ranked AS (          -- average ranks for ties (FLOAT64 cannot be a partition key)
  SELECT *,
    RANK() OVER (PARTITION BY population, variable ORDER BY value)
      + (COUNT(*) OVER (PARTITION BY population, variable, CAST(value AS STRING)) - 1) / 2 AS rnk,
    PERCENTILE_CONT(value, 0.25) OVER (PARTITION BY population, variable, aki_label) AS q1,
    PERCENTILE_CONT(value, 0.50) OVER (PARTITION BY population, variable, aki_label) AS q2,
    PERCENTILE_CONT(value, 0.75) OVER (PARTITION BY population, variable, aki_label) AS q3,
    PERCENTILE_CONT(value, 0.25) OVER (PARTITION BY population, variable) AS all_q1,
    PERCENTILE_CONT(value, 0.50) OVER (PARTITION BY population, variable) AS all_q2,
    PERCENTILE_CONT(value, 0.75) OVER (PARTITION BY population, variable) AS all_q3
  FROM src
),
ties AS (
  SELECT population, variable, SUM(POW(k, 3) - k) AS tie_term
  FROM (SELECT population, variable, CAST(value AS STRING) AS v, COUNT(*) AS k
        FROM src GROUP BY 1, 2, 3)
  GROUP BY 1, 2
)
SELECT r.population, r.variable, r.aki_label, COUNT(*) AS n,
       ANY_VALUE(q1) AS q1, ANY_VALUE(q2) AS median, ANY_VALUE(q3) AS q3,
       ANY_VALUE(all_q1) AS all_q1, ANY_VALUE(all_q2) AS all_median, ANY_VALUE(all_q3) AS all_q3,
       AVG(value) AS mean, VAR_SAMP(value) AS variance,
       SUM(rnk) AS rank_sum, ANY_VALUE(t.tie_term) AS tie_term
FROM ranked r JOIN ties t ON t.population = r.population AND t.variable = r.variable
GROUP BY 1, 2, 3;

CREATE OR REPLACE TABLE `bis-638-507517.aki_3nf_yw_v2.table1_categorical` AS
WITH src AS (
  SELECT 'all' AS population, aki_label, variable, level
  FROM (
    SELECT aki_label, race_group, admission_group, careunit_group,
           CAST(male AS STRING) AS male,
           CAST(has_prior_admission AS STRING) AS has_prior_admission,
           CAST(med_vancomycin_iv AS STRING) AS med_vancomycin_iv,
           CAST(med_nsaid AS STRING) AS med_nsaid,
           CAST(med_loop_diuretic AS STRING) AS med_loop_diuretic,
           CAST(med_vasopressor AS STRING) AS med_vasopressor,
           CAST(med_nephrotoxic_gray AS STRING) AS med_nephrotoxic_gray,
           CAST(adm_vasopressor AS STRING) AS adm_vasopressor
    FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset`
  ) UNPIVOT (level FOR variable IN (race_group, admission_group, careunit_group,
    male, has_prior_admission, med_vancomycin_iv, med_nsaid, med_loop_diuretic, med_vasopressor, med_nephrotoxic_gray, adm_vasopressor))
  UNION ALL
  SELECT 'prior_admission', aki_label, variable, CAST(flag AS STRING)
  FROM (SELECT * FROM `bis-638-507517.aki_3nf_yw_v2.analytic_dataset` WHERE has_prior_admission = 1)
  UNPIVOT (flag FOR variable IN (elix_chf, elix_carit, elix_valv, elix_pcd, elix_pvd, elix_hypunc, elix_hypc, elix_para, elix_ond, elix_cpd, elix_diabunc, elix_diabc, elix_hypothy, elix_rf, elix_ld, elix_pud, elix_aids, elix_lymph, elix_metacanc, elix_solidtum, elix_rheumd, elix_coag, elix_obes, elix_wloss, elix_fed, elix_blane, elix_dane, elix_alcohol, elix_drug, elix_psycho, elix_depre))
)
SELECT population, variable, level, aki_label, COUNT(*) AS n
FROM src GROUP BY 1, 2, 3, 4;
