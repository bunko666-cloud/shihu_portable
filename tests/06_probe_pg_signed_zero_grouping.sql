SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
select x, count(*), min(o) from unnest('{-0.0,0.0,-0.0,0.0}'::float8[]) with ordinality u(x,o) group by x;
select array_agg(x order by x) from unnest('{0.0,-0.0,0.0,-0.0}'::float8[]) x;
select array_agg(x order by x, (1.0/x)) from unnest('{0.0,-0.0,0.0,-0.0}'::float8[]) x;
select ('-0.0'::float8)::text, (0.0::float8)::text;
select x, count(*) from unnest('{1.10,1.1,1.100}'::numeric[]) x group by x;
select array_agg(x order by x) from unnest('{1.10,1.1}'::numeric[]) x;
