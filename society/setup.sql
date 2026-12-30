-- Society app database. Run once in Supabase: SQL Editor > New query > paste > Run.
-- Tables live in a private schema with no direct access. The app can only call the
-- three functions at the bottom, and each one checks who is calling and their role.
-- The first person to log in becomes the owner, so log in right after setup.
create schema if not exists society;
revoke all on schema society from public;

create table society.settings (one boolean primary key default true check (one), name text not null default 'My society');
insert into society.settings default values;
create table society.members (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (length(name) between 2 and 40),
  role text not null check (role in ('own','com','res','wrk')),
  phone text not null check (phone ~ '^\d{10}$'),
  ok boolean not null default false, created timestamptz not null default now());
create unique index one_owner on society.members (role) where role = 'own';
create unique index worker_name on society.members (lower(name)) where role = 'wrk';
create table society.problems (
  id bigint generated always as identity primary key,
  title text not null check (length(trim(title)) between 1 and 80), cat text not null check (length(cat) <= 20),
  place text not null check (length(place) <= 30), detail text not null default '' check (length(detail) <= 600),
  "by" text not null, at timestamptz not null default now(),
  status text not null default 'new' check (status in ('new','assigned','working','check','closed')),
  worker text not null default '', due date, cost bigint not null default 0 check (cost >= 0));
create table society.me_too (problem bigint references society.problems on delete cascade, flat text, primary key (problem, flat));
create table society.works (
  id bigint generated always as identity primary key,
  title text not null check (length(trim(title)) between 1 and 80), place text not null check (length(place) <= 30),
  budget bigint not null check (budget > 0), spent bigint not null default 0, pct int not null default 0 check (pct between 0 and 100),
  due date not null, worker text not null, at timestamptz not null default now());
create table society.logs (
  id bigint generated always as identity primary key,
  problem bigint references society.problems on delete cascade, work bigint references society.works on delete cascade,
  at timestamptz not null default now(), who text not null, text text not null check (length(text) between 1 and 800),
  photo text check (photo is null or (length(photo) <= 400000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$')),
  check (num_nonnulls(problem, work) = 1));
create index on society.logs (problem);
create index on society.logs (work);
create table society.notices (
  id bigint generated always as identity primary key, title text not null check (length(trim(title)) between 1 and 80),
  body text not null check (length(body) between 1 and 600), "by" text not null, pin boolean not null default false, at timestamptz not null default now());
create table society.polls (
  id bigint generated always as identity primary key, q text not null check (length(trim(q)) between 1 and 100),
  opts text[] not null check (cardinality(opts) between 2 and 3), closes date not null, "by" text not null, at timestamptz not null default now());
create table society.poll_votes (poll bigint references society.polls on delete cascade, flat text, choice int not null, primary key (poll, flat));

alter table society.settings enable row level security;
alter table society.members enable row level security;
alter table society.problems enable row level security;
alter table society.me_too enable row level security;
alter table society.works enable row level security;
alter table society.logs enable row level security;
alter table society.notices enable row level security;
alter table society.polls enable row level security;
alter table society.poll_votes enable row level security;

create function society.ms(t timestamptz) returns bigint language sql immutable set search_path = '' as $$ select (extract(epoch from t) * 1000)::bigint $$;
create function society.today() returns date language sql stable set search_path = '' as $$ select (now() at time zone 'Asia/Kolkata')::date $$;
create function society.log_of(p bigint, w bigint) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'at', society.ms(at), 'who', who, 'text', text, 'photo', photo is not null) order by id), '[]')
  from society.logs where problem = p or work = w $$;

-- Everything the caller is allowed to see.
create function public.society_state() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m society.members; boss boolean;
begin
  if auth.uid() is null then raise exception 'Please log in'; end if;
  select * into m from society.members where id = auth.uid();
  if m.id is null or not m.ok then
    return jsonb_build_object('name', (select name from society.settings), 'waiting', m.id is not null,
      'first', not exists (select from society.members where role = 'own'));
  end if;
  boss := m.role in ('own', 'com');
  return jsonb_build_object('name', (select name from society.settings), 'me', m.id,
    'users', (select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'role', role, 'ok', ok, 'phone', phone) order by created)
      from society.members where id = m.id or boss or (ok and role <> 'res')),
    'problems', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title, 'cat', cat, 'place', place, 'detail', detail, 'by', "by",
      'at', society.ms(at), 'status', status, 'worker', worker, 'due', coalesce(due::text, ''), 'cost', cost,
      'votes', (select coalesce(jsonb_agg(flat), '[]') from society.me_too where problem = p.id), 'log', society.log_of(p.id, null)) order by p.id desc), '[]') from society.problems p),
    'works', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title, 'place', place, 'budget', budget, 'spent', spent, 'pct', pct,
      'due', due::text, 'worker', worker, 'log', society.log_of(null, w.id)) order by w.id desc), '[]') from society.works w),
    'notices', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title, 'body', body, 'by', "by", 'pin', pin, 'at', society.ms(at)) order by id desc), '[]') from society.notices),
    -- Vote counts only, plus the caller's own choice. Nobody sees how another flat voted.
    'polls', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'q', q, 'by', "by", 'end', closes::text,
      'o', (select jsonb_agg(jsonb_build_object('t', t, 'n', (select count(*) from society.poll_votes v where v.poll = p.id and v.choice = i - 1),
        'mine', m.role = 'res' and exists (select from society.poll_votes v where v.poll = p.id and v.choice = i - 1 and v.flat = m.name)) order by i)
        from unnest(p.opts) with ordinality u(t, i))) order by id desc), '[]') from society.polls p));
