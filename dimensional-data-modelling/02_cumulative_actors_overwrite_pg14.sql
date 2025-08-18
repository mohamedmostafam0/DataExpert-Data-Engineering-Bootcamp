/* 
for the second method, we will be using 'delete using' to ensure idempotency.
*/

WITH params(y) AS (VALUES (2019)),

WITH current_year AS (
  SELECT extract(year from current_date)::int AS y
),

last_year as (
	select actor_id, max(year) as y
	from actor_films
	where year <= (SELECT y FROM current_year)
	group by actor_id
),

	avg_last as (
	select actor_films.actor_id, avg(actor_films.rating) as avg_rating
	from actor_films
	join last_year ly on ly.actor_id = actor_films.actor_id and actor_films.year = ly.y
	group by actor_films.actor_id
	),

	new_data as (
		select 
		af.actor, 
		af.actor_id,
		jsonb_agg(
			jsonb_build_object(
				'film', af.film,
				'votes', af.votes,
				'rating', af.rating,
				'filmid', af.filmID
			)
			order by af.year desc, af.votes desc
		) as films,
		(
		case 
			when coalesce(al.avg_rating,0) > 8 then 'star'
			when coalesce(al.avg_rating,0) > 7 then 'good'
			when coalesce(al.avg_rating,0) > 6 then 'average'
			else 'bad'
			end
		)::quality_class_enum as quality_class,
		exists(
			select 1
			from actor_films a2
			where a2.actor_id = af.actor_id and a2.year = extract(year from current_date)::int 
			) as is_active
		from actor_films af
		left join avg_last al
		on af.actor_id = al.actor_id
		where af.year = (SELECT y FROM current_year)
		group by af.actor, af.actor_id, al.avg_rating
	),

del as (
	delete from actors a
	using new_data nd
	where a.actor_id = nd.actor_id
	returning a.actor_id
)

insert into
    actors (
        actor,
        actor_id,
        films,
        quality_class,
        is_active
    )
select
    actor,
    actor_id,
    films,
    quality_class,
    is_active
from new_data;