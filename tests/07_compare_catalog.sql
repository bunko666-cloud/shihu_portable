SET statement_timeout = '60s';
SET temp_file_limit = '1GB';
\pset footer off
WITH r AS (SELECT p.proname, pg_get_function_arguments(p.oid) args, pg_get_function_result(p.oid) res, p.provolatile v, p.proisstrict st, p.proparallel par, p.prokind k
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname LIKE 'shihu%'),
p AS (SELECT p.proname, pg_get_function_arguments(p.oid) args, pg_get_function_result(p.oid) res, p.provolatile v, p.proisstrict st, p.proparallel par, p.prokind k, l.lanname lang
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace JOIN pg_language l ON l.oid=p.prolang WHERE n.nspname='shihu_portable' AND p.proname LIKE 'shihu%')
SELECT coalesce(r.proname,p.proname) AS name, coalesce(r.args,p.args) AS args, r.res = p.res AS same_result, r.v=p.v AND r.st=p.st AND r.par=p.par AS same_attrs, p.lang
FROM r FULL JOIN p ON r.proname=p.proname AND r.args=p.args AND r.k=p.k
ORDER BY 1,2;
SELECT count(*) FILTER (WHERE n.nspname='public') rust_objs, count(*) FILTER (WHERE n.nspname='shihu_portable' AND p.proname NOT LIKE 'shihu_portable_%') portable_public_objs, count(*) FILTER (WHERE n.nspname='shihu_portable' AND p.proname LIKE 'shihu_portable_%') helper_objs FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE p.proname LIKE 'shihu%';
