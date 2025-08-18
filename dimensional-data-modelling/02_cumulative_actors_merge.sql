-- =====================================================
-- Script: 02_cumulative_actors_merge_pg15.sql
-- Purpose:
--   Populate/refresh the `actors` table one year at a time
--   using MERGE (idempotent, PG15+).
--
-- Parameters:
--   params(y): snapshot year to load (e.g., 2019)
--
-- Notes:
--   - Requires Postgres 15 or newer (MERGE support).
--   - Films are re-aggregated for the given year.
-- =====================================================


WITH current_year AS (
  SELECT date_trunc('year', current_date)::date AS y
),

last_year AS (
  -- Latest film year per actor up to and including params.y
  SELECT actor_id, MAX(year) AS y
  FROM actor_films
  WHERE year <= (SELECT y FROM current_year)
  GROUP BY actor_id
),

avg_last AS (
  -- Average rating for that latest year
  SELECT af.actor_id, AVG(af.rating) AS avg_rating
  FROM actor_films af
  JOIN last_year ly
    ON ly.actor_id = af.actor_id
   AND af.year = ly.y
  GROUP BY af.actor_id
),

new_data AS (
  -- New slice for params.y
  SELECT 
      af.actor, 
      af.actor_id,
      JSONB_AGG(
        JSONB_BUILD_OBJECT(
          'film',   af.film,
          'votes',  af.votes,
          'rating', af.rating,
          'filmid', af.filmid
        )
        ORDER BY af.year DESC, af.votes DESC
      ) AS films,
      (
        CASE 
          WHEN COALESCE(al.avg_rating,0) > 8 THEN 'star'
          WHEN COALESCE(al.avg_rating,0) > 7 THEN 'good'
          WHEN COALESCE(al.avg_rating,0) > 6 THEN 'average'
          ELSE 'bad'
        END
      )::quality_class_enum AS quality_class,
      EXISTS (
        SELECT 1
        FROM actor_films a2
        WHERE a2.actor_id = af.actor_id
          AND a2.year = EXTRACT(YEAR FROM CURRENT_DATE)::INT 
      ) AS is_active
  FROM actor_films af
  LEFT JOIN avg_last al ON af.actor_id = al.actor_id
  WHERE af.year = (SELECT y FROM params)
  GROUP BY af.actor, af.actor_id, al.avg_rating
)

MERGE INTO actors AS a USING new_data AS nd ON a.actor_id = nd.actor_id WHEN MATCHED THEN
UPDATE
SET
    films = a.films || nd.films,
    quality_class = nd.quality_class,
    is_active = nd.is_active WHEN NOT MATCHED THEN
INSERT (
        actor,
        actor_id,
        films,
        quality_class,
        is_active
    )
VALUES (
        nd.actor,
        nd.actor_id,
        nd.films,
        nd.quality_class,
        nd.is_active
    );