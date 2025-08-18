-- =====================================================
-- Script: 01_create_actors_table.sql
-- Purpose: 
--   - Define base schema for actor data
--   - Build the `actors` dimension table with films,
--     quality classification, and active status
--
-- Tables Created:
--   - actor_films (raw film-level data)
--   - actors      (aggregated actor dimension with SCD-ready fields)
--
-- =====================================================

-- -----------------------------------------------------
-- 1. Raw fact-like table: actor_films
--    Stores detailed film-level records.
--    Primary key = (actor_id, filmid)
-- -----------------------------------------------------
CREATE TABLE actor_films (
    actor TEXT,
    actor_id TEXT,
    film TEXT,
    year INTEGER,
    votes INTEGER,
    rating REAL,
    filmid TEXT,
    PRIMARY KEY(actor_id, filmid)
);

-- -----------------------------------------------------
-- 2. Enum for actor quality classification
--    Quality class depends on average rating of films 
--    in the actor’s most recent year.
-- -----------------------------------------------------
CREATE OR REPLACE TYPE quality_class_enum 
    AS ENUM ('star','good','average','bad');

-- -----------------------------------------------------
-- 3. Dimension table: actors
--    Built from actor_films.
--    Fields:
--      - films: JSONB array of film objects
--      - quality_class: ENUM based on recent ratings
--      - is_active: TRUE if actor has films in current year
-- -----------------------------------------------------
DROP TABLE IF EXISTS actors;

CREATE TABLE actors AS
WITH last_year AS (
    -- For each actor, find their most recent film year
    SELECT actor_id, MAX(year) AS y
    FROM actor_films
    GROUP BY actor_id
),
avg_last AS (
    -- Compute average rating in that most recent year
    SELECT af.actor_id, AVG(af.rating) AS avg_rating
    FROM actor_films af
    JOIN last_year ly 
      ON ly.actor_id = af.actor_id 
     AND af.year = ly.y
    GROUP BY af.actor_id
),
current_year AS (
    -- Current calendar year
    SELECT EXTRACT(YEAR FROM current_date)::INT AS y
)
SELECT 
    af.actor, 
    af.actor_id,

    -- Aggregate films into JSON array (ordered by year DESC, votes DESC)
    JSONB_AGG(
        JSONB_BUILD_OBJECT(
            'film', af.film,
            'votes', af.votes,
            'rating', af.rating,
            'filmid', af.filmid
        )
        ORDER BY af.year DESC, af.votes DESC
    ) AS films,

    -- Classify actor based on avg rating in last year
    (
        CASE
            WHEN COALESCE(avg_last.avg_rating,0) > 8 THEN 'star'
            WHEN COALESCE(avg_last.avg_rating,0) > 7 THEN 'good'
            WHEN COALESCE(avg_last.avg_rating,0) > 6 THEN 'average'
            ELSE 'bad'
        END
    )::quality_class_enum AS quality_class,

    -- Mark actor as active if they released a film this year
    EXISTS (
        SELECT 1
        FROM actor_films a2, current_year
        WHERE a2.actor_id = af.actor_id
          AND a2.year = current_year.y 
    ) AS is_active

FROM actor_films af
JOIN avg_last ON avg_last.actor_id = af.actor_id
GROUP BY af.actor, af.actor_id, avg_last.avg_rating;
