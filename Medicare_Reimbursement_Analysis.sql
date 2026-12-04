/* =============================================================================
   Medicare Inpatient Reimbursement Analysis — 2023
   =============================================================================
   Data source:
     CMS Medicare Inpatient Hospitals by Provider and Service, 2023

   Raw file:
     MUP_INP_RY25_P03_V10_DY23_PrvSvc.csv

   Project goal:
     1. Validate the hospital–DRG dataset.
     2. Measure variation in average Medicare payment across hospitals.
     3. Identify DRGs with sufficient hospital volume and geographic coverage.
     4. Select a DRG for a nationwide state-level comparison using robust
        variation metrics.
     5. Create Tableau-ready views.

   Final geographic case study:
     MS-DRG 392 — Esophagitis, Gastroenteritis and Miscellaneous
     Digestive Disorders without MCC

   Important dataset note:
     One row represents one hospital + one DRG.
     CMS suppresses hospital–DRG combinations with 10 or fewer discharges,
     so the minimum reported discharge count is expected to be 11.

   Selection rules used:
     - At least 200 reporting hospitals
     - At least 3,000 total discharges
     - At least 30 states/DC with 3+ reporting hospitals
     - Prefer complete usable geographic coverage (51 state/DC areas)
     - Within complete-coverage DRGs, rank by relative IQR

   Key variation metrics:
     CV = standard deviation / mean
     Relative IQR = (Q3 - Q1) / median

   NOTE:
     The raw table is imported separately through pgAdmin.
     For a fresh database, run Section 1, import the CSV as described below,
     and then run Sections 2–8. Do not import the CSV twice.
============================================================================= */


/* =============================================================================
   1. RAW TABLE SETUP
   =============================================================================
   Run this section only when creating the raw table before the CSV import.
   Do NOT drop the table after data has been imported unless you intend to
   re-import the source file.
============================================================================= */

CREATE TABLE IF NOT EXISTS medicare_inpatient_2023_raw (
    provider_ccn                  VARCHAR(6) NOT NULL,
    provider_name                 VARCHAR(50) NOT NULL,
    provider_city                 VARCHAR(20) NOT NULL,
    provider_street               VARCHAR(50) NOT NULL,
    state_fips                    VARCHAR(2) NOT NULL,
    zip5                          VARCHAR(5) NOT NULL,
    state                         VARCHAR(2) NOT NULL,
    ruca_code                     VARCHAR(4),
    ruca_description              VARCHAR(100),
    drg_code                      VARCHAR(3) NOT NULL,
    drg_description               VARCHAR(100) NOT NULL,
    total_discharges              INTEGER NOT NULL,
    avg_submitted_covered_charge  NUMERIC NOT NULL,
    avg_total_payment             NUMERIC NOT NULL,
    avg_medicare_payment          NUMERIC NOT NULL
);


/* =============================================================================
   DATA IMPORT
   =============================================================================
   1. Download the 2023 CMS dataset using the link in the README.
   2. In pgAdmin, locate medicare_inpatient_2023_raw in the Object Browser
      (refresh the Tables folder if needed), and right-click the table.
   3. Select Import/Export Data and choose Import.
   4. Select MUP_INP_RY25_P03_V10_DY23_PrvSvc.csv.
   5. Set Format to CSV, Header to Yes, Delimiter to comma, and Quote to a
      double quote. Use the encoding that matches the downloaded CSV
      (the original import script used WIN1252).
   6. Confirm that the CSV column order matches the raw table above.
   7. Import the data before running Section 2.

   Expected record count: 146,427 (confirmed by the check in Section 2.5).
   Do not import the data again if the table is already populated.
============================================================================= */


/* =============================================================================
   2. DATA QUALITY CHECKS
============================================================================= */

-- 2.1 Check for duplicate hospital–DRG combinations.
-- Expected result: 0 rows.
SELECT
    provider_ccn,
    drg_code,
    COUNT(*) AS row_count
FROM medicare_inpatient_2023_raw
GROUP BY
    provider_ccn,
    drg_code
HAVING COUNT(*) > 1;


