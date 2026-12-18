SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\set ON_ERROR_STOP off
\pset null '∅'
select shihu_median('{Infinity,1}'::float8[]) as med_inf;
select datcollate, datlocprovider from pg_database where datname=current_database();
\echo W1 float Inf weight
select shihu_weighted_mean(ARRAY[1.0,2], ARRAY['Infinity',1]::float8[]);
\echo W2 float NaN weight
select shihu_weighted_mean(ARRAY[1.0,2], ARRAY['NaN',1]::float8[]);
\echo W3 float Inf value
select shihu_weighted_mean(ARRAY['Infinity',2]::float8[], ARRAY[1.0,1]);
\echo W4 numeric weights Inf
select shihu_weighted_mean('{1,2}'::numeric[], '{Infinity,1}'::numeric[]);
\echo W5 numeric weights NaN
select shihu_weighted_mean('{1,2}'::numeric[], '{NaN,1}'::numeric[]);
\echo W6 numeric weights float8 Inf
select shihu_weighted_mean('{1,2}'::numeric[], '{Infinity,1}'::float8[]);
\echo W7 numeric value Inf, float8 weights
select shihu_weighted_mean('{Infinity,2}'::numeric[], '{1,1}'::float8[]);
\echo W8 2d vs 1d different dims same count
select shihu_weighted_mean('{{1,2},{3,4}}'::float8[], '{{1,1,1,1}}'::float8[]);
\echo H1 bins 0
select * from shihu_histogram('{1,2,3}'::float8[], 0);
\echo P1 percentiles with NaN p
select shihu_percentiles('{1,2,3}'::float8[], '{0.5,NaN}');
\echo S1 sum numeric with Inf
select shihu_sum('{Infinity}'::numeric[]);
\echo M1 mode numeric Inf
select shihu_mode('{Infinity}'::numeric[]);
\echo C1 count of 2d
select shihu_count('{{1,2},{3,4}}'::int[]);
\echo T1 trimmed proportion exactly boundary
select shihu_trimmed_mean('{1,2,3,4}'::float8[], 0.5);
\echo V1 var numeric
select shihu_var_samp('{1,2,3}'::numeric[]), shihu_stddev_pop('{1,2,3}'::int[]);
\echo N1 numeric with huge scale
select shihu_mean('{1e-20, 3e-20}'::numeric[]), shihu_mode('{0.10, 0.1, 0.100}'::numeric[]);
