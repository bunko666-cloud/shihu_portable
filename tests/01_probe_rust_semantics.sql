SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\set ON_ERROR_STOP off
\pset null '∅'
select 'empty_count' k, shihu_count('{}'::float8[]) v union all
select 'empty_nullcount', shihu_null_count('{}'::float8[]);
select shihu_sum('{}'::float8[]) s, shihu_mean('{NULL,NULL}'::float8[]) m, shihu_null_count('{NULL,NULL}'::float8[]) nc;
select shihu_sum('{NaN,1}'::float8[]);
select shihu_sum('{Infinity,1}'::float8[]), shihu_max('{-Infinity,1}'::float8[]), shihu_mean('{Infinity,-Infinity}'::float8[]);
select shihu_sum('{NaN,1}'::numeric[]), shihu_sum('{Infinity,1}'::numeric[]), shihu_min('{Infinity,1}'::numeric[]), shihu_max('{1,-Infinity}'::numeric[]);
select shihu_sum('{NaN,1}'::numeric[]);
select shihu_median('{NaN,1}'::numeric[]), shihu_mode('{NaN,1}'::numeric[]), shihu_weighted_mean('{1,2}'::numeric[], '{Infinity,1}'::numeric[]);
select shihu_median('{Infinity,1}'::float8[]), shihu_percentile('{1,2}', 'NaN');
select array_ndims('{{1,2},{3,4}}'::float8[]), shihu_sum('{{1,2},{3,4}}'::float8[]), shihu_median('{{1,2},{3,4}}'::float8[]), shihu_count('{{1,NULL},{3,4}}'::float8[]), shihu_null_count('{{1,NULL},{3,4}}'::float8[]);
select shihu_sum('[0:1]={5,6}'::float8[]);
select shihu_count(NULL::float8[]) is null as strict_null;
select shihu_percentiles(ARRAY[1.0,2,3], ARRAY[0.5, NULL, 0.25]), shihu_percentiles(ARRAY[1.0,2,3], '{}'::float8[]), shihu_percentiles('{}'::float8[], ARRAY[0.5]);
select shihu_percentiles(ARRAY[1.0,2,3], ARRAY[0.5, 1.5]);
select shihu_percentile('{1,2,3,4}', 0.25), shihu_median('{1,2,3,4}'), shihu_median('{3,1,2}'), shihu_iqr('{1,2,3,4}');
select * from shihu_summary('{}'::float8[]);
select * from shihu_summary('{1,NULL,3}'::float8[]);
select * from shihu_histogram('{1,2,3,4,5}'::float8[], 2);
select * from shihu_histogram('{7,7,7}'::float8[], 3);
select * from shihu_histogram('{}'::float8[], 3);
select * from shihu_histogram('{1,2,3,10}'::float8[], 2, 0, 4);
select * from shihu_histogram('{1,2,3}'::float8[], 2, 5, 1);
select shihu_trimmed_mean('{1,2,3,4,5,6,7,8,9,10}'::float8[], 0.2), shihu_trimmed_mean('{1,2,3}'::float8[], 0.4), shihu_trimmed_mean('{1,2,3}'::float8[], 0.34), shihu_trimmed_mean('{}'::float8[], 0.1);
select shihu_mode('{3,1,3,1}'::float8[]), shihu_mode('{3,1,3,1}'::int[]), shihu_mode('{b,a,b,a}'::text[]), shihu_mode('{1.0,1.00,2}'::numeric[]), shihu_mode('{-0.0,0.0,-0.0}'::float8[]);
select shihu_weighted_mean(ARRAY[1.0,2,3], ARRAY[1.0,1]), shihu_weighted_mean(ARRAY[1.0,NULL,3], ARRAY[1.0,5,1]), shihu_weighted_mean(ARRAY[1.0,2], ARRAY[0.0,0]), shihu_weighted_mean(ARRAY[1.0,2], ARRAY[-1.0,1]);
select shihu_weighted_mean('{1,2}'::numeric[], '{1,3}'::numeric[]), shihu_weighted_mean('{1,NULL}'::numeric[], '{1,3}'::numeric[]);
select shihu_sum('{1,2,9223372036854775807}'::bigint[]), shihu_range('{-9223372036854775808, 9223372036854775807}'::bigint[]), shihu_range('{-2147483648,2147483647}'::int[]);
select shihu_sum('{0.1,0.2}'::numeric[]), shihu_mean('{1,2}'::numeric[]), shihu_mean('{1,2,2}'::numeric[]);
select shihu_concat_agg(a) from (values (ARRAY[1,2]), (ARRAY[3]), (NULL::int[])) t(a);
select shihu_var_samp('{1}'::float8[]), shihu_var_pop('{1}'::float8[]), shihu_stddev_samp('{2,4,4,4,5,5,7,9}'::float8[]);
select shihu_mad('{1,1,2,2,4,6,9}'::float8[]), shihu_mad('{1,2,3,4}'::float8[]);