-- 2.2 Review the overall range of discharges and Medicare payments.
SELECT
    MIN(total_discharges) AS min_discharges,
    MAX(total_discharges) AS max_discharges,
    MIN(avg_medicare_payment) AS min_medicare_payment,
    MAX(avg_medicare_payment) AS max_medicare_payment
FROM medicare_inpatient_2023_raw;


-- 2.3 Inspect the 10 lowest hospital-level Medicare payment records.
SELECT
    provider_name,
    state,
    drg_code,
    drg_description,
    total_discharges,
    avg_medicare_payment
FROM medicare_inpatient_2023_raw
ORDER BY avg_medicare_payment ASC
LIMIT 10;


-- 2.4 Inspect the 10 highest hospital-level Medicare payment records.
SELECT
    provider_name,
    state,
    drg_code,
    drg_description,
    total_discharges,
    avg_medicare_payment
FROM medicare_inpatient_2023_raw
ORDER BY avg_medicare_payment DESC
LIMIT 10;


-- 2.5 Confirm the size of the dataset.
SELECT
    COUNT(*) AS total_rows,
    COUNT(DISTINCT provider_ccn) AS hospital_count,
    COUNT(DISTINCT drg_code) AS drg_count,
    COUNT(DISTINCT state) AS state_count
FROM medicare_inpatient_2023_raw;


/* =============================================================================
   3. INITIAL DRG-LEVEL EXPLORATION
============================================================================= */

-- 3.1 Find the most widely reported DRGs.
-- Because duplicate hospital–DRG records were ruled out, COUNT(*) is also the
-- number of hospitals reporting each DRG.
SELECT
    drg_code,
    drg_description,
    COUNT(*) AS hospital_count,
    COUNT(DISTINCT state) AS state_count,
    SUM(total_discharges) AS total_discharges,
    ROUND(AVG(avg_medicare_payment), 2) AS avg_medicare_payment
FROM medicare_inpatient_2023_raw
GROUP BY
    drg_code,
    drg_description
ORDER BY hospital_count DESC
LIMIT 20;


-- 3.2 Measure hospital-to-hospital payment variation for every DRG.
-- CV makes variation comparable across DRGs with different payment levels.
SELECT
    drg_code,
    drg_description,
    COUNT(*) AS hospital_count,
    COUNT(DISTINCT state) AS state_count,
    SUM(total_discharges) AS total_discharges,
    ROUND(AVG(avg_medicare_payment), 2) AS avg_medicare_payment,
    ROUND(STDDEV_SAMP(avg_medicare_payment), 2) AS payment_stddev,
    ROUND(
        STDDEV_SAMP(avg_medicare_payment)
        / NULLIF(AVG(avg_medicare_payment), 0),
        3
    ) AS payment_cv
FROM medicare_inpatient_2023_raw
GROUP BY
    drg_code,
    drg_description
ORDER BY payment_cv DESC NULLS LAST;


/* =============================================================================
   4. GEOGRAPHIC COVERAGE BY DRG
============================================================================= */

-- Count the number of states/DC areas with at least 3 reporting hospitals
-- for each DRG.
WITH drg_state_counts AS (
    SELECT
        drg_code,
        drg_description,
        state,
        COUNT(*) AS hospital_count
    FROM medicare_inpatient_2023_raw
    GROUP BY
        drg_code,
        drg_description,
        state
)

SELECT
    drg_code,
    drg_description,
    COUNT(*) AS states_with_any_hospital,
    COUNT(*) FILTER (
        WHERE hospital_count >= 3
    ) AS states_with_3plus_hospitals,
    SUM(hospital_count) AS total_hospitals
FROM drg_state_counts
GROUP BY
    drg_code,
    drg_description
ORDER BY
    states_with_3plus_hospitals DESC,
    total_hospitals DESC;


/* =============================================================================
   5. ROBUST VARIATION AND FINAL DRG SELECTION
   =============================================================================
   This step uses both:
     - CV, which is sensitive to the full distribution and extreme values.
     - Relative IQR, which measures the spread of the middle 50% of payments
       relative to the median and is more resistant to outliers.

   Final ranking logic:
     1. Apply minimum hospital, discharge, and geographic-coverage thresholds.
     2. Prefer DRGs with 3+ hospitals in all 51 state/DC areas.
     3. Rank those DRGs by relative IQR from highest to lowest.
============================================================================= */

