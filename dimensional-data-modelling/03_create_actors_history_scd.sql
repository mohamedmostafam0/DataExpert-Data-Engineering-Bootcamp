/*
task 3
3. **DDL for `actors_history_scd` table:** Create a DDL for an `actors_history_scd` table with the following features:
- Implements type 2 dimension modeling (i.e., includes `start_date` and `end_date` fields).
- Tracks `quality_class` and `is_active` status for each actor in the `actors` table.
*/
drop table actors_history_scd;

create table actors_history_scd (
    surrogate_key serial PRIMARY KEY,
    actor_id text not null,
    actor text not null,
    quality_class quality_class_enum not null,
    is_active boolean not null,
    EffectiveStartDate DATE not null,
    EffectiveEndDate DATE,
    IsCurrent boolean not null default true
)

-- At most ONE open row per actor
CREATE UNIQUE INDEX IF NOT EXISTS ux_actor_current ON actors_history_scd (actor_id)
WHERE
    iscurrent = TRUE;