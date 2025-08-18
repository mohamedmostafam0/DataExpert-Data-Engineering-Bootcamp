# SCD Dimensional Data Modeling

## 1. Source Tables

- **actor_films**: raw data
- **actors**: staging with aggregated yearly snapshot

## 2. Target Table

- **actors_history_scd**
  - Surrogate key
  - actor_id, actor
  - quality_class, is_active
  - EffectiveStartDate, EffectiveEndDate, IsCurrent

## Task 3 — SCD Type 2 History Table (`actors_history_scd`)

### Goal

Create a Slowly Changing Dimension (SCD) Type 2 table to track how **`quality_class`** and **`is_active`** evolve over time for each actor.

### Table: `actors_history_scd`

| Column               | Type                 | Description                                    |
| -------------------- | -------------------- | ---------------------------------------------- |
| `surrogate_key`      | `serial` (PK)        | Technical primary key (stable row id).         |
| `actor_id`           | `text` (NOT NULL)    | Business key from `actors`.                    |
| `actor`              | `text` (NOT NULL)    | Actor name (copied forward for convenience).   |
| `quality_class`      | `quality_class_enum` | Tracked attribute (star/good/average/bad).     |
| `is_active`          | `boolean`            | Tracked attribute (active in snapshot year).   |
| `effectivestartdate` | `date` (NOT NULL)    | Start of version (inclusive).                  |
| `effectiveenddate`   | `date` (nullable)    | End of version (inclusive). `NULL` = open row. |
| `iscurrent`          | `boolean`            | TRUE on the open row (latest version).         |

### Integrity & Performance

- **`ux_actor_current` (partial unique index)**: guarantees **one open row per actor** and speeds the incremental SCD update.

### Open Row Definition

The **open row** is the current version for an actor:

- `effectiveenddate IS NULL`
- `iscurrent = TRUE`

This is the row closed by the incremental step when a change is detected, and a new version is inserted with a new `effectivestartdate`.

### Notes

- Keep identifiers lowercase/unquoted to avoid Postgres casing pitfalls.
- The table is designed to be loaded by:
  - **Backfill** (Task 4): generating historical windows.
  - **Incremental** (Task 5): closing old rows and inserting new ones for the current snapshot.

## Task 4 — Backfill SCD2 History

### Goal

Populate the entire `actors_history_scd` table in one pass by:

1. producing yearly snapshots per actor,
2. detecting attribute changes (`quality_class`, `is_active`),
3. compressing consecutive years without changes into SCD Type 2 ranges.

### Approach

- Build intermediate CTEs:

  - `snapshot_years`: distinct years from `actor_films`
  - `year_avg`: average rating per (actor, year)
  - `latest_avg_per_snapshot`: for each snapshot year, use the **most recent** available year’s average (`<= snapshot_year`)
  - `actors_seen_by_year`: actors present in each year (at least one film)
  - `scd_rows`: per-(actor, year) rows with derived `quality_class` and `is_active`
  - `marked` / `runs` / `run_ids`: detect and label change runs
  - `ranges` / `with_next`: compress runs to start/end years and compute end dates

- Finally, insert ranges into `actors_history_scd`:
  - `effectivestartdate` = Jan 1 of `start_year`
  - `effectiveenddate` = day before the next run’s start (or `NULL` for the current open run)
  - `iscurrent` = `TRUE` when `effectiveenddate IS NULL`

### Idempotence

- We `TRUNCATE actors_history_scd` first and then load, so re-running produces the same final content (deterministic sources assumed).

## Task 5 — Incremental SCD2 Load

### Goal

Apply changes from the current-year snapshot (`actors`) to `actors_history_scd` without rebuilding history.

### Inputs

- `actors` (current-year snapshot; Task 2)
- `actors_history_scd` (history; Tasks 3–4)

### Process

1. **Compute `snapshot_date`** = Jan 1 of the current year.
2. **Close** the current open row per actor if `quality_class` or `is_active` changed:
   - `effectiveenddate` = `snapshot_date - 1 day`
   - `iscurrent` = `false`
3. **Insert** a new open row:
   - `effectivestartdate` = `snapshot_date`
   - `effectiveenddate` = `NULL`
   - `iscurrent` = `true`
4. **No change** → no new row.

### Idempotence & Integrity

- Re-running for the same snapshot is safe (no duplicate versions).
- Recommended constraints/indexes:
  - `UNIQUE (actor_id, effectivestartdate)` to avoid duplicate version starts.
  - `UNIQUE INDEX ON (actor_id) WHERE iscurrent = TRUE` to ensure one open row per actor and speed updates.

### Operational Notes

- Ensure `actors` is refreshed **before** running this step.
- If you need to backfill historical snapshots, run **Task 4** once, then schedule **Task 5** for ongoing loads.