CREATE OR REPLACE VIEW drg_selection_summary AS

WITH drg_stats AS (
    SELECT
        drg_code,
        drg_description,
        COUNT(*) AS hospital_count,
        SUM(total_discharges) AS total_discharges,
        AVG(avg_medicare_payment) AS mean_payment,
        STDDEV_SAMP(avg_medicare_payment) AS payment_stddev,

        PERCENTILE_CONT(0.25)
            WITHIN GROUP (ORDER BY avg_medicare_payment) AS q1_payment,

        PERCENTILE_CONT(0.50)
            WITHIN GROUP (ORDER BY avg_medicare_payment) AS median_payment,

        PERCENTILE_CONT(0.75)
            WITHIN GROUP (ORDER BY avg_medicare_payment) AS q3_payment

    FROM medicare_inpatient_2023_raw
    GROUP BY
        drg_code,
        drg_description
),

state_counts AS (
    SELECT
        drg_code,
        state,
        COUNT(*) AS hospital_count
    FROM medicare_inpatient_2023_raw
    GROUP BY
        drg_code,
        state
),

state_summary AS (
    SELECT
        drg_code,
        COUNT(*) AS states_with_any_hospital,
        COUNT(*) FILTER (
            WHERE hospital_count >= 3
        ) AS states_with_3plus_hospitals
    FROM state_counts
    GROUP BY drg_code
),

eligible_drgs AS (
    SELECT
        d.drg_code,
        d.drg_description,
        d.hospital_count,
        d.total_discharges,
        s.states_with_any_hospital,
        s.states_with_3plus_hospitals,
        d.mean_payment,
        d.median_payment,

        d.payment_stddev
            / NULLIF(d.mean_payment, 0) AS payment_cv,

        (d.q3_payment - d.q1_payment)
            / NULLIF(d.median_payment, 0) AS relative_iqr,

        CASE
            WHEN s.states_with_3plus_hospitals = 51 THEN 1
            ELSE 0
        END AS full_geographic_coverage

    FROM drg_stats AS d
    INNER JOIN state_summary AS s
        ON d.drg_code = s.drg_code

    WHERE
        d.hospital_count >= 200
        AND d.total_discharges >= 3000
        AND s.states_with_3plus_hospitals >= 30
)

SELECT
    RANK() OVER (
        ORDER BY
            full_geographic_coverage DESC,
            relative_iqr DESC
    ) AS selection_rank,

    drg_code,
    drg_description,
    hospital_count,
    total_discharges,
    states_with_any_hospital,
    states_with_3plus_hospitals,
    ROUND(mean_payment, 2) AS mean_payment,
    ROUND(median_payment::numeric, 2) AS median_payment,
    ROUND(payment_cv::numeric, 3) AS payment_cv,
    ROUND(relative_iqr::numeric, 3) AS relative_iqr

FROM eligible_drgs;


-- Review the final ranked DRG candidates.
-- DRG 392 should rank first under the finalized selection criteria.
SELECT *
FROM drg_selection_summary
ORDER BY selection_rank;


/* =============================================================================
   6. DRG 392 STATE-LEVEL ANALYSIS
============================================================================= */

-- Create one Tableau-ready row per state/DC area for DRG 392.
--
-- unweighted_avg_payment:
--   Gives every hospital equal influence.
--
-- weighted_avg_payment:
--   Gives hospitals with more DRG 392 discharges more influence.
--   This is a discharge-weighted estimate based on hospital-level aggregates;
--   it is not calculated from individual patient claims.

CREATE OR REPLACE VIEW drg392_state_summary AS

SELECT
    state,
    COUNT(*) AS hospital_count,
    SUM(total_discharges) AS total_discharges,

    ROUND(
        AVG(avg_medicare_payment),
        2
    ) AS unweighted_avg_payment,

    ROUND(
        SUM(avg_medicare_payment * total_discharges)
        / NULLIF(SUM(total_discharges), 0),
        2
    ) AS weighted_avg_payment

