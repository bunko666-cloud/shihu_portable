SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\pset null '∅'
select shihu_min('{0.0,-0.0}'::float8[]) mn, shihu_max('{0.0,-0.0}'::float8[]) mx, shihu_min('{-0.0,0.0}'::float8[]) mn2, shihu_max('{0.0,-0.0,0.0}'::float8[]) mx2;
select (select x from unnest('{0.0,-0.0}'::float8[]) x order by x limit 1) sql_min_first, (select min(x) from unnest('{0.0,-0.0}'::float8[]) x) sql_min, (select max(x) from unnest('{-0.0,0.0}'::float8[]) x) sql_max;
select shihu_median('{-0.0,0.0}'::float8[]) , shihu_percentile('{0.0,-0.0}'::float8[], 0), shihu_percentile('{-0.0,0.0}'::float8[], 1);
