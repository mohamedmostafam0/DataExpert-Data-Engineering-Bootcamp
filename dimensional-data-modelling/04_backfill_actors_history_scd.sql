-- =====================================================
-- Script: 04_backfill_actors_history_scd.sql
-- Purpose:
--   Build a full SCD Type 2 history for all actors in one shot.
--   - Derive yearly snapshots per actor
--   - Detect change runs (quality_class, is_active)
--   - Compress runs into SCD rows with start/end dates
--
-- Notes:
--   - TRUNCATE first to keep the result idempotent
--   - Keep identifiers unquoted/lowercase for Postgres sanity
-- =====================================================

-- 0) Idempotent rebuild: clear target first (run as a separate statement)
TRUNCATE TABLE actors_history_scd;

WITH
-- 1) All snapshot years we care about
snapshot_years AS (
  SELECT DISTINCT year AS snapshot_year
  FROM actor_films
),

-- 2) Canonical actor name per actor_id
actor_names AS (
  SELECT actor_id, MIN(actor) AS actor
  FROM actor_films
  GROUP BY actor_id
),

-- 3) Average rating per (actor, year)
year_avg AS (
  SELECT actor_id, year, AVG(rating) AS avg_rating
  FROM actor_films
  GROUP BY actor_id, year
),

-- 4) For each (actor, snapshot_year), pick the latest available year's avg_rating
latest_avg_per_snapshot AS (
  SELECT DISTINCT ON (s.snapshot_year, ya.actor_id)
         s.snapshot_year,
         ya.actor_id,
         ya.avg_rating
  FROM snapshot_years s
  JOIN year_avg ya
    ON ya.year <= s.snapshot_year
  ORDER BY s.snapshot_year, ya.actor_id, ya.year DESC
),

-- 5) Which actors exist in each snapshot year (appear at least once that year)
actors_seen_by_year AS (
  SELECT DISTINCT s.snapshot_year, af.actor_id
  FROM snapshot_years s
  JOIN actor_films af
    ON af.year = s.snapshot_year
),

-- 6) Build the per-(actor, snapshot_year) row with derived attributes
scd_rows AS (
  SELECT
    asby.snapshot_year,
    an.actor_id,
    an.actor,
    (
      CASE
        WHEN COALESCE(laps.avg_rating, 0) > 8 THEN 'star'
        WHEN COALESCE(laps.avg_rating, 0) > 7 THEN 'good'
        WHEN COALESCE(laps.avg_rating, 0) > 6 THEN 'average'
        ELSE 'bad'
      END
    )::quality_class_enum AS quality_class,
    -- active if the actor released any film in the snapshot year
    EXISTS (
      SELECT 1
      FROM actor_films af2
      WHERE af2.actor_id = asby.actor_id
        AND af2.year = asby.snapshot_year
    ) AS is_active
  FROM actors_seen_by_year asby
  JOIN actor_names an
    ON an.actor_id = asby.actor_id
  LEFT JOIN latest_avg_per_snapshot laps
    ON laps.actor_id = asby.actor_id
   AND laps.snapshot_year = asby.snapshot_year
),

-- 7) Mark change points across years for each actor
marked AS (
  SELECT
    s.*,
    LAG(s.quality_class) OVER (PARTITION BY s.actor_id ORDER BY s.snapshot_year) AS prev_qc,
    LAG(s.is_active)     OVER (PARTITION BY s.actor_id ORDER BY s.snapshot_year) AS prev_active
  FROM scd_rows s
),

-- 8) Identify run starts (a run = consecutive years with same attributes)
runs AS (
  SELECT
    m.*,
    CASE
      WHEN m.prev_qc     IS DISTINCT FROM m.quality_class
        OR m.prev_active IS DISTINCT FROM m.is_active
        OR m.prev_qc IS NULL
        OR m.prev_active IS NULL
      THEN 1 ELSE 0
    END AS change_flag
  FROM marked m
),

-- 9) Create a stable run_id per actor using cumulative sum
run_ids AS (
  SELECT
    r.*,
    SUM(change_flag) OVER (PARTITION BY r.actor_id ORDER BY r.snapshot_year) AS run_id
  FROM runs r
),

-- 10) Collapse each run to [start_year, end_year_inclusive]
ranges AS (
  SELECT
    actor_id,
    MIN(actor)        AS actor,
    quality_class,
    is_active,
    MIN(snapshot_year) AS start_year,
    MAX(snapshot_year) AS end_year_inclusive
  FROM run_ids
  GROUP BY actor_id, run_id, quality_class, is_active
),

-- 11) Look ahead to determine each run's next start (to compute end_date)
with_next AS (
  SELECT
    r.*,
    LEAD(r.start_year) OVER (PARTITION BY r.actor_id ORDER BY r.start_year) AS next_start_year
  FROM ranges r
)

-- 12) Insert SCD rows (end_date = day before next run's start; NULL = open)
INSERT INTO actors_history_scd
  (actor_id, actor, quality_class, is_active, effectivestartdate, effectiveenddate, iscurrent)
SELECT
  actor_id,
  actor,
  quality_class,
  is_active,
  make_date(start_year, 1, 1) AS effectivestartdate,
  CASE 
    WHEN next_start_year IS NULL THEN NULL
    ELSE make_date(next_start_year, 1, 1) - INTERVAL '1 day'
  END AS effectiveenddate,
  CASE 
    WHEN next_start_year IS NULL THEN TRUE
    ELSE FALSE
  END AS iscurrent
FROM with_next
ORDER BY actor_id, effectivestartdate;
