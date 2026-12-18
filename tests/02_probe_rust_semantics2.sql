SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\set ON_ERROR_STOP off
\pset null '∅'
select shihu_median('{Infinity,1}'::float8[]), shihu_percentile('{1,2,3,4}'::float8[], 0.25), shihu_percentile('{1,2,3}'::float8[], 'NaN'), shihu_percentile('{1,2,3}'::float8[], 'Infinity');
select shihu_sum('{Infinity,1}'::float8[]), shihu_range('{-Infinity,Infinity}'::float8[]), shihu_median('{-Infinity,Infinity}'::float8[]), shihu_var_samp('{Infinity,1}'::float8[]);
select shihu_weighted_mean(ARRAY[1.0,2], ARRAY['Infinity',1]::float8[]), shihu_weighted_mean(ARRAY[1.0,2], ARRAY['NaN',1]::float8[]), shihu_weighted_mean(ARRAY['Infinity',2]::float8[], ARRAY[1.0,1]);
select shihu_weighted_mean('{1,2}'::numeric[], '{Infinity,1}'::numeric[]);
select shihu_mode(ARRAY['B','a','B','a']::text[]), shihu_mode(ARRAY['b','B','b','B']::text[]);
show lc_collate;
select array_length('{{1,2},{3,4}}'::float8[],1), shihu_weighted_mean('{{1,2},{3,4}}'::float8[], '{1,1,1,1}'::float8[]), shihu_weighted_mean('{{1,2},{3,4}}'::float8[], '{{1,1},{1,1}}'::float8[]);
select shihu_trimmed_mean('{1,2,3}'::float8[], 'NaN'), shihu_trimmed_mean('{1,2,3}'::float8[], -0.1);
select * from shihu_histogram('{1,2,3}'::float8[], -1);
select * from shihu_histogram('{1,2,3}'::float8[], 2, 'NaN', 4);
select * from shihu_histogram('{1,NaN}'::float8[], 2);
select shihu_mode('{}'::text[]), shihu_mode('{NULL}'::text[]), shihu_mode('{NULL,NULL,a}'::text[]);
select shihu_sum('{NULL}'::numeric[]), shihu_mean('{NULL}'::bigint[]);
select shihu_percentiles('{1,2,3}'::float8[], NULL::float8[]) is null as p_null;
select shihu_concat_agg(a) from (values (NULL::int[])) t(a);
select shihu_concat_agg(a) from (values (ARRAY[1,NULL,2]), (ARRAY[3])) t(a);
select shihu_median('{1e308,1e308}'::float8[]), shihu_sum('{1e308,1e308}'::float8[]);
select shihu_sum('{1e308,1e308}'::numeric[]);
select * from shihu_histogram('{-Infinity, 0, Infinity}'::float8[], 2);
select shihu_percentile('{1,2,3}'::numeric[], 0.5), shihu_summary('{1.10, 2.345}'::numeric[]);
select pg_typeof(shihu_mode('{1.10,1.1}'::numeric[])), shihu_mode('{1.10,1.1,2}'::numeric[]);
