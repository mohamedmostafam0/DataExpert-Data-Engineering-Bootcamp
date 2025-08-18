-- =====================================================
-- Script: 05_incremental_load_actors_history_scd.sql
-- Purpose:
--   Incrementally update the SCD Type 2 table (actors_history_scd)
--   using the current year's snapshot from `actors`.
--
--   Logic:
--     1) Build a snapshot_date = Jan 1 of the current year
--     2) Compare incoming rows (from `actors`) to the current open SCD rows
--     3) Close rows that changed (set effectiveenddate, iscurrent=false)
--     4) Insert new open rows for changed or brand-new actors
--
-- Requirements / Assumptions:
--   - Table `actors` has already been refreshed for the current year
--     (see Task 2) and contains: actor_id, actor, quality_class, is_active.

--   - `actors_history_scd` columns (lowercase):
--       actor_id, actor, quality_class, is_active,
--       effectivestartdate, effectiveenddate, iscurrent

--   - Recommended indexes (from Task 3):
--       CREATE UNIQUE INDEX ux_actor_current
--         ON actors_history_scd (actor_id) WHERE iscurrent = TRUE;
--       ALTER TABLE actors_history_scd
--         ADD CONSTRAINT uq_actor_start UNIQUE (actor_id, effectivestartdate);
-- =====================================================


WITH snapshot AS (
  -- Anchor each incremental load to the first day of the current year
  SELECT date_trunc('year', current_date)::date AS snapshot_date
),

incoming AS (
  -- The new snapshot state we want to record (from Task 2 output)
  SELECT
    a.actor_id,
    a.actor,
    a.quality_class,
    a.is_active,
    (SELECT snapshot_date FROM snapshot) AS snapshot_date
  FROM actors a
),

current_rows AS (
  -- Only need the key to test existence of a current open row
  SELECT h.actor_id
  FROM actors_history_scd h
  WHERE h.iscurrent = TRUE
),

-- 1) Close open rows that have actually changed since the last snapshot
closed AS (
    UPDATE actors_history_scd h
    SET
        effectiveenddate = (
            SELECT snapshot_date
            FROM snapshot
        ) - INTERVAL '1 day',
        iscurrent = FALSE
    FROM incoming i
    WHERE
        h.actor_id = i.actor_id
        AND h.iscurrent = TRUE
        AND (
            h.quality_class IS DISTINCT
            FROM i.quality_class
                OR h.is_active IS DISTINCT
            FROM i.is_active
        ) RETURNING h.actor_id
),

-- 2) Figure out who needs a new open row:
--      - brand new actors (no current row)
--      - changed actors (just closed above)
to_insert AS (
    SELECT i.actor_id, i.actor, i.quality_class, i.is_active, i.snapshot_date
    FROM
        incoming i
        LEFT JOIN current_rows c ON c.actor_id = i.actor_id
        LEFT JOIN closed cl ON cl.actor_id = i.actor_id
    WHERE
        c.actor_id IS NULL -- brand new actor
        OR cl.actor_id IS NOT NULL -- attributes changed this snapshot
)

-- 3) Insert the new current version rows (open-ended)
INSERT INTO
    actors_history_scd (
        actor_id,
        actor,
        quality_class,
        is_active,
        effectivestartdate,
        effectiveenddate,
        iscurrent
    )
SELECT
    t.actor_id,
    t.actor,
    t.quality_class,
    t.is_active,
    t.snapshot_date AS effectivestartdate,
    NULL AS effectiveenddate,
    TRUE AS iscurrent
FROM to_insert t
ORDER BY t.actor_id;