end $$;

create function public.society_photo(log_id bigint) returns text language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select from society.members where id = auth.uid() and ok) then raise exception 'Not allowed'; end if;
  return (select photo from society.logs where id = log_id);
end $$;

-- Every change goes through here.
create function public.society_act(what text, j jsonb default '{}') returns jsonb language plpgsql security definer set search_path = '' as $$
declare m society.members; p society.problems; w society.works; me text; boss boolean; n bigint; nm text; r text;
  t text := trim(coalesce(j->>'text', '')); photo text := nullif(j->>'photo', ''); amt bigint := coalesce((nullif(j->>'cost', ''))::bigint, 0); jid bigint;
begin
  if auth.uid() is null then raise exception 'Please log in'; end if;
  select * into m from society.members where id = auth.uid();

  if what = 'join' then
    if m.id is not null then raise exception 'You have already asked to join'; end if;
    perform pg_advisory_xact_lock(7461);
    if not exists (select from society.members where role = 'own') then
      insert into society.members values (auth.uid(), 'Owner', 'own', j->>'phone', true);
    else
      r := j->>'role'; nm := regexp_replace(trim(coalesce(j->>'name', '')), '\s+', ' ', 'g');
      if r is null or r not in ('res','com','wrk') then raise exception 'Choose who you are'; end if;
      if r = 'res' then nm := 'Flat ' || upper(regexp_replace(nm, '^flat\s*', '', 'i')); if length(nm) < 6 then raise exception 'Write your flat number'; end if; end if;
      if r = 'com' then nm := 'Committee'; end if;
      if r = 'wrk' and (lower(nm) in ('owner','committee') or nm ~* '^flat') then raise exception 'Write your name and work'; end if;
      begin insert into society.members values (auth.uid(), nm, r, j->>'phone', false);
      exception when unique_violation then raise exception 'A worker with this name exists. Add a surname.'; end;
    end if;
    return public.society_state();
  end if;

  if m.id is null or not m.ok then raise exception 'The committee has not approved you yet'; end if;
  me := m.name; boss := m.role in ('own', 'com');
  if amt < 0 or amt > 100000000 then raise exception 'Check the amount'; end if;
  if what in ('approve', 'remove') then null; else jid := (nullif(j->>'id', ''))::bigint; end if;

  if what in ('assign', 'metoo', 'start', 'update', 'confirm', 'comment') and coalesce(j->>'kind', 'p') = 'p' then
    select * into p from society.problems where id = jid for update;
    if p.id is null then raise exception 'This problem no longer exists'; end if;
  end if;

  case what
  when 'approve' then
    if not boss then raise exception 'Not allowed'; end if;
    update society.members set ok = true where id = (j->>'id')::uuid and not ok and (role <> 'com' or m.role = 'own');
    if not found then raise exception 'Only the owner can approve a committee member'; end if;
  when 'remove' then
    -- The committee can decline a request. Only the owner can remove someone already approved.
    delete from society.members where id = (j->>'id')::uuid and role <> 'own' and (m.role = 'own' or (boss and not ok));
    if not found then raise exception 'Not allowed'; end if;
  when 'post' then
    if m.role not in ('res', 'com') then raise exception 'Not allowed'; end if;
    insert into society.problems (title, cat, place, detail, "by") values (trim(j->>'title'), j->>'cat', j->>'place', t, me) returning id into n;
    insert into society.logs (problem, who, text, photo) values (n, me, 'Posted the problem', photo);
  when 'task', 'assign', 'newwork' then
    if m.role <> 'own' then raise exception 'Only the owner can give work'; end if;
    if not exists (select from society.members where role = 'wrk' and ok and name = j->>'worker') then raise exception 'Choose a worker'; end if;
    if nullif(j->>'due', '') is null then raise exception 'Choose a date'; end if;
    if what = 'task' then
      insert into society.problems (title, cat, place, detail, "by", status, worker, due)
        values (trim(j->>'title'), j->>'cat', j->>'place', t, me, 'assigned', j->>'worker', (j->>'due')::date) returning id into n;
      insert into society.logs (problem, who, text, photo) values (n, me, 'Gave this task to ' || (j->>'worker') || ', finish by ' || to_char((j->>'due')::date, 'FMDD Mon'), photo);
    elsif what = 'assign' then
      if p.status in ('check', 'closed') then raise exception 'This work is already finished'; end if;
      update society.problems set worker = j->>'worker', due = (j->>'due')::date, status = case when worker = j->>'worker' then status else 'assigned' end where id = p.id;
      insert into society.logs (problem, who, text) values (p.id, me, case when p.worker = j->>'worker' then 'New date: ' else 'Assigned to ' || (j->>'worker') || ', fix by ' end || to_char((j->>'due')::date, 'FMDD Mon'));
    else
      insert into society.works (title, place, budget, due, worker) values (trim(j->>'title'), j->>'place', (j->>'budget')::bigint, (j->>'due')::date, j->>'worker') returning id into n;
      insert into society.logs (work, who, text) values (n, me, 'Work approved');
    end if;
  when 'metoo' then
    if m.role <> 'res' or p."by" = me or p.status = 'closed' then raise exception 'Not allowed'; end if;
    delete from society.me_too where problem = p.id and flat = me;
    if not found then insert into society.me_too values (p.id, me); end if;
  when 'start' then
    if m.role <> 'wrk' or p.worker <> me or p.status <> 'assigned' then raise exception 'Not allowed'; end if;
    update society.problems set status = 'working' where id = p.id;
    insert into society.logs (problem, who, text) values (p.id, me, 'Started work');
  when 'update' then
    if t = '' then raise exception 'Write what you did'; end if;
    if j->>'kind' = 'w' then
      select * into w from society.works where id = jid for update;
      if w.id is null or m.role <> 'wrk' or w.worker <> me or w.pct = 100 then raise exception 'Not allowed'; end if;
      update society.works set spent = spent + amt, pct = (j->>'pct')::int where id = w.id;
      insert into society.logs (work, who, text, photo) values (w.id, me, t || case when amt > 0 then ' Spent ₹' || amt || '.' else '' end, photo);
    else
      if m.role <> 'wrk' or p.worker <> me or p.status <> 'working' then raise exception 'Not allowed'; end if;
      update society.problems p2 set cost = p2.cost + amt, status = case when (j->>'done')::boolean then 'check' else 'working' end where p2.id = p.id;
      insert into society.logs (problem, who, text, photo) values (p.id, me, t || case when amt > 0 then ' Spent ₹' || amt || '.' else '' end || case when (j->>'done')::boolean then ' Work finished, please check.' else '' end, photo);
    end if;
  when 'confirm' then
    if p."by" <> me or p.status <> 'check' then raise exception 'Only the person who posted it can confirm'; end if;
    update society.problems set status = case when (j->>'fixed')::boolean then 'closed' else 'working' end where id = p.id;
    insert into society.logs (problem, who, text) values (p.id, me, case when (j->>'fixed')::boolean then 'Confirmed it is fixed' else 'Checked it. The problem is still there.' end);
  when 'comment' then insert into society.logs (problem, who, text) values (p.id, me, left(t, 300));
  when 'cast' then
    if m.role <> 'res' or not exists (select from society.polls where id = jid and closes >= society.today() and (j->>'choice')::int < cardinality(opts)) then raise exception 'This vote is closed'; end if;
    delete from society.poll_votes where poll = jid and flat = me;
    if (j->>'choice')::int >= 0 then insert into society.poll_votes values (jid, me, (j->>'choice')::int); end if;
  when 'notice', 'pin', 'delnotice', 'poll', 'delpoll' then
    if not boss then raise exception 'Not allowed'; end if;
    if what = 'notice' then insert into society.notices (title, body, "by") values (trim(j->>'title'), t, me);
    elsif what = 'pin' then update society.notices set pin = not pin where id = jid;
    elsif what = 'delnotice' then delete from society.notices where id = jid;
    elsif what = 'delpoll' then delete from society.polls where id = jid;
    else insert into society.polls (q, opts, closes, "by") values (trim(j->>'title'), array(select left(trim(x), 60) from jsonb_array_elements_text(j->'opts') x where trim(x) <> ''), (j->>'due')::date, me); end if;
  when 'rename' then
    if m.role <> 'own' then raise exception 'Not allowed'; end if;
    update society.settings set name = left(trim(j->>'name'), 50) where length(trim(j->>'name')) > 0;
  else raise exception 'Unknown action';
  end case;
  return public.society_state();
end $$;

revoke all on all tables in schema society from public, anon, authenticated;
revoke all on all functions in schema society from public, anon, authenticated;
revoke all on function public.society_state(), public.society_photo(bigint), public.society_act(text, jsonb) from public, anon;
grant execute on function public.society_state(), public.society_photo(bigint), public.society_act(text, jsonb) to authenticated;