FROM medicare_inpatient_2023_raw
WHERE drg_code = '392'
GROUP BY state;


-- Review state-level results.
SELECT *
FROM drg392_state_summary
ORDER BY weighted_avg_payment DESC;


/* =============================================================================
   7. DRG 392 HOSPITAL-LEVEL DETAIL AND NATIONAL SUMMARY
============================================================================= */

-- 7.1 Create hospital-level detail.
-- Retain the hospital-level records for DRG 392 so Tableau can show
-- hospital-level variation, high/low payment hospitals, or detailed tooltips.

CREATE OR REPLACE VIEW drg392_hospital_detail AS

SELECT
    provider_ccn,
    provider_name,
    provider_city,
    state,
    total_discharges,
    ROUND(avg_medicare_payment, 2) AS avg_medicare_payment,
    ROUND(avg_total_payment, 2) AS avg_total_payment

FROM medicare_inpatient_2023_raw
WHERE drg_code = '392';


-- Review hospital-level results.
SELECT *
FROM drg392_hospital_detail
ORDER BY avg_medicare_payment DESC;


-- 7.2 Calculate the national discharge-weighted average payment.
SELECT
    SUM(total_discharges) AS total_discharges,

    ROUND(
        SUM(avg_medicare_payment * total_discharges)
        / NULLIF(SUM(total_discharges), 0),
        2
    ) AS national_weighted_avg_payment

FROM medicare_inpatient_2023_raw
WHERE drg_code = '392';


-- 7.3 Create the national summary view for Tableau KPI metrics.
CREATE OR REPLACE VIEW drg392_national_summary AS

SELECT
    COUNT(*) AS hospital_count,
    SUM(total_discharges) AS total_discharges,

    ROUND(
        SUM(avg_medicare_payment * total_discharges)
        / NULLIF(SUM(total_discharges), 0),
        2
    ) AS national_weighted_avg_payment

FROM medicare_inpatient_2023_raw
WHERE drg_code = '392';


-- Preview hospital detail columns and records.
SELECT *
FROM drg392_hospital_detail
LIMIT 5;


-- 7.4 Hospital payment distribution.
-- Group hospital-level average Medicare payments into $1,000 bins.
-- Each bin includes its lower bound and excludes its upper bound.
-- Calculate the hospital count and percentage in each payment range.
SELECT
    FLOOR(avg_medicare_payment / 1000) * 1000 AS payment_bin,
    COUNT(DISTINCT provider_ccn) AS hospital_count,
    ROUND(
        COUNT(DISTINCT provider_ccn) * 100.0 /
        (SELECT COUNT(DISTINCT provider_ccn)
         FROM drg392_hospital_detail), 2
    ) AS percentage
FROM drg392_hospital_detail
GROUP BY payment_bin
ORDER BY payment_bin;


-- 7.5 Hospital payment summary statistics.
-- Calculate unweighted hospital-level payment statistics for the report.
-- This mean gives every hospital equal weight, unlike the national
-- discharge-weighted average calculated above.
SELECT
    COUNT(DISTINCT provider_ccn) AS total_hospitals,
    ROUND(MIN(avg_medicare_payment), 2) AS min_payment,
    ROUND(MAX(avg_medicare_payment), 2) AS max_payment,
    ROUND(AVG(avg_medicare_payment), 2) AS mean_payment,
    ROUND(
        PERCENTILE_CONT(0.5) WITHIN GROUP
        (ORDER BY avg_medicare_payment)::numeric, 2
    ) AS median_payment
FROM drg392_hospital_detail;


/* =============================================================================
   8. FINAL TABLEAU DATA SOURCES
   =============================================================================
   View 1: drg_selection_summary
     Purpose: Documents the DRG screening and selection methodology.

   View 2: drg392_state_summary
     Purpose: Supports the state-level DRG 392 reimbursement map.

   View 3: drg392_hospital_detail
     Purpose: Supports hospital-level detail and payment-distribution analysis.

   View 4: drg392_national_summary
     Purpose: Provides national summary metrics, including hospital count,
              total discharges, and national weighted average payment.
============================================================================= */

