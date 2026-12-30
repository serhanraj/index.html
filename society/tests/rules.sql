-- Checks the access rules on a throwaway Postgres. Never run this on the real database.
\set ON_ERROR_STOP 1
\set QUIET 1
create role anon; create role authenticated;
create schema auth; create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
alter default privileges in schema public grant execute on functions to anon, authenticated; -- as Supabase does
\ir ../setup.sql
insert into auth.users select ('00000000-0000-0000-0000-00000000000' || i)::uuid from generate_series(1, 9) i;
create function u(i int) returns text language sql as $$ select '00000000-0000-0000-0000-00000000000' || i $$;
create function ok(i int, what text, j jsonb default '{}') returns jsonb language plpgsql as $$
declare r jsonb; begin perform set_config('request.jwt.claim.sub', u(i), true); set local role authenticated;
  r := public.society_act(what, j); reset role; return r; end $$;
create function no(i int, what text, j jsonb default '{}') returns void language plpgsql as $$
begin begin perform ok(i, what, j); exception when others then reset role; raise notice 'refused as expected: % %: %', i, what, sqlerrm; return; end;
  raise exception 'SHOULD HAVE BEEN REFUSED: user % %', i, what; end $$;
create function t(c boolean, label text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', label; end if; raise notice 'ok: %', label; end $$;
grant usage on schema public to authenticated, anon;
-- 1 owner, 2 committee, 3 and 4 residents, 5 and 6 workers, 7 not approved, 8 never joined
do $$ declare s jsonb; ph jsonb := '{"phone":"9999900000"}'; begin
 perform no(3, 'join', '{"phone":"12","role":"res","name":"x"}');
 s := ok(1, 'join', ph || '{"role":"res","name":"B-1"}'); perform t(s->'users'->0->>'role' = 'own', 'first person is owner');
 s := ok(2, 'join', ph || '{"role":"com"}'); perform t(s->>'waiting' = 'true' and not s ? 'problems' and not s ? 'users', 'waiting person sees no data');
 perform no(2, 'join', ph || '{"role":"res","name":"B-1"}');
 perform no(9, 'join', ph || '{"role":"own","name":"me"}');
 perform no(9, 'join', ph || '{"role":"wrk","name":"Owner"}');
 perform ok(3, 'join', ph || '{"role":"res","name":"flat b-204"}'); perform ok(4, 'join', ph || '{"role":"res","name":"A-101"}');
 perform ok(5, 'join', ph || '{"role":"wrk","name":"Ramesh, plumber"}'); perform ok(6, 'join', ph || '{"role":"wrk","name":"Imran"}');
 perform no(9, 'join', ph || '{"role":"wrk","name":"imran"}');
 perform ok(7, 'join', ph || '{"role":"com"}');
 perform no(2, 'approve', jsonb_build_object('id', u(2))); perform no(3, 'approve', jsonb_build_object('id', u(3)));
 perform ok(1, 'approve', jsonb_build_object('id', u(2)));
 for i in 3..6 loop perform ok(2, 'approve', jsonb_build_object('id', u(i))); end loop;
 perform no(2, 'approve', jsonb_build_object('id', u(7))); -- committee cannot add committee
 perform no(2, 'remove', jsonb_build_object('id', u(3))); perform no(3, 'remove', jsonb_build_object('id', u(4))); perform no(1, 'remove', jsonb_build_object('id', u(1)));
 perform no(7, 'post', '{"title":"x","cat":"Water","place":"Park"}'); perform no(8, 'post', '{"title":"x","cat":"Water","place":"Park"}');
 s := ok(3, 'post', '{"title":"Leak","cat":"Water","place":"Park","photo":"data:image/jpeg;base64,AAAA"}');
 perform t(s->'problems'->0->>'by' = 'Flat B-204', 'posted under own flat');
 perform t(jsonb_array_length(s->'users') = 5 and not s->'users' @> '[{"name":"Flat A-101"}]', 'resident cannot see other residents or their phones');
 perform no(3, 'post', '{"title":"x","cat":"Water","place":"Park","photo":"data:text/html,<script>"}'); perform no(3, 'post', '{"title":" ","cat":"Water","place":"Park"}');
 perform no(2, 'assign', '{"id":1,"worker":"Imran","due":"2027-01-05"}'); perform no(5, 'start', '{"id":1}');
 perform no(1, 'assign', '{"id":1,"worker":"Nobody","due":"2027-01-05"}');
 s := ok(1, 'assign', '{"id":1,"worker":"Ramesh, plumber","due":"2027-01-05"}'); perform t(s->'problems'->0->>'status' = 'assigned', 'owner assigns');
 perform no(6, 'start', '{"id":1}'); perform no(3, 'metoo', '{"id":1}');
 s := ok(4, 'metoo', '{"id":1}'); perform t(jsonb_array_length(s->'problems'->0->'votes') = 1, 'me too');
 perform ok(5, 'start', '{"id":1}'); perform no(5, 'update', '{"id":1,"text":"x","cost":-5,"done":true}'); perform no(6, 'update', '{"id":1,"text":"x","done":true}');
 s := ok(5, 'update', '{"id":1,"text":"Fixed","cost":300,"done":true}'); perform t(s->'problems'->0->>'status' = 'check' and s->'problems'->0->>'cost' = '300', 'worker finishes');
 perform no(5, 'confirm', '{"id":1,"fixed":true}'); perform no(1, 'confirm', '{"id":1,"fixed":true}'); perform no(4, 'confirm', '{"id":1,"fixed":true}');
 perform ok(3, 'confirm', '{"id":1,"fixed":false}'); perform ok(5, 'update', '{"id":1,"text":"Again","done":true}');
 s := ok(3, 'confirm', '{"id":1,"fixed":true}'); perform t(s->'problems'->0->>'status' = 'closed', 'only the poster closes it');
 perform no(1, 'assign', '{"id":1,"worker":"Imran","due":"2027-01-05"}');
 perform no(2, 'newwork', '{"title":"Tank","place":"Park","budget":5000,"worker":"Imran","due":"2027-01-05"}');
 perform ok(1, 'newwork', '{"title":"Tank","place":"Park","budget":5000,"worker":"Imran","due":"2027-01-05"}');
 perform no(5, 'update', '{"kind":"w","id":1,"text":"x","pct":50}'); perform no(6, 'update', '{"kind":"w","id":1,"text":"x","pct":500}');
 s := ok(6, 'update', '{"kind":"w","id":1,"text":"Half","pct":50,"cost":100}'); perform t(s->'works'->0->>'pct' = '50' and s->'works'->0->>'spent' = '100', 'work progress');
 perform ok(1, 'task', '{"title":"Clean","cat":"Cleaning","place":"Park","worker":"Imran","due":"2027-01-05"}');
 perform no(3, 'notice', '{"title":"a","text":"b"}'); perform no(3, 'poll', '{"title":"q","opts":["a","b"],"due":"2099-01-01"}');
 perform ok(2, 'notice', '{"title":"a","text":"b"}'); perform no(2, 'poll', '{"title":"q","opts":["a"," "],"due":"2099-01-01"}');
 perform ok(2, 'poll', '{"title":"q","opts":["a","b"],"due":"2099-01-01"}');
 perform no(5, 'cast', '{"id":2,"choice":0}'); perform no(3, 'cast', '{"id":2,"choice":7}');
 perform ok(3, 'cast', '{"id":2,"choice":0}'); perform ok(3, 'cast', '{"id":2,"choice":1}'); s := ok(4, 'cast', '{"id":2,"choice":1}');
 perform t(s->'polls'->0->'o'->1->>'n' = '2' and s->'polls'->0->'o'->0->>'n' = '0', 'one vote per flat'); perform t(not (s->'polls')::text like '%B-204%', 'other votes stay secret');
 perform no(2, 'rename', '{"name":"x"}'); s := ok(1, 'rename', '{"name":"Green View"}'); perform t(s->>'name' = 'Green View', 'rename');
 perform ok(1, 'remove', jsonb_build_object('id', u(4))); perform no(4, 'comment', '{"id":1,"text":"hi"}');
end $$;
do $$ begin
 perform t(not has_schema_privilege('authenticated', 'society', 'usage') and not has_table_privilege('authenticated', 'society.members', 'select'), 'no direct table access');
 perform t(not has_function_privilege('anon', 'public.society_state()', 'execute') and not has_function_privilege('anon', 'public.society_act(text,jsonb)', 'execute') and not has_function_privilege('anon', 'public.society_photo(bigint)', 'execute'), 'logged out people can do nothing');
 perform set_config('request.jwt.claim.sub', u(7), true);
 begin perform public.society_photo(1); raise exception 'LEAK'; exception when others then perform t(sqlerrm = 'Not allowed', 'waiting person cannot open photos'); end;
end $$;
\echo ALL RULE CHECKS PASSED
