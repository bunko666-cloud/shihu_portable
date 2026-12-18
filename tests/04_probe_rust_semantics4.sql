SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\set ON_ERROR_STOP off
\pset null '∅'
\echo E1 empty + invalid p
select shihu_percentile('{}'::float8[], 1.5);
\echo E2 all-null + invalid p
select shihu_percentile('{NULL}'::float8[], 1.5);
\echo E3 empty trimmed invalid prop
select shihu_trimmed_mean('{}'::float8[], 0.7);
\echo E4 empty percentiles invalid
select shihu_percentiles('{}'::float8[], '{1.5}');
\echo E5 empty histogram bins 0
select * from shihu_histogram('{}'::float8[], 0);
\echo E6 empty hist bad bounds
select * from shihu_histogram('{}'::float8[], 2, 5, 1);
\echo E7 empty weighted mismatch
select shihu_weighted_mean('{}'::float8[], '{1}'::float8[]);
\echo E8 NaN in array and invalid p
select shihu_percentile('{NaN,1}'::float8[], 1.5);
\echo E9 -Inf weight
select shihu_weighted_mean(ARRAY[1.0,2], ARRAY['-Infinity',1]::float8[]);
\echo E10 neg zero mode mixed single
select shihu_mode('{-0.0,0.0}'::float8[]), shihu_mode('{0.0,-0.0}'::float8[]), shihu_min('{-0.0,0.0}'::float8[]), shihu_max('{-0.0,0.0}'::float8[]);
\echo E11 text mode tie case
select shihu_mode('{B,a}'::text[]), shihu_mode('{a,B}'::text[]);
\echo E12 bounds inf
select * from shihu_histogram('{1,2}'::float8[], 2, 0, 'Infinity');
\echo E13 summary all null
select * from shihu_summary('{NULL,NULL}'::int[]);
\echo E14 percentiles ps empty vs null element only
select shihu_percentiles('{1,2,3}'::float8[], '{NULL}'::float8[]);
\echo E15 weighted numeric zero weights
select shihu_weighted_mean('{1,2}'::numeric[], '{0,0}'::numeric[]);
\echo E16 histogram proportion numeric input
select * from shihu_histogram('{1,2,2,3,8}'::numeric[], 3);
\echo E17 trimmed numeric
select shihu_trimmed_mean('{1,2,3,4,5,6,7,8,9,10}'::numeric[], 0.15);
\echo E18 float sum order
select shihu_sum('{1e16, 1, -1e16}'::float8[]), shihu_mean('{0.1,0.2,0.3}'::float8[]);
