-- Chefpy HRMS: tables (locked with RLS) + SECURITY DEFINER functions (the only way in).
-- Everything is prefixed hrms_ so nothing else in the project is touched.

create extension if not exists pgcrypto with schema extensions;

-- ---------- tables ----------
create table if not exists public.hrms_settings (
  id int primary key default 1 check (id = 1),
  inc numeric not null default 1,
  rzp_balance numeric not null default 850000,
  rzp_acct text not null default 'RazorpayX current account ••7788',
  golive date not null default ((now() at time zone 'Asia/Kolkata')::date),
  late_after int not null default 585,
  updated_at timestamptz not null default now()
);

create table if not exists public.hrms_employees (
  id text primary key,
  name text not null,
  role text not null check (role in ('admin','hr','manager','sales','ops')),
  dept text not null default '',
  title text not null default '',
  salary numeric not null default 0 check (salary >= 0),
  mgr text references public.hrms_employees(id),
  phone text not null default '',
  bank text not null default '',
  pw_hash text not null,
  joined date not null default ((now() at time zone 'Asia/Kolkata')::date),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.hrms_employees add column if not exists role_label text not null default '';
alter table public.hrms_employees add column if not exists weekly_off smallint[] not null default '{0}';
alter table public.hrms_settings add column if not exists pay_day smallint not null default 1 check (pay_day between 1 and 28);

create table if not exists public.hrms_sessions (
  token uuid primary key default gen_random_uuid(),
  emp text not null references public.hrms_employees(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '30 days'
);
create index if not exists hrms_sessions_emp on public.hrms_sessions(emp);

create table if not exists public.hrms_days (
  emp text not null references public.hrms_employees(id) on delete cascade,
  day date not null,
  in_at timestamptz not null,
  out_at timestamptz,
  last_seen timestamptz not null default now(),
  primary key (emp, day)
);

create table if not exists public.hrms_segments (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  day date not null,
  kind text not null check (kind in ('work','break','idle')),
  start_at timestamptz not null,
  end_at timestamptz
);
create index if not exists hrms_segments_emp_day on public.hrms_segments(emp, day);

create table if not exists public.hrms_calls (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  at timestamptz not null default now(),
  day date not null default ((now() at time zone 'Asia/Kolkata')::date),
  lead text not null,
  phone text not null default '',
  outcome text not null check (outcome in ('Connected','No answer','Callback','Converted')),
  dur_sec int not null default 0 check (dur_sec >= 0),
  rev numeric not null default 0 check (rev >= 0),
  note text not null default ''
);
create index if not exists hrms_calls_emp_day on public.hrms_calls(emp, day);

create table if not exists public.hrms_tasks (
  id bigserial primary key,
  title text not null,
  descr text not null default '',
  to_emp text not null references public.hrms_employees(id) on delete cascade,
  by_emp text not null references public.hrms_employees(id) on delete cascade,
  due date not null,
  pri text not null default 'Medium' check (pri in ('High','Medium','Low')),
  st text not null default 'todo' check (st in ('todo','doing','done')),
  created_at timestamptz not null default now()
);

create table if not exists public.hrms_leaves (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  type text not null check (type in ('Casual','Sick','Earned')),
  from_d date not null,
  to_d date not null,
  reason text not null default '',
  st text not null default 'pending' check (st in ('pending','approved','rejected')),
  applied date not null default ((now() at time zone 'Asia/Kolkata')::date),
  by_emp text references public.hrms_employees(id),
  check (to_d >= from_d)
);

create table if not exists public.hrms_targets (
  emp text primary key references public.hrms_employees(id) on delete cascade,
  calls int not null default 900, talk int not null default 2400,
  conv int not null default 24, rev numeric not null default 400000
);

create table if not exists public.hrms_adj (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  ym text not null,
  amt numeric not null,
  reason text not null,
  by_emp text references public.hrms_employees(id),
  at timestamptz not null default now()
);

create table if not exists public.hrms_payouts (
  id text primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  ym text not null,
  label text not null,
  amt numeric not null check (amt > 0),
  mode text not null,
  to_acct text not null,
  st text not null default 'processing' check (st in ('processing','processed')),
  at timestamptz not null default now(),
  done_at timestamptz,
  by_emp text references public.hrms_employees(id),
  utr text
);
create unique index if not exists hrms_payouts_once on public.hrms_payouts(emp, ym);

create table if not exists public.hrms_notes (
  id bigserial primary key,
  to_emp text not null references public.hrms_employees(id) on delete cascade,
  at timestamptz not null default now(),
  msg text not null,
  view text not null default 'dash',
  read boolean not null default false
);
create index if not exists hrms_notes_to on public.hrms_notes(to_emp, at desc);

create table if not exists public.hrms_tabs (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  day date not null,
  at timestamptz not null default now(),
  domain text not null,
  title text not null default '',
  secs int not null default 60 check (secs between 0 and 600),
  active boolean not null default true
);
create index if not exists hrms_tabs_emp_day on public.hrms_tabs(emp, day, at desc);

-- Lock every table: no direct access for anon/authenticated; only the functions.
do $$ declare t text; begin
  foreach t in array array['hrms_settings','hrms_employees','hrms_sessions','hrms_days','hrms_segments','hrms_calls','hrms_tasks','hrms_leaves','hrms_targets','hrms_adj','hrms_payouts','hrms_notes','hrms_tabs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ---------- helpers (not callable from the browser) ----------
create or replace function public.hrms_today() returns date language sql stable
set search_path = public as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

create or replace function public.hrms_me(p_token uuid) returns public.hrms_employees
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees;
begin
  select x.* into e from hrms_sessions s join hrms_employees x on x.id = s.emp
   where s.token = p_token and s.expires_at > now() and x.active;
  if e.id is null then raise exception 'Your session has ended. Please sign in again.' using errcode = '28000'; end if;
  return e;
end $$;

create or replace function public.hrms_note(p_to text, p_msg text, p_view text) returns void
language sql security definer set search_path = public as $$
  insert into hrms_notes(to_emp, msg, view) values (p_to, p_msg, p_view) $$;

create or replace function public.hrms_scope(p_me public.hrms_employees) returns setof text
language sql stable security definer set search_path = public as $$
  select id from hrms_employees
   where active and (p_me.role in ('admin','hr') or id = p_me.id or (p_me.role = 'manager' and mgr = p_me.id)) $$;

create or replace function public.hrms_fmt_inr(n numeric) returns text language sql immutable set search_path = public as $$
  select '₹' || to_char(round(n), 'FM99,99,99,99,999') $$;

-- close any open segment for emp at p_at
create or replace function public.hrms_close_open(p_emp text, p_at timestamptz) returns void
language sql security definer set search_path = public as $$
  update hrms_segments set end_at = greatest(start_at, p_at) where emp = p_emp and end_at is null $$;

-- ---------- auth ----------
create or replace function public.hrms_login(p_id text, p_pw text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees; t uuid;
begin
  select * into e from hrms_employees where id = upper(trim(p_id)) and active;
  if e.id is null or e.pw_hash <> extensions.crypt(p_pw, e.pw_hash) then
    perform pg_sleep(0.4);
    raise exception 'Wrong employee ID or password';
  end if;
  delete from hrms_sessions where emp = e.id and expires_at < now();
  insert into hrms_sessions(emp) values (e.id) returning token into t;
  return json_build_object('token', t, 'id', e.id, 'name', e.name, 'role', e.role);
end $$;

create or replace function public.hrms_logout(p_token uuid) returns void
language sql security definer set search_path = public as $$ delete from hrms_sessions where token = p_token $$;

create or replace function public.hrms_change_password(p_token uuid, p_old text, p_new text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.pw_hash <> extensions.crypt(p_old, e.pw_hash) then raise exception 'Current password is wrong'; end if;
  if length(p_new) < 6 then raise exception 'New password must be at least 6 characters'; end if;
  update hrms_employees set pw_hash = extensions.crypt(p_new, extensions.gen_salt('bf')) where id = e.id;
  delete from hrms_sessions where emp = e.id and token <> p_token;
end $$;

create or replace function public.hrms_reset_password(p_token uuid, p_emp text, p_new text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can change another person''s password'; end if;
  if length(p_new) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  update hrms_employees set pw_hash = extensions.crypt(p_new, extensions.gen_salt('bf')) where id = p_emp;
  delete from hrms_sessions where emp = p_emp;
  perform hrms_note(p_emp, e.name || ' reset your password. Use the new one to sign in.', 'dash');
end $$;

-- ---------- everything the signed-in person may see ----------
create or replace function public.hrms_data(p_token uuid) returns json
language plpgsql security definer set search_path = public as $$
declare
  e public.hrms_employees := hrms_me(p_token);
  td date := hrms_today();
  since date := (date_trunc('month', hrms_today()) - interval '1 month')::date;
  boss boolean := e.role in ('admin','hr');
  r json;
begin
  -- settle test-mode payouts a few seconds after they were sent
  with done as (
    update hrms_payouts set st = 'processed', done_at = now(),
      utr = lpad((floor(random()*1e12))::bigint::text, 12, '1')
     where st = 'processing' and at < now() - interval '3 seconds' returning *)
  insert into hrms_notes(to_emp, msg, view)
    select emp, 'Your ' || label || ' salary of ' || hrms_fmt_inr(amt) || ' was credited to ' || to_acct ||
           ' through Razorpay (' || mode || ', UTR ' || utr || ').', 'payslip' from done
    union all
    select by_emp, 'Payout to ' || (select name from hrms_employees where id = done.emp) || ' processed: ' ||
           hrms_fmt_inr(amt) || ', UTR ' || utr || '.', 'payroll' from done where by_emp is not null and by_emp <> emp;

  select json_build_object(
    'me', e.id,
    'today', td,
    'now', now(),
    'settings', (select json_build_object('inc', inc, 'balance', rzp_balance, 'acct', rzp_acct, 'golive', golive, 'late', late_after, 'payday', pay_day) from hrms_settings where id = 1),
    'employees', (select coalesce(json_agg(json_build_object(
        'id', x.id, 'name', x.name, 'role', x.role, 'label', x.role_label, 'off', x.weekly_off, 'dept', x.dept, 'title', x.title, 'mgr', x.mgr, 'phone', x.phone, 'joined', x.joined,
        'salary', case when boss or x.id = e.id then x.salary end,
        'bank', case when boss or x.id = e.id then x.bank end) order by x.id), '[]') from hrms_employees x where x.active),
    'today_days', (select coalesce(json_agg(json_build_object('emp', d.emp, 'in', d.in_at, 'out', d.out_at, 'seen', d.last_seen,
        'segs', (select coalesce(json_agg(json_build_object('t', s.kind, 's', s.start_at, 'e', s.end_at) order by s.start_at), '[]')
                   from hrms_segments s where s.emp = d.emp and s.day = d.day))), '[]')
        from hrms_days d where d.day = td and d.emp in (select hrms_scope(e))),
    'past_days', (select coalesce(json_agg(json_build_object('emp', d.emp, 'day', d.day, 'in', d.in_at,
        'out', coalesce(d.out_at, (select max(coalesce(s.end_at, d.last_seen)) from hrms_segments s where s.emp = d.emp and s.day = d.day), d.last_seen),
        'work', (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'work'),
        'brk',  (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'break'),
        'idle', (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'idle'))), '[]')
        from hrms_days d where d.day < td and d.day >= since and d.emp in (select hrms_scope(e))),
    'calls_today', (select coalesce(json_agg(json_build_object('id', c.id, 'emp', c.emp, 'at', c.at, 'lead', c.lead, 'phone', c.phone,
        'out', c.outcome, 'dur', c.dur_sec, 'rev', c.rev, 'note', c.note) order by c.at desc), '[]')
        from hrms_calls c where c.day = td and c.emp in (select hrms_scope(e))),
    'calls_daily', (select coalesce(json_agg(json_build_object('emp', emp, 'day', day, 'calls', n, 'talk', talk, 'conv', conv, 'rev', rev)), '[]') from (
        select c.emp, c.day, count(*) n, sum(c.dur_sec)/60.0 talk, count(*) filter (where c.outcome = 'Converted') conv, sum(c.rev) rev
          from hrms_calls c where c.day < td and c.day >= since and c.emp in (select hrms_scope(e)) group by c.emp, c.day) q),
    'tasks', (select coalesce(json_agg(json_build_object('id', t.id, 'title', t.title, 'desc', t.descr, 'to', t.to_emp, 'by', t.by_emp,
        'due', t.due, 'pri', t.pri, 'st', t.st) order by t.created_at desc), '[]')
        from hrms_tasks t where t.to_emp in (select hrms_scope(e)) or t.by_emp = e.id),
    'leaves', (select coalesce(json_agg(json_build_object('id', l.id, 'emp', l.emp, 'type', l.type, 'from', l.from_d, 'to', l.to_d,
        'reason', l.reason, 'st', l.st, 'applied', l.applied, 'by', l.by_emp) order by l.id desc), '[]')
        from hrms_leaves l where l.emp in (select hrms_scope(e))),
    'targets', (select coalesce(json_object_agg(t.emp, json_build_object('calls', t.calls, 'talk', t.talk, 'conv', t.conv, 'rev', t.rev)), '{}')
        from hrms_targets t where t.emp in (select hrms_scope(e))),
    'adj', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'ym', a.ym, 'amt', a.amt, 'reason', a.reason) order by a.at), '[]')
        from hrms_adj a where boss or a.emp = e.id),
    'payouts', (select coalesce(json_agg(json_build_object('id', p.id, 'emp', p.emp, 'ym', p.ym, 'label', p.label, 'amt', p.amt, 'mode', p.mode,
        'to', p.to_acct, 'st', p.st, 'at', p.at, 'utr', p.utr, 'by', p.by_emp) order by p.at desc), '[]')
        from hrms_payouts p where boss or p.emp = e.id),
    'notes', (select coalesce(json_agg(json_build_object('id', n.id, 'at', n.at, 'msg', n.msg, 'view', n.view, 'read', n.read) order by n.at desc), '[]')
        from (select * from hrms_notes where to_emp = e.id order by at desc limit 100) n),
    'tabs_now', (select coalesce(json_agg(json_build_object('emp', t.emp, 'domain', t.domain, 'title', t.title, 'at', t.at, 'active', t.active)), '[]')
        from (select distinct on (emp) * from hrms_tabs where day = td and emp in (select hrms_scope(e)) order by emp, at desc) t)
  ) into r;
  return r;
end $$;

-- ---------- work day ----------
create or replace function public.hrms_checkin(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); late int; mins int; h text;
begin
  if exists (select 1 from hrms_days where emp = e.id and day = td) then raise exception 'You have already checked in today'; end if;
  perform hrms_close_open(e.id, now());
  insert into hrms_days(emp, day, in_at, last_seen) values (e.id, td, now(), now());
  insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  if mins > late then
    h := to_char(now() at time zone 'Asia/Kolkata', 'FMHH12:MI am');
    perform hrms_note(x.id, e.name || ' checked in late at ' || h || '.', 'attendance')
       from hrms_employees x where x.active and x.id <> e.id and (x.role = 'hr' or (x.id = e.mgr and x.role = 'manager'));
  end if;
end $$;

-- p_kind: work | break | idle ; p_at lets the app back-date idle to the last activity
create or replace function public.hrms_state(p_token uuid, p_kind text, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; t timestamptz;
begin
  if p_kind not in ('work','break','idle') then raise exception 'Unknown state'; end if;
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null then raise exception 'Check in first'; end if;
  if d.out_at is not null then raise exception 'You have already checked out today'; end if;
  t := least(now(), greatest(coalesce(p_at, now()), d.in_at, coalesce((select max(start_at) from hrms_segments where emp = e.id and day = td), d.in_at)));
  if (select kind from hrms_segments where emp = e.id and end_at is null order by start_at desc limit 1) = p_kind then return; end if;
  if p_kind = 'idle' and exists (select 1 from hrms_tabs where emp = e.id and day = td and active and at > now() - interval '3 minutes') then return; end if;
  perform hrms_close_open(e.id, t);
  insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, p_kind, t);
  update hrms_days set last_seen = now() where emp = e.id and day = td;
end $$;

-- heartbeat while the app is open; a gap over 5 minutes (app closed) becomes idle time
create or replace function public.hrms_ping(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text;
begin
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null then return; end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'work' and d.last_seen < now() - interval '5 minutes' then
    perform hrms_close_open(e.id, d.last_seen);
    insert into hrms_segments(emp, day, kind, start_at, end_at) values (e.id, td, 'idle', d.last_seen, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
  update hrms_days set last_seen = now() where emp = e.id and day = td;
end $$;

create or replace function public.hrms_checkout(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today();
begin
  if not exists (select 1 from hrms_days where emp = e.id and day = td and out_at is null) then raise exception 'You are not checked in'; end if;
  perform hrms_close_open(e.id, now());
  update hrms_days set out_at = now(), last_seen = now() where emp = e.id and day = td;
end $$;

-- ---------- calls ----------
create or replace function public.hrms_log_call(p_token uuid, p_lead text, p_phone text, p_out text, p_dur int, p_rev numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if coalesce(trim(p_lead), '') = '' then raise exception 'Customer name is required'; end if;
  insert into hrms_calls(emp, lead, phone, outcome, dur_sec, rev, note)
  values (e.id, left(trim(p_lead), 80), left(coalesce(p_phone, ''), 20), p_out,
          case when p_out = 'No answer' then 0 else greatest(0, coalesce(p_dur, 0)) end,
          case when p_out = 'Converted' then greatest(0, coalesce(p_rev, 0)) else 0 end, left(coalesce(p_note, ''), 120));
  if p_out = 'Converted' and e.mgr is not null then
    perform hrms_note(e.mgr, e.name || ' booked ' || hrms_fmt_inr(coalesce(p_rev, 0)) || ' with ' || trim(p_lead) || '.', 'sales');
  end if;
end $$;

-- ---------- leave ----------
create or replace function public.hrms_workdays(a date, b date) returns int language sql immutable set search_path = public as $$
  select count(*)::int from generate_series(a, b, interval '1 day') g where extract(dow from g) <> 0 $$;

create or replace function public.hrms_emp_workdays(p_emp text, a date, b date) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from generate_series(a, b, interval '1 day') g
   where not (extract(dow from g)::smallint = any (coalesce((select weekly_off from hrms_employees where id = p_emp), '{0}'))) $$;

create or replace function public.hrms_apply_leave(p_token uuid, p_type text, p_from date, p_to date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); n int; quota int; used int;
begin
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  if p_from < hrms_today() then raise exception 'Leave cannot start in the past'; end if;
  n := hrms_emp_workdays(e.id, p_from, p_to);
  if n = 0 then raise exception 'Those dates are all your weekly off'; end if;
  quota := case p_type when 'Casual' then 8 when 'Sick' then 6 when 'Earned' then 12 end;
  if quota is null then raise exception 'Unknown leave type'; end if;
  select coalesce(sum(hrms_emp_workdays(e.id, from_d, to_d)), 0) into used from hrms_leaves
   where emp = e.id and type = p_type and st in ('approved','pending') and extract(year from from_d) = extract(year from p_from);
  if used + n > quota then raise exception 'Not enough % leave left', lower(p_type); end if;
  insert into hrms_leaves(emp, type, from_d, to_d, reason, st, by_emp)
  values (e.id, p_type, p_from, p_to, left(coalesce(p_reason, ''), 200),
          case when e.role = 'admin' then 'approved' else 'pending' end, case when e.role = 'admin' then e.id end);
  if e.role <> 'admin' then
    perform hrms_note(x.id, e.name || ' applied for ' || n || ' day' || case when n > 1 then 's' else '' end || ' of ' || lower(p_type) ||
                      ' leave (' || to_char(p_from, 'Dy DD Mon') || ').', 'leaves')
      from hrms_employees x where x.active and x.id <> e.id and (x.role = 'hr' or (x.id = e.mgr and x.role in ('manager','admin')));
  end if;
end $$;

create or replace function public.hrms_decide_leave(p_token uuid, p_id bigint, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); l public.hrms_leaves; owner public.hrms_employees;
begin
  if p_st not in ('approved','rejected') then raise exception 'Unknown decision'; end if;
  select * into l from hrms_leaves where id = p_id;
  select * into owner from hrms_employees where id = l.emp;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if l.emp = e.id or not (e.role in ('admin','hr') or (e.role = 'manager' and owner.mgr = e.id)) then
    raise exception 'You cannot decide this request'; end if;
  update hrms_leaves set st = p_st, by_emp = e.id where id = p_id;
  perform hrms_note(l.emp, e.name || ' ' || p_st || ' your ' || lower(l.type) || ' leave for ' || to_char(l.from_d, 'Dy DD Mon') ||
     case when l.to_d <> l.from_d then ' to ' || to_char(l.to_d, 'Dy DD Mon') else '' end || '.' ||
     case when p_st = 'approved' then ' It is paid and shows in attendance.' else '' end, 'leaves');
end $$;

-- ---------- tasks ----------
create or replace function public.hrms_save_task(p_token uuid, p_id bigint, p_title text, p_desc text, p_to text, p_due date, p_pri text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); t public.hrms_tasks;
begin
  if coalesce(trim(p_title), '') = '' then raise exception 'Task title is required'; end if;
  if not (e.role in ('admin','hr') or (e.role = 'manager' and (p_to = e.id or exists (select 1 from hrms_employees where id = p_to and mgr = e.id)))) then
    raise exception 'You cannot assign tasks to this person'; end if;
  if p_id is null then
    insert into hrms_tasks(title, descr, to_emp, by_emp, due, pri) values (left(trim(p_title), 120), left(coalesce(p_desc, ''), 400), p_to, e.id, p_due, p_pri);
    if p_to <> e.id then perform hrms_note(p_to, e.name || ' assigned you: ' || trim(p_title) || ' (due ' || to_char(p_due, 'Dy DD Mon') || ')', 'tasks'); end if;
  else
    select * into t from hrms_tasks where id = p_id;
    if t.id is null then raise exception 'Task not found'; end if;
    if e.role <> 'admin' then raise exception 'Only Admin can edit tasks'; end if;
    update hrms_tasks set title = left(trim(p_title), 120), descr = left(coalesce(p_desc, ''), 400), to_emp = p_to, due = p_due, pri = p_pri where id = p_id;
    if p_to <> e.id then perform hrms_note(p_to, e.name || ' updated your task: ' || trim(p_title), 'tasks'); end if;
  end if;
end $$;

create or replace function public.hrms_task_status(p_token uuid, p_id bigint, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); t public.hrms_tasks;
begin
  select * into t from hrms_tasks where id = p_id;
  if t.id is null or not (t.to_emp = e.id or t.by_emp = e.id or e.role in ('admin','hr')) then raise exception 'You cannot change this task'; end if;
  if p_st not in ('todo','doing','done') then raise exception 'Unknown status'; end if;
  update hrms_tasks set st = p_st where id = p_id;
  if p_st = 'done' and t.by_emp <> e.id then perform hrms_note(t.by_emp, e.name || ' completed: ' || t.title, 'tasks'); end if;
end $$;

create or replace function public.hrms_delete_task(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can delete tasks'; end if;
  delete from hrms_tasks where id = p_id;
end $$;

-- ---------- targets, payroll ----------
create or replace function public.hrms_set_target(p_token uuid, p_emp text, p_calls int, p_talk int, p_conv int, p_rev numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if not (e.role = 'admin' or (e.role = 'manager' and exists (select 1 from hrms_employees where id = p_emp and mgr = e.id))) then
    raise exception 'You cannot set this target'; end if;
  insert into hrms_targets(emp, calls, talk, conv, rev) values (p_emp, p_calls, p_talk, p_conv, p_rev)
  on conflict (emp) do update set calls = excluded.calls, talk = excluded.talk, conv = excluded.conv, rev = excluded.rev;
  perform hrms_note(p_emp, e.name || ' set your ' || to_char(hrms_today(), 'FMMonth') || ' target: ' || p_calls || ' calls, ' || p_conv ||
                    ' bookings, ' || hrms_fmt_inr(p_rev) || ' revenue.', 'sales');
end $$;

create or replace function public.hrms_add_adj(p_token uuid, p_emp text, p_ym text, p_amt numeric, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can adjust pay'; end if;
  if exists (select 1 from hrms_payouts where emp = p_emp and ym = p_ym) then raise exception 'This month is already paid'; end if;
  insert into hrms_adj(emp, ym, amt, reason, by_emp) values (p_emp, p_ym, p_amt, left(trim(p_reason), 80), e.id);
  perform hrms_note(p_emp, case when p_amt > 0 then 'Bonus' else 'Deduction' end || ' of ' || hrms_fmt_inr(abs(p_amt)) ||
                    ' added to your pay: ' || trim(p_reason) || '.', 'payslip');
end $$;

create or replace function public.hrms_set_inc(p_token uuid, p_inc numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can change the incentive'; end if;
  update hrms_settings set inc = greatest(0, least(20, p_inc)), updated_at = now() where id = 1;
end $$;

-- p_items: [{emp, ym, label, amt}]  (amounts are calculated by the payroll screen)
create or replace function public.hrms_pay(p_token uuid, p_items json) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); it json; tot numeric := 0; n int := 0; x public.hrms_employees;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can pay salaries'; end if;
  select coalesce(sum((v->>'amt')::numeric), 0) into tot from json_array_elements(p_items) v;
  if tot > (select rzp_balance from hrms_settings where id = 1) then raise exception 'Not enough balance in RazorpayX'; end if;
  for it in select * from json_array_elements(p_items) loop
    select * into x from hrms_employees where id = it->>'emp' and active;
    continue when x.id is null or (it->>'amt')::numeric <= 0;
    continue when exists (select 1 from hrms_payouts where emp = x.id and ym = it->>'ym');
    insert into hrms_payouts(id, emp, ym, label, amt, mode, to_acct, by_emp)
    values ('pout_' || substr(md5(random()::text || clock_timestamp()::text), 1, 14), x.id, it->>'ym', it->>'label', round((it->>'amt')::numeric),
            case when x.bank ilike 'UPI%' then 'UPI' else 'IMPS' end, coalesce(nullif(x.bank, ''), 'Bank account'), e.id);
    update hrms_settings set rzp_balance = rzp_balance - round((it->>'amt')::numeric) where id = 1;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- notifications ----------
create or replace function public.hrms_read(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  update hrms_notes set read = true where to_emp = e.id and (p_id is null or id = p_id);
end $$;

-- ---------- people ----------
drop function if exists public.hrms_add_employee(uuid,text,text,text,text,numeric,text,text,text,text);
create or replace function public.hrms_add_employee(p_token uuid, p_name text, p_role text, p_dept text, p_title text, p_salary numeric,
  p_mgr text, p_phone text, p_bank text, p_pw text, p_label text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees := hrms_me(p_token); nid text; n int;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can add employees'; end if;
  if p_role = 'admin' and e.role <> 'admin' then raise exception 'Only Admin can create another admin'; end if;
  if length(coalesce(p_pw, '')) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  select coalesce(max(substr(id, 2)::int), 0) + 1 into n from hrms_employees where id ~ '^E[0-9]+$';
  nid := 'E' || lpad(n::text, 2, '0');
  if p_role not in ('admin','hr','manager','sales','ops') then raise exception 'Unknown role'; end if;
  insert into hrms_employees(id, name, role, role_label, dept, title, salary, mgr, phone, bank, pw_hash)
  values (nid, trim(p_name), p_role, left(trim(coalesce(p_label, '')), 40), trim(p_dept), trim(p_title), p_salary, nullif(p_mgr, ''), coalesce(p_phone, ''), coalesce(p_bank, ''),
          extensions.crypt(p_pw, extensions.gen_salt('bf')));
  if p_role = 'sales' then insert into hrms_targets(emp, calls, talk, conv, rev) values (nid, 900, 2400, 20, 350000); end if;
  perform hrms_note(nid, 'Welcome to Chefpy HRMS. Check in from My day when you start work.', 'me');
  return nid;
end $$;

create or replace function public.hrms_remove_employee(p_token uuid, p_emp text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can delete employees'; end if;
  if p_emp = e.id then raise exception 'You cannot delete yourself'; end if;
  update hrms_employees set active = false where id = p_emp;
  update hrms_employees set mgr = null where mgr = p_emp;
  delete from hrms_sessions where emp = p_emp;
end $$;


-- ---------- admin: edit and delete ----------
create or replace function public.hrms_admin(p_token uuid) returns public.hrms_employees
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can edit or delete records'; end if;
  return e;
end $$;

drop function if exists public.hrms_update_employee(uuid,text,text,text,text,text,numeric,text,text,text,text);
create or replace function public.hrms_update_employee(p_token uuid, p_emp text, p_name text, p_role text, p_dept text, p_title text, p_salary numeric,
  p_mgr text, p_phone text, p_bank text, p_pw text, p_label text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  if not exists (select 1 from hrms_employees where id = p_emp and active) then raise exception 'Employee not found'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Name is required'; end if;
  if p_role not in ('admin','hr','manager','sales','ops') then raise exception 'Unknown role'; end if;
  if p_emp = e.id and p_role <> 'admin' then raise exception 'You cannot remove your own Admin access'; end if;
  if coalesce(p_salary, 0) < 0 then raise exception 'Salary cannot be negative'; end if;
  if nullif(p_mgr, '') = p_emp then raise exception 'A person cannot report to themselves'; end if;
  if nullif(p_mgr, '') is not null and not exists (select 1 from hrms_employees where id = p_mgr and active) then raise exception 'Reports-to person not found'; end if;
  if coalesce(p_pw, '') <> '' and length(p_pw) < 6 then raise exception 'Password must be at least 6 characters'; end if;
  update hrms_employees set name = trim(p_name), role = p_role, role_label = left(trim(coalesce(p_label, '')), 40), dept = trim(coalesce(p_dept, '')), title = trim(coalesce(p_title, '')),
         salary = coalesce(p_salary, 0), mgr = nullif(p_mgr, ''), phone = trim(coalesce(p_phone, '')), bank = trim(coalesce(p_bank, ''))
   where id = p_emp;
  if p_role = 'sales' then insert into hrms_targets(emp) values (p_emp) on conflict do nothing; end if;
  if coalesce(p_pw, '') <> '' then
    update hrms_employees set pw_hash = extensions.crypt(p_pw, extensions.gen_salt('bf')) where id = p_emp;
    delete from hrms_sessions where emp = p_emp and token <> p_token;
    if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' set a new password for you. Use it the next time you sign in.', 'dash'); end if;
  end if;
end $$;

create or replace function public.hrms_update_leave(p_token uuid, p_id bigint, p_type text, p_from date, p_to date, p_reason text, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves;
begin
  select * into l from hrms_leaves where id = p_id;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if p_type not in ('Casual','Sick','Earned') then raise exception 'Unknown leave type'; end if;
  if p_st not in ('pending','approved','rejected') then raise exception 'Unknown status'; end if;
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  update hrms_leaves set type = p_type, from_d = p_from, to_d = p_to, reason = left(coalesce(p_reason, ''), 200), st = p_st,
         by_emp = case when p_st = 'pending' then null else e.id end where id = p_id;
  if l.emp <> e.id then perform hrms_note(l.emp, e.name || ' updated your ' || lower(p_type) || ' leave (' || to_char(p_from, 'Dy DD Mon') || '): ' || p_st || '.', 'leaves'); end if;
end $$;

create or replace function public.hrms_delete_leave(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves;
begin
  delete from hrms_leaves where id = p_id returning * into l;
  if l.id is not null and l.emp <> e.id then
    perform hrms_note(l.emp, e.name || ' deleted your ' || lower(l.type) || ' leave request for ' || to_char(l.from_d, 'Dy DD Mon') || '.', 'leaves'); end if;
end $$;

create or replace function public.hrms_calls_on(p_token uuid, p_day date) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return (select coalesce(json_agg(json_build_object('id', c.id, 'emp', c.emp, 'at', c.at, 'lead', c.lead, 'phone', c.phone,
        'out', c.outcome, 'dur', c.dur_sec, 'rev', c.rev, 'note', c.note) order by c.at desc), '[]')
    from hrms_calls c where c.day = p_day and c.emp in (select hrms_scope(e)));
end $$;

create or replace function public.hrms_update_call(p_token uuid, p_id bigint, p_lead text, p_phone text, p_out text, p_dur int, p_rev numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  if coalesce(trim(p_lead), '') = '' then raise exception 'Customer name is required'; end if;
  if p_out not in ('Connected','No answer','Callback','Converted') then raise exception 'Unknown outcome'; end if;
  update hrms_calls set lead = left(trim(p_lead), 80), phone = left(coalesce(p_phone, ''), 20), outcome = p_out,
         dur_sec = case when p_out = 'No answer' then 0 else greatest(0, coalesce(p_dur, 0)) end,
         rev = case when p_out = 'Converted' then greatest(0, coalesce(p_rev, 0)) else 0 end, note = left(coalesce(p_note, ''), 120)
   where id = p_id;
  if not found then raise exception 'Call not found'; end if;
end $$;

create or replace function public.hrms_delete_call(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  delete from hrms_calls where id = p_id;
end $$;

-- set a day's attendance by hand (times are India time, 'HH:MM'); creates the day if it has no record
create or replace function public.hrms_set_day(p_token uuid, p_emp text, p_day date, p_in text, p_out text, p_brk int, p_idle int) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); tin timestamptz; tout timestamptz;
  b interval := make_interval(mins => greatest(0, coalesce(p_brk, 0))); i interval := make_interval(mins => greatest(0, coalesce(p_idle, 0))); w timestamptz;
begin
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if p_day > hrms_today() then raise exception 'You cannot edit a future day'; end if;
  if coalesce(p_in, '') = '' then raise exception 'Check-in time is required'; end if;
  tin := (p_day + p_in::time) at time zone 'Asia/Kolkata';
  if coalesce(p_out, '') <> '' then
    tout := (p_day + p_out::time) at time zone 'Asia/Kolkata';
    if tout <= tin then raise exception 'Check-out must be after check-in'; end if;
    if tout - tin < b + i then raise exception 'Break and idle time are longer than the working day'; end if;
  elsif p_day < hrms_today() then raise exception 'Check-out time is required for a past day';
  elsif tin > now() then raise exception 'Check-in time is later than now';
  elsif now() - tin < b + i then raise exception 'Break and idle time are longer than the time since check-in';
  end if;
  delete from hrms_segments where emp = p_emp and day = p_day;
  insert into hrms_days(emp, day, in_at, out_at, last_seen) values (p_emp, p_day, tin, tout, coalesce(tout, now()))
  on conflict (emp, day) do update set in_at = excluded.in_at, out_at = excluded.out_at, last_seen = excluded.last_seen;
  w := coalesce(tout, now()) - b - i;
  insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'work', tin, w);
  if b > interval '0' then insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'break', w, w + b); end if;
  if i > interval '0' then insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'idle', w + b, w + b + i); end if;
  if tout is null then insert into hrms_segments(emp, day, kind, start_at) values (p_emp, p_day, 'work', now()); end if;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' updated your attendance for ' || to_char(p_day, 'Dy DD Mon') || '.', 'attendance'); end if;
end $$;

create or replace function public.hrms_delete_day(p_token uuid, p_emp text, p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  delete from hrms_segments where emp = p_emp and day = p_day;
  delete from hrms_days where emp = p_emp and day = p_day;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' removed your attendance record for ' || to_char(p_day, 'Dy DD Mon') || '.', 'attendance'); end if;
end $$;

create or replace function public.hrms_delete_adj(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); a public.hrms_adj;
begin
  select * into a from hrms_adj where id = p_id;
  if a.id is null then return; end if;
  if exists (select 1 from hrms_payouts where emp = a.emp and ym = a.ym) then raise exception 'This month is already paid'; end if;
  delete from hrms_adj where id = p_id;
  if a.emp <> e.id then perform hrms_note(a.emp, e.name || ' removed a pay adjustment: ' || a.reason || '.', 'payslip'); end if;
end $$;

-- test mode only: cancel a payout record and put the amount back in the balance, so the month can be paid again
create or replace function public.hrms_delete_payout(p_token uuid, p_id text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); p public.hrms_payouts;
begin
  delete from hrms_payouts where id = p_id returning * into p;
  if p.id is null then raise exception 'Payout not found'; end if;
  update hrms_settings set rzp_balance = rzp_balance + p.amt where id = 1;
  if p.emp <> e.id then perform hrms_note(p.emp, e.name || ' cancelled the ' || p.label || ' salary payout record of ' || hrms_fmt_inr(p.amt) || '.', 'payslip'); end if;
end $$;


create or replace function public.hrms_set_weekly_off(p_token uuid, p_emp text, p_days int[]) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[]; old smallint[]; txt text;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can set weekly off'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) x where x < 0 or x > 6) then raise exception 'Unknown day'; end if;
  select coalesce(array_agg(distinct x::smallint order by x::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) x;
  if cardinality(d) > 6 then raise exception 'Leave at least one working day'; end if;
  select weekly_off into old from hrms_employees where id = p_emp and active;
  if not found then raise exception 'Employee not found'; end if;
  if old is not distinct from d then return; end if;
  update hrms_employees set weekly_off = d where id = p_emp;
  select coalesce(string_agg((array['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'])[x + 1], ', ' order by (x + 6) % 7), 'none') into txt from unnest(d) x;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' set your weekly off: ' || txt || '.', 'attendance'); end if;
end $$;


create or replace function public.hrms_set_payday(p_token uuid, p_day int) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  if p_day is null or p_day < 1 or p_day > 28 then raise exception 'Pay day must be between 1 and 28'; end if;
  update hrms_settings set pay_day = p_day, updated_at = now() where id = 1;
end $$;

create or replace function public.hrms_set_joined(p_token uuid, p_emp text, p_joined date) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); old date;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can set the date of joining'; end if;
  if p_joined is null then raise exception 'Date of joining is required'; end if;
  if p_joined > hrms_today() + 365 then raise exception 'Date of joining is too far ahead'; end if;
  if p_joined < date '2000-01-01' then raise exception 'Check the date of joining'; end if;
  select joined into old from hrms_employees where id = p_emp and active;
  if not found then raise exception 'Employee not found'; end if;
  if old = p_joined then return; end if;
  update hrms_employees set joined = p_joined where id = p_emp;
end $$;

-- attendance and call totals for one older month (the main load covers this month and last)
create or replace function public.hrms_month(p_token uuid, p_ym text) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); a date; b date;
begin
  if p_ym !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Unknown month'; end if;
  a := (p_ym || '-01')::date; b := (a + interval '1 month')::date - 1;
  if b >= hrms_today() then b := hrms_today() - 1; end if;
  return json_build_object(
    'past_days', (select coalesce(json_agg(json_build_object('emp', d.emp, 'day', d.day, 'in', d.in_at,
        'out', coalesce(d.out_at, (select max(coalesce(s.end_at, d.last_seen)) from hrms_segments s where s.emp = d.emp and s.day = d.day), d.last_seen),
        'work', (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'work'),
        'brk',  (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'break'),
        'idle', (select coalesce(sum(extract(epoch from coalesce(s.end_at, d.last_seen) - s.start_at)), 0)/60 from hrms_segments s where s.emp = d.emp and s.day = d.day and s.kind = 'idle'))), '[]')
        from hrms_days d where d.day between a and b and d.emp in (select hrms_scope(e))),
    'calls_daily', (select coalesce(json_agg(json_build_object('emp', emp, 'day', day, 'calls', n, 'talk', talk, 'conv', conv, 'rev', rev)), '[]') from (
        select c.emp, c.day, count(*) n, sum(c.dur_sec)/60.0 talk, count(*) filter (where c.outcome = 'Converted') conv, sum(c.rev) rev
          from hrms_calls c where c.day between a and b and c.emp in (select hrms_scope(e)) group by c.emp, c.day) q));
end $$;


-- laptop tracker (Chrome extension): one sample a minute, stored only while checked in
create or replace function public.hrms_track(p_token uuid, p_domain text, p_title text, p_secs int, p_active boolean) returns json
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text; last timestamptz;
begin
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null then return json_build_object('tracking', false, 'reason', 'not_checked_in', 'name', e.name); end if;
  if d.out_at is not null then return json_build_object('tracking', false, 'reason', 'checked_out', 'name', e.name); end if;
  select max(at) into last from hrms_tabs where emp = e.id and day = td;
  if last is not null and last > now() - interval '20 seconds' then return json_build_object('tracking', true, 'name', e.name); end if;
  insert into hrms_tabs(emp, day, domain, title, secs, active)
  values (e.id, td, left(coalesce(nullif(lower(trim(p_domain)), ''), 'unknown'), 100), left(coalesce(p_title, ''), 150),
          least(greatest(coalesce(p_secs, 60), 0), 600), coalesce(p_active, true));
  if coalesce(p_active, true) then
    select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
    if open_kind = 'idle' then
      perform hrms_close_open(e.id, now());
      insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
      update hrms_days set last_seen = now() where emp = e.id and day = td;
    else
      perform hrms_ping(p_token);
    end if;
  end if;
  return json_build_object('tracking', true, 'name', e.name);
end $$;

-- one person's screen activity for a day: time per website and the tab timeline
create or replace function public.hrms_tabs_report(p_token uuid, p_emp text, p_day date) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if not exists (select 1 from hrms_scope(e) x where x = p_emp) then raise exception 'You cannot see this person''s activity'; end if;
  return json_build_object(
    'top', (select coalesce(json_agg(json_build_object('domain', domain, 'secs', secs, 'idle', idle, 'title', title) order by secs desc nulls last), '[]') from (
        select domain, coalesce(sum(secs) filter (where active), 0) secs, coalesce(sum(secs) filter (where not active), 0) idle,
               (array_agg(title order by at desc))[1] title
          from hrms_tabs where emp = p_emp and day = p_day group by domain order by 2 desc limit 30) q),
    'total', (select coalesce(sum(secs) filter (where active), 0) from hrms_tabs where emp = p_emp and day = p_day),
    'idle', (select coalesce(sum(secs) filter (where not active), 0) from hrms_tabs where emp = p_emp and day = p_day),
    'first', (select min(at) from hrms_tabs where emp = p_emp and day = p_day),
    'last', (select max(at) from hrms_tabs where emp = p_emp and day = p_day),
    'timeline', (select coalesce(json_agg(json_build_object('at', at, 'domain', domain, 'title', title, 'mins', mins, 'active', active) order by at desc), '[]') from (
        select min(at) at, domain, title, bool_or(active) active, round(sum(secs) / 60.0) mins from (
          select *, sum(chg) over (order by at) grp from (
            select at, domain, title, secs, active,
                   case when lag(domain || '|' || title) over (order by at) is distinct from domain || '|' || title then 1 else 0 end chg
              from hrms_tabs where emp = p_emp and day = p_day) a) b
        group by grp, domain, title order by min(at) desc limit 200) c));
end $$;

-- ---------- permissions: only the public API functions are callable ----------
do $$ declare f text; begin
  foreach f in array array[
    'hrms_today()','hrms_me(uuid)','hrms_note(text,text,text)','hrms_scope(public.hrms_employees)','hrms_fmt_inr(numeric)',
    'hrms_close_open(text,timestamptz)','hrms_workdays(date,date)','hrms_admin(uuid)','hrms_emp_workdays(text,date,date)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array[
    'hrms_login(text,text)','hrms_logout(uuid)','hrms_change_password(uuid,text,text)','hrms_reset_password(uuid,text,text)',
    'hrms_data(uuid)','hrms_checkin(uuid)','hrms_state(uuid,text,timestamptz)','hrms_ping(uuid)','hrms_checkout(uuid)',
    'hrms_log_call(uuid,text,text,text,int,numeric,text)','hrms_apply_leave(uuid,text,date,date,text)','hrms_decide_leave(uuid,bigint,text)',
    'hrms_save_task(uuid,bigint,text,text,text,date,text)','hrms_task_status(uuid,bigint,text)','hrms_delete_task(uuid,bigint)',
    'hrms_set_target(uuid,text,int,int,int,numeric)','hrms_add_adj(uuid,text,text,numeric,text)','hrms_set_inc(uuid,numeric)',
    'hrms_pay(uuid,json)','hrms_read(uuid,bigint)',
    'hrms_add_employee(uuid,text,text,text,text,numeric,text,text,text,text,text)','hrms_remove_employee(uuid,text)',
    'hrms_update_employee(uuid,text,text,text,text,text,numeric,text,text,text,text,text)','hrms_update_leave(uuid,bigint,text,date,date,text,text)',
    'hrms_delete_leave(uuid,bigint)','hrms_calls_on(uuid,date)','hrms_update_call(uuid,bigint,text,text,text,int,numeric,text)','hrms_delete_call(uuid,bigint)',
    'hrms_set_day(uuid,text,date,text,text,int,int)','hrms_set_weekly_off(uuid,text,int[])','hrms_set_payday(uuid,int)','hrms_set_joined(uuid,text,date)','hrms_month(uuid,text)','hrms_track(uuid,text,text,int,boolean)','hrms_tabs_report(uuid,text,date)','hrms_delete_day(uuid,text,date)','hrms_delete_adj(uuid,bigint)','hrms_delete_payout(uuid,text)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- ---------- employee records: personal details, ID proofs, bank, documents (Admin only) ----------
create table if not exists public.hrms_profiles (
  emp text primary key references public.hrms_employees(id) on delete cascade,
  dob date,
  gender text not null default '',
  blood text not null default '',
  email text not null default '',
  addr_now text not null default '',
  addr_perm text not null default '',
  em_name text not null default '',
  em_rel text not null default '',
  em_phone text not null default '',
  aadhaar4 text not null default '' check (aadhaar4 ~ '^([0-9]{4})?$'),
  pan text not null default '' check (pan ~ '^([A-Z]{5}[0-9]{4}[A-Z])?$'),
  uan text not null default '' check (uan ~ '^([0-9]{12})?$'),
  acc_name text not null default '',
  bank_name text not null default '',
  acc_no text not null default '' check (acc_no ~ '^([0-9]{6,18})?$'),
  ifsc text not null default '' check (ifsc ~ '^([A-Z]{4}0[A-Z0-9]{6})?$'),
  upi text not null default '',
  notes text not null default '',
  updated_at timestamptz not null default now(),
  updated_by text not null default ''
);

create table if not exists public.hrms_docs (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  kind text not null check (kind in ('aadhaar','pan','resume','bank','photo','offer','edu','other')),
  name text not null,
  mime text not null,
  size int not null,
  data bytea not null,
  at timestamptz not null default now(),
  by text not null
);
create index if not exists hrms_docs_emp on public.hrms_docs(emp);

create table if not exists public.hrms_doc_log (
  id bigserial primary key,
  at timestamptz not null default now(),
  by text not null,
  emp text not null,
  what text not null
);
create index if not exists hrms_doc_log_emp on public.hrms_doc_log(emp, at desc);

do $$ declare t text; begin
  foreach t in array array['hrms_profiles','hrms_docs','hrms_doc_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

create or replace function public.hrms_rec_admin(p_token uuid) returns public.hrms_employees
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role <> 'admin' then raise exception 'Only Admin can open employee records'; end if;
  return e;
end $$;

create or replace function public.hrms_doc_label(k text) returns text language sql immutable set search_path = public as $$
  select case k when 'aadhaar' then 'Aadhaar card' when 'pan' then 'PAN card' when 'resume' then 'Resume'
    when 'bank' then 'Bank proof' when 'photo' then 'Photo' when 'offer' then 'Offer / appointment letter'
    when 'edu' then 'Education certificate' else 'Other document' end $$;

-- overview: how complete each person's record is
create or replace function public.hrms_records(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token);
begin
  return coalesce((select json_agg(json_build_object(
      'emp', e.id,
      'personal', p.dob is not null and p.addr_now <> '',
      'emergency', coalesce(p.em_name,'') <> '' and coalesce(p.em_phone,'') <> '',
      'pan', coalesce(p.pan,'') <> '',
      'aadhaar', coalesce(p.aadhaar4,'') <> '',
      'bank', coalesce(p.acc_no,'') <> '' and coalesce(p.ifsc,'') <> '',
      'docs', coalesce((select json_agg(distinct d.kind) from hrms_docs d where d.emp = e.id), '[]'::json),
      'updated', p.updated_at) order by e.id)
    from hrms_employees e left join hrms_profiles p on p.emp = e.id where e.active), '[]'::json);
end $$;

-- one person's full record (details + file list + who touched it)
create or replace function public.hrms_profile(p_token uuid, p_emp text) returns json
language plpgsql stable security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token); p public.hrms_profiles;
begin
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  select * into p from hrms_profiles where emp = p_emp;
  return json_build_object(
    'p', case when p.emp is null then null else (to_jsonb(p) - 'emp') end,
    'docs', coalesce((select json_agg(json_build_object('id', d.id, 'kind', d.kind, 'name', d.name, 'mime', d.mime,
        'size', d.size, 'at', d.at, 'by', coalesce(b.name, d.by)) order by d.at desc)
      from hrms_docs d left join hrms_employees b on b.id = d.by where d.emp = p_emp), '[]'::json),
    'log', coalesce((select json_agg(x) from (select l.at, coalesce(b.name, l.by) as by, l.what
      from hrms_doc_log l left join hrms_employees b on b.id = l.by where l.emp = p_emp order by l.at desc limit 25) x), '[]'::json));
end $$;

create or replace function public.hrms_save_profile(p_token uuid, p_emp text, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token);
  v_aad text := regexp_replace(coalesce(p->>'aadhaar4',''), '\D', '', 'g');
  v_pan text := upper(regexp_replace(coalesce(p->>'pan',''), '\s', '', 'g'));
  v_ifsc text := upper(regexp_replace(coalesce(p->>'ifsc',''), '\s', '', 'g'));
  v_acc text := regexp_replace(coalesce(p->>'acc_no',''), '[\s-]', '', 'g');
  v_uan text := regexp_replace(coalesce(p->>'uan',''), '\s', '', 'g');
  v_dob date;
  t text := '';
begin
  if not exists (select 1 from hrms_employees where id = p_emp and active) then raise exception 'Employee not found'; end if;
  -- never keep a full Aadhaar number: only the last 4 digits
  if length(v_aad) = 12 then v_aad := right(v_aad, 4); end if;
  if v_aad <> '' and length(v_aad) <> 4 then raise exception 'Aadhaar: enter only the last 4 digits'; end if;
  if v_pan <> '' and v_pan !~ '^[A-Z]{5}[0-9]{4}[A-Z]$' then raise exception 'PAN should look like ABCDE1234F'; end if;
  if v_ifsc <> '' and v_ifsc !~ '^[A-Z]{4}0[A-Z0-9]{6}$' then raise exception 'IFSC should look like HDFC0001234 (11 characters)'; end if;
  if v_acc <> '' and v_acc !~ '^[0-9]{6,18}$' then raise exception 'Bank account number should be 6 to 18 digits'; end if;
  if v_uan <> '' and v_uan !~ '^[0-9]{12}$' then raise exception 'UAN should be 12 digits'; end if;
  if coalesce(p->>'dob','') <> '' then
    v_dob := (p->>'dob')::date;
    if v_dob > hrms_today() - 365 * 14 or v_dob < date '1940-01-01' then raise exception 'Check the date of birth'; end if;
  end if;
  insert into hrms_profiles as x (emp, dob, gender, blood, email, addr_now, addr_perm, em_name, em_rel, em_phone,
      aadhaar4, pan, uan, acc_name, bank_name, acc_no, ifsc, upi, notes, updated_at, updated_by)
    values (p_emp, v_dob, left(coalesce(p->>'gender',''),20), left(coalesce(p->>'blood',''),5), left(trim(coalesce(p->>'email','')),80),
      left(trim(coalesce(p->>'addr_now','')),300), left(trim(coalesce(p->>'addr_perm','')),300),
      left(trim(coalesce(p->>'em_name','')),60), left(trim(coalesce(p->>'em_rel','')),30), left(trim(coalesce(p->>'em_phone','')),15),
      v_aad, v_pan, v_uan, left(trim(coalesce(p->>'acc_name','')),60), left(trim(coalesce(p->>'bank_name','')),60), v_acc, v_ifsc,
      left(trim(coalesce(p->>'upi','')),60), left(trim(coalesce(p->>'notes','')),500), now(), a.id)
  on conflict (emp) do update set dob = excluded.dob, gender = excluded.gender, blood = excluded.blood, email = excluded.email,
      addr_now = excluded.addr_now, addr_perm = excluded.addr_perm, em_name = excluded.em_name, em_rel = excluded.em_rel,
      em_phone = excluded.em_phone, aadhaar4 = excluded.aadhaar4, pan = excluded.pan, uan = excluded.uan,
      acc_name = excluded.acc_name, bank_name = excluded.bank_name, acc_no = excluded.acc_no, ifsc = excluded.ifsc,
      upi = excluded.upi, notes = excluded.notes, updated_at = now(), updated_by = a.id;
  insert into hrms_doc_log (by, emp, what) values (a.id, p_emp, 'Updated personal and bank details');
end $$;

create or replace function public.hrms_doc_add(p_token uuid, p_emp text, p_kind text, p_name text, p_mime text, p_b64 text) returns bigint
language plpgsql security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token); b bytea; nid bigint;
begin
  if not exists (select 1 from hrms_employees where id = p_emp and active) then raise exception 'Employee not found'; end if;
  if p_kind not in ('aadhaar','pan','resume','bank','photo','offer','edu','other') then raise exception 'Unknown document type'; end if;
  if p_mime not in ('application/pdf','image/jpeg','image/png','image/webp','application/msword',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document') then
    raise exception 'Upload a PDF, JPG, PNG or Word file'; end if;
  if length(coalesce(p_b64,'')) > 4300000 then raise exception 'File is too big. Keep it under 3 MB'; end if;
  b := decode(p_b64, 'base64');
  if length(b) = 0 then raise exception 'The file is empty'; end if;
  if length(b) > 3 * 1024 * 1024 then raise exception 'File is too big. Keep it under 3 MB'; end if;
  if (select count(*) from hrms_docs where emp = p_emp) >= 30 then raise exception 'This person already has 30 files. Delete old ones first'; end if;
  insert into hrms_docs (emp, kind, name, mime, size, data, by)
    values (p_emp, p_kind, left(coalesce(nullif(trim(p_name),''),'document'),120), p_mime, length(b), b, a.id) returning id into nid;
  insert into hrms_doc_log (by, emp, what) values (a.id, p_emp, 'Uploaded ' || hrms_doc_label(p_kind) || ' (' || left(p_name,60) || ')');
  return nid;
end $$;

create or replace function public.hrms_doc_get(p_token uuid, p_id bigint) returns json
language plpgsql security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token); d public.hrms_docs;
begin
  select * into d from hrms_docs where id = p_id;
  if not found then raise exception 'File not found'; end if;
  insert into hrms_doc_log (by, emp, what) values (a.id, d.emp, 'Opened ' || hrms_doc_label(d.kind) || ' (' || left(d.name,60) || ')');
  return json_build_object('name', d.name, 'mime', d.mime, 'b64', encode(d.data, 'base64'));
end $$;

create or replace function public.hrms_doc_del(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare a public.hrms_employees := hrms_rec_admin(p_token); d public.hrms_docs;
begin
  select * into d from hrms_docs where id = p_id;
  if not found then raise exception 'File not found'; end if;
  delete from hrms_docs where id = p_id;
  insert into hrms_doc_log (by, emp, what) values (a.id, d.emp, 'Deleted ' || hrms_doc_label(d.kind) || ' (' || left(d.name,60) || ')');
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_rec_admin(uuid)','hrms_doc_label(text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_records(uuid)','hrms_profile(uuid,text)','hrms_save_profile(uuid,text,jsonb)',
      'hrms_doc_add(uuid,text,text,text,text,text)','hrms_doc_get(uuid,bigint)','hrms_doc_del(uuid,bigint)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- ---------- payroll: mark salaries paid outside Razorpay; who has not started using the app ----------
-- p_items: [{emp, ym, label, amt}]; p_mode: Bank transfer / UPI / Cash / Cheque
create or replace function public.hrms_mark_paid(p_token uuid, p_items json, p_mode text, p_ref text, p_date date) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); it json; n int := 0; x public.hrms_employees; v_at timestamptz;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can mark salaries as paid'; end if;
  if p_mode not in ('Bank transfer','UPI','Cash','Cheque') then raise exception 'Choose how it was paid'; end if;
  if p_date is null or p_date > hrms_today() then raise exception 'Paid date cannot be in the future'; end if;
  v_at := (p_date + time '12:00') at time zone 'Asia/Kolkata';
  for it in select * from json_array_elements(p_items) loop
    select * into x from hrms_employees where id = it->>'emp' and active;
    continue when x.id is null or coalesce((it->>'amt')::numeric, 0) <= 0 or coalesce(it->>'ym','') !~ '^[0-9]{4}-[0-9]{2}$';
    continue when exists (select 1 from hrms_payouts where emp = x.id and ym = it->>'ym');
    insert into hrms_payouts(id, emp, ym, label, amt, mode, to_acct, st, at, done_at, by_emp, utr)
    values ('paid_' || substr(md5(random()::text || clock_timestamp()::text), 1, 14), x.id, it->>'ym', left(it->>'label', 30),
            round((it->>'amt')::numeric), p_mode, case when p_mode = 'Cash' then 'Cash' else coalesce(nullif(x.bank, ''), 'Bank account') end,
            'processed', v_at, v_at, e.id, nullif(left(trim(coalesce(p_ref, '')), 40), ''));
    perform hrms_note(x.id, 'Your ' || (it->>'label') || ' salary of ' || hrms_fmt_inr(round((it->>'amt')::numeric)) || ' was paid on ' ||
      to_char(p_date, 'FMDD Mon YYYY') || ' (' || p_mode || coalesce(', ref ' || nullif(trim(coalesce(p_ref, '')), ''), '') || ').', 'payslip');
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Nothing to mark: already paid or nothing due'; end if;
  return n;
end $$;

-- cancelling a payout: only Razorpay payouts go back to the RazorpayX balance
create or replace function public.hrms_delete_payout(p_token uuid, p_id text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); p public.hrms_payouts;
begin
  delete from hrms_payouts where id = p_id returning * into p;
  if p.id is null then raise exception 'Payout not found'; end if;
  if p.id like 'pout_%' then update hrms_settings set rzp_balance = rzp_balance + p.amt where id = 1; end if;
  if p.emp <> e.id then perform hrms_note(p.emp, e.name || ' cancelled the ' || p.label || ' salary payment record of ' || hrms_fmt_inr(p.amt) || '.', 'payslip'); end if;
end $$;

alter table public.hrms_employees add column if not exists last_login timestamptz;
create or replace function public.hrms_seen_login() returns trigger
language plpgsql security definer set search_path = public as $$
begin update hrms_employees set last_login = new.created_at where id = new.emp; return new; end $$;
drop trigger if exists hrms_sessions_seen on public.hrms_sessions;
create trigger hrms_sessions_seen after insert on public.hrms_sessions for each row execute function public.hrms_seen_login();
update public.hrms_employees e set last_login = s.m from (select emp, max(created_at) m from public.hrms_sessions group by emp) s
  where s.emp = e.id and (e.last_login is null or e.last_login < s.m);

create or replace function public.hrms_usage(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can see this'; end if;
  return coalesce((select json_agg(json_build_object('emp', x.id, 'login', x.last_login,
      'day', (select max(d.day) from hrms_days d where d.emp = x.id))) from hrms_employees x where x.active), '[]'::json);
end $$;

do $$ declare f text; begin
  revoke all on function public.hrms_seen_login() from public, anon, authenticated;
  foreach f in array array['hrms_mark_paid(uuid,json,text,text,date)','hrms_delete_payout(uuid,text)','hrms_usage(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- ---------- accurate time tracking: no double counting, several devices, forgotten check-outs ----------
alter table public.hrms_days add column if not exists last_active timestamptz;
alter table public.hrms_days add column if not exists auto_out boolean not null default false;

-- one change at a time per person (two phones/tabs sending at once used to create overlapping time)
create or replace function public.hrms_lock(p_emp text) returns void
language sql security definer set search_path = public as $$ select pg_advisory_xact_lock(hashtext('hrms:' || p_emp)) $$;

-- rebuild one day as a clean timeline: no overlaps, inside check-in..check-out; where devices disagree, work wins over break over idle
create or replace function public.hrms_normalize_day(p_emp text, p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare d public.hrms_days; far timestamptz := 'infinity'; r record; cur_kind text; cur_s timestamptz; cur_e timestamptz;
  hi timestamptz; open_tail boolean;
begin
  select * into d from hrms_days where emp = p_emp and day = p_day;
  if d.emp is null then return; end if;
  hi := coalesce(d.out_at, far);
  open_tail := d.out_at is null and exists (select 1 from hrms_segments where emp = p_emp and day = p_day and end_at is null);
  create temp table if not exists _hrms_new(kind text, s timestamptz, e timestamptz) on commit drop;
  delete from _hrms_new where true;
  for r in
    with seg as (
      select kind, greatest(start_at, d.in_at) s, least(coalesce(end_at, far), hi) e
      from hrms_segments where emp = p_emp and day = p_day),
    pts as (select s p from seg union select e from seg),
    iv as (select p a, lead(p) over (order by p) b from pts)
    select iv.a, iv.b,
      (select x.kind from seg x where x.s <= iv.a and x.e >= iv.b and x.e > x.s
        order by case x.kind when 'work' then 1 when 'break' then 2 else 3 end limit 1) kind
    from iv where iv.b is not null and iv.b > iv.a order by iv.a
  loop
    if r.kind is null then continue; end if;
    if cur_kind = r.kind and cur_e = r.a then cur_e := r.b;
    else
      if cur_kind is not null then insert into _hrms_new values (cur_kind, cur_s, cur_e); end if;
      cur_kind := r.kind; cur_s := r.a; cur_e := r.b;
    end if;
  end loop;
  if cur_kind is not null then insert into _hrms_new values (cur_kind, cur_s, cur_e); end if;
  delete from hrms_segments where emp = p_emp and day = p_day;
  insert into hrms_segments(emp, day, kind, start_at, end_at)
    select p_emp, p_day, kind, s, case when e = far then null else e end from _hrms_new order by s;
  -- an open day keeps exactly one open segment at the end
  if open_tail and not exists (select 1 from hrms_segments where emp = p_emp and day = p_day and end_at is null) then
    insert into hrms_segments(emp, day, kind, start_at)
    select p_emp, p_day, coalesce((select kind from _hrms_new order by s desc limit 1), 'work'),
           coalesce((select max(end_at) from hrms_segments where emp = p_emp and day = p_day), d.in_at);
  end if;
end $$;

-- forgot to check out: close every earlier day at the last moment the app saw them (not at the next morning)
create or replace function public.hrms_autoclose(p_emp text default null) returns void
language plpgsql security definer set search_path = public as $$
declare d record;
begin
  for d in select * from hrms_days where out_at is null and day < hrms_today() and (p_emp is null or emp = p_emp) loop
    perform hrms_lock(d.emp);
    update hrms_segments set end_at = greatest(start_at, d.last_seen) where emp = d.emp and day = d.day and (end_at is null or end_at > d.last_seen);
    delete from hrms_segments where emp = d.emp and day = d.day and start_at >= d.last_seen and end_at <= start_at;
    update hrms_days set out_at = greatest(in_at, last_seen), auto_out = true where emp = d.emp and day = d.day;
    perform hrms_normalize_day(d.emp, d.day);
    perform hrms_note(d.emp, 'You did not check out on ' || to_char(d.day, 'Dy DD Mon') || '. The day was closed at ' ||
      to_char(greatest(d.in_at, d.last_seen) at time zone 'Asia/Kolkata', 'FMHH12:MI am') || ', the last time the app was open. Ask HR to correct it if you worked later.', 'attendance');
    perform hrms_note(x.id, (select name from hrms_employees where id = d.emp) || ' did not check out on ' || to_char(d.day, 'Dy DD Mon') ||
      '. The day was closed at ' || to_char(greatest(d.in_at, d.last_seen) at time zone 'Asia/Kolkata', 'FMHH12:MI am') ||
      ', the last time the app was open. Correct it in Attendance if needed.', 'attendance')
      from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> d.emp;
  end loop;
end $$;

create or replace function public.hrms_checkin(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); late int; mins int; h text;
begin
  perform hrms_lock(e.id);
  if exists (select 1 from hrms_days where emp = e.id and day = td) then raise exception 'You have already checked in today'; end if;
  perform hrms_autoclose();
  perform hrms_close_open(e.id, now());
  insert into hrms_days(emp, day, in_at, last_seen, last_active) values (e.id, td, now(), now(), now());
  insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  if mins > late then
    h := to_char(now() at time zone 'Asia/Kolkata', 'FMHH12:MI am');
    perform hrms_note(x.id, e.name || ' checked in late at ' || h || '.', 'attendance')
       from hrms_employees x where x.active and x.id <> e.id and (x.role = 'hr' or (x.id = e.mgr and x.role = 'manager'));
  end if;
end $$;

-- p_kind: work | break | idle ; p_at lets the app back-date idle to the last activity on that device
create or replace function public.hrms_state(p_token uuid, p_kind text, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; t timestamptz; open_kind text;
begin
  if p_kind not in ('work','break','idle') then raise exception 'Unknown state'; end if;
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null then raise exception 'Check in first'; end if;
  if d.out_at is not null then raise exception 'You have already checked out today'; end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = p_kind then
    if p_kind = 'work' then update hrms_days set last_active = now(), last_seen = now() where emp = e.id and day = td; end if;
    return;
  end if;
  if p_kind = 'idle' then
    -- another device or the laptop tracker saw activity in the last few minutes: the person is not idle
    if d.last_active > now() - interval '4 minutes' then return; end if;
    if exists (select 1 from hrms_tabs where emp = e.id and day = td and active and at > now() - interval '3 minutes') then return; end if;
    -- an automatic idle never replaces a break the person started
    if open_kind = 'break' then return; end if;
  end if;
  t := least(now(), greatest(coalesce(p_at, now()), d.in_at, coalesce(d.last_active, d.in_at),
       coalesce((select max(start_at) from hrms_segments where emp = e.id and day = td), d.in_at)));
  if p_kind <> 'idle' then t := now(); end if;
  perform hrms_close_open(e.id, t);
  insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, p_kind, t);
  update hrms_days set last_seen = now(), last_active = case when p_kind = 'work' then now() else last_active end where emp = e.id and day = td;
end $$;

-- heartbeat while the app is open; a gap over 5 minutes (app closed) becomes idle time
create or replace function public.hrms_ping(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text;
begin
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null then return; end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'work' and d.last_seen < now() - interval '5 minutes' then
    perform hrms_close_open(e.id, d.last_seen);
    insert into hrms_segments(emp, day, kind, start_at, end_at) values (e.id, td, 'idle', d.last_seen, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
  update hrms_days set last_seen = now() where emp = e.id and day = td;
end $$;

-- heartbeat with the time this device was last used: activity on any device keeps the person working
create or replace function public.hrms_beat(p_token uuid, p_last timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text;
begin
  perform hrms_lock(e.id);
  perform hrms_ping(p_token);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null or p_last is null then return; end if;
  update hrms_days set last_active = greatest(coalesce(last_active, in_at), least(now(), p_last)) where emp = e.id and day = td;
  if p_last < now() - interval '90 seconds' then return; end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'idle' then
    perform hrms_close_open(e.id, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
end $$;

create or replace function public.hrms_checkout(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today();
begin
  perform hrms_lock(e.id);
  if not exists (select 1 from hrms_days where emp = e.id and day = td and out_at is null) then raise exception 'You are not checked in'; end if;
  perform hrms_close_open(e.id, now());
  update hrms_days set out_at = now(), last_seen = now(), auto_out = false where emp = e.id and day = td;
  perform hrms_normalize_day(e.id, td);
end $$;

-- laptop tracker (Chrome extension): one sample a minute, stored only while checked in
create or replace function public.hrms_track(p_token uuid, p_domain text, p_title text, p_secs int, p_active boolean) returns json
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text; last timestamptz;
begin
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null then return json_build_object('tracking', false, 'reason', 'not_checked_in', 'name', e.name); end if;
  if d.out_at is not null then return json_build_object('tracking', false, 'reason', 'checked_out', 'name', e.name); end if;
  select max(at) into last from hrms_tabs where emp = e.id and day = td;
  if last is not null and last > now() - interval '20 seconds' then return json_build_object('tracking', true, 'name', e.name); end if;
  insert into hrms_tabs(emp, day, domain, title, secs, active)
  values (e.id, td, left(coalesce(nullif(lower(trim(p_domain)), ''), 'unknown'), 100), left(coalesce(p_title, ''), 150),
          least(greatest(coalesce(p_secs, 60), 0), 600), coalesce(p_active, true));
  perform hrms_ping(p_token);
  if coalesce(p_active, true) then
    update hrms_days set last_active = now() where emp = e.id and day = td;
    select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
    if open_kind = 'idle' then
      perform hrms_close_open(e.id, now());
      insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
    end if;
  end if;
  return json_build_object('tracking', true, 'name', e.name);
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_lock(text)','hrms_normalize_day(text,date)','hrms_autoclose(text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_checkin(uuid)','hrms_state(uuid,text,timestamptz)','hrms_ping(uuid)','hrms_beat(uuid,timestamptz)',
      'hrms_checkout(uuid)','hrms_track(uuid,text,text,integer,boolean)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- trackers (laptop extension, phone app): one sample a minute while checked in.
-- Active samples keep the person working; when every device has been inactive for 5 minutes, time becomes idle.
create or replace function public.hrms_track(p_token uuid, p_domain text, p_title text, p_secs int, p_active boolean) returns json
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text; last timestamptz; idle_from timestamptz;
begin
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null then return json_build_object('tracking', false, 'reason', 'not_checked_in', 'name', e.name); end if;
  if d.out_at is not null then return json_build_object('tracking', false, 'reason', 'checked_out', 'name', e.name); end if;
  -- one sample per device per ~minute: the phone app marks its samples with a 'Phone: ' title
  select max(at) into last from hrms_tabs where emp = e.id and day = td and (title like 'Phone: %') = (coalesce(p_title, '') like 'Phone: %');
  if last is not null and last > now() - interval '20 seconds' then return json_build_object('tracking', true, 'name', e.name); end if;
  insert into hrms_tabs(emp, day, domain, title, secs, active)
  values (e.id, td, left(coalesce(nullif(lower(trim(p_domain)), ''), 'unknown'), 100), left(coalesce(p_title, ''), 150),
          least(greatest(coalesce(p_secs, 60), 0), 600), coalesce(p_active, true));
  perform hrms_ping(p_token);
  select * into d from hrms_days where emp = e.id and day = td;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if coalesce(p_active, true) then
    update hrms_days set last_active = now() where emp = e.id and day = td;
    if open_kind = 'idle' then
      perform hrms_close_open(e.id, now());
      insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
    end if;
  elsif open_kind = 'work' and coalesce(d.last_active, d.in_at) < now() - interval '5 minutes'
        and not exists (select 1 from hrms_tabs where emp = e.id and day = td and active and at > now() - interval '5 minutes') then
    idle_from := greatest(coalesce(d.last_active, d.in_at), (select max(start_at) from hrms_segments where emp = e.id and day = td));
    perform hrms_close_open(e.id, idle_from);
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'idle', idle_from);
  end if;
  return json_build_object('tracking', true, 'name', e.name);
end $$;
-- ---------- Dec 7: no waiting for a check-in to close old days, HR alerts, calls count as work, team targets ----------
create table if not exists public.hrms_flags (day date not null, kind text not null, primary key (day, kind));
alter table public.hrms_flags enable row level security;
revoke all on public.hrms_flags from anon, authenticated;

-- forgot to check out: close every earlier day at the last moment the app saw them.
-- Never waits on someone else's lock (so heartbeats from different people can't block each other).
create or replace function public.hrms_autoclose(p_emp text default null) returns void
language plpgsql security definer set search_path = public as $$
declare d record;
begin
  for d in select * from hrms_days where out_at is null and day < hrms_today() and (p_emp is null or emp = p_emp) loop
    if not pg_try_advisory_xact_lock(hashtext('hrms:' || d.emp)) then continue; end if;
    if not exists (select 1 from hrms_days where emp = d.emp and day = d.day and out_at is null) then continue; end if;
    update hrms_segments set end_at = greatest(start_at, d.last_seen) where emp = d.emp and day = d.day and (end_at is null or end_at > d.last_seen);
    delete from hrms_segments where emp = d.emp and day = d.day and start_at >= d.last_seen and end_at <= start_at;
    update hrms_days set out_at = greatest(in_at, last_seen), auto_out = true where emp = d.emp and day = d.day;
    perform hrms_normalize_day(d.emp, d.day);
    perform hrms_note(d.emp, 'You did not check out on ' || to_char(d.day, 'Dy DD Mon') || '. The day was closed at ' ||
      to_char(greatest(d.in_at, d.last_seen) at time zone 'Asia/Kolkata', 'FMHH12:MI am') || ', the last time the app was open. Ask HR to correct it if you worked later.', 'attendance');
    perform hrms_note(x.id, (select name from hrms_employees where id = d.emp) || ' did not check out on ' || to_char(d.day, 'Dy DD Mon') ||
      '. The day was closed at ' || to_char(greatest(d.in_at, d.last_seen) at time zone 'Asia/Kolkata', 'FMHH12:MI am') ||
      ', the last time the app was open. Correct it in Attendance if needed.', 'attendance')
      from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> d.emp;
  end loop;
end $$;

-- people expected to check in every working day: everyone except Admin accounts, plus Admins who check in regularly
create or replace function public.hrms_regulars() returns setof text
language sql stable security definer set search_path = public as $$
  select x.id from hrms_employees x where x.active and (x.role <> 'admin' or
    (select count(distinct d.day) from hrms_days d where d.emp = x.id and d.day >= hrms_today() - 14) >= 3) $$;

-- once a day, 30 minutes after the late mark, HR and Admin get one note listing who has not checked in
create or replace function public.hrms_hr_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare td date := hrms_today(); late int; mins int; names text;
begin
  if extract(isodow from td) = 7 then return; end if;
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  if mins < late + 30 or mins > 20 * 60 then return; end if;
  if exists (select 1 from hrms_flags where day = td and kind = 'not_in') then return; end if;
  insert into hrms_flags(day, kind) values (td, 'not_in') on conflict do nothing;
  if not found then return; end if;
  select string_agg(x.name, ', ' order by x.name) into names from hrms_employees x
   where x.id in (select hrms_regulars())
     and not exists (select 1 from hrms_days d where d.emp = x.id and d.day = td)
     and not exists (select 1 from hrms_leaves l where l.emp = x.id and l.st = 'approved' and td between l.from_d and l.to_d);
  if names is null then return; end if;
  perform hrms_note(a.id, 'Not checked in by ' || to_char(time '00:00' + (late + 30) * interval '1 minute', 'FMHH12:MI am') || ': ' || names ||
    '. See Dashboard → Needs attention.', 'dash')
    from hrms_employees a where a.active and a.role in ('admin','hr');
end $$;

create or replace function public.hrms_login(p_id text, p_pw text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare e public.hrms_employees; t uuid;
begin
  select * into e from hrms_employees where id = upper(trim(p_id)) and active;
  if e.id is null or e.pw_hash <> extensions.crypt(p_pw, e.pw_hash) then
    perform pg_sleep(0.4);
    raise exception 'Wrong employee ID or password';
  end if;
  delete from hrms_sessions where emp = e.id and expires_at < now();
  insert into hrms_sessions(emp) values (e.id) returning token into t;
  if exists (select 1 from hrms_days where out_at is null and day < hrms_today()) then perform hrms_autoclose(); end if;
  return json_build_object('token', t, 'id', e.id, 'name', e.name, 'role', e.role);
end $$;

-- heartbeat with the time this device was last used: activity on any device keeps the person working.
-- Every heartbeat also closes forgotten days and runs the daily HR check, so nothing waits for a check-in.
create or replace function public.hrms_beat(p_token uuid, p_last timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; open_kind text;
begin
  perform hrms_lock(e.id);
  if exists (select 1 from hrms_days where out_at is null and day < td) then perform hrms_autoclose(); end if;
  perform hrms_hr_sweep();
  perform hrms_ping(p_token);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null or p_last is null then return; end if;
  update hrms_days set last_active = greatest(coalesce(last_active, in_at), least(now(), p_last)) where emp = e.id and day = td;
  if p_last < now() - interval '90 seconds' then return; end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'idle' then
    perform hrms_close_open(e.id, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
end $$;

-- a logged call is proof of work: the call's length counts as working time (even if the screen looked idle), and the person is active now
create or replace function public.hrms_log_call(p_token uuid, p_lead text, p_phone text, p_out text, p_dur int, p_rev numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; dur int; open_kind text;
begin
  if coalesce(trim(p_lead), '') = '' then raise exception 'Customer name is required'; end if;
  dur := case when p_out = 'No answer' then 0 else least(greatest(0, coalesce(p_dur, 0)), 4 * 3600) end;
  insert into hrms_calls(emp, lead, phone, outcome, dur_sec, rev, note)
  values (e.id, left(trim(p_lead), 80), left(coalesce(p_phone, ''), 20), p_out, dur,
          case when p_out = 'Converted' then greatest(0, coalesce(p_rev, 0)) else 0 end, left(coalesce(p_note, ''), 120));
  if p_out = 'Converted' and e.mgr is not null then
    perform hrms_note(e.mgr, e.name || ' booked ' || hrms_fmt_inr(coalesce(p_rev, 0)) || ' with ' || trim(p_lead) || '.', 'sales');
  end if;
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null then return; end if;
  if dur > 0 then
    insert into hrms_segments(emp, day, kind, start_at, end_at) values (e.id, td, 'work', greatest(d.in_at, now() - dur * interval '1 second'), now());
    perform hrms_normalize_day(e.id, td);
  end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'idle' then
    perform hrms_close_open(e.id, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
  delete from hrms_segments where emp = e.id and day = td and end_at is not null and end_at <= start_at;
  update hrms_days set last_active = now(), last_seen = now() where emp = e.id and day = td;
end $$;

-- HR, Admin and sales managers: who needs attention right now
create or replace function public.hrms_alerts(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); late int; mins int; pd date; out json;
begin
  if e.role not in ('admin','hr','manager') then raise exception 'Only HR, Admin or a manager can see this'; end if;
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  select max(day) into pd from hrms_days where day < td;
  with ppl as (select x.* from hrms_employees x where x.id in (select hrms_scope(e)) and x.id in (select hrms_regulars())),
    dd as (select * from hrms_days where day = td),
    lv as (select distinct emp from hrms_leaves where st = 'approved' and td between from_d and to_d),
    tb as (select emp, max(at) last_at, count(*) n from hrms_tabs where day = td group by emp),
    sg as (select distinct on (emp) emp, kind, start_at from hrms_segments where day = td and end_at is null order by emp, start_at desc),
    cl as (select emp, count(*) n from hrms_calls where day = td group by emp),
    rows as (
      select p.id emp, p.name, 'not_in' kind, 1 sev,
        'Not checked in' || case when (p.last_login at time zone 'Asia/Kolkata')::date = td
          then ' · signed in at ' || to_char(p.last_login at time zone 'Asia/Kolkata', 'FMHH12:MI am') || ' but did not tap Check in' else '' end txt
      from ppl p where extract(isodow from td) <> 7 and mins >= late
        and not exists (select 1 from dd where dd.emp = p.id) and not exists (select 1 from lv where lv.emp = p.id)
      union all
      select p.id, p.name, 'away', 1, 'Checked in, but FCS - SEVA closed for ' || floor(extract(epoch from now() - dd.last_seen) / 60) ||
        ' min and no tracker running'
      from ppl p join dd on dd.emp = p.id left join tb on tb.emp = p.id
      where dd.out_at is null and dd.last_seen < now() - interval '20 minutes' and coalesce(tb.last_at, '-infinity') < now() - interval '20 minutes'
      union all
      select p.id, p.name, 'idle', 2, 'Idle for ' || floor(extract(epoch from now() - sg.start_at) / 60) || ' min'
      from ppl p join dd on dd.emp = p.id join sg on sg.emp = p.id left join tb on tb.emp = p.id
      where dd.out_at is null and sg.kind = 'idle' and sg.start_at < now() - interval '20 minutes'
        and (dd.last_seen >= now() - interval '20 minutes' or tb.last_at >= now() - interval '20 minutes')
      union all
      select p.id, p.name, 'break', 2, 'On break for ' || floor(extract(epoch from now() - sg.start_at) / 60) || ' min'
      from ppl p join dd on dd.emp = p.id join sg on sg.emp = p.id
      where dd.out_at is null and sg.kind = 'break' and sg.start_at < now() - interval '45 minutes'
      union all
      select p.id, p.name, 'calls', 2, 'Only ' || coalesce(cl.n, 0) || ' call' || case when coalesce(cl.n, 0) = 1 then '' else 's' end ||
        ' logged today · daily target ' || round(coalesce(t.calls, 900) / 26.0)
      from ppl p join dd on dd.emp = p.id left join cl on cl.emp = p.id left join hrms_targets t on t.emp = p.id
      where p.role = 'sales' and now() - dd.in_at > interval '2 hours'
        and coalesce(cl.n, 0) < 0.5 * round(coalesce(t.calls, 900) / 26.0) * least(1, extract(epoch from now() - dd.in_at) / (8 * 3600))
      union all
      select p.id, p.name, 'tracker', 3, 'No tracker today (laptop extension or phone app)'
      from ppl p join dd on dd.emp = p.id left join tb on tb.emp = p.id
      where tb.n is null and now() - dd.in_at > interval '30 minutes'
      union all
      select p.id, p.name, 'auto_out', 3, 'Did not check out on ' || to_char(d2.day, 'Dy DD Mon') || ' · closed at ' ||
        to_char(d2.out_at at time zone 'Asia/Kolkata', 'FMHH12:MI am')
      from ppl p join hrms_days d2 on d2.emp = p.id and d2.day = pd and d2.auto_out)
  select coalesce(json_agg(json_build_object('emp', emp, 'name', name, 'kind', kind, 'sev', sev, 'text', txt) order by sev, name), '[]'::json)
    into out from rows;
  return out;
end $$;

-- targets: HR can set them too; one form sets the same monthly target for the whole sales team
create or replace function public.hrms_set_target(p_token uuid, p_emp text, p_calls int, p_talk int, p_conv int, p_rev numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if not (e.role in ('admin','hr') or (e.role = 'manager' and exists (select 1 from hrms_employees where id = p_emp and mgr = e.id))) then
    raise exception 'You cannot set this target'; end if;
  if least(p_calls, p_talk, p_conv) < 0 or p_rev < 0 then raise exception 'Targets cannot be negative'; end if;
  insert into hrms_targets(emp, calls, talk, conv, rev) values (p_emp, p_calls, p_talk, p_conv, p_rev)
  on conflict (emp) do update set calls = excluded.calls, talk = excluded.talk, conv = excluded.conv, rev = excluded.rev;
  perform hrms_note(p_emp, e.name || ' set your ' || to_char(hrms_today(), 'FMMonth') || ' target: ' || p_calls || ' calls, ' || p_conv ||
                    ' bookings, ' || hrms_fmt_inr(p_rev) || ' revenue.', 'sales');
end $$;

create or replace function public.hrms_set_team_target(p_token uuid, p_calls int, p_talk int, p_conv int, p_rev numeric) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); n int := 0; x record;
begin
  if e.role not in ('admin','hr','manager') then raise exception 'You cannot set targets'; end if;
  if least(p_calls, p_talk, p_conv) < 0 or p_rev < 0 then raise exception 'Targets cannot be negative'; end if;
  for x in select id from hrms_employees where active and role = 'sales' and id in (select hrms_scope(e)) loop
    insert into hrms_targets(emp, calls, talk, conv, rev) values (x.id, p_calls, p_talk, p_conv, p_rev)
    on conflict (emp) do update set calls = excluded.calls, talk = excluded.talk, conv = excluded.conv, rev = excluded.rev;
    perform hrms_note(x.id, e.name || ' set the team''s ' || to_char(hrms_today(), 'FMMonth') || ' target for each executive: ' || p_calls || ' calls, ' ||
      p_conv || ' bookings, ' || hrms_fmt_inr(p_rev) || ' revenue.', 'sales');
    n := n + 1;
  end loop;
  return n;
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_regulars()','hrms_hr_sweep()','hrms_autoclose(text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_login(text,text)','hrms_beat(uuid,timestamptz)','hrms_log_call(uuid,text,text,text,integer,numeric,text)',
      'hrms_alerts(uuid)','hrms_set_target(uuid,text,integer,integer,integer,numeric)','hrms_set_team_target(uuid,integer,integer,integer,numeric)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
-- ---------- Dec 8: employee-wise roster (weekly off with effective dates and history) ----------
create table if not exists public.hrms_roster (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  eff_from date not null,
  off smallint[] not null,
  note text not null default '',
  src text not null default 'admin' check (src in ('initial','admin','request','auto')),
  by_emp text,
  at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancelled_by text);
create index if not exists hrms_roster_emp_idx on public.hrms_roster(emp, eff_from);
alter table public.hrms_roster enable row level security;
revoke all on public.hrms_roster from anon, authenticated;

create table if not exists public.hrms_roster_req (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  eff_from date not null,
  until date,
  off smallint[] not null,
  reason text not null default '',
  st text not null default 'pending' check (st in ('pending','approved','rejected','withdrawn')),
  at timestamptz not null default now(),
  by_emp text,
  decided_at timestamptz,
  reply text not null default '');
alter table public.hrms_roster_req enable row level security;
revoke all on public.hrms_roster_req from anon, authenticated;

-- everyone's weekly off as it is today becomes the first roster record (applies to all earlier dates)
insert into public.hrms_roster(emp, eff_from, off, note, src)
select x.id, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial'
  from public.hrms_employees x where not exists (select 1 from public.hrms_roster r where r.emp = x.id);

-- the weekly off pattern that applies to one person on one date: the latest record effective on or before it
create or replace function public.hrms_off_on(p_emp text, p_day date) returns smallint[]
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select r.off from hrms_roster r where r.emp = p_emp and r.eff_from <= p_day and r.cancelled_at is null order by r.eff_from desc, r.id desc limit 1),
    (select weekly_off from hrms_employees where id = p_emp), '{0}') $$;

create or replace function public.hrms_is_off(p_emp text, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select extract(dow from p_day)::smallint = any (hrms_off_on(p_emp, p_day)) $$;

-- leave day counts follow the roster in force on each date
create or replace function public.hrms_emp_workdays(p_emp text, a date, b date) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from generate_series(a, b, interval '1 day') g where not hrms_is_off(p_emp, g::date) $$;

create or replace function public.hrms_days_txt(d smallint[]) returns text
language sql immutable set search_path = public as $$
  select coalesce(string_agg((array['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'])[x + 1], ', ' order by (x + 6) % 7), 'no weekly off')
    from unnest(d) x $$;

-- core: record a weekly off change for one person (never edits or deletes earlier records)
create or replace function public.hrms_roster_apply(p_by text, p_emp text, p_from date, p_days int[], p_until date, p_note text, p_src text)
returns bigint language plpgsql security definer set search_path = public as $$
declare d smallint[]; back smallint[]; rid bigint; td date := hrms_today(); first_rec boolean; x public.hrms_employees; paid text; txt text;
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_from is null then raise exception 'Choose the date the change starts'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
  select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
  if cardinality(d) > 6 then raise exception 'Leave at least one working day'; end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if p_until is not null and p_until > p_from + 366 then raise exception 'A temporary change can last at most a year'; end if;
  first_rec := not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null);
  if first_rec and exists (select 1 from hrms_days where emp = p_emp) then
    -- someone with history but no roster yet: keep their current weekly off for all earlier dates
    insert into hrms_roster(emp, eff_from, off, note, src) values (p_emp, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial');
    first_rec := false;
  end if;
  if first_rec then
    p_from := date '2000-01-01'; p_until := null;
  else
    if p_from < (date_trunc('month', td) - interval '1 month')::date then
      raise exception 'A roster change can start at most one month back (from %)', to_char((date_trunc('month', td) - interval '1 month')::date, 'DD Mon YYYY'); end if;
    select min(ym) into paid from hrms_payouts where emp = p_emp and ym >= to_char(p_from, 'YYYY-MM');
    if paid is not null then
      raise exception '%''s salary for % is already paid, so the roster for that month cannot change. Choose a date after it.',
        x.name, to_char(to_date(paid || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY'); end if;
    if p_until is null and hrms_off_on(p_emp, p_from) is not distinct from d
       and not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null and eff_from > p_from) then
      return null; end if;
  end if;
  if p_until is not null then back := hrms_off_on(p_emp, p_until + 1); end if;
  insert into hrms_roster(emp, eff_from, off, note, src, by_emp) values (p_emp, p_from, d, left(coalesce(p_note, ''), 200), case when first_rec then 'initial' else p_src end, p_by)
    returning id into rid;
  if p_until is not null then
    insert into hrms_roster(emp, eff_from, off, note, src, by_emp, at)
    values (p_emp, p_until + 1, back, 'Back to the usual weekly off after the change ending ' || to_char(p_until, 'DD Mon'), 'auto', p_by,
            (select at from hrms_roster where id = rid));
  end if;
  update hrms_employees set weekly_off = hrms_off_on(p_emp, td) where id = p_emp;
  txt := hrms_days_txt(d);
  if not first_rec and p_by is distinct from p_emp then
    perform hrms_note(p_emp, 'Your weekly off ' || case when p_from <= td then 'is now ' else 'from ' || to_char(p_from, 'Dy DD Mon') || ' will be ' end || txt ||
      case when p_until is not null then ' until ' || to_char(p_until, 'Dy DD Mon') || ', then ' || hrms_days_txt(back) else '' end || '. See Roster.', 'roster');
  end if;
  return rid;
end $$;

create or replace function public.hrms_set_roster(p_token uuid, p_emp text, p_from date, p_days int[], p_until date default null, p_note text default '')
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  return hrms_roster_apply(e.id, p_emp, p_from, p_days, p_until, p_note, 'admin');
end $$;

-- the old Team form: the change starts today
create or replace function public.hrms_set_weekly_off(p_token uuid, p_emp text, p_days int[]) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can set weekly off'; end if;
  perform hrms_roster_apply(e.id, p_emp, hrms_today(), p_days, null, 'Set in Team', 'admin');
end $$;

-- a scheduled (future) change can be cancelled; the record stays, marked cancelled
create or replace function public.hrms_cancel_roster(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); r public.hrms_roster;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  select * into r from hrms_roster where id = p_id and cancelled_at is null;
  if r.id is null then raise exception 'Roster record not found'; end if;
  if r.eff_from <= hrms_today() or r.src = 'initial' then raise exception 'Only a change that has not started yet can be cancelled. To change it, add a new roster change.'; end if;
  update hrms_roster set cancelled_at = now(), cancelled_by = e.id
   where (id = r.id or (emp = r.emp and src = 'auto' and at = r.at and eff_from > hrms_today())) and cancelled_at is null;
  if r.emp <> e.id then
    perform hrms_note(r.emp, e.name || ' cancelled the weekly off change planned from ' || to_char(r.eff_from, 'Dy DD Mon') || '.', 'roster');
  end if;
end $$;

-- employees ask; Admin or HR approves
create or replace function public.hrms_request_roster(p_token uuid, p_from date, p_days int[], p_until date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[];
begin
  if p_from is null or p_from < hrms_today() then raise exception 'The change must start today or later'; end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
  select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
  if cardinality(d) = 0 or cardinality(d) > 6 then raise exception 'Choose your weekly off day(s)'; end if;
  if exists (select 1 from hrms_roster_req where emp = e.id and st = 'pending') then raise exception 'You already have a request waiting. Withdraw it first to send a new one.'; end if;
  insert into hrms_roster_req(emp, eff_from, until, off, reason) values (e.id, p_from, p_until, d, left(trim(p_reason), 200));
  perform hrms_note(x.id, e.name || ' asked to change weekly off to ' || hrms_days_txt(d) || ' from ' || to_char(p_from, 'Dy DD Mon') ||
    case when p_until is not null then ' until ' || to_char(p_until, 'Dy DD Mon') else '' end || '. Approve or reject it in Roster.', 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

create or replace function public.hrms_withdraw_roster_req(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  update hrms_roster_req set st = 'withdrawn', decided_at = now() where id = p_id and emp = e.id and st = 'pending';
  if not found then raise exception 'Request not found'; end if;
end $$;

create or replace function public.hrms_decide_roster(p_token uuid, p_id bigint, p_ok boolean, p_reply text default '') returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); q public.hrms_roster_req;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can approve roster changes'; end if;
  select * into q from hrms_roster_req where id = p_id and st = 'pending' for update;
  if q.id is null then raise exception 'Request not found or already decided'; end if;
  if q.emp = e.id and e.role <> 'admin' then raise exception 'Someone else must approve your own request'; end if;
  if p_ok then
    perform hrms_roster_apply(e.id, q.emp, greatest(q.eff_from, hrms_today()), q.off, q.until, 'Approved request: ' || q.reason, 'request');
  end if;
  update hrms_roster_req set st = case when p_ok then 'approved' else 'rejected' end, by_emp = e.id, decided_at = now(), reply = left(coalesce(p_reply, ''), 200)
   where id = q.id;
  perform hrms_note(q.emp, e.name || case when p_ok then ' approved' else ' rejected' end || ' your weekly off change to ' || hrms_days_txt(q.off) ||
    ' from ' || to_char(q.eff_from, 'Dy DD Mon') || case when coalesce(p_reply, '') <> '' then ': ' || p_reply else '' end || '.', 'roster');
end $$;

-- roster records and requests the person may see (Admin/HR: everyone; manager: their team; others: themselves)
create or replace function public.hrms_roster_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return json_build_object(
    'roster', (select coalesce(json_agg(json_build_object('id', r.id, 'emp', r.emp, 'from', r.eff_from, 'off', r.off, 'note', r.note, 'src', r.src,
        'by', r.by_emp, 'at', r.at, 'cancelled', r.cancelled_at, 'cby', r.cancelled_by) order by r.emp, r.eff_from, r.id), '[]')
        from hrms_roster r where r.emp in (select hrms_scope(e))),
    'requests', (select coalesce(json_agg(json_build_object('id', q.id, 'emp', q.emp, 'from', q.eff_from, 'until', q.until, 'off', q.off, 'reason', q.reason,
        'st', q.st, 'at', q.at, 'by', q.by_emp, 'decided', q.decided_at, 'reply', q.reply) order by q.at desc), '[]')
        from hrms_roster_req q where q.emp = e.id or (e.role in ('admin','hr') and q.emp in (select hrms_scope(e)))));
end $$;

-- alerts and the daily HR note follow each person's own weekly off (not Sunday for everyone)
create or replace function public.hrms_hr_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare td date := hrms_today(); late int; mins int; names text;
begin
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  if mins < late + 30 or mins > 20 * 60 then return; end if;
  if exists (select 1 from hrms_flags where day = td and kind = 'not_in') then return; end if;
  insert into hrms_flags(day, kind) values (td, 'not_in') on conflict do nothing;
  if not found then return; end if;
  select string_agg(x.name, ', ' order by x.name) into names from hrms_employees x
   where x.id in (select hrms_regulars()) and not hrms_is_off(x.id, td)
     and not exists (select 1 from hrms_days d where d.emp = x.id and d.day = td)
     and not exists (select 1 from hrms_leaves l where l.emp = x.id and l.st = 'approved' and td between l.from_d and l.to_d);
  if names is null then return; end if;
  perform hrms_note(a.id, 'Not checked in by ' || to_char(time '00:00' + (late + 30) * interval '1 minute', 'FMHH12:MI am') || ': ' || names ||
    '. See Dashboard → Needs attention.', 'dash')
    from hrms_employees a where a.active and a.role in ('admin','hr');
end $$;

create or replace function public.hrms_alerts(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); late int; mins int; pd date; out json;
begin
  if e.role not in ('admin','hr','manager') then raise exception 'Only HR, Admin or a manager can see this'; end if;
  select late_after into late from hrms_settings where id = 1;
  mins := extract(hour from now() at time zone 'Asia/Kolkata') * 60 + extract(minute from now() at time zone 'Asia/Kolkata');
  select max(day) into pd from hrms_days where day < td;
  with ppl as (select x.* from hrms_employees x where x.id in (select hrms_scope(e)) and x.id in (select hrms_regulars())),
    dd as (select * from hrms_days where day = td),
    lv as (select distinct emp from hrms_leaves where st = 'approved' and td between from_d and to_d),
    tb as (select emp, max(at) last_at, count(*) n from hrms_tabs where day = td group by emp),
    sg as (select distinct on (emp) emp, kind, start_at from hrms_segments where day = td and end_at is null order by emp, start_at desc),
    cl as (select emp, count(*) n from hrms_calls where day = td group by emp),
    rows as (
      select p.id emp, p.name, 'not_in' kind, 1 sev,
        'Not checked in' || case when (p.last_login at time zone 'Asia/Kolkata')::date = td
          then ' · signed in at ' || to_char(p.last_login at time zone 'Asia/Kolkata', 'FMHH12:MI am') || ' but did not tap Check in' else '' end txt
      from ppl p where not hrms_is_off(p.id, td) and mins >= late
        and not exists (select 1 from dd where dd.emp = p.id) and not exists (select 1 from lv where lv.emp = p.id)
      union all
      select p.id, p.name, 'away', 1, 'Checked in, but FCS - SEVA closed for ' || floor(extract(epoch from now() - dd.last_seen) / 60) ||
        ' min and no tracker running'
      from ppl p join dd on dd.emp = p.id left join tb on tb.emp = p.id
      where dd.out_at is null and dd.last_seen < now() - interval '20 minutes' and coalesce(tb.last_at, '-infinity') < now() - interval '20 minutes'
      union all
      select p.id, p.name, 'idle', 2, 'Idle for ' || floor(extract(epoch from now() - sg.start_at) / 60) || ' min'
      from ppl p join dd on dd.emp = p.id join sg on sg.emp = p.id left join tb on tb.emp = p.id
      where dd.out_at is null and sg.kind = 'idle' and sg.start_at < now() - interval '20 minutes'
        and (dd.last_seen >= now() - interval '20 minutes' or tb.last_at >= now() - interval '20 minutes')
      union all
      select p.id, p.name, 'break', 2, 'On break for ' || floor(extract(epoch from now() - sg.start_at) / 60) || ' min'
      from ppl p join dd on dd.emp = p.id join sg on sg.emp = p.id
      where dd.out_at is null and sg.kind = 'break' and sg.start_at < now() - interval '45 minutes'
      union all
      select p.id, p.name, 'calls', 2, 'Only ' || coalesce(cl.n, 0) || ' call' || case when coalesce(cl.n, 0) = 1 then '' else 's' end ||
        ' logged today · daily target ' || round(coalesce(t.calls, 900) / 26.0)
      from ppl p join dd on dd.emp = p.id left join cl on cl.emp = p.id left join hrms_targets t on t.emp = p.id
      where p.role = 'sales' and now() - dd.in_at > interval '2 hours'
        and coalesce(cl.n, 0) < 0.5 * round(coalesce(t.calls, 900) / 26.0) * least(1, extract(epoch from now() - dd.in_at) / (8 * 3600))
      union all
      select p.id, p.name, 'tracker', 3, 'No tracker today (laptop extension or phone app)'
      from ppl p join dd on dd.emp = p.id left join tb on tb.emp = p.id
      where tb.n is null and now() - dd.in_at > interval '30 minutes'
      union all
      select p.id, p.name, 'auto_out', 3, 'Did not check out on ' || to_char(d2.day, 'Dy DD Mon') || ' · closed at ' ||
        to_char(d2.out_at at time zone 'Asia/Kolkata', 'FMHH12:MI am')
      from ppl p join hrms_days d2 on d2.emp = p.id and d2.day = pd and d2.auto_out)
  select coalesce(json_agg(json_build_object('emp', emp, 'name', name, 'kind', kind, 'sev', sev, 'text', txt) order by sev, name), '[]'::json)
    into out from rows;
  return out;
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_roster_apply(text,text,date,integer[],date,text,text)','hrms_off_on(text,date)','hrms_is_off(text,date)','hrms_days_txt(smallint[])'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_set_roster(uuid,text,date,integer[],date,text)','hrms_set_weekly_off(uuid,text,integer[])','hrms_cancel_roster(uuid,bigint)',
      'hrms_request_roster(uuid,date,integer[],date,text)','hrms_withdraw_roster_req(uuid,bigint)','hrms_decide_roster(uuid,bigint,boolean,text)',
      'hrms_roster_data(uuid)','hrms_alerts(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
-- ---------- Dec 8 (2): rotational roster (weekly off that changes week by week in a repeating cycle) ----------
alter table public.hrms_roster add column if not exists weeks jsonb;   -- null = fixed; else [[2],[3],[4]]: week 1, week 2, ... repeating
alter table public.hrms_roster add column if not exists anchor date;   -- the week the cycle counts from (default: eff_from)

-- the record in force on a date
create or replace function public.hrms_roster_at(p_emp text, p_day date) returns public.hrms_roster
language sql stable security definer set search_path = public as $$
  select r.* from hrms_roster r where r.emp = p_emp and r.eff_from <= p_day and r.cancelled_at is null order by r.eff_from desc, r.id desc limit 1 $$;

create or replace function public.hrms_off_on(p_emp text, p_day date) returns smallint[]
language plpgsql stable security definer set search_path = public as $$
declare r public.hrms_roster := hrms_roster_at(p_emp, p_day); n int; i int;
begin
  if r.id is null then return coalesce((select weekly_off from hrms_employees where id = p_emp), '{0}'); end if;
  if r.weeks is null or jsonb_array_length(r.weeks) = 0 then return r.off; end if;
  n := jsonb_array_length(r.weeks);
  i := (((date_trunc('week', p_day)::date - date_trunc('week', coalesce(r.anchor, r.eff_from))::date) / 7) % n + n) % n;
  return (select coalesce(array_agg(v::smallint order by v::smallint), '{}') from jsonb_array_elements_text(r.weeks -> i) v);
end $$;

create or replace function public.hrms_roster_txt(r public.hrms_roster) returns text
language sql stable set search_path = public as $$
  select case when r.weeks is null then hrms_days_txt(r.off)
    else 'rotating weekly: ' || (select string_agg(hrms_days_txt((select coalesce(array_agg(v::smallint), '{}') from jsonb_array_elements_text(w) v)), ' → ' order by o)
                                   from jsonb_array_elements(r.weeks) with ordinality t(w, o)) end $$;

-- core with an optional rotation (p_weeks); the older 7-argument version calls this one
create or replace function public.hrms_roster_apply_w(p_by text, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_note text, p_src text)
returns bigint language plpgsql security definer set search_path = public as $$
declare d smallint[]; rid bigint; td date := hrms_today(); first_rec boolean; x public.hrms_employees; paid text; cur public.hrms_roster; back public.hrms_roster;
  w jsonb; wk jsonb; nw int; txt text;
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_from is null then raise exception 'Choose the date the change starts'; end if;
  if p_weeks is not null and jsonb_typeof(p_weeks) = 'array' and jsonb_array_length(p_weeks) > 0 then
    nw := jsonb_array_length(p_weeks);
    if nw < 2 or nw > 6 then raise exception 'A rotation needs 2 to 6 weeks'; end if;
    w := '[]'::jsonb;
    for wk in select value from jsonb_array_elements(p_weeks) loop
      if jsonb_typeof(wk) <> 'array' then raise exception 'Unknown rotation'; end if;
      if exists (select 1 from jsonb_array_elements_text(wk) v where v !~ '^[0-6]$') then raise exception 'Unknown day'; end if;
      if (select count(distinct v) from jsonb_array_elements_text(wk) v) > 6 then raise exception 'Leave at least one working day each week'; end if;
      w := w || jsonb_build_array((select coalesce(jsonb_agg(distinct v::int), '[]'::jsonb) from jsonb_array_elements_text(wk) v));
    end loop;
    select coalesce(array_agg(v::smallint order by v::smallint), '{}') into d from jsonb_array_elements_text(w -> 0) v;
  else
    w := null;
    if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
    select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
    if cardinality(d) > 6 then raise exception 'Leave at least one working day'; end if;
  end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if p_until is not null and p_until > p_from + 366 then raise exception 'A temporary change can last at most a year'; end if;
  first_rec := not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null);
  if first_rec and exists (select 1 from hrms_days where emp = p_emp) then
    insert into hrms_roster(emp, eff_from, off, note, src) values (p_emp, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial');
    first_rec := false;
  end if;
  if first_rec then
    p_from := date '2000-01-01'; p_until := null;
  else
    if p_from < (date_trunc('month', td) - interval '1 month')::date then
      raise exception 'A roster change can start at most one month back (from %)', to_char((date_trunc('month', td) - interval '1 month')::date, 'DD Mon YYYY'); end if;
    select min(ym) into paid from hrms_payouts where emp = p_emp and ym >= to_char(p_from, 'YYYY-MM');
    if paid is not null then
      raise exception '%''s salary for % is already paid, so the roster for that month cannot change. Choose a date after it.',
        x.name, to_char(to_date(paid || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY'); end if;
    cur := hrms_roster_at(p_emp, p_from);
    if p_until is null and w is null and cur.weeks is null and cur.off is not distinct from d
       and not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null and eff_from > p_from) then
      return null; end if;
  end if;
  if p_until is not null then back := hrms_roster_at(p_emp, p_until + 1); end if;
  insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp)
  values (p_emp, p_from, d, w, case when w is not null then p_from end, left(coalesce(p_note, ''), 200), case when first_rec then 'initial' else p_src end, p_by)
    returning id into rid;
  if p_until is not null then
    insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp, at)
    values (p_emp, p_until + 1, coalesce(back.off, x.weekly_off), back.weeks, case when back.weeks is not null then coalesce(back.anchor, back.eff_from) end,
            'Back to the usual weekly off after the change ending ' || to_char(p_until, 'DD Mon'), 'auto', p_by, (select at from hrms_roster where id = rid));
  end if;
  update hrms_employees set weekly_off = hrms_off_on(p_emp, td) where id = p_emp;
  txt := hrms_roster_txt((select r from hrms_roster r where id = rid));
  if not first_rec and p_by is distinct from p_emp then
    perform hrms_note(p_emp, 'Your weekly off ' || case when p_from <= td then 'is now ' else 'from ' || to_char(p_from, 'Dy DD Mon') || ' will be ' end || txt ||
      case when p_until is not null then ' until ' || to_char(p_until, 'Dy DD Mon') || ', then ' ||
        case when back.id is null then hrms_days_txt(x.weekly_off) else hrms_roster_txt(back) end else '' end || '. See Roster & Weekly Off.', 'roster');
  end if;
  return rid;
end $$;

create or replace function public.hrms_roster_apply(p_by text, p_emp text, p_from date, p_days int[], p_until date, p_note text, p_src text)
returns bigint language sql security definer set search_path = public as $$
  select hrms_roster_apply_w(p_by, p_emp, p_from, p_days, null, p_until, p_note, p_src) $$;

-- Admin/HR: fixed (p_weeks null) or rotational (p_weeks = [[..],[..],...])
create or replace function public.hrms_save_roster(p_token uuid, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_note text)
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  return hrms_roster_apply_w(e.id, p_emp, p_from, p_days, p_weeks, p_until, p_note, 'admin');
end $$;

create or replace function public.hrms_roster_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return json_build_object(
    'roster', (select coalesce(json_agg(json_build_object('id', r.id, 'emp', r.emp, 'from', r.eff_from, 'off', r.off, 'weeks', r.weeks, 'anchor', r.anchor,
        'note', r.note, 'src', r.src, 'by', r.by_emp, 'at', r.at, 'cancelled', r.cancelled_at, 'cby', r.cancelled_by) order by r.emp, r.eff_from, r.id), '[]')
        from hrms_roster r where r.emp in (select hrms_scope(e))),
    'requests', (select coalesce(json_agg(json_build_object('id', q.id, 'emp', q.emp, 'from', q.eff_from, 'until', q.until, 'off', q.off, 'reason', q.reason,
        'st', q.st, 'at', q.at, 'by', q.by_emp, 'decided', q.decided_at, 'reply', q.reply) order by q.at desc), '[]')
        from hrms_roster_req q where q.emp = e.id or (e.role in ('admin','hr') and q.emp in (select hrms_scope(e)))));
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_roster_at(text,date)','hrms_roster_apply_w(text,text,date,integer[],jsonb,date,text,text)','hrms_off_on(text,date)',
      'hrms_roster_txt(hrms_roster)','hrms_roster_apply(text,text,date,integer[],date,text,text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_save_roster(uuid,text,date,integer[],jsonb,date,text)','hrms_roster_data(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
-- ---------- Dec 8 (3): optional notification, clearer rotation text ----------
-- "Rotational – Week 1: Saturday, Week 2: Sunday" (consecutive equal weeks are one step: "switches every 2 weeks")
create or replace function public.hrms_roster_txt(r public.hrms_roster) returns text
language plpgsql stable set search_path = public as $$
declare pats text[] := '{}'; cnts int[] := '{}'; w jsonb; t text; i int; same boolean := true; out text := '';
begin
  if r.weeks is null or jsonb_array_length(r.weeks) = 0 then return hrms_days_txt(r.off); end if;
  for w in select value from jsonb_array_elements(r.weeks) loop
    t := hrms_days_txt((select coalesce(array_agg(v::smallint), '{}') from jsonb_array_elements_text(w) v));
    if cardinality(pats) > 0 and pats[cardinality(pats)] = t then cnts[cardinality(cnts)] := cnts[cardinality(cnts)] + 1;
    else pats := pats || t; cnts := cnts || 1; end if;
  end loop;
  for i in 1 .. cardinality(pats) loop
    out := out || case when i > 1 then ', ' else '' end || 'Week ' || i || ': ' || pats[i];
    if cnts[i] <> cnts[1] then same := false; end if;
  end loop;
  return 'rotational – ' || out || case when same and cnts[1] > 1 then ' (switching every ' || cnts[1] || ' weeks)' else '' end;
end $$;
revoke all on function public.hrms_roster_txt(public.hrms_roster) from public, anon, authenticated;

-- notifications from roster changes can be switched off for one save (Admin unticks "Notify employee")
create or replace function public.hrms_roster_note(p_to text, p_msg text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('hrms.quiet', true), '') = '1' then return; end if;
  perform hrms_note(p_to, p_msg, 'roster');
end $$;
revoke all on function public.hrms_roster_note(text, text) from public, anon, authenticated;

create or replace function public.hrms_roster_apply_w(p_by text, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_note text, p_src text)
returns bigint language plpgsql security definer set search_path = public as $$
declare d smallint[]; rid bigint; td date := hrms_today(); first_rec boolean; x public.hrms_employees; paid text; cur public.hrms_roster; back public.hrms_roster;
  w jsonb; wk jsonb; nw int; txt text;
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_from is null then raise exception 'Choose the date the change starts'; end if;
  if p_weeks is not null and jsonb_typeof(p_weeks) = 'array' and jsonb_array_length(p_weeks) > 0 then
    nw := jsonb_array_length(p_weeks);
    if nw < 2 or nw > 6 then raise exception 'A rotation needs 2 to 6 weeks'; end if;
    w := '[]'::jsonb;
    for wk in select value from jsonb_array_elements(p_weeks) loop
      if jsonb_typeof(wk) <> 'array' then raise exception 'Unknown rotation'; end if;
      if exists (select 1 from jsonb_array_elements_text(wk) v where v !~ '^[0-6]$') then raise exception 'Unknown day'; end if;
      if (select count(distinct v) from jsonb_array_elements_text(wk) v) > 6 then raise exception 'Leave at least one working day each week'; end if;
      w := w || jsonb_build_array((select coalesce(jsonb_agg(distinct v::int), '[]'::jsonb) from jsonb_array_elements_text(wk) v));
    end loop;
    select coalesce(array_agg(v::smallint order by v::smallint), '{}') into d from jsonb_array_elements_text(w -> 0) v;
  else
    w := null;
    if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
    select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
    if cardinality(d) > 6 then raise exception 'Leave at least one working day'; end if;
  end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if p_until is not null and p_until > p_from + 366 then raise exception 'A temporary change can last at most a year'; end if;
  first_rec := not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null);
  if first_rec and exists (select 1 from hrms_days where emp = p_emp) then
    insert into hrms_roster(emp, eff_from, off, note, src) values (p_emp, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial');
    first_rec := false;
  end if;
  if first_rec then
    p_from := date '2000-01-01'; p_until := null;
  else
    if p_from < (date_trunc('month', td) - interval '1 month')::date then
      raise exception 'A roster change can start at most one month back (from %)', to_char((date_trunc('month', td) - interval '1 month')::date, 'DD Mon YYYY'); end if;
    select min(ym) into paid from hrms_payouts where emp = p_emp and ym >= to_char(p_from, 'YYYY-MM');
    if paid is not null then
      raise exception '%''s salary for % is already paid, so the roster for that month cannot change. Choose a date after it.',
        x.name, to_char(to_date(paid || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY'); end if;
    cur := hrms_roster_at(p_emp, p_from);
    if p_until is null and w is null and cur.weeks is null and cur.off is not distinct from d
       and not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null and eff_from > p_from) then
      return null; end if;
  end if;
  if p_until is not null then back := hrms_roster_at(p_emp, p_until + 1); end if;
  insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp)
  values (p_emp, p_from, d, w, case when w is not null then p_from end, left(coalesce(p_note, ''), 200), case when first_rec then 'initial' else p_src end, p_by)
    returning id into rid;
  if p_until is not null then
    insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp, at)
    values (p_emp, p_until + 1, coalesce(back.off, x.weekly_off), back.weeks, case when back.weeks is not null then coalesce(back.anchor, back.eff_from) end,
            'Back to the usual weekly off after the change ending ' || to_char(p_until, 'DD Mon'), 'auto', p_by, (select at from hrms_roster where id = rid));
  end if;
  update hrms_employees set weekly_off = hrms_off_on(p_emp, td) where id = p_emp;
  txt := hrms_roster_txt((select r from hrms_roster r where id = rid));
  if not first_rec and p_by is distinct from p_emp then
    perform hrms_roster_note(p_emp, coalesce((select name from hrms_employees where id = p_by), 'Admin') || ' changed your weekly off. ' ||
      case when p_from <= td then 'From ' || to_char(p_from, 'Dy DD Mon') || ': ' else 'From ' || to_char(p_from, 'Dy DD Mon') || ': ' end || txt ||
      case when p_until is not null then '. Until ' || to_char(p_until, 'Dy DD Mon') || ', then back to ' ||
        case when back.id is null then hrms_days_txt(x.weekly_off) else hrms_roster_txt(back) end else '' end || '. See Roster & Weekly Off.');
  end if;
  return rid;
end $$;

create or replace function public.hrms_save_roster(p_token uuid, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_note text, p_notify boolean)
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  perform set_config('hrms.quiet', case when coalesce(p_notify, true) then '0' else '1' end, true);
  return hrms_roster_apply_w(e.id, p_emp, p_from, p_days, p_weeks, p_until, p_note, 'admin');
end $$;
revoke all on function public.hrms_save_roster(uuid,text,date,integer[],jsonb,date,text,boolean) from public;
grant execute on function public.hrms_save_roster(uuid,text,date,integer[],jsonb,date,text,boolean) to anon, authenticated;
revoke all on function public.hrms_roster_apply_w(text,text,date,integer[],jsonb,date,text,text) from public, anon, authenticated;
-- ---------- Dec 9: Admin past-date corrections (attendance on a date, or the roster of a date) ----------
-- One row per corrected date. Check-in/out records in hrms_days are never changed: a correction is an overlay.
create table if not exists public.hrms_fixes (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  day date not null,
  kind text not null check (kind in ('worked_off','present','half','absent','roster_off','roster_work')),
  sched text not null,                         -- what the roster said for that date when corrected: 'off' or 'work'
  orig jsonb,                                  -- recorded check-in/out for that date when corrected (null = none)
  portion numeric not null default 1,          -- worked on weekly off: 1 full day, 0.5 half day
  comp text not null default 'none' check (comp in ('none','comp_off','overtime')),
  mult numeric not null default 1,             -- overtime: multiple of one day's pay
  in_t time, out_t time,                       -- optional actual times given by Admin
  pay_ym text,                                 -- salary month that carries the overtime
  reason text not null,
  by_emp text not null,
  at timestamptz not null default now(),
  rev_at timestamptz, rev_by text, rev_reason text);
create index if not exists hrms_fixes_emp_day on public.hrms_fixes(emp, day);
alter table public.hrms_fixes enable row level security;
revoke all on public.hrms_fixes from anon, authenticated;

-- historical roster corrections are marked on the roster record itself
alter table public.hrms_roster add column if not exists corr boolean not null default false;

-- comp off can be taken as leave
alter table public.hrms_leaves drop constraint if exists hrms_leaves_type_check;
alter table public.hrms_leaves add constraint hrms_leaves_type_check2 check (type in ('Casual','Sick','Earned','Comp off'));

-- a date-level roster correction wins over the roster pattern
create or replace function public.hrms_is_off(p_emp text, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select f.kind = 'roster_off' from hrms_fixes f where f.emp = p_emp and f.day = p_day and f.kind in ('roster_off','roster_work') and f.rev_at is null order by f.id desc limit 1),
    extract(dow from p_day)::smallint = any (hrms_off_on(p_emp, p_day))) $$;

-- comp off days earned (active corrections) minus comp off leave taken or requested
create or replace function public.hrms_comp_left(p_emp text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(portion) from hrms_fixes where emp = p_emp and comp = 'comp_off' and rev_at is null), 0)
       - coalesce((select sum(hrms_emp_workdays(emp, from_d, to_d)) from hrms_leaves where emp = p_emp and type = 'Comp off' and st in ('approved','pending')), 0) $$;

-- for the correction screen: each date of a range with the original schedule, recorded attendance, leave and corrections
create or replace function public.hrms_fix_context(p_token uuid, p_emp text, p_from date, p_to date) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can see this'; end if;
  if p_to - p_from > 62 then raise exception 'Choose at most two months'; end if;
  return json_build_object('comp_left', hrms_comp_left(p_emp), 'days', (select coalesce(json_agg(json_build_object(
      'day', g::date,
      'sched', case when extract(dow from g)::smallint = any (hrms_off_on(p_emp, g::date)) then 'off' else 'work' end,
      'is_off', hrms_is_off(p_emp, g::date),
      'in', d.in_at, 'out', d.out_at, 'auto_out', d.auto_out,
      'leave', (select l.type from hrms_leaves l where l.emp = p_emp and l.st = 'approved' and g::date between l.from_d and l.to_d limit 1),
      'paid', exists (select 1 from hrms_payouts p where p.emp = p_emp and p.ym = to_char(g, 'YYYY-MM')),
      'fixes', (select coalesce(json_agg(json_build_object('id', f.id, 'kind', f.kind, 'comp', f.comp, 'portion', f.portion) order by f.id), '[]')
                  from hrms_fixes f where f.emp = p_emp and f.day = g::date and f.rev_at is null)) order by g), '[]')
    from generate_series(p_from, p_to, interval '1 day') g
    left join hrms_days d on d.emp = p_emp and d.day = g::date));
end $$;

create or replace function public.hrms_num(n numeric) returns text
language sql immutable as $$ select case when n = trunc(n) then trunc(n)::bigint::text else to_char(n, 'FM999990.0') end $$;

-- Admin only: correct one or more past dates
create or replace function public.hrms_save_fix(p_token uuid, p_emp text, p_days date[], p_kind text, p_portion numeric, p_comp text,
                                                p_in time, p_out time, p_reason text) returns json
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); x public.hrms_employees; td date := hrms_today(); dd date; sched text; offnow boolean;
  o jsonb; v_ym text; n int := 0; fid bigint; ids bigint[] := '{}'; is_roster boolean; lv text; comp_days numeric := 0; ot_days numeric := 0;
  list text := ''; pays text[] := '{}';
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_kind not in ('worked_off','present','half','absent','roster_off','roster_work') then raise exception 'Unknown correction'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the correction'; end if;
  if p_days is null or cardinality(p_days) = 0 then raise exception 'Choose at least one date'; end if;
  if cardinality(p_days) > 62 then raise exception 'Correct at most 62 dates at a time'; end if;
  is_roster := p_kind in ('roster_off','roster_work');
  if p_kind <> 'worked_off' then p_comp := 'none'; p_portion := 1; end if;
  if p_kind = 'worked_off' then
    if p_portion not in (0.5, 1) then raise exception 'Choose full day or half day'; end if;
    if coalesce(p_comp, 'none') not in ('none','comp_off','overtime') then raise exception 'Unknown compensation'; end if;
  end if;
  if (p_in is null) <> (p_out is null) then raise exception 'Give both the start and end time, or neither'; end if;
  if p_in is not null and p_out <= p_in then raise exception 'The end time is before the start time'; end if;
  for dd in select distinct v from unnest(p_days) v order by v loop
    if dd >= td then raise exception '% is not a past date', to_char(dd, 'DD Mon YYYY'); end if;
    if x.joined is not null and dd < x.joined then raise exception '% is before % joined', to_char(dd, 'DD Mon YYYY'), x.name; end if;
    sched := case when extract(dow from dd)::smallint = any (hrms_off_on(p_emp, dd)) then 'off' else 'work' end;
    offnow := hrms_is_off(p_emp, dd);
    select l.type into lv from hrms_leaves l where l.emp = p_emp and l.st = 'approved' and dd between l.from_d and l.to_d limit 1;
    if p_kind = 'worked_off' and not offnow then raise exception '% was a working day for %, not a weekly off. Use Present instead.', to_char(dd, 'Dy DD Mon'), x.name; end if;
    if p_kind in ('present','half','absent') and offnow then raise exception '% was a weekly off for %. Use Worked on weekly off, or correct the roster first.', to_char(dd, 'Dy DD Mon'), x.name; end if;
    if p_kind in ('present','half','absent') and lv is not null then raise exception '% has approved % leave on %. Change the leave first.', x.name, lower(lv), to_char(dd, 'Dy DD Mon'); end if;
    if p_kind = 'roster_off' and offnow then raise exception '% is already a weekly off for %', to_char(dd, 'Dy DD Mon'), x.name; end if;
    if p_kind = 'roster_work' and not offnow then raise exception '% is already a working day for %', to_char(dd, 'Dy DD Mon'), x.name; end if;
    if is_roster and exists (select 1 from hrms_fixes where emp = p_emp and day = dd and rev_at is null and kind not in ('roster_off','roster_work')) then
      raise exception '% already has an attendance correction. Undo it first, then correct the roster.', to_char(dd, 'Dy DD Mon'); end if;
    select to_jsonb(t) into o from (select in_at, out_at, auto_out from hrms_days where emp = p_emp and day = dd) t;
    v_ym := null;
    if p_comp = 'overtime' then
      -- paid month: the overtime goes into the next salary that is not paid yet
      v_ym := to_char(dd, 'YYYY-MM');
      while exists (select 1 from hrms_payouts p where p.emp = p_emp and p.ym = v_ym) loop
        v_ym := to_char(to_date(v_ym || '-01', 'YYYY-MM-DD') + interval '1 month', 'YYYY-MM');
      end loop;
      pays := pays || v_ym;
    end if;
    -- an earlier correction of the same kind for that date is replaced (and kept, marked replaced)
    update hrms_fixes set rev_at = now(), rev_by = e.id, rev_reason = 'Replaced by a newer correction'
     where emp = p_emp and day = dd and rev_at is null and (kind in ('roster_off','roster_work')) = is_roster;
    insert into hrms_fixes(emp, day, kind, sched, orig, portion, comp, mult, in_t, out_t, pay_ym, reason, by_emp)
    values (p_emp, dd, p_kind, sched, o, coalesce(p_portion, 1), coalesce(p_comp, 'none'), 1, p_in, p_out, v_ym, left(trim(p_reason), 300), e.id)
    returning id into fid;
    ids := ids || fid; n := n + 1;
    if p_comp = 'comp_off' then comp_days := comp_days + p_portion; end if;
    if p_comp = 'overtime' then ot_days := ot_days + p_portion; end if;
    list := list || case when list = '' then '' else ', ' end || to_char(dd, 'Dy DD Mon');
  end loop;
  perform hrms_note(p_emp, e.name || ' corrected ' || case when n = 1 then 'your record for ' else n || ' dates: ' end || list || ': ' ||
    case p_kind when 'worked_off' then 'worked on weekly off' || case when p_portion = 0.5 then ' (half day)' else '' end
      when 'present' then 'present' when 'half' then 'half day' when 'absent' then 'absent'
      when 'roster_off' then 'weekly off (roster corrected)' else 'working day (roster corrected)' end ||
    case when comp_days > 0 then '. You get ' || hrms_num(comp_days) || ' comp off day' || case when comp_days <> 1 then 's' else '' end || ' to use as leave'
         when ot_days > 0 then '. Overtime of ' || hrms_num(ot_days) || ' day''s pay is added to your ' ||
           (select string_agg(distinct to_char(to_date(v || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY'), ', ') from unnest(pays) v) || ' salary' else '' end ||
    '. Reason: ' || left(trim(p_reason), 120), 'roster');
  return json_build_object('saved', n, 'ids', ids);
end $$;

-- Admin only: undo a correction; it stays in the log, marked undone
create or replace function public.hrms_reverse_fix(p_token uuid, p_id bigint, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); f public.hrms_fixes;
begin
  select * into f from hrms_fixes where id = p_id and rev_at is null;
  if f.id is null then raise exception 'Correction not found or already undone'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason'; end if;
  if f.comp = 'overtime' and exists (select 1 from hrms_payouts where emp = f.emp and ym = f.pay_ym) then
    raise exception 'This overtime was already paid in the % salary. Add a deduction in Payroll instead.', to_char(to_date(f.pay_ym || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY'); end if;
  if f.comp = 'comp_off' and hrms_comp_left(f.emp) < f.portion then
    raise exception 'The comp off from this date has already been used as leave. Cancel that leave first.'; end if;
  if f.kind in ('roster_off','roster_work') and exists (select 1 from hrms_fixes where emp = f.emp and day = f.day and rev_at is null and kind not in ('roster_off','roster_work')) then
    raise exception 'Undo the attendance correction for that date first'; end if;
  update hrms_fixes set rev_at = now(), rev_by = e.id, rev_reason = left(trim(p_reason), 200) where id = p_id;
  perform hrms_note(f.emp, e.name || ' undid the correction for ' || to_char(f.day, 'Dy DD Mon') || '. Reason: ' || left(trim(p_reason), 120), 'roster');
end $$;

-- Admin only: correct a wrongly assigned roster from a past date (any month, even paid). The original records stay.
create or replace function public.hrms_correct_roster(p_token uuid, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); x public.hrms_employees; d smallint[]; w jsonb; wk jsonb; nw int; rid bigint; back public.hrms_roster; td date := hrms_today();
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the correction'; end if;
  if p_from is null or p_from >= td then raise exception 'A roster correction starts on a past date. For today or later, use Edit Employee Roster.'; end if;
  if x.joined is not null and p_from < x.joined then p_from := x.joined; end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if p_weeks is not null and jsonb_typeof(p_weeks) = 'array' and jsonb_array_length(p_weeks) > 0 then
    nw := jsonb_array_length(p_weeks);
    if nw < 2 or nw > 6 then raise exception 'A rotation needs 2 to 6 weeks'; end if;
    w := '[]'::jsonb;
    for wk in select value from jsonb_array_elements(p_weeks) loop
      if jsonb_typeof(wk) <> 'array' or exists (select 1 from jsonb_array_elements_text(wk) v where v !~ '^[0-6]$') then raise exception 'Unknown day'; end if;
      w := w || jsonb_build_array((select coalesce(jsonb_agg(distinct v::int), '[]'::jsonb) from jsonb_array_elements_text(wk) v));
    end loop;
    select coalesce(array_agg(v::smallint order by v::smallint), '{}') into d from jsonb_array_elements_text(w -> 0) v;
  else
    if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
    select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
    if cardinality(d) > 6 then raise exception 'Leave at least one working day'; end if;
  end if;
  if not exists (select 1 from hrms_roster where emp = p_emp and cancelled_at is null) then
    insert into hrms_roster(emp, eff_from, off, note, src) values (p_emp, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial');
  end if;
  if p_until is not null then back := hrms_roster_at(p_emp, p_until + 1); end if;
  insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp, corr)
  values (p_emp, p_from, d, w, case when w is not null then p_from end, 'Correction: ' || left(trim(p_reason), 190), 'admin', e.id, true) returning id into rid;
  if p_until is not null then
    -- records that started inside the corrected period are overridden too (they stay in history)
    insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp, at, corr)
    select p_emp, q.f, d, w, case when w is not null then p_from end, 'Correction: ' || left(trim(p_reason), 190), 'admin', e.id, (select at from hrms_roster where id = rid), true
      from (select distinct eff_from f from hrms_roster where emp = p_emp and cancelled_at is null and eff_from > p_from and eff_from <= p_until and id <> rid) q;
    insert into hrms_roster(emp, eff_from, off, weeks, anchor, note, src, by_emp, at, corr)
    values (p_emp, p_until + 1, coalesce(back.off, x.weekly_off), back.weeks, case when back.weeks is not null then coalesce(back.anchor, back.eff_from) end,
            'Back to the earlier weekly off after the correction ending ' || to_char(p_until, 'DD Mon'), 'auto', e.id, (select at from hrms_roster where id = rid), true);
  end if;
  update hrms_employees set weekly_off = hrms_off_on(p_emp, td) where id = p_emp;
  perform hrms_note(p_emp, e.name || ' corrected your past roster: from ' || to_char(p_from, 'Dy DD Mon YYYY') ||
    case when p_until is not null then ' to ' || to_char(p_until, 'Dy DD Mon YYYY') else '' end || ' your weekly off was ' ||
    hrms_roster_txt((select r from hrms_roster r where id = rid)) || '. Reason: ' || left(trim(p_reason), 120), 'roster');
  return rid;
end $$;

-- roster data now also carries corrections and the comp off balance
create or replace function public.hrms_roster_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return json_build_object(
    'roster', (select coalesce(json_agg(json_build_object('id', r.id, 'emp', r.emp, 'from', r.eff_from, 'off', r.off, 'weeks', r.weeks, 'anchor', r.anchor,
        'note', r.note, 'src', r.src, 'by', r.by_emp, 'at', r.at, 'cancelled', r.cancelled_at, 'cby', r.cancelled_by, 'corr', r.corr) order by r.emp, r.eff_from, r.id), '[]')
        from hrms_roster r where r.emp in (select hrms_scope(e))),
    'requests', (select coalesce(json_agg(json_build_object('id', q.id, 'emp', q.emp, 'from', q.eff_from, 'until', q.until, 'off', q.off, 'reason', q.reason,
        'st', q.st, 'at', q.at, 'by', q.by_emp, 'decided', q.decided_at, 'reply', q.reply) order by q.at desc), '[]')
        from hrms_roster_req q where q.emp = e.id or (e.role in ('admin','hr') and q.emp in (select hrms_scope(e)))),
    'fixes', (select coalesce(json_agg(json_build_object('id', f.id, 'emp', f.emp, 'day', f.day, 'kind', f.kind, 'sched', f.sched, 'orig', f.orig,
        'portion', f.portion, 'comp', f.comp, 'mult', f.mult, 'in', f.in_t, 'out', f.out_t, 'pay_ym', f.pay_ym, 'reason', f.reason, 'by', f.by_emp, 'at', f.at,
        'rev_at', f.rev_at, 'rev_by', f.rev_by, 'rev_reason', f.rev_reason) order by f.at desc, f.id desc), '[]')
        from hrms_fixes f where f.emp = e.id or (e.role in ('admin','hr','manager') and f.emp in (select hrms_scope(e)))),
    'comp', (select coalesce(json_object_agg(x.id, hrms_comp_left(x.id)), '{}') from hrms_employees x
        where x.active and (x.id = e.id or (e.role in ('admin','hr','manager') and x.id in (select hrms_scope(e))))));
end $$;

-- leave: comp off uses the earned balance instead of a yearly quota
create or replace function public.hrms_apply_leave(p_token uuid, p_type text, p_from date, p_to date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); n int; quota int; used int;
begin
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  if p_from < hrms_today() then raise exception 'Leave cannot start in the past'; end if;
  n := hrms_emp_workdays(e.id, p_from, p_to);
  if n = 0 then raise exception 'Those dates are all your weekly off'; end if;
  if p_type = 'Comp off' then
    if hrms_comp_left(e.id) < n then raise exception 'Not enough comp off: you have % day(s) left', hrms_num(greatest(hrms_comp_left(e.id), 0)); end if;
  else
    quota := case p_type when 'Casual' then 8 when 'Sick' then 6 when 'Earned' then 12 end;
    if quota is null then raise exception 'Unknown leave type'; end if;
    select coalesce(sum(hrms_emp_workdays(e.id, from_d, to_d)), 0) into used from hrms_leaves
     where emp = e.id and type = p_type and st in ('approved','pending') and extract(year from from_d) = extract(year from p_from);
    if used + n > quota then raise exception 'Not enough % leave left', lower(p_type); end if;
  end if;
  insert into hrms_leaves(emp, type, from_d, to_d, reason, st, by_emp)
  values (e.id, p_type, p_from, p_to, left(coalesce(p_reason, ''), 200),
          case when e.role = 'admin' then 'approved' else 'pending' end, case when e.role = 'admin' then e.id end);
  if e.role <> 'admin' then
    perform hrms_note(x.id, e.name || ' applied for ' || n || ' day' || case when n > 1 then 's' else '' end || ' of ' || lower(p_type) ||
                      ' leave (' || to_char(p_from, 'Dy DD Mon') || ').', 'leaves')
      from hrms_employees x where x.active and x.id <> e.id and (x.role = 'hr' or (x.id = e.mgr and x.role in ('manager','admin')));
  end if;
end $$;

create or replace function public.hrms_update_leave(p_token uuid, p_id bigint, p_type text, p_from date, p_to date, p_reason text, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves;
begin
  select * into l from hrms_leaves where id = p_id;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if p_type not in ('Casual','Sick','Earned','Comp off') then raise exception 'Unknown leave type'; end if;
  if p_st not in ('pending','approved','rejected') then raise exception 'Unknown status'; end if;
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  update hrms_leaves set type = p_type, from_d = p_from, to_d = p_to, reason = left(coalesce(p_reason, ''), 200), st = p_st,
         by_emp = case when p_st = 'pending' then null else e.id end where id = p_id;
  if l.emp <> e.id then perform hrms_note(l.emp, e.name || ' updated your ' || lower(p_type) || ' leave (' || to_char(p_from, 'Dy DD Mon') || '): ' || p_st || '.', 'leaves'); end if;
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_comp_left(text)','hrms_num(numeric)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_fix_context(uuid,text,date,date)','hrms_save_fix(uuid,text,date[],text,numeric,text,time,time,text)',
      'hrms_reverse_fix(uuid,bigint,text)','hrms_correct_roster(uuid,text,date,integer[],jsonb,date,text)','hrms_roster_data(uuid)',
      'hrms_apply_leave(uuid,text,date,date,text)','hrms_update_leave(uuid,bigint,text,date,date,text,text)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
-- ---------- Dec 9: salary revisions, frozen month-wise payroll, partial payments, pending balances ----------
-- 1. Salary revisions: the employee master keeps the current salary; every change is a dated revision.
create table if not exists public.hrms_salary_rev (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  eff_from date not null,
  amount numeric not null check (amount >= 0),
  prev numeric,
  reason text not null default '',
  src text not null default 'admin' check (src in ('initial','admin','master')),
  by_emp text,
  at timestamptz not null default now());
create index if not exists hrms_salary_rev_emp on public.hrms_salary_rev(emp, eff_from);
alter table public.hrms_salary_rev enable row level security;
revoke all on public.hrms_salary_rev from anon, authenticated;

insert into public.hrms_salary_rev(emp, eff_from, amount, reason, src)
select x.id, date '2000-01-01', coalesce(x.salary, 0), 'Salary when revision history started', 'initial'
  from public.hrms_employees x where not exists (select 1 from public.hrms_salary_rev r where r.emp = x.id);

create or replace function public.hrms_salary_on(p_emp text, p_day date) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select amount from hrms_salary_rev where emp = p_emp and eff_from <= p_day order by eff_from desc, id desc limit 1),
                  (select salary from hrms_employees where id = p_emp), 0) $$;

-- a salary typed into the employee form is still recorded as a revision (from today)
create or replace function public.hrms_salary_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('hrms.salrev', true), '') = '1' then return new; end if;
  if tg_op = 'INSERT' then
    insert into hrms_salary_rev(emp, eff_from, amount, reason, src) values (new.id, date '2000-01-01', coalesce(new.salary, 0), 'Starting salary', 'initial');
  elsif new.salary is distinct from old.salary then
    if not exists (select 1 from hrms_salary_rev where emp = new.id) then
      insert into hrms_salary_rev(emp, eff_from, amount, reason, src) values (new.id, date '2000-01-01', coalesce(old.salary, 0), 'Salary when revision history started', 'initial');
    end if;
    insert into hrms_salary_rev(emp, eff_from, amount, prev, reason, src)
    values (new.id, hrms_today(), coalesce(new.salary, 0), old.salary, 'Changed in the employee form', 'master');
  end if;
  return new;
end $$;
drop trigger if exists hrms_salary_rev_trg on public.hrms_employees;
create trigger hrms_salary_rev_trg after insert or update of salary on public.hrms_employees for each row execute function public.hrms_salary_trg();

-- 2. Frozen payroll: one approved snapshot per employee and month; corrections add a new version, the old one stays
create table if not exists public.hrms_payroll (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  ym text not null check (ym ~ '^[0-9]{4}-[0-9]{2}$'),
  version int not null default 1,
  st text not null default 'approved' check (st in ('approved','superseded')),
  gross numeric not null, net numeric not null check (net >= 0),
  wd int, paid_days numeric, lop_days numeric, ded numeric not null default 0, bonus numeric not null default 0,
  inc numeric not null default 0, ot numeric not null default 0,
  data jsonb not null default '{}',
  reason text not null default '',
  by_emp text, at timestamptz not null default now(),
  sup_at timestamptz, sup_by text);
create unique index if not exists hrms_payroll_active on public.hrms_payroll(emp, ym) where st = 'approved';
alter table public.hrms_payroll enable row level security;
revoke all on public.hrms_payroll from anon, authenticated;

create table if not exists public.hrms_pay_audit (
  id bigserial primary key,
  at timestamptz not null default now(),
  by_emp text, emp text, ym text,
  action text not null, amount numeric, detail text not null default '', reason text not null default '');
alter table public.hrms_pay_audit enable row level security;
revoke all on public.hrms_pay_audit from anon, authenticated;

-- 3. A month can now be paid in parts
drop index if exists public.hrms_payouts_once;
create index if not exists hrms_payouts_emp_ym on public.hrms_payouts(emp, ym);

-- months paid before this upgrade: the payment becomes the frozen record, so nothing old shows as pending
insert into public.hrms_payroll(emp, ym, gross, net, ded, data, reason, by_emp, at)
select p.emp, p.ym, sum(p.amt), sum(p.amt), 0, '{"legacy":true}', 'Created from the payment recorded before payroll history started', min(p.by_emp), min(p.at)
  from public.hrms_payouts p
 where not exists (select 1 from public.hrms_payroll s where s.emp = p.emp and s.ym = p.ym and s.st = 'approved')
 group by p.emp, p.ym;

create or replace function public.hrms_paid_amt(p_emp text, p_ym text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amt), 0) from hrms_payouts where emp = p_emp and ym = p_ym $$;

create or replace function public.hrms_ym_label(p_ym text) returns text
language sql immutable as $$ select to_char(to_date(p_ym || '-01', 'YYYY-MM-DD'), 'FMMonth YYYY') $$;

-- insert a snapshot from the payroll screen's calculation (amounts are worked out by the screen, as for payouts)
create or replace function public.hrms_snap_put(p_by text, it json, p_version int, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare x public.hrms_employees; sid bigint; v_ym text := it->>'ym';
begin
  select * into x from hrms_employees where id = it->>'emp';
  if x.id is null then raise exception 'Employee not found'; end if;
  if coalesce(v_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Unknown month'; end if;
  if v_ym > to_char(hrms_today(), 'YYYY-MM') then raise exception 'A future month cannot be approved'; end if;
  if coalesce((it->>'net')::numeric, -1) < 0 or coalesce((it->>'gross')::numeric, -1) < 0 then raise exception 'Payroll amounts are missing'; end if;
  insert into hrms_payroll(emp, ym, version, gross, net, wd, paid_days, lop_days, ded, bonus, inc, ot, data, reason, by_emp)
  values (x.id, v_ym, p_version, round((it->>'gross')::numeric), round((it->>'net')::numeric), (it->>'wd')::int, (it->>'paid_days')::numeric,
          (it->>'lop_days')::numeric, coalesce((it->>'ded')::numeric, 0), coalesce((it->>'bonus')::numeric, 0), coalesce((it->>'inc')::numeric, 0),
          coalesce((it->>'ot')::numeric, 0), coalesce((it->'data')::jsonb, '{}'), coalesce(p_reason, ''), p_by)
  returning id into sid;
  return sid;
end $$;

-- Admin approves (freezes) the payroll of one or more employees for a month
create or replace function public.hrms_approve_payroll(p_token uuid, p_items json) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); it json; n int := 0;
begin
  for it in select * from json_array_elements(p_items) loop
    continue when exists (select 1 from hrms_payroll where emp = it->>'emp' and ym = it->>'ym' and st = 'approved');
    perform hrms_snap_put(e.id, it, 1, '');
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
    values (e.id, it->>'emp', it->>'ym', 'approved', round((it->>'net')::numeric), 'Gross ' || hrms_fmt_inr(round((it->>'gross')::numeric)) || ', net ' || hrms_fmt_inr(round((it->>'net')::numeric)));
    n := n + 1;
  end loop;
  return n;
end $$;

-- Admin corrects an approved month: the old snapshot is kept as superseded, with the reason in the audit trail
create or replace function public.hrms_correct_payroll(p_token uuid, p_item json, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); old public.hrms_payroll; sid bigint; paid numeric;
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the correction'; end if;
  select * into old from hrms_payroll where emp = p_item->>'emp' and ym = p_item->>'ym' and st = 'approved';
  if old.id is null then raise exception 'This month is not approved yet; approve it instead'; end if;
  paid := hrms_paid_amt(old.emp, old.ym);
  if round((p_item->>'net')::numeric) < paid then
    raise exception 'Already paid % for %. The corrected net pay cannot be less than that.', hrms_fmt_inr(paid), hrms_ym_label(old.ym); end if;
  update hrms_payroll set st = 'superseded', sup_at = now(), sup_by = e.id where id = old.id;
  sid := hrms_snap_put(e.id, p_item, old.version + 1, left(trim(p_reason), 300));
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, old.emp, old.ym, 'corrected', round((p_item->>'net')::numeric),
          'Net ' || hrms_fmt_inr(old.net) || ' → ' || hrms_fmt_inr(round((p_item->>'net')::numeric)) || '; gross ' || hrms_fmt_inr(old.gross) || ' → ' ||
          hrms_fmt_inr(round((p_item->>'gross')::numeric)) || ' (version ' || old.version + 1 || ')', left(trim(p_reason), 300));
  perform hrms_note(old.emp, e.name || ' corrected your ' || hrms_ym_label(old.ym) || ' payroll: net pay ' || hrms_fmt_inr(old.net) || ' → ' ||
    hrms_fmt_inr(round((p_item->>'net')::numeric)) || '. Reason: ' || left(trim(p_reason), 120), 'payslip');
  return sid;
end $$;

-- Admin revises a salary from a date (can be mid-month). Approved months are never recalculated.
create or replace function public.hrms_revise_salary(p_token uuid, p_emp text, p_amount numeric, p_from date, p_reason text) returns json
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); x public.hrms_employees; prev numeric; rid bigint; frozen text;
begin
  select * into x from hrms_employees where id = p_emp and active;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_amount is null or p_amount < 0 then raise exception 'Enter the new monthly salary'; end if;
  if p_from is null then raise exception 'Choose the effective date'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the revision'; end if;
  if not exists (select 1 from hrms_salary_rev where emp = p_emp) then
    insert into hrms_salary_rev(emp, eff_from, amount, reason, src) values (p_emp, date '2000-01-01', coalesce(x.salary, 0), 'Salary when revision history started', 'initial');
  end if;
  prev := hrms_salary_on(p_emp, p_from);
  if prev = round(p_amount) and not exists (select 1 from hrms_salary_rev where emp = p_emp and eff_from > p_from) then
    raise exception 'The salary on that date is already %', hrms_fmt_inr(prev); end if;
  insert into hrms_salary_rev(emp, eff_from, amount, prev, reason, src, by_emp)
  values (p_emp, p_from, round(p_amount), prev, left(trim(p_reason), 200), 'admin', e.id) returning id into rid;
  perform set_config('hrms.salrev', '1', true);
  update hrms_employees set salary = hrms_salary_on(p_emp, hrms_today()) where id = p_emp;
  perform set_config('hrms.salrev', '0', true);
  select string_agg(hrms_ym_label(ym), ', ' order by ym) into frozen from hrms_payroll where emp = p_emp and st = 'approved' and ym >= to_char(p_from, 'YYYY-MM');
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, p_emp, to_char(p_from, 'YYYY-MM'), 'salary_revised', round(p_amount), hrms_fmt_inr(prev) || ' → ' || hrms_fmt_inr(round(p_amount)) || ' from ' || to_char(p_from, 'DD Mon YYYY'), left(trim(p_reason), 200));
  if p_emp <> e.id then
    perform hrms_note(p_emp, 'Your monthly salary is revised from ' || hrms_fmt_inr(prev) || ' to ' || hrms_fmt_inr(round(p_amount)) || ' from ' || to_char(p_from, 'DD Mon YYYY') ||
      '. Reason: ' || left(trim(p_reason), 120), 'payslip');
  end if;
  return json_build_object('id', rid, 'prev', prev, 'frozen', frozen);
end $$;

-- record a full or partial payment (outside Razorpay). If the month is not approved yet, Admin's payment approves it first.
create or replace function public.hrms_pay_check(e public.hrms_employees, it json) returns numeric
language plpgsql security definer set search_path = public as $$
declare s public.hrms_payroll;
begin
  select * into s from hrms_payroll where emp = it->>'emp' and ym = it->>'ym' and st = 'approved';
  if s.id is null then
    -- paying a month that is not approved yet approves it with the payroll screen's calculation (or, from older screens, the amount paid)
    perform hrms_snap_put(e.id, coalesce(it->'snap', json_build_object('emp', it->>'emp', 'ym', it->>'ym', 'gross', it->>'amt', 'net', it->>'amt', 'data', json_build_object('from_payment', true))), 1, '');
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
    values (e.id, it->>'emp', it->>'ym', 'approved', round(coalesce((it->'snap'->>'net')::numeric, (it->>'amt')::numeric)), 'Approved when paying');
    select * into s from hrms_payroll where emp = it->>'emp' and ym = it->>'ym' and st = 'approved';
  end if;
  return s.net - hrms_paid_amt(s.emp, s.ym);
end $$;

create or replace function public.hrms_record_payment(p_token uuid, p_item json, p_mode text, p_ref text, p_date date, p_note text) returns numeric
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); x public.hrms_employees; bal numeric; amt numeric := round((p_item->>'amt')::numeric); v_at timestamptz;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can record salary payments'; end if;
  if p_mode not in ('Bank transfer','UPI','Cash','Cheque') then raise exception 'Choose how it was paid'; end if;
  if p_date is null or p_date > hrms_today() then raise exception 'Payment date cannot be in the future'; end if;
  select * into x from hrms_employees where id = p_item->>'emp';
  if x.id is null then raise exception 'Employee not found'; end if;
  if amt is null or amt <= 0 then raise exception 'Enter the amount paid'; end if;
  bal := hrms_pay_check(e, p_item);
  if bal <= 0 then raise exception '% is already fully paid', hrms_ym_label(p_item->>'ym'); end if;
  if amt > bal then raise exception 'Only % is outstanding for %', hrms_fmt_inr(bal), hrms_ym_label(p_item->>'ym'); end if;
  v_at := (p_date + time '12:00') at time zone 'Asia/Kolkata';
  insert into hrms_payouts(id, emp, ym, label, amt, mode, to_acct, st, at, done_at, by_emp, utr)
  values ('paid_' || substr(md5(random()::text || clock_timestamp()::text), 1, 14), x.id, p_item->>'ym', hrms_ym_label(p_item->>'ym'), amt, p_mode,
          case when p_mode = 'Cash' then 'Cash' else coalesce(nullif(x.bank, ''), 'Bank account') end, 'processed', v_at, v_at, e.id,
          nullif(left(trim(coalesce(p_ref, '')), 40), ''));
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, x.id, p_item->>'ym', 'payment', amt, p_mode || coalesce(' · ref ' || nullif(trim(coalesce(p_ref, '')), ''), '') || ' · paid on ' || to_char(p_date, 'DD Mon YYYY') ||
          case when amt < bal then ' · partial, ' || hrms_fmt_inr(bal - amt) || ' still due' else ' · paid in full' end, left(coalesce(trim(p_note), ''), 200));
  perform hrms_note(x.id, case when amt < bal then 'Part payment of ' else 'Payment of ' end || hrms_fmt_inr(amt) || ' for your ' || hrms_ym_label(p_item->>'ym') ||
    ' salary on ' || to_char(p_date, 'FMDD Mon YYYY') || ' (' || p_mode || coalesce(', ref ' || nullif(trim(coalesce(p_ref, '')), ''), '') || ').' ||
    case when amt < bal then ' Still due: ' || hrms_fmt_inr(bal - amt) || '.' else ' Paid in full.' end, 'payslip');
  return bal - amt;
end $$;

-- the existing bulk "Mark paid": pays each month's outstanding balance
create or replace function public.hrms_mark_paid(p_token uuid, p_items json, p_mode text, p_ref text, p_date date) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); it json; n int := 0; x public.hrms_employees; v_at timestamptz; bal numeric; amt numeric;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can mark salaries as paid'; end if;
  if p_mode not in ('Bank transfer','UPI','Cash','Cheque') then raise exception 'Choose how it was paid'; end if;
  if p_date is null or p_date > hrms_today() then raise exception 'Paid date cannot be in the future'; end if;
  v_at := (p_date + time '12:00') at time zone 'Asia/Kolkata';
  for it in select * from json_array_elements(p_items) loop
    select * into x from hrms_employees where id = it->>'emp' and active;
    continue when x.id is null or coalesce(it->>'ym','') !~ '^[0-9]{4}-[0-9]{2}$';
    bal := hrms_pay_check(e, it);
    amt := least(bal, round(coalesce((it->>'amt')::numeric, bal)));
    continue when amt <= 0;
    insert into hrms_payouts(id, emp, ym, label, amt, mode, to_acct, st, at, done_at, by_emp, utr)
    values ('paid_' || substr(md5(random()::text || clock_timestamp()::text), 1, 14), x.id, it->>'ym', coalesce(nullif(left(it->>'label', 30), ''), hrms_ym_label(it->>'ym')),
            amt, p_mode, case when p_mode = 'Cash' then 'Cash' else coalesce(nullif(x.bank, ''), 'Bank account') end,
            'processed', v_at, v_at, e.id, nullif(left(trim(coalesce(p_ref, '')), 40), ''));
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
    values (e.id, x.id, it->>'ym', 'payment', amt, p_mode || coalesce(' · ref ' || nullif(trim(coalesce(p_ref, '')), ''), '') || ' · paid on ' || to_char(p_date, 'DD Mon YYYY') ||
            case when amt < bal then ' · partial' else ' · paid in full' end);
    perform hrms_note(x.id, 'Your ' || coalesce(nullif(it->>'label', ''), hrms_ym_label(it->>'ym')) || ' salary of ' || hrms_fmt_inr(amt) || ' was paid on ' ||
      to_char(p_date, 'FMDD Mon YYYY') || ' (' || p_mode || coalesce(', ref ' || nullif(trim(coalesce(p_ref, '')), ''), '') || ').', 'payslip');
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Nothing to mark: already paid or nothing due'; end if;
  return n;
end $$;

-- the existing Razorpay payout: pays each month's outstanding balance (RazorpayX handling unchanged)
create or replace function public.hrms_pay(p_token uuid, p_items json) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); it json; tot numeric := 0; n int := 0; x public.hrms_employees; bal numeric; amt numeric;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can pay salaries'; end if;
  select coalesce(sum((v->>'amt')::numeric), 0) into tot from json_array_elements(p_items) v;
  if tot > (select rzp_balance from hrms_settings where id = 1) then raise exception 'Not enough balance in RazorpayX'; end if;
  for it in select * from json_array_elements(p_items) loop
    select * into x from hrms_employees where id = it->>'emp' and active;
    continue when x.id is null or (it->>'amt')::numeric <= 0;
    bal := hrms_pay_check(e, it);
    amt := least(bal, round((it->>'amt')::numeric));
    continue when amt <= 0;
    insert into hrms_payouts(id, emp, ym, label, amt, mode, to_acct, by_emp)
    values ('pout_' || substr(md5(random()::text || clock_timestamp()::text), 1, 14), x.id, it->>'ym', hrms_ym_label(it->>'ym'), amt,
            case when x.bank ilike 'UPI%' then 'UPI' else 'IMPS' end, coalesce(nullif(x.bank, ''), 'Bank account'), e.id);
    update hrms_settings set rzp_balance = rzp_balance - amt where id = 1;
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
    values (e.id, x.id, it->>'ym', 'payment', amt, 'RazorpayX payout' || case when amt < bal then ' · partial' else ' · paid in full' end);
    n := n + 1;
  end loop;
  return n;
end $$;

-- cancelling a payment record is kept in the audit trail
create or replace function public.hrms_delete_payout(p_token uuid, p_id text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); p public.hrms_payouts;
begin
  delete from hrms_payouts where id = p_id returning * into p;
  if p.id is null then raise exception 'Payout not found'; end if;
  if p.id like 'pout_%' then update hrms_settings set rzp_balance = rzp_balance + p.amt where id = 1; end if;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
  values (e.id, p.emp, p.ym, 'payment_cancelled', p.amt, p.mode || coalesce(' · ref ' || p.utr, '') || ' · recorded ' || to_char(p.at at time zone 'Asia/Kolkata', 'DD Mon YYYY'));
  if p.emp <> e.id then perform hrms_note(p.emp, e.name || ' cancelled the ' || p.label || ' salary payment record of ' || hrms_fmt_inr(p.amt) || '.', 'payslip'); end if;
end $$;

-- bonus / deduction: only while the month is not approved
create or replace function public.hrms_add_adj(p_token uuid, p_emp text, p_ym text, p_amt numeric, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can adjust pay'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = p_ym and st = 'approved') then
    raise exception 'The % payroll is approved and frozen. Admin can change it with Correct payroll.', hrms_ym_label(p_ym); end if;
  if exists (select 1 from hrms_payouts where emp = p_emp and ym = p_ym) then raise exception 'This month is already paid'; end if;
  insert into hrms_adj(emp, ym, amt, reason, by_emp) values (p_emp, p_ym, p_amt, left(trim(p_reason), 80), e.id);
  perform hrms_note(p_emp, case when p_amt > 0 then 'Bonus' else 'Deduction' end || ' of ' || hrms_fmt_inr(abs(p_amt)) ||
                    ' added to your pay: ' || trim(p_reason) || '.', 'payslip');
end $$;

-- everything the payroll screens need about history
create or replace function public.hrms_payroll_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); boss boolean := e.role in ('admin','hr');
begin
  return json_build_object(
    'revisions', (select coalesce(json_agg(json_build_object('id', r.id, 'emp', r.emp, 'from', r.eff_from, 'amount', r.amount, 'prev', r.prev, 'reason', r.reason,
        'src', r.src, 'by', r.by_emp, 'at', r.at) order by r.emp, r.eff_from, r.id), '[]')
        from hrms_salary_rev r where r.emp = e.id or boss),
    'snaps', (select coalesce(json_agg(json_build_object('id', s.id, 'emp', s.emp, 'ym', s.ym, 'version', s.version, 'st', s.st, 'gross', s.gross, 'net', s.net,
        'wd', s.wd, 'paid_days', s.paid_days, 'lop_days', s.lop_days, 'ded', s.ded, 'bonus', s.bonus, 'inc', s.inc, 'ot', s.ot, 'data', s.data,
        'reason', s.reason, 'by', s.by_emp, 'at', s.at, 'sup_at', s.sup_at, 'sup_by', s.sup_by) order by s.emp, s.ym, s.version), '[]')
        from hrms_payroll s where s.emp = e.id or boss),
    'audit', (select coalesce(json_agg(json_build_object('id', a.id, 'at', a.at, 'by', a.by_emp, 'emp', a.emp, 'ym', a.ym, 'action', a.action,
        'amount', a.amount, 'detail', a.detail, 'reason', a.reason) order by a.at desc), '[]')
        from (select * from hrms_pay_audit where boss or emp = e.id order by at desc limit 1000) a));
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_salary_on(text,date)','hrms_salary_trg()','hrms_paid_amt(text,text)','hrms_ym_label(text)','hrms_snap_put(text,json,integer,text)',
      'hrms_pay_check(hrms_employees,json)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_approve_payroll(uuid,json)','hrms_correct_payroll(uuid,json,text)','hrms_revise_salary(uuid,text,numeric,date,text)',
      'hrms_record_payment(uuid,json,text,text,date,text)','hrms_mark_paid(uuid,json,text,text,date)','hrms_pay(uuid,json)','hrms_delete_payout(uuid,text)',
      'hrms_add_adj(uuid,text,text,numeric,text)','hrms_payroll_data(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
-- ---------- Dec 10: leave types, half-day leave, leave balances and corrections; roster swaps and clarifications;
-- ---------- typed pay adjustments with approval, arrears, payroll workflow, payslip records, payroll components, exit dates ----------

-- ===== 1. Leave types (configurable) =====
create table if not exists public.hrms_leave_types (
  name text primary key,
  paid boolean not null default true,          -- unpaid leave reduces salary
  quota numeric,                               -- days per calendar year; null = no yearly limit
  half boolean not null default true,          -- can be taken as H1 / H2
  active boolean not null default true,
  sort int not null default 0,
  label text not null default '');
alter table public.hrms_leave_types enable row level security;
revoke all on public.hrms_leave_types from anon, authenticated;
insert into public.hrms_leave_types(name, paid, quota, half, sort, label) values
  ('Casual', true, 8, true, 1, 'Casual leave'), ('Sick', true, 6, true, 2, 'Sick leave'),
  ('Earned', true, 12, true, 3, 'Privilege / earned leave'), ('Comp off', true, null, true, 4, 'Comp off (earned by working on a weekly off)'),
  ('Unpaid', false, null, true, 5, 'Unpaid leave (LOP)')
on conflict (name) do nothing;

-- leave records: half day, where the record came from, and corrections that replaced it (the original row is kept)
alter table public.hrms_leaves drop constraint if exists hrms_leaves_type_check;
alter table public.hrms_leaves drop constraint if exists hrms_leaves_type_check2;
alter table public.hrms_leaves drop constraint if exists hrms_leaves_st_check;
alter table public.hrms_leaves add constraint hrms_leaves_st_check2 check (st in ('pending','approved','rejected','corrected','cancelled'));
alter table public.hrms_leaves add column if not exists half text check (half in ('H1','H2'));
alter table public.hrms_leaves add column if not exists src text not null default 'request';
alter table public.hrms_leaves add column if not exists corr_of bigint;
alter table public.hrms_leaves add column if not exists corr_reason text;
alter table public.hrms_leaves add column if not exists corr_by text;
alter table public.hrms_leaves add column if not exists corr_at timestamptz;
alter table public.hrms_leaves add column if not exists dec_at timestamptz;

-- opening balances carried into a year (per person and leave type)
create table if not exists public.hrms_leave_open (
  emp text not null references public.hrms_employees(id) on delete cascade,
  type text not null, yr int not null, opening numeric not null default 0,
  note text not null default '', by_emp text, at timestamptz not null default now(),
  primary key (emp, type, yr));
alter table public.hrms_leave_open enable row level security;
revoke all on public.hrms_leave_open from anon, authenticated;

-- days a leave record uses: working days in the range, or 0.5 for a half day
create or replace function public.hrms_leave_units(l public.hrms_leaves) returns numeric
language sql stable security definer set search_path = public as $$
  select case when l.half is not null then case when hrms_is_off(l.emp, l.from_d) then 0 else 0.5 end
              else hrms_emp_workdays(l.emp, l.from_d, l.to_d)::numeric end $$;

create or replace function public.hrms_leave_used(p_emp text, p_type text, p_yr int, p_pending boolean) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(hrms_leave_units(l)), 0) from hrms_leaves l
   where l.emp = p_emp and l.type = p_type and extract(year from l.from_d) = p_yr
     and (l.st = 'approved' or (p_pending and l.st = 'pending')) $$;

create or replace function public.hrms_comp_left(p_emp text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(portion) from hrms_fixes where emp = p_emp and comp = 'comp_off' and rev_at is null), 0)
       - coalesce((select sum(hrms_leave_units(l)) from hrms_leaves l where l.emp = p_emp and l.type = 'Comp off' and l.st in ('approved','pending')), 0) $$;

-- checks shared by applying and correcting: type, half day, weekly off, overlap, balance
create or replace function public.hrms_leave_check(p_emp text, p_type text, p_from date, p_to date, p_half text, p_skip bigint, p_balance boolean) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare t public.hrms_leave_types; n numeric; left_ numeric; v_yr int := extract(year from p_from);
begin
  select * into t from hrms_leave_types where name = p_type and active;
  if t.name is null then raise exception 'Unknown leave type'; end if;
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  if p_half is not null then
    if p_half not in ('H1','H2') then raise exception 'Choose first half (H1) or second half (H2)'; end if;
    if not t.half then raise exception '% cannot be taken as a half day', t.label; end if;
    if p_to <> p_from then raise exception 'A half-day leave is for one date'; end if;
    if hrms_is_off(p_emp, p_from) then raise exception '% is a weekly off', to_char(p_from, 'Dy DD Mon'); end if;
    n := 0.5;
  else
    n := hrms_emp_workdays(p_emp, p_from, p_to);
    if n = 0 then raise exception 'Those dates are all weekly offs'; end if;
  end if;
  if extract(year from p_to) <> v_yr then raise exception 'Split leave that crosses into the next year into two requests'; end if;
  -- the same date cannot be taken twice, except first half + second half
  if exists (select 1 from hrms_leaves l where l.emp = p_emp and l.st in ('pending','approved') and l.id is distinct from p_skip
               and l.from_d <= p_to and l.to_d >= p_from
               and not (l.half is not null and p_half is not null and l.half <> p_half)) then
    raise exception 'There is already a leave on % for those dates', case when p_from = p_to then to_char(p_from, 'Dy DD Mon') else 'some of' end; end if;
  if p_balance then
    if p_type = 'Comp off' then
      left_ := hrms_comp_left(p_emp) + coalesce((select hrms_leave_units(l) from hrms_leaves l where l.id = p_skip and l.type = 'Comp off' and l.st in ('approved','pending')), 0);
      if left_ < n then raise exception 'Not enough comp off: % day(s) left', hrms_num(greatest(left_, 0)); end if;
    elsif t.quota is not null then
      left_ := t.quota + coalesce((select opening from hrms_leave_open where emp = p_emp and type = p_type and yr = extract(year from p_from)), 0)
             - hrms_leave_used(p_emp, p_type, v_yr, true)
             + coalesce((select hrms_leave_units(l) from hrms_leaves l where l.id = p_skip and l.st in ('approved','pending')), 0);
      if left_ < n then raise exception 'Not enough % left: % day(s) available', lower(t.label), hrms_num(greatest(left_, 0)); end if;
    end if;
  end if;
  return n;
end $$;

drop function if exists public.hrms_apply_leave(uuid, text, date, date, text);
create or replace function public.hrms_apply_leave(p_token uuid, p_type text, p_from date, p_to date, p_reason text, p_half text default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); n numeric; t public.hrms_leave_types;
begin
  if p_from < hrms_today() then raise exception 'Leave cannot start in the past. Admin can record past leave with Past-date correction.'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  n := hrms_leave_check(e.id, p_type, p_from, coalesce(p_to, p_from), nullif(p_half, ''), null, true);
  select * into t from hrms_leave_types where name = p_type;
  insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, by_emp, dec_at)
  values (e.id, p_type, p_from, coalesce(p_to, p_from), nullif(p_half, ''), left(trim(p_reason), 200),
          case when e.role = 'admin' then 'approved' else 'pending' end, case when e.role = 'admin' then e.id end, case when e.role = 'admin' then now() end);
  if e.role <> 'admin' then
    perform hrms_note(x.id, e.name || ' applied for ' || hrms_num(n) || ' day' || case when n <> 1 then 's' else '' end || ' of ' || lower(t.label) ||
                      case when p_half is not null then ' (' || p_half || ', ' || case p_half when 'H1' then 'first' else 'second' end || ' half)' else '' end ||
                      ' (' || to_char(p_from, 'Dy DD Mon') || ').', 'leaves')
      from hrms_employees x where x.active and x.id <> e.id and (x.role = 'hr' or (x.id = e.mgr and x.role in ('manager','admin')));
  end if;
end $$;

drop function if exists public.hrms_update_leave(uuid, bigint, text, date, date, text, text);
create or replace function public.hrms_update_leave(p_token uuid, p_id bigint, p_type text, p_from date, p_to date, p_reason text, p_st text, p_half text default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves;
begin
  select * into l from hrms_leaves where id = p_id;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if p_st not in ('pending','approved','rejected') then raise exception 'Unknown status'; end if;
  if l.st in ('corrected','cancelled') then raise exception 'This leave was replaced by a correction and is kept for history'; end if;
  if p_st <> 'rejected' then perform hrms_leave_check(l.emp, p_type, p_from, p_to, nullif(p_half, ''), l.id, false); end if;
  update hrms_leaves set type = p_type, from_d = p_from, to_d = p_to, half = nullif(p_half, ''), reason = left(coalesce(p_reason, ''), 200), st = p_st,
         by_emp = case when p_st = 'pending' then null else e.id end, dec_at = case when p_st = 'pending' then null else now() end where id = p_id;
  if l.emp <> e.id then perform hrms_note(l.emp, e.name || ' updated your ' || lower(p_type) || ' leave (' || to_char(p_from, 'Dy DD Mon') ||
     coalesce(' ' || nullif(p_half, ''), '') || '): ' || p_st || '.', 'leaves'); end if;
end $$;

create or replace function public.hrms_decide_leave(p_token uuid, p_id bigint, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); l public.hrms_leaves; owner public.hrms_employees; t public.hrms_leave_types;
begin
  if p_st not in ('approved','rejected') then raise exception 'Unknown decision'; end if;
  select * into l from hrms_leaves where id = p_id;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if l.st <> 'pending' then raise exception 'This request is already %', l.st; end if;
  select * into owner from hrms_employees where id = l.emp;
  select * into t from hrms_leave_types where name = l.type;
  if l.emp = e.id or not (e.role in ('admin','hr') or (e.role = 'manager' and owner.mgr = e.id)) then
    raise exception 'You cannot decide this request'; end if;
  update hrms_leaves set st = p_st, by_emp = e.id, dec_at = now() where id = p_id;
  perform hrms_note(l.emp, e.name || ' ' || p_st || ' your ' || lower(coalesce(t.label, l.type)) || ' for ' || to_char(l.from_d, 'Dy DD Mon') ||
     case when l.half is not null then ' (' || l.half || ')' when l.to_d <> l.from_d then ' to ' || to_char(l.to_d, 'Dy DD Mon') else '' end || '.' ||
     case when p_st = 'approved' then case when coalesce(t.paid, true) then ' It is paid and shows in attendance.' else ' It is unpaid: salary for it is deducted.' end else '' end, 'leaves');
end $$;

-- Admin: correct leave on one date (past or present). The original leave record is kept (status "corrected");
-- the rest of its range is re-created around the date, then the new leave (full, H1, H2) or nothing is recorded.
create or replace function public.hrms_leave_fix(p_token uuid, p_emp text, p_day date, p_set text, p_type text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves; first_id bigint; txt text;
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the correction'; end if;
  if p_set not in ('full','H1','H2','none') then raise exception 'Unknown correction'; end if;
  if p_day > hrms_today() then raise exception 'Future dates are changed through leave requests'; end if;
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if p_set <> 'none' and hrms_is_off(p_emp, p_day) then raise exception '% is a weekly off. Correct the roster first if that is wrong.', to_char(p_day, 'Dy DD Mon'); end if;
  for l in select * from hrms_leaves where emp = p_emp and st in ('approved','pending') and from_d <= p_day and to_d >= p_day order by id loop
    first_id := coalesce(first_id, l.id);
    update hrms_leaves set st = 'corrected', corr_reason = left(trim(p_reason), 300), corr_by = e.id, corr_at = now() where id = l.id;
    if l.from_d < p_day then
      insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, applied, by_emp, src, corr_of, dec_at)
      values (l.emp, l.type, l.from_d, p_day - 1, l.half, l.reason, l.st, l.applied, l.by_emp, 'split', l.id, l.dec_at); end if;
    if l.to_d > p_day then
      insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, applied, by_emp, src, corr_of, dec_at)
      values (l.emp, l.type, p_day + 1, l.to_d, l.half, l.reason, l.st, l.applied, l.by_emp, 'split', l.id, l.dec_at); end if;
  end loop;
  if p_set <> 'none' then
    perform hrms_leave_check(p_emp, p_type, p_day, p_day, case when p_set = 'full' then null else p_set end, null, false);
    insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, by_emp, src, corr_of, corr_reason, corr_by, corr_at, dec_at)
    values (p_emp, p_type, p_day, p_day, case when p_set = 'full' then null else p_set end, left(trim(p_reason), 200), 'approved', e.id,
            'correction', first_id, left(trim(p_reason), 300), e.id, now(), now());
  end if;
  txt := case p_set when 'none' then 'no leave' when 'full' then 'full-day ' || lower(p_type) || ' leave' else p_set || ' ' || lower(p_type) || ' leave (' ||
         case p_set when 'H1' then 'first' else 'second' end || ' half)' end;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' corrected ' || to_char(p_day, 'Dy DD Mon') || ' to ' || txt || ': ' || trim(p_reason) || '.', 'leaves'); end if;
end $$;

create or replace function public.hrms_save_leave_type(p_token uuid, p_name text, p_label text, p_paid boolean, p_quota numeric, p_half boolean, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); nm text := trim(coalesce(p_name, ''));
begin
  if nm = '' or length(nm) > 30 then raise exception 'Give the leave type a short name'; end if;
  if p_quota is not null and (p_quota < 0 or p_quota > 365) then raise exception 'Days per year must be 0 to 365'; end if;
  if nm = 'Comp off' and p_quota is not null then raise exception 'Comp off has no yearly quota: it is earned by working on weekly offs'; end if;
  insert into hrms_leave_types(name, paid, quota, half, active, sort, label)
  values (nm, p_paid, p_quota, p_half, p_active, (select coalesce(max(sort), 0) + 1 from hrms_leave_types), coalesce(nullif(trim(p_label), ''), nm || ' leave'))
  on conflict (name) do update set paid = excluded.paid, quota = excluded.quota, half = excluded.half, active = excluded.active,
     label = coalesce(nullif(trim(p_label), ''), hrms_leave_types.label);
end $$;

create or replace function public.hrms_set_leave_open(p_token uuid, p_emp text, p_type text, p_yr int, p_opening numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can set leave balances'; end if;
  if not exists (select 1 from hrms_leave_types where name = p_type and quota is not null) then raise exception 'This leave type has no yearly balance'; end if;
  insert into hrms_leave_open(emp, type, yr, opening, note, by_emp) values (p_emp, p_type, p_yr, coalesce(p_opening, 0), left(coalesce(p_note, ''), 200), e.id)
  on conflict (emp, type, yr) do update set opening = excluded.opening, note = excluded.note, by_emp = excluded.by_emp, at = now();
end $$;

-- ===== 2. Roster requests: change type (permanent / temporary / one-time swap) and clarification =====
alter table public.hrms_roster_req add column if not exists kind text not null default 'permanent';
alter table public.hrms_roster_req add column if not exists swap_old date;
alter table public.hrms_roster_req add column if not exists swap_new date;
alter table public.hrms_roster_req add column if not exists thread jsonb not null default '[]';
alter table public.hrms_roster_req drop constraint if exists hrms_roster_req_st_check;
alter table public.hrms_roster_req add constraint hrms_roster_req_st_check2 check (st in ('pending','approved','rejected','withdrawn','clarify'));
update public.hrms_roster_req set kind = 'temporary' where until is not null and kind = 'permanent';

-- weekly offs for the week of p_old with p_old moved to p_new (one-time swap); checks the dates
create or replace function public.hrms_swap_days(p_emp text, p_old date, p_new date) returns smallint[]
language plpgsql stable security definer set search_path = public as $$
declare mon date := p_old - ((extract(isodow from p_old)::int) - 1); d smallint[] := '{}'; k date;
begin
  if p_old is null or p_new is null then raise exception 'Choose both dates'; end if;
  if p_new < mon or p_new > mon + 6 then raise exception 'The new day off must be in the same week (Mon % to Sun %)', to_char(mon, 'DD Mon'), to_char(mon + 6, 'DD Mon'); end if;
  if not hrms_is_off(p_emp, p_old) then raise exception '% is not a weekly off for this person', to_char(p_old, 'Dy DD Mon'); end if;
  if hrms_is_off(p_emp, p_new) then raise exception '% is already a weekly off', to_char(p_new, 'Dy DD Mon'); end if;
  for k in select generate_series(mon, mon + 6, interval '1 day')::date loop
    if (k <> p_old and hrms_is_off(p_emp, k)) or k = p_new then d := d || extract(dow from k)::smallint; end if;
  end loop;
  return (select array_agg(distinct v order by v) from unnest(d) v);
end $$;

create or replace function public.hrms_request_swap(p_token uuid, p_old date, p_new date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[]; mon date := p_old - ((extract(isodow from p_old)::int) - 1);
begin
  if least(p_old, p_new) < hrms_today() then raise exception 'Both dates must be today or later'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if exists (select 1 from hrms_roster_req where emp = e.id and st in ('pending','clarify')) then raise exception 'You already have a request waiting. Withdraw it first to send a new one.'; end if;
  d := hrms_swap_days(e.id, p_old, p_new);
  insert into hrms_roster_req(emp, eff_from, until, off, reason, kind, swap_old, swap_new)
  values (e.id, greatest(mon, hrms_today()), mon + 6, d, left(trim(p_reason), 200), 'swap', p_old, p_new);
  perform hrms_note(x.id, e.name || ' asked to swap weekly off ' || to_char(p_old, 'Dy DD Mon') || ' for ' || to_char(p_new, 'Dy DD Mon') ||
    ' (that week only). Approve or reject it in Roster.', 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

create or replace function public.hrms_set_swap(p_token uuid, p_emp text, p_old date, p_new date, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[]; mon date := p_old - ((extract(isodow from p_old)::int) - 1); rid bigint;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  if least(p_old, p_new) < hrms_today() then raise exception 'For past dates use Past-date correction'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  d := hrms_swap_days(p_emp, p_old, p_new);
  rid := hrms_roster_apply_w(e.id, p_emp, greatest(mon, hrms_today()), d::int[], null, mon + 6,
           'One-time swap: ' || to_char(p_old, 'Dy DD Mon') || ' → ' || to_char(p_new, 'Dy DD Mon') || '. ' || trim(p_reason), 'admin');
  return rid;
end $$;

-- the original request function: also blocks while a request awaits clarification, and records the change type
create or replace function public.hrms_request_roster(p_token uuid, p_from date, p_days int[], p_until date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[];
begin
  if p_from is null or p_from < hrms_today() then raise exception 'The change must start today or later'; end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
  select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
  if cardinality(d) = 0 then raise exception 'No weekly off can only be set by Admin'; end if;
  if cardinality(d) > 6 then raise exception 'Choose your weekly off day(s)'; end if;
  if exists (select 1 from hrms_roster_req where emp = e.id and st in ('pending','clarify')) then raise exception 'You already have a request waiting. Withdraw it first to send a new one.'; end if;
  insert into hrms_roster_req(emp, eff_from, until, off, reason, kind) values (e.id, p_from, p_until, d, left(trim(p_reason), 200), case when p_until is null then 'permanent' else 'temporary' end);
  perform hrms_note(x.id, e.name || ' asked to change weekly off to ' || hrms_days_txt(d) || ' from ' || to_char(p_from, 'Dy DD Mon') ||
    case when p_until is not null then ' until ' || to_char(p_until, 'Dy DD Mon') else '' end || '. Approve or reject it in Roster.', 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

create or replace function public.hrms_withdraw_roster_req(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  update hrms_roster_req set st = 'withdrawn', decided_at = now() where id = p_id and emp = e.id and st in ('pending','clarify');
  if not found then raise exception 'Request not found'; end if;
end $$;

create or replace function public.hrms_decide_roster(p_token uuid, p_id bigint, p_ok boolean, p_reply text default '') returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); q public.hrms_roster_req; d smallint[];
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can approve roster changes'; end if;
  select * into q from hrms_roster_req where id = p_id and st in ('pending','clarify') for update;
  if q.id is null then raise exception 'Request not found or already decided'; end if;
  if q.emp = e.id and e.role <> 'admin' then raise exception 'Someone else must approve your own request'; end if;
  if p_ok then
    if q.kind = 'swap' then
      if q.swap_old < hrms_today() then raise exception 'The swap date has passed. Reject it, or record what happened with Past-date correction.'; end if;
      d := hrms_swap_days(q.emp, q.swap_old, q.swap_new);   -- checks the dates again against today's roster
      perform hrms_roster_apply(e.id, q.emp, greatest(q.eff_from, hrms_today()), d::int[], q.until,
        'One-time swap: ' || to_char(q.swap_old, 'Dy DD Mon') || ' → ' || to_char(q.swap_new, 'Dy DD Mon') || '. ' || q.reason, 'request');
    else
      if q.until is not null and q.until < hrms_today() then raise exception 'This request has already ended'; end if;
      perform hrms_roster_apply(e.id, q.emp, greatest(q.eff_from, hrms_today()), q.off::int[], q.until, 'Approved request: ' || q.reason, 'request');
    end if;
  end if;
  update hrms_roster_req set st = case when p_ok then 'approved' else 'rejected' end, by_emp = e.id, decided_at = now(), reply = left(coalesce(p_reply, ''), 200),
         thread = thread || jsonb_build_array(jsonb_build_object('by', e.id, 'at', now(), 'msg', case when p_ok then 'Approved' else 'Rejected' end ||
                    case when coalesce(p_reply, '') <> '' then ': ' || left(p_reply, 200) else '' end))
   where id = q.id;
  perform hrms_note(q.emp, e.name || case when p_ok then ' approved' else ' rejected' end || ' your ' ||
    case when q.kind = 'swap' then 'weekly off swap (' || to_char(q.swap_old, 'Dy DD Mon') || ' → ' || to_char(q.swap_new, 'Dy DD Mon') || ')'
         else 'weekly off change to ' || hrms_days_txt(q.off) || ' from ' || to_char(q.eff_from, 'Dy DD Mon') end ||
    case when coalesce(p_reply, '') <> '' then ': ' || p_reply else '' end || '.', 'roster');
end $$;

create or replace function public.hrms_clarify_roster(p_token uuid, p_id bigint, p_msg text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); q public.hrms_roster_req;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can ask for clarification'; end if;
  if coalesce(trim(p_msg), '') = '' then raise exception 'Write what you need to know'; end if;
  select * into q from hrms_roster_req where id = p_id and st = 'pending' for update;
  if q.id is null then raise exception 'Request not found or already decided'; end if;
  update hrms_roster_req set st = 'clarify', reply = left(trim(p_msg), 200),
         thread = thread || jsonb_build_array(jsonb_build_object('by', e.id, 'at', now(), 'msg', left(trim(p_msg), 300))) where id = q.id;
  perform hrms_note(q.emp, e.name || ' needs more information about your weekly off request: ' || trim(p_msg) || ' Reply in Roster.', 'roster');
end $$;

create or replace function public.hrms_reply_roster(p_token uuid, p_id bigint, p_msg text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); q public.hrms_roster_req;
begin
  if coalesce(trim(p_msg), '') = '' then raise exception 'Write your reply'; end if;
  select * into q from hrms_roster_req where id = p_id and emp = e.id and st = 'clarify' for update;
  if q.id is null then raise exception 'Request not found'; end if;
  update hrms_roster_req set st = 'pending', thread = thread || jsonb_build_array(jsonb_build_object('by', e.id, 'at', now(), 'msg', left(trim(p_msg), 300))) where id = q.id;
  perform hrms_note(x.id, e.name || ' replied about their weekly off request: ' || trim(p_msg), 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

create or replace function public.hrms_roster_reqs(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return (select coalesce(json_agg(json_build_object('id', q.id, 'kind', q.kind, 'swap_old', q.swap_old, 'swap_new', q.swap_new, 'thread', q.thread)), '[]')
    from hrms_roster_req q where q.emp = e.id or (e.role in ('admin','hr') and q.emp in (select hrms_scope(e))));
end $$;

-- ===== 3. Exit date and payroll rules =====
alter table public.hrms_employees add column if not exists exit_date date;
alter table public.hrms_employees add column if not exists exit_reason text not null default '';
alter table public.hrms_settings add column if not exists pay_rules jsonb not null default '{"lop_absent":false,"pf":false,"pt":false}';

create or replace function public.hrms_set_exit(p_token uuid, p_emp text, p_exit date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); x public.hrms_employees;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can record an exit'; end if;
  select * into x from hrms_employees where id = p_emp;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_exit is not null and p_exit < x.joined then raise exception 'Exit date is before the joining date'; end if;
  if p_exit is not null and exists (select 1 from hrms_payroll where emp = p_emp and st = 'approved' and ym > to_char(p_exit, 'YYYY-MM')) then
    raise exception 'Payroll after % is already approved for this person', to_char(p_exit, 'Mon YYYY'); end if;
  update hrms_employees set exit_date = p_exit, exit_reason = left(coalesce(p_reason, ''), 200) where id = p_emp;
  insert into hrms_pay_audit(by_emp, emp, ym, action, detail, reason)
  values (e.id, p_emp, to_char(coalesce(p_exit, hrms_today()), 'YYYY-MM'), 'exit', case when p_exit is null then 'Exit date removed' else 'Last working day ' || to_char(p_exit, 'DD Mon YYYY') end, coalesce(p_reason, ''));
end $$;

create or replace function public.hrms_set_pay_rules(p_token uuid, p_rules json) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  update hrms_settings set pay_rules = jsonb_build_object('lop_absent', coalesce((p_rules->>'lop_absent')::boolean, false),
         'pf', coalesce((p_rules->>'pf')::boolean, false), 'pt', coalesce((p_rules->>'pt')::boolean, false)), updated_at = now() where id = 1;
  insert into hrms_pay_audit(by_emp, emp, ym, action, detail) values (e.id, e.id, to_char(hrms_today(), 'YYYY-MM'), 'rules', 'Payroll rules: ' || p_rules::text);
end $$;

-- ===== 4. Pay adjustments: type, addition/deduction, approval =====
alter table public.hrms_adj add column if not exists kind text not null default '';
alter table public.hrms_adj add column if not exists st text not null default 'approved';
alter table public.hrms_adj add column if not exists dec_by text;
alter table public.hrms_adj add column if not exists dec_at timestamptz;
alter table public.hrms_adj add column if not exists dec_note text not null default '';
alter table public.hrms_adj drop constraint if exists hrms_adj_st_check;
alter table public.hrms_adj add constraint hrms_adj_st_check check (st in ('pending','approved','rejected','cancelled'));
update public.hrms_adj set kind = case when amt >= 0 then 'Bonus' else 'Approved deduction' end where kind = '';

create or replace function public.hrms_adj_kinds() returns text[] language sql immutable as $$
  select array['Sales incentive','Performance incentive','Bonus','Overtime','Reimbursement','Other allowance',
               'Approved deduction','Unpaid leave / LOP adjustment','Approved recovery','Other authorised deduction'] $$;

create or replace function public.hrms_add_adj2(p_token uuid, p_emp text, p_ym text, p_kind text, p_amt numeric, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); ded boolean; aid bigint; st_ text;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can adjust pay'; end if;
  if not (p_kind = any (hrms_adj_kinds())) then raise exception 'Unknown adjustment type'; end if;
  if coalesce(p_amt, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if coalesce(p_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Unknown month'; end if;
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = p_ym and st = 'approved') then
    raise exception 'The % payroll is approved and locked. Add it to an open month, or Admin can use Correct payroll.', hrms_ym_label(p_ym); end if;
  ded := p_kind in ('Approved deduction','Unpaid leave / LOP adjustment','Approved recovery','Other authorised deduction');
  st_ := case when e.role = 'admin' then 'approved' else 'pending' end;
  insert into hrms_adj(emp, ym, amt, reason, by_emp, kind, st, dec_by, dec_at)
  values (p_emp, p_ym, case when ded then -round(p_amt) else round(p_amt) end, left(trim(p_reason), 120), e.id, p_kind, st_,
          case when st_ = 'approved' then e.id end, case when st_ = 'approved' then now() end)
  returning id into aid;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, p_emp, p_ym, 'adjustment', case when ded then -round(p_amt) else round(p_amt) end, p_kind || case when st_ = 'pending' then ' (waiting for Admin approval)' else '' end, trim(p_reason));
  if st_ = 'approved' then
    perform hrms_note(p_emp, p_kind || ' of ' || hrms_fmt_inr(round(p_amt)) || case when ded then ' deducted from' else ' added to' end || ' your ' ||
                      hrms_ym_label(p_ym) || ' pay: ' || trim(p_reason) || '.', 'payslip');
  else
    perform hrms_note(x.id, e.name || ' added ' || lower(p_kind) || ' of ' || hrms_fmt_inr(round(p_amt)) || ' for ' || (select name from hrms_employees where id = p_emp) ||
                      ' (' || hrms_ym_label(p_ym) || '). Approve it in Payroll.', 'payroll') from hrms_employees x where x.active and x.role = 'admin';
  end if;
  return aid;
end $$;

create or replace function public.hrms_decide_adj(p_token uuid, p_id bigint, p_ok boolean, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); a public.hrms_adj;
begin
  select * into a from hrms_adj where id = p_id for update;
  if a.id is null or a.st <> 'pending' then raise exception 'Adjustment not found or already decided'; end if;
  if p_ok and exists (select 1 from hrms_payroll where emp = a.emp and ym = a.ym and st = 'approved') then
    raise exception 'The % payroll is already approved and locked', hrms_ym_label(a.ym); end if;
  update hrms_adj set st = case when p_ok then 'approved' else 'rejected' end, dec_by = e.id, dec_at = now(), dec_note = left(coalesce(p_note, ''), 200) where id = a.id;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, a.emp, a.ym, case when p_ok then 'adj_approved' else 'adj_rejected' end, a.amt, a.kind, coalesce(p_note, ''));
  if p_ok then perform hrms_note(a.emp, a.kind || ' of ' || hrms_fmt_inr(abs(a.amt)) || case when a.amt < 0 then ' deducted from' else ' added to' end ||
                    ' your ' || hrms_ym_label(a.ym) || ' pay: ' || a.reason || '.', 'payslip'); end if;
end $$;

-- removing an adjustment keeps it as "cancelled" (nothing is deleted)
create or replace function public.hrms_delete_adj(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); a public.hrms_adj;
begin
  select * into a from hrms_adj where id = p_id;
  if a.id is null then return; end if;
  if exists (select 1 from hrms_payroll where emp = a.emp and ym = a.ym and st = 'approved') then raise exception 'The % payroll is approved and locked', hrms_ym_label(a.ym); end if;
  update hrms_adj set st = 'cancelled', dec_by = e.id, dec_at = now() where id = p_id;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail) values (e.id, a.emp, a.ym, 'adj_cancelled', a.amt, coalesce(nullif(a.kind, ''), 'Adjustment') || ': ' || a.reason);
  if a.emp <> e.id then perform hrms_note(a.emp, e.name || ' removed a pay adjustment: ' || a.reason || '.', 'payslip'); end if;
end $$;

-- the old entry point keeps working (bonus / deduction)
create or replace function public.hrms_add_adj(p_token uuid, p_emp text, p_ym text, p_amt numeric, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform hrms_add_adj2(p_token, p_emp, p_ym, case when p_amt >= 0 then 'Bonus' else 'Approved deduction' end, abs(p_amt), p_reason);
end $$;

-- ===== 5. Arrears: kept apart from the original payroll =====
create table if not exists public.hrms_arrears (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  of_ym text not null,            -- the approved month the difference belongs to
  pay_ym text not null,           -- the open month that pays it
  approved_gross numeric not null, revised_gross numeric not null, amt numeric not null,
  rev_id bigint,                  -- the salary revision that caused it
  reason text not null,
  st text not null default 'approved' check (st in ('pending','approved','rejected','cancelled')),
  by_emp text not null, at timestamptz not null default now(), dec_by text, dec_at timestamptz);
create index if not exists hrms_arrears_emp on public.hrms_arrears(emp, pay_ym);
alter table public.hrms_arrears enable row level security;
revoke all on public.hrms_arrears from anon, authenticated;

create or replace function public.hrms_add_arrears(p_token uuid, p_emp text, p_pay_ym text, p_items json, p_reason text, p_rev bigint default null) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); it json; n int := 0; s public.hrms_payroll; amt numeric; st_ text; tot numeric := 0;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can record arrears'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if coalesce(p_pay_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Choose the month that pays the arrears'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = p_pay_ym and st = 'approved') then
    raise exception 'The % payroll is already approved. Choose an open month.', hrms_ym_label(p_pay_ym); end if;
  st_ := case when e.role = 'admin' then 'approved' else 'pending' end;
  for it in select * from json_array_elements(p_items) loop
    select * into s from hrms_payroll where emp = p_emp and ym = it->>'of' and st = 'approved';
    if s.id is null then raise exception 'Arrears are for approved months; % is not approved', hrms_ym_label(it->>'of'); end if;
    if (it->>'of') >= p_pay_ym then raise exception 'Arrears for % must be paid in a later month', hrms_ym_label(it->>'of'); end if;
    amt := round((it->>'revised')::numeric) - s.gross;
    continue when amt = 0;
    if exists (select 1 from hrms_arrears a where a.emp = p_emp and a.of_ym = it->>'of' and a.rev_id is not distinct from p_rev and a.st in ('pending','approved') and p_rev is not null) then
      raise exception 'Arrears for % from this revision are already recorded', hrms_ym_label(it->>'of'); end if;
    insert into hrms_arrears(emp, of_ym, pay_ym, approved_gross, revised_gross, amt, rev_id, reason, st, by_emp, dec_by, dec_at)
    values (p_emp, it->>'of', p_pay_ym, s.gross, round((it->>'revised')::numeric), amt, p_rev, left(trim(p_reason), 200), st_,
            e.id, case when st_ = 'approved' then e.id end, case when st_ = 'approved' then now() end);
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
    values (e.id, p_emp, p_pay_ym, 'arrears', amt, 'Arrears for ' || hrms_ym_label(it->>'of') || ': approved gross ' || hrms_fmt_inr(s.gross) ||
            ', revised ' || hrms_fmt_inr(round((it->>'revised')::numeric)) || case when st_ = 'pending' then ' (waiting for Admin approval)' else '' end, trim(p_reason));
    n := n + 1; tot := tot + amt;
  end loop;
  if n > 0 and st_ = 'approved' then perform hrms_note(p_emp, 'Arrears of ' || hrms_fmt_inr(tot) || ' added to your ' || hrms_ym_label(p_pay_ym) || ' pay: ' || trim(p_reason) || '.', 'payslip'); end if;
  return n;
end $$;

create or replace function public.hrms_decide_arrears(p_token uuid, p_id bigint, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); a public.hrms_arrears;
begin
  if p_st not in ('approved','rejected','cancelled') then raise exception 'Unknown decision'; end if;
  select * into a from hrms_arrears where id = p_id for update;
  if a.id is null then raise exception 'Arrears not found'; end if;
  if exists (select 1 from hrms_payroll where emp = a.emp and ym = a.pay_ym and st = 'approved') then raise exception 'The % payroll is already approved and locked', hrms_ym_label(a.pay_ym); end if;
  if p_st = 'approved' and a.st <> 'pending' then raise exception 'Already decided'; end if;
  update hrms_arrears set st = p_st, dec_by = e.id, dec_at = now() where id = a.id;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail) values (e.id, a.emp, a.pay_ym, 'arrears_' || p_st, a.amt, 'Arrears for ' || hrms_ym_label(a.of_ym));
end $$;

-- ===== 6. Payroll workflow per month, payslip records, payroll component lines =====
create table if not exists public.hrms_payroll_run (
  ym text primary key, stage text not null default 'prep' check (stage in ('prep','review','approved')),
  review_by text, review_at timestamptz, appr_by text, appr_at timestamptz, slips_by text, slips_at timestamptz, note text not null default '');
alter table public.hrms_payroll_run enable row level security;
revoke all on public.hrms_payroll_run from anon, authenticated;

create table if not exists public.hrms_payslips (
  emp text not null references public.hrms_employees(id) on delete cascade, ym text not null, version int not null,
  net numeric not null, by_emp text not null, at timestamptz not null default now(), primary key (emp, ym, version));
alter table public.hrms_payslips enable row level security;
revoke all on public.hrms_payslips from anon, authenticated;

create table if not exists public.hrms_payroll_lines (
  payroll_id bigint not null references public.hrms_payroll(id) on delete cascade,
  seq int not null, kind text not null check (kind in ('earning','deduction')), name text not null, amount numeric not null,
  primary key (payroll_id, seq));
alter table public.hrms_payroll_lines enable row level security;
revoke all on public.hrms_payroll_lines from anon, authenticated;

create or replace function public.hrms_snap_put(p_by text, it json, p_version int, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare x public.hrms_employees; sid bigint; v_ym text := it->>'ym'; ln json; i int := 0;
begin
  select * into x from hrms_employees where id = it->>'emp';
  if x.id is null then raise exception 'Employee not found'; end if;
  if coalesce(v_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Unknown month'; end if;
  if v_ym > to_char(hrms_today(), 'YYYY-MM') then raise exception 'A future month cannot be approved'; end if;
  if coalesce((it->>'net')::numeric, -1) < 0 or coalesce((it->>'gross')::numeric, -1) < 0 then raise exception 'Payroll amounts are missing'; end if;
  insert into hrms_payroll(emp, ym, version, gross, net, wd, paid_days, lop_days, ded, bonus, inc, ot, data, reason, by_emp)
  values (x.id, v_ym, p_version, round((it->>'gross')::numeric), round((it->>'net')::numeric), (it->>'wd')::int, (it->>'paid_days')::numeric,
          (it->>'lop_days')::numeric, coalesce((it->>'ded')::numeric, 0), coalesce((it->>'bonus')::numeric, 0), coalesce((it->>'inc')::numeric, 0),
          coalesce((it->>'ot')::numeric, 0), coalesce((it->'data')::jsonb, '{}'), coalesce(p_reason, ''), p_by)
  returning id into sid;
  for ln in select * from json_array_elements(coalesce(it->'lines', '[]')) loop
    i := i + 1;
    insert into hrms_payroll_lines(payroll_id, seq, kind, name, amount)
    values (sid, i, case when ln->>'kind' = 'deduction' then 'deduction' else 'earning' end, left(coalesce(ln->>'name', ''), 80), round(coalesce((ln->>'amount')::numeric, 0)));
  end loop;
  return sid;
end $$;

create or replace function public.hrms_payroll_stage(p_token uuid, p_ym text, p_action text) returns text
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); r public.hrms_payroll_run; n int := 0;
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can run payroll'; end if;
  if coalesce(p_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' or p_ym > to_char(hrms_today(), 'YYYY-MM') then raise exception 'Unknown month'; end if;
  insert into hrms_payroll_run(ym) values (p_ym) on conflict do nothing;
  select * into r from hrms_payroll_run where ym = p_ym for update;
  if p_action = 'review' then
    if r.stage <> 'prep' then raise exception 'Payroll for % is already %', hrms_ym_label(p_ym), case r.stage when 'review' then 'in review' else 'approved' end; end if;
    update hrms_payroll_run set stage = 'review', review_by = e.id, review_at = now() where ym = p_ym;
    perform hrms_note(x.id, e.name || ' sent the ' || hrms_ym_label(p_ym) || ' payroll for approval.', 'payroll') from hrms_employees x where x.active and x.role = 'admin' and x.id <> e.id;
  elsif p_action = 'reopen' then
    if e.role <> 'admin' then raise exception 'Only Admin can send payroll back'; end if;
    if r.stage <> 'review' then raise exception 'Only payroll in review can be sent back'; end if;
    update hrms_payroll_run set stage = 'prep' where ym = p_ym;
  elsif p_action = 'slips' then
    insert into hrms_payslips(emp, ym, version, net, by_emp)
    select s.emp, s.ym, s.version, s.net, e.id from hrms_payroll s where s.ym = p_ym and s.st = 'approved'
    on conflict do nothing;
    get diagnostics n = row_count;
    if n = 0 then raise exception 'No new approved payroll to generate payslips for'; end if;
    update hrms_payroll_run set slips_by = e.id, slips_at = now() where ym = p_ym;
    perform hrms_note(s.emp, 'Your ' || hrms_ym_label(p_ym) || ' payslip is ready. Open Payslip to view or download it.', 'payslip')
      from hrms_payroll s where s.ym = p_ym and s.st = 'approved' and exists (select 1 from hrms_payslips p where p.emp = s.emp and p.ym = s.ym and p.version = s.version and p.at > now() - interval '5 seconds');
  else raise exception 'Unknown action'; end if;
  insert into hrms_pay_audit(by_emp, emp, ym, action, detail) values (e.id, e.id, p_ym, 'stage_' || p_action,
     case p_action when 'review' then 'Sent for approval' when 'reopen' then 'Sent back to preparation' else n || ' payslips generated' end);
  return (select stage from hrms_payroll_run where ym = p_ym);
end $$;

-- approval: the month must be prepared and sent for review first (Admin approval is stage 3)
create or replace function public.hrms_approve_payroll(p_token uuid, p_items json) returns int
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); it json; n int := 0; yms text[] := '{}'; y text;
begin
  for it in select * from json_array_elements(p_items) loop
    if not ((it->>'ym') = any (yms)) then yms := yms || (it->>'ym'); end if;
  end loop;
  foreach y in array yms loop
    if not exists (select 1 from hrms_payroll_run where ym = y and stage in ('review','approved')) then
      raise exception 'Send the % payroll for review first', hrms_ym_label(y); end if;
  end loop;
  for it in select * from json_array_elements(p_items) loop
    continue when exists (select 1 from hrms_payroll where emp = it->>'emp' and ym = it->>'ym' and st = 'approved');
    perform hrms_snap_put(e.id, it, 1, '');
    insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail)
    values (e.id, it->>'emp', it->>'ym', 'approved', round((it->>'net')::numeric), 'Gross ' || hrms_fmt_inr(round((it->>'gross')::numeric)) || ', net ' || hrms_fmt_inr(round((it->>'net')::numeric)));
    n := n + 1;
  end loop;
  update hrms_payroll_run set stage = 'approved', appr_by = e.id, appr_at = now() where ym = any (yms);
  return n;
end $$;

-- ===== 7. Everything the new screens need, in one call =====
create or replace function public.hrms_hr_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); boss boolean := e.role in ('admin','hr');
begin
  return json_build_object(
    'leave_types', (select coalesce(json_agg(json_build_object('name', t.name, 'label', t.label, 'paid', t.paid, 'quota', t.quota, 'half', t.half, 'active', t.active) order by t.sort, t.name), '[]') from hrms_leave_types t),
    'leaves', (select coalesce(json_agg(json_build_object('id', l.id, 'emp', l.emp, 'type', l.type, 'from', l.from_d, 'to', l.to_d, 'half', l.half,
        'reason', l.reason, 'st', l.st, 'applied', l.applied, 'by', l.by_emp, 'src', l.src, 'corr_of', l.corr_of, 'corr_reason', l.corr_reason,
        'corr_by', l.corr_by, 'corr_at', l.corr_at, 'dec_at', l.dec_at) order by l.id desc), '[]')
        from hrms_leaves l where l.emp in (select hrms_scope(e))),
    'leave_open', (select coalesce(json_agg(json_build_object('emp', o.emp, 'type', o.type, 'yr', o.yr, 'opening', o.opening, 'note', o.note)), '[]')
        from hrms_leave_open o where o.emp in (select hrms_scope(e))),
    'adj', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'ym', a.ym, 'amt', a.amt, 'reason', a.reason, 'kind', a.kind, 'st', a.st,
        'by', a.by_emp, 'at', a.at, 'dec_by', a.dec_by, 'dec_at', a.dec_at, 'dec_note', a.dec_note) order by a.at), '[]')
        from hrms_adj a where boss or a.emp = e.id),
    'arrears', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'of', a.of_ym, 'pay', a.pay_ym, 'approved_gross', a.approved_gross,
        'revised_gross', a.revised_gross, 'amt', a.amt, 'rev', a.rev_id, 'reason', a.reason, 'st', a.st, 'by', a.by_emp, 'at', a.at) order by a.at), '[]')
        from hrms_arrears a where boss or a.emp = e.id),
    'runs', (select coalesce(json_agg(row_to_json(r)), '[]') from hrms_payroll_run r),
    'slips', (select coalesce(json_agg(json_build_object('emp', p.emp, 'ym', p.ym, 'version', p.version, 'net', p.net, 'by', p.by_emp, 'at', p.at)), '[]')
        from hrms_payslips p where boss or p.emp = e.id),
    'exits', (select coalesce(json_object_agg(x.id, json_build_object('date', x.exit_date, 'reason', x.exit_reason)), '{}')
        from hrms_employees x where x.exit_date is not null and x.id in (select hrms_scope(e))),
    'rules', (select pay_rules from hrms_settings where id = 1),
    'roster_reqs', hrms_roster_reqs(p_token));
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_leave_units(hrms_leaves)','hrms_leave_used(text,text,integer,boolean)','hrms_leave_check(text,text,date,date,text,bigint,boolean)',
      'hrms_swap_days(text,date,date)','hrms_adj_kinds()','hrms_snap_put(text,json,integer,text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['hrms_apply_leave(uuid,text,date,date,text,text)','hrms_update_leave(uuid,bigint,text,date,date,text,text,text)','hrms_decide_leave(uuid,bigint,text)',
      'hrms_leave_fix(uuid,text,date,text,text,text)','hrms_save_leave_type(uuid,text,text,boolean,numeric,boolean,boolean)','hrms_set_leave_open(uuid,text,text,integer,numeric,text)',
      'hrms_request_swap(uuid,date,date,text)','hrms_set_swap(uuid,text,date,date,text)','hrms_request_roster(uuid,date,integer[],date,text)','hrms_withdraw_roster_req(uuid,bigint)',
      'hrms_decide_roster(uuid,bigint,boolean,text)','hrms_clarify_roster(uuid,bigint,text)','hrms_reply_roster(uuid,bigint,text)','hrms_roster_reqs(uuid)',
      'hrms_set_exit(uuid,text,date,text)','hrms_set_pay_rules(uuid,json)','hrms_add_adj2(uuid,text,text,text,numeric,text)','hrms_decide_adj(uuid,bigint,boolean,text)',
      'hrms_delete_adj(uuid,bigint)','hrms_add_adj(uuid,text,text,numeric,text)','hrms_add_arrears(uuid,text,text,json,text,bigint)','hrms_decide_arrears(uuid,bigint,text)',
      'hrms_payroll_stage(uuid,text,text)','hrms_approve_payroll(uuid,json)','hrms_hr_data(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

-- ===== 8. "No weekly off" needs Admin; company details for payslips =====
create or replace function public.hrms_save_roster(p_token uuid, p_emp text, p_from date, p_days int[], p_weeks jsonb, p_until date, p_note text, p_notify boolean)
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can change the roster'; end if;
  if (p_weeks is null or jsonb_typeof(p_weeks) <> 'array' or jsonb_array_length(p_weeks) = 0) and cardinality(coalesce(p_days, '{}')) = 0 and e.role <> 'admin' then
    raise exception 'Only Admin can approve No weekly off'; end if;
  if cardinality(coalesce(p_days, '{}')) = 0 and (p_weeks is null or jsonb_typeof(p_weeks) <> 'array' or jsonb_array_length(p_weeks) = 0) and coalesce(trim(p_note), '') = '' then
    raise exception 'Give a reason for No weekly off'; end if;
  perform set_config('hrms.quiet', case when coalesce(p_notify, true) then '0' else '1' end, true);
  return hrms_roster_apply_w(e.id, p_emp, p_from, p_days, p_weeks, p_until, p_note, 'admin');
end $$;

create or replace function public.hrms_set_pay_rules(p_token uuid, p_rules json) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  update hrms_settings set pay_rules = jsonb_build_object('lop_absent', coalesce((p_rules->>'lop_absent')::boolean, false),
         'pf', coalesce((p_rules->>'pf')::boolean, false), 'pt', coalesce((p_rules->>'pt')::boolean, false),
         'company', left(coalesce(p_rules->>'company', pay_rules->>'company', 'Chefpy'), 80),
         'address', left(coalesce(p_rules->>'address', pay_rules->>'address', ''), 200)), updated_at = now() where id = 1;
  insert into hrms_pay_audit(by_emp, emp, ym, action, detail) values (e.id, e.id, to_char(hrms_today(), 'YYYY-MM'), 'rules', 'Payroll rules: ' || p_rules::text);
end $$;
revoke all on function public.hrms_set_pay_rules(uuid,json) from public;
grant execute on function public.hrms_set_pay_rules(uuid,json) to anon, authenticated;

-- removing a leave keeps the record as "cancelled" with who and when (history is never deleted)
create or replace function public.hrms_delete_leave(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); l public.hrms_leaves;
begin
  update hrms_leaves set st = 'cancelled', corr_by = e.id, corr_at = now(), corr_reason = coalesce(corr_reason, 'Cancelled by Admin')
   where id = p_id and st in ('pending','approved','rejected') returning * into l;
  if l.id is not null and l.emp <> e.id then
    perform hrms_note(l.emp, e.name || ' cancelled your ' || lower(l.type) || ' leave for ' || to_char(l.from_d, 'Dy DD Mon') || '.', 'leaves'); end if;
end $$;
-- ---------- Dec 10 (b): future-date override (one-day change) — separate from past-date correction ----------
create table if not exists public.hrms_day_override (
  id bigserial primary key,
  emp text not null references public.hrms_employees(id) on delete cascade,
  day date not null,
  set_to text not null check (set_to in ('off','work','leave_full','H1','H2')),
  ltype text,                         -- leave type for leave overrides
  orig text not null,                 -- status before the override (from the roster and leave records)
  leave_id bigint,                    -- the approved leave record a leave override created
  reason text not null,
  st text not null default 'active' check (st in ('active','cancelled','replaced')),
  by_emp text not null, at timestamptz not null default now(),
  end_by text, end_at timestamptz, end_reason text, replaced_by bigint,
  req_id bigint);                     -- the employee request it came from, if any
create unique index if not exists hrms_day_override_one on public.hrms_day_override(emp, day) where st = 'active';
alter table public.hrms_day_override enable row level security;
revoke all on public.hrms_day_override from anon, authenticated;

-- the regular roster for a date (past corrections + weekly off pattern), without one-day overrides
create or replace function public.hrms_is_off_base(p_emp text, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select f.kind = 'roster_off' from hrms_fixes f where f.emp = p_emp and f.day = p_day and f.kind in ('roster_off','roster_work') and f.rev_at is null order by f.id desc limit 1),
    extract(dow from p_day)::smallint = any (hrms_off_on(p_emp, p_day))) $$;

-- weekly off on a date: past-date corrections first, then a one-day override, then the regular pattern
create or replace function public.hrms_is_off(p_emp text, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select f.kind = 'roster_off' from hrms_fixes f where f.emp = p_emp and f.day = p_day and f.kind in ('roster_off','roster_work') and f.rev_at is null order by f.id desc limit 1),
    (select o.set_to = 'off' from hrms_day_override o where o.emp = p_emp and o.day = p_day and o.st = 'active'),
    extract(dow from p_day)::smallint = any (hrms_off_on(p_emp, p_day))) $$;

create or replace function public.hrms_ovr_word(p text, t text) returns text language sql immutable as $$
  select case p when 'off' then 'Weekly off' when 'work' then 'Working day' when 'leave_full' then 'Full-day ' || lower(coalesce(t, '')) || ' leave'
              when 'H1' then 'First-half ' || lower(coalesce(t, '')) || ' leave (H1)' when 'H2' then 'Second-half ' || lower(coalesce(t, '')) || ' leave (H2)' else p end $$;

-- internal: end an active override (cancel or replace); its leave record is kept as cancelled
create or replace function public.hrms_ovr_end(p_by text, o public.hrms_day_override, p_st text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update hrms_day_override set st = p_st, end_by = p_by, end_at = now(), end_reason = left(coalesce(p_reason, ''), 300) where id = o.id;
  if o.leave_id is not null then
    update hrms_leaves set st = 'cancelled', corr_by = p_by, corr_at = now(), corr_reason = 'One-day override ' || case p_st when 'replaced' then 'changed' else 'cancelled' end || ': ' || coalesce(p_reason, '')
     where id = o.leave_id and st in ('approved','pending');
  end if;
end $$;

-- internal: put a one-day override in place (used by Admin directly and by approving an employee's one-day request)
create or replace function public.hrms_ovr_put(e public.hrms_employees, p_emp text, p_day date, p_set text, p_type text, p_reason text, p_req bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare x public.hrms_employees; cur public.hrms_day_override; base_off boolean; orig text; lid bigint; oid bigint; lv record; h text;
begin
  select * into x from hrms_employees where id = p_emp;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_set not in ('off','work','leave_full','H1','H2') then raise exception 'Choose what the date becomes'; end if;
  if p_day is null or p_day < hrms_today() then raise exception 'One-day overrides are for today or future dates. For earlier dates use Past-date correction.'; end if;
  if x.joined is not null and p_day < x.joined then raise exception '% is before % joined', to_char(p_day, 'Dy DD Mon YYYY'), x.name; end if;
  if x.exit_date is not null and p_day > x.exit_date then raise exception '% is after % leaves (%)', to_char(p_day, 'Dy DD Mon YYYY'), x.name, to_char(x.exit_date, 'DD Mon YYYY'); end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = to_char(p_day, 'YYYY-MM') and st = 'approved') then
    raise exception 'The % payroll is approved and locked', hrms_ym_label(to_char(p_day, 'YYYY-MM')); end if;
  if exists (select 1 from hrms_payouts where emp = p_emp and ym = to_char(p_day, 'YYYY-MM')) then
    raise exception '%''s salary for % is already paid, so that month''s roster cannot change', x.name, hrms_ym_label(to_char(p_day, 'YYYY-MM')); end if;
  select * into cur from hrms_day_override where emp = p_emp and day = p_day and st = 'active' for update;
  base_off := hrms_is_off_base(p_emp, p_day);
  -- what the date was before any override: weekly off / working day, plus leave already on it
  select string_agg(case when l.half is null then 'full-day ' else l.half || ' ' end || lower(l.type) || ' leave (' || l.st || ')', ', ') into h
    from hrms_leaves l where l.emp = p_emp and l.st in ('approved','pending') and l.from_d <= p_day and l.to_d >= p_day and (cur.leave_id is null or l.id <> cur.leave_id);
  orig := case when base_off then 'Weekly off' else 'Working day' end || coalesce(' with ' || h, '');
  if p_set = 'off' and h is not null then raise exception '% already has %. Cancel or correct that leave first.', to_char(p_day, 'Dy DD Mon'), h; end if;
  if p_set in ('leave_full','H1','H2') then
    if p_type is null or not exists (select 1 from hrms_leave_types where name = p_type and active) then raise exception 'Choose the leave type'; end if;
    if p_set in ('H1','H2') and not (select half from hrms_leave_types where name = p_type) then raise exception '% cannot be taken as a half day', p_type; end if;
    if h is not null then raise exception '% already has %. Cancel or correct that leave first.', to_char(p_day, 'Dy DD Mon'), h; end if;
    if base_off then raise exception '% is a weekly off. Make it a working day instead, or choose a working date.', to_char(p_day, 'Dy DD Mon'); end if;
  end if;
  if p_set = 'off' and base_off and cur.id is null then raise exception '% is already a weekly off', to_char(p_day, 'Dy DD Mon'); end if;
  if p_set = 'work' and not base_off and cur.id is null then raise exception '% is already a working day', to_char(p_day, 'Dy DD Mon'); end if;
  if cur.id is not null and cur.set_to = p_set and coalesce(cur.ltype, '') = coalesce(p_type, '') then raise exception 'This override is already in place'; end if;
  if cur.id is not null then perform hrms_ovr_end(e.id, cur, 'replaced', p_reason); end if;
  if p_set in ('leave_full','H1','H2') then
    insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, by_emp, src, corr_reason, corr_by, corr_at, dec_at)
    values (p_emp, p_type, p_day, p_day, case when p_set = 'leave_full' then null else p_set end, left(trim(p_reason), 200), 'approved', e.id,
            'override', 'One-day override by ' || e.name, e.id, now(), now()) returning id into lid;
  end if;
  insert into hrms_day_override(emp, day, set_to, ltype, orig, leave_id, reason, by_emp, req_id)
  values (p_emp, p_day, p_set, case when p_set in ('leave_full','H1','H2') then p_type end, orig, lid, left(trim(p_reason), 300), e.id, p_req) returning id into oid;
  if cur.id is not null then update hrms_day_override set replaced_by = oid where id = cur.id; end if;
  if p_emp <> e.id then
    perform hrms_note(p_emp, e.name || ' changed ' || to_char(p_day, 'Dy DD Mon') || ' to ' || hrms_ovr_word(p_set, p_type) ||
      ' (that date only; your regular weekly off is unchanged). Reason: ' || left(trim(p_reason), 120), 'roster');
  end if;
  return oid;
end $$;

create or replace function public.hrms_set_override(p_token uuid, p_emp text, p_day date, p_set text, p_type text, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  return hrms_ovr_put(e, p_emp, p_day, p_set, nullif(p_type, ''), p_reason, null);
end $$;

create or replace function public.hrms_cancel_override(p_token uuid, p_id bigint, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token); o public.hrms_day_override;
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for cancelling'; end if;
  select * into o from hrms_day_override where id = p_id and st = 'active' for update;
  if o.id is null then raise exception 'Override not found or already ended'; end if;
  if o.day < hrms_today() then raise exception 'This date has passed. Use Past-date correction to change what happened.'; end if;
  if exists (select 1 from hrms_payroll where emp = o.emp and ym = to_char(o.day, 'YYYY-MM') and st = 'approved') then
    raise exception 'The % payroll is approved and locked', hrms_ym_label(to_char(o.day, 'YYYY-MM')); end if;
  if exists (select 1 from hrms_payouts where emp = o.emp and ym = to_char(o.day, 'YYYY-MM')) then
    raise exception 'The salary for % is already paid, so that month''s roster cannot change', hrms_ym_label(to_char(o.day, 'YYYY-MM')); end if;
  perform hrms_ovr_end(e.id, o, 'cancelled', p_reason);
  if o.emp <> e.id then perform hrms_note(o.emp, e.name || ' cancelled the change for ' || to_char(o.day, 'Dy DD Mon') || '; your regular roster applies. Reason: ' || left(trim(p_reason), 120), 'roster'); end if;
end $$;

-- employees: ask for one date off (a one-day override once approved)
create or replace function public.hrms_request_oneday(p_token uuid, p_day date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if p_day is null or p_day < hrms_today() then raise exception 'Choose today or a later date'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if hrms_is_off(e.id, p_day) then raise exception '% is already your weekly off', to_char(p_day, 'Dy DD Mon YYYY'); end if;
  if exists (select 1 from hrms_roster_req where emp = e.id and st in ('pending','clarify')) then raise exception 'You already have a request waiting. Withdraw it first to send a new one.'; end if;
  insert into hrms_roster_req(emp, eff_from, until, off, reason, kind, swap_new) values (e.id, p_day, p_day, '{}', left(trim(p_reason), 200), 'oneday', p_day);
  perform hrms_note(x.id, e.name || ' (' || e.id || ') asked for ' || to_char(p_day, 'Day DD Mon YYYY') || ' off (that date only). Approve or reject it in Roster.', 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

-- requests: a single date must match the weekday asked for
create or replace function public.hrms_request_roster(p_token uuid, p_from date, p_days int[], p_until date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); d smallint[];
begin
  if p_from is null or p_from < hrms_today() then raise exception 'The change must start today or later'; end if;
  if p_until is not null and p_until < p_from then raise exception 'The end date is before the start date'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if exists (select 1 from unnest(coalesce(p_days, '{}')) v where v < 0 or v > 6) then raise exception 'Unknown day'; end if;
  select coalesce(array_agg(distinct v::smallint order by v::smallint), '{}') into d from unnest(coalesce(p_days, '{}')) v;
  if cardinality(d) = 0 then raise exception 'No weekly off can only be set by Admin'; end if;
  if cardinality(d) > 6 then raise exception 'Choose your weekly off day(s)'; end if;
  if p_until is not null and p_until - p_from < 6 and not exists (select 1 from generate_series(p_from, p_until, interval '1 day') g where extract(dow from g)::smallint = any (d)) then
    raise exception '% to % has no %. To take one date off, choose "One day off".',
      to_char(p_from, 'Dy DD Mon'), to_char(p_until, 'Dy DD Mon'), hrms_days_txt(d); end if;
  if exists (select 1 from hrms_roster_req where emp = e.id and st in ('pending','clarify')) then raise exception 'You already have a request waiting. Withdraw it first to send a new one.'; end if;
  insert into hrms_roster_req(emp, eff_from, until, off, reason, kind) values (e.id, p_from, p_until, d, left(trim(p_reason), 200), case when p_until is null then 'permanent' else 'temporary' end);
  perform hrms_note(x.id, e.name || ' (' || e.id || ') asked to change weekly off to ' || hrms_days_txt(d) || ' from ' || to_char(p_from, 'Dy DD Mon') ||
    case when p_until is not null then ' until ' || to_char(p_until, 'Dy DD Mon') else '' end || '. Approve or reject it in Roster.', 'roster')
    from hrms_employees x where x.active and x.role in ('admin','hr') and x.id <> e.id;
end $$;

-- approval: one-day requests become overrides; a temporary request whose dates hold none of the asked weekdays is refused
create or replace function public.hrms_decide_roster(p_token uuid, p_id bigint, p_ok boolean, p_reply text default '') returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); q public.hrms_roster_req; d smallint[];
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can approve roster changes'; end if;
  select * into q from hrms_roster_req where id = p_id and st in ('pending','clarify') for update;
  if q.id is null then raise exception 'Request not found or already decided'; end if;
  if q.emp = e.id and e.role <> 'admin' then raise exception 'Someone else must approve your own request'; end if;
  if p_ok then
    if q.kind = 'oneday' then
      perform hrms_ovr_put(e, q.emp, q.swap_new, 'off', null, 'Approved request: ' || q.reason, q.id);
    elsif q.kind = 'swap' then
      if q.swap_old < hrms_today() then raise exception 'The swap date has passed. Reject it, or record what happened with Past-date correction.'; end if;
      d := hrms_swap_days(q.emp, q.swap_old, q.swap_new);
      perform hrms_roster_apply(e.id, q.emp, greatest(q.eff_from, hrms_today()), d::int[], q.until,
        'One-time swap: ' || to_char(q.swap_old, 'Dy DD Mon') || ' → ' || to_char(q.swap_new, 'Dy DD Mon') || '. ' || q.reason, 'request');
    else
      if q.until is not null and q.until < hrms_today() then raise exception 'This request has already ended'; end if;
      if q.until is not null and q.until - q.eff_from < 6 and not exists (select 1 from generate_series(q.eff_from, q.until, interval '1 day') g where extract(dow from g)::smallint = any (q.off)) then
        raise exception 'Day and date do not match: % to % has no %. Ask the employee to clarify, or set the date with Edit individual date.',
          to_char(q.eff_from, 'Dy DD Mon'), to_char(q.until, 'Dy DD Mon'), hrms_days_txt(q.off); end if;
      perform hrms_roster_apply(e.id, q.emp, greatest(q.eff_from, hrms_today()), q.off::int[], q.until, 'Approved request: ' || q.reason, 'request');
    end if;
  end if;
  update hrms_roster_req set st = case when p_ok then 'approved' else 'rejected' end, by_emp = e.id, decided_at = now(), reply = left(coalesce(p_reply, ''), 200),
         thread = thread || jsonb_build_array(jsonb_build_object('by', e.id, 'at', now(), 'msg', case when p_ok then 'Approved' else 'Rejected' end ||
                    case when coalesce(p_reply, '') <> '' then ': ' || left(p_reply, 200) else '' end))
   where id = q.id;
  if q.kind <> 'oneday' or not p_ok then
    perform hrms_note(q.emp, e.name || case when p_ok then ' approved' else ' rejected' end || ' your ' ||
      case when q.kind = 'swap' then 'weekly off swap (' || to_char(q.swap_old, 'Dy DD Mon') || ' → ' || to_char(q.swap_new, 'Dy DD Mon') || ')'
           when q.kind = 'oneday' then 'request for ' || to_char(q.swap_new, 'Dy DD Mon') || ' off'
           else 'weekly off change to ' || hrms_days_txt(q.off) || ' from ' || to_char(q.eff_from, 'Dy DD Mon') end ||
      case when coalesce(p_reply, '') <> '' then ': ' || p_reply else '' end || '.', 'roster');
  end if;
end $$;

create or replace function public.hrms_overrides(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  return (select coalesce(json_agg(json_build_object('id', o.id, 'emp', o.emp, 'day', o.day, 'set', o.set_to, 'ltype', o.ltype, 'orig', o.orig, 'leave_id', o.leave_id,
      'reason', o.reason, 'st', o.st, 'by', o.by_emp, 'at', o.at, 'end_by', o.end_by, 'end_at', o.end_at, 'end_reason', o.end_reason, 'replaced_by', o.replaced_by, 'req', o.req_id) order by o.day desc, o.id desc), '[]')
    from hrms_day_override o where o.emp in (select hrms_scope(e)));
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_is_off_base(text,date)','hrms_ovr_end(text,hrms_day_override,text,text)','hrms_ovr_put(hrms_employees,text,date,text,text,text,bigint)','hrms_ovr_word(text,text)'] loop
    begin execute format('revoke all on function public.%s from public, anon, authenticated', f); exception when undefined_function then null; end;
  end loop;
  foreach f in array array['hrms_set_override(uuid,text,date,text,text,text)','hrms_cancel_override(uuid,bigint,text)','hrms_request_oneday(uuid,date,text)',
      'hrms_request_roster(uuid,date,integer[],date,text)','hrms_decide_roster(uuid,bigint,boolean,text)','hrms_overrides(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

create or replace function public.hrms_hr_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); boss boolean := e.role in ('admin','hr');
begin
  return json_build_object(
    'leave_types', (select coalesce(json_agg(json_build_object('name', t.name, 'label', t.label, 'paid', t.paid, 'quota', t.quota, 'half', t.half, 'active', t.active) order by t.sort, t.name), '[]') from hrms_leave_types t),
    'leaves', (select coalesce(json_agg(json_build_object('id', l.id, 'emp', l.emp, 'type', l.type, 'from', l.from_d, 'to', l.to_d, 'half', l.half,
        'reason', l.reason, 'st', l.st, 'applied', l.applied, 'by', l.by_emp, 'src', l.src, 'corr_of', l.corr_of, 'corr_reason', l.corr_reason,
        'corr_by', l.corr_by, 'corr_at', l.corr_at, 'dec_at', l.dec_at) order by l.id desc), '[]')
        from hrms_leaves l where l.emp in (select hrms_scope(e))),
    'leave_open', (select coalesce(json_agg(json_build_object('emp', o.emp, 'type', o.type, 'yr', o.yr, 'opening', o.opening, 'note', o.note)), '[]')
        from hrms_leave_open o where o.emp in (select hrms_scope(e))),
    'adj', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'ym', a.ym, 'amt', a.amt, 'reason', a.reason, 'kind', a.kind, 'st', a.st,
        'by', a.by_emp, 'at', a.at, 'dec_by', a.dec_by, 'dec_at', a.dec_at, 'dec_note', a.dec_note) order by a.at), '[]')
        from hrms_adj a where boss or a.emp = e.id),
    'arrears', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'of', a.of_ym, 'pay', a.pay_ym, 'approved_gross', a.approved_gross,
        'revised_gross', a.revised_gross, 'amt', a.amt, 'rev', a.rev_id, 'reason', a.reason, 'st', a.st, 'by', a.by_emp, 'at', a.at) order by a.at), '[]')
        from hrms_arrears a where boss or a.emp = e.id),
    'runs', (select coalesce(json_agg(row_to_json(r)), '[]') from hrms_payroll_run r),
    'slips', (select coalesce(json_agg(json_build_object('emp', p.emp, 'ym', p.ym, 'version', p.version, 'net', p.net, 'by', p.by_emp, 'at', p.at)), '[]')
        from hrms_payslips p where boss or p.emp = e.id),
    'exits', (select coalesce(json_object_agg(x.id, json_build_object('date', x.exit_date, 'reason', x.exit_reason)), '{}')
        from hrms_employees x where x.exit_date is not null and x.id in (select hrms_scope(e))),
    'rules', (select pay_rules from hrms_settings where id = 1),
    'roster_reqs', hrms_roster_reqs(p_token),
    'overrides', hrms_overrides(p_token));
end $$;

-- ---------- Dec 10 (b): adjustment types: salary correction (either way) and other approved addition ----------
create or replace function public.hrms_adj_ded_kinds() returns text[] language sql immutable as $$
  select array['Approved deduction','Unpaid leave / LOP adjustment','Approved recovery','Salary correction (deduction)','Other authorised deduction'] $$;
create or replace function public.hrms_adj_kinds() returns text[] language sql immutable as $$
  select array['Sales incentive','Performance incentive','Bonus','Overtime','Reimbursement','Salary correction','Other allowance','Other approved addition'] || hrms_adj_ded_kinds() $$;
create or replace function public.hrms_add_adj2(p_token uuid, p_emp text, p_ym text, p_kind text, p_amt numeric, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); ded boolean; aid bigint; st_ text;
begin
  if e.role not in ('admin','hr') then raise exception 'Only HR or Admin can adjust pay'; end if;
  if not (p_kind = any (hrms_adj_kinds())) then raise exception 'Unknown adjustment type'; end if;
  if coalesce(p_amt, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if coalesce(p_ym, '') !~ '^[0-9]{4}-[0-9]{2}$' then raise exception 'Unknown month'; end if;
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = p_ym and st = 'approved') then
    raise exception 'The % payroll is approved and locked. Add it to an open month, or Admin can use Correct payroll.', hrms_ym_label(p_ym); end if;
  ded := p_kind = any (hrms_adj_ded_kinds());
  st_ := case when e.role = 'admin' then 'approved' else 'pending' end;
  insert into hrms_adj(emp, ym, amt, reason, by_emp, kind, st, dec_by, dec_at)
  values (p_emp, p_ym, case when ded then -round(p_amt) else round(p_amt) end, left(trim(p_reason), 120), e.id, p_kind, st_,
          case when st_ = 'approved' then e.id end, case when st_ = 'approved' then now() end)
  returning id into aid;
  insert into hrms_pay_audit(by_emp, emp, ym, action, amount, detail, reason)
  values (e.id, p_emp, p_ym, 'adjustment', case when ded then -round(p_amt) else round(p_amt) end, p_kind || case when st_ = 'pending' then ' (waiting for Admin approval)' else '' end, trim(p_reason));
  if st_ = 'approved' then
    perform hrms_note(p_emp, p_kind || ' of ' || hrms_fmt_inr(round(p_amt)) || case when ded then ' deducted from' else ' added to' end || ' your ' ||
                      hrms_ym_label(p_ym) || ' pay: ' || trim(p_reason) || '.', 'payslip');
  else
    perform hrms_note(x.id, e.name || ' added ' || lower(p_kind) || ' of ' || hrms_fmt_inr(round(p_amt)) || ' for ' || (select name from hrms_employees where id = p_emp) ||
                      ' (' || hrms_ym_label(p_ym) || '). Approve it in Payroll.', 'payroll') from hrms_employees x where x.active and x.role = 'admin';
  end if;
  return aid;
end $$;
revoke all on function public.hrms_adj_ded_kinds() from public, anon, authenticated;
revoke all on function public.hrms_adj_kinds() from public, anon, authenticated;
-- ---------- Dec 14: booking revenue was dropped unless the outcome was "Converted"; executives can mark a logged call as booked ----------
create or replace function public.hrms_log_call(p_token uuid, p_lead text, p_phone text, p_out text, p_dur int, p_rev numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); td date := hrms_today(); d public.hrms_days; dur int; open_kind text;
        v_out text := case when coalesce(p_rev, 0) > 0 and p_out in ('Connected','Callback') then 'Converted' else p_out end;  -- a booking amount on a connected call means it converted
begin
  if v_out not in ('Connected','No answer','Callback','Converted') then raise exception 'Unknown outcome'; end if;
  if coalesce(trim(p_lead), '') = '' then raise exception 'Customer name is required'; end if;
  dur := case when v_out = 'No answer' then 0 else least(greatest(0, coalesce(p_dur, 0)), 4 * 3600) end;
  insert into hrms_calls(emp, lead, phone, outcome, dur_sec, rev, note)
  values (e.id, left(trim(p_lead), 80), left(coalesce(p_phone, ''), 20), v_out, dur,
          case when v_out = 'Converted' then greatest(0, coalesce(p_rev, 0)) else 0 end, left(coalesce(p_note, ''), 120));
  if v_out = 'Converted' and e.mgr is not null then
    perform hrms_note(e.mgr, e.name || ' booked ' || hrms_fmt_inr(coalesce(p_rev, 0)) || ' with ' || trim(p_lead) || '.', 'sales');
  end if;
  perform hrms_lock(e.id);
  select * into d from hrms_days where emp = e.id and day = td;
  if d.emp is null or d.out_at is not null then return; end if;
  if dur > 0 then
    insert into hrms_segments(emp, day, kind, start_at, end_at) values (e.id, td, 'work', greatest(d.in_at, now() - dur * interval '1 second'), now());
    perform hrms_normalize_day(e.id, td);
  end if;
  select kind into open_kind from hrms_segments where emp = e.id and day = td and end_at is null order by start_at desc limit 1;
  if open_kind = 'idle' then
    perform hrms_close_open(e.id, now());
    insert into hrms_segments(emp, day, kind, start_at) values (e.id, td, 'work', now());
  end if;
  delete from hrms_segments where emp = e.id and day = td and end_at is not null and end_at <= start_at;
  update hrms_days set last_active = now(), last_seen = now() where emp = e.id and day = td;
end $$;

create or replace function public.hrms_book_call(p_token uuid, p_id bigint, p_rev numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); c public.hrms_calls; x public.hrms_employees;
begin
  select * into c from hrms_calls where id = p_id for update;
  if c.id is null then raise exception 'Call not found'; end if;
  if c.emp <> e.id and e.role not in ('admin','hr') then raise exception 'You can only change your own calls'; end if;
  if coalesce(p_rev, 0) <= 0 then raise exception 'Enter the booking amount'; end if;
  if p_rev > 10000000 then raise exception 'Check the booking amount'; end if;
  if c.day < date_trunc('month', hrms_today())::date and e.role <> 'admin' then raise exception 'Calls from earlier months can only be changed by Admin'; end if;
  if exists (select 1 from hrms_payroll where emp = c.emp and ym = to_char(c.day, 'YYYY-MM') and st = 'approved') then
    raise exception 'The % payroll is approved and locked', hrms_ym_label(to_char(c.day, 'YYYY-MM')); end if;
  update hrms_calls set outcome = 'Converted', rev = round(p_rev) where id = c.id;
  select * into x from hrms_employees where id = c.emp;
  if x.mgr is not null and x.mgr <> e.id then
    perform hrms_note(x.mgr, x.name || ' booked ' || hrms_fmt_inr(round(p_rev)) || ' with ' || c.lead || ' (call on ' || to_char(c.day, 'DD Mon') || ').', 'sales');
  end if;
end $$;
revoke all on function public.hrms_book_call(uuid,bigint,numeric) from public;
grant execute on function public.hrms_book_call(uuid,bigint,numeric) to anon, authenticated;
-- ---------- Dec 14 (b): HR can correct attendance (times, half day, leave) and calls, like Admin; nobody corrects their own ----------
create or replace function public.hrms_admin_hr(p_token uuid, p_emp text default null) returns public.hrms_employees
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token);
begin
  if e.role not in ('admin','hr') then raise exception 'Only Admin or HR can do this'; end if;
  if e.role = 'hr' and p_emp is not null and p_emp = e.id then raise exception 'Someone else (Admin) must correct your own record'; end if;
  return e;
end $$;
revoke all on function public.hrms_admin_hr(uuid,text) from public, anon, authenticated;


create or replace function public.hrms_set_day(p_token uuid, p_emp text, p_day date, p_in text, p_out text, p_brk int, p_idle int) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin_hr(p_token, p_emp); tin timestamptz; tout timestamptz;
  b interval := make_interval(mins => greatest(0, coalesce(p_brk, 0))); i interval := make_interval(mins => greatest(0, coalesce(p_idle, 0))); w timestamptz;
begin
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if p_day > hrms_today() then raise exception 'You cannot edit a future day'; end if;
  if coalesce(p_in, '') = '' then raise exception 'Check-in time is required'; end if;
  tin := (p_day + p_in::time) at time zone 'Asia/Kolkata';
  if coalesce(p_out, '') <> '' then
    tout := (p_day + p_out::time) at time zone 'Asia/Kolkata';
    if tout <= tin then raise exception 'Check-out must be after check-in'; end if;
    if tout - tin < b + i then raise exception 'Break and idle time are longer than the working day'; end if;
  elsif p_day < hrms_today() then raise exception 'Check-out time is required for a past day';
  elsif tin > now() then raise exception 'Check-in time is later than now';
  elsif now() - tin < b + i then raise exception 'Break and idle time are longer than the time since check-in';
  end if;
  delete from hrms_segments where emp = p_emp and day = p_day;
  insert into hrms_days(emp, day, in_at, out_at, last_seen) values (p_emp, p_day, tin, tout, coalesce(tout, now()))
  on conflict (emp, day) do update set in_at = excluded.in_at, out_at = excluded.out_at, last_seen = excluded.last_seen;
  w := coalesce(tout, now()) - b - i;
  insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'work', tin, w);
  if b > interval '0' then insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'break', w, w + b); end if;
  if i > interval '0' then insert into hrms_segments(emp, day, kind, start_at, end_at) values (p_emp, p_day, 'idle', w + b, w + b + i); end if;
  if tout is null then insert into hrms_segments(emp, day, kind, start_at) values (p_emp, p_day, 'work', now()); end if;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' updated your attendance for ' || to_char(p_day, 'Dy DD Mon') || '.', 'attendance'); end if;
end $$;

create or replace function public.hrms_delete_day(p_token uuid, p_emp text, p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin_hr(p_token, p_emp);
begin
  delete from hrms_segments where emp = p_emp and day = p_day;
  delete from hrms_days where emp = p_emp and day = p_day;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' removed your attendance record for ' || to_char(p_day, 'Dy DD Mon') || '.', 'attendance'); end if;
end $$;

create or replace function public.hrms_leave_fix(p_token uuid, p_emp text, p_day date, p_set text, p_type text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin_hr(p_token, p_emp); l public.hrms_leaves; first_id bigint; txt text;
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason for the correction'; end if;
  if p_set not in ('full','H1','H2','none') then raise exception 'Unknown correction'; end if;
  if p_day > hrms_today() then raise exception 'Future dates are changed through leave requests'; end if;
  if not exists (select 1 from hrms_employees where id = p_emp) then raise exception 'Employee not found'; end if;
  if p_set <> 'none' and hrms_is_off(p_emp, p_day) then raise exception '% is a weekly off. Correct the roster first if that is wrong.', to_char(p_day, 'Dy DD Mon'); end if;
  for l in select * from hrms_leaves where emp = p_emp and st in ('approved','pending') and from_d <= p_day and to_d >= p_day order by id loop
    first_id := coalesce(first_id, l.id);
    update hrms_leaves set st = 'corrected', corr_reason = left(trim(p_reason), 300), corr_by = e.id, corr_at = now() where id = l.id;
    if l.from_d < p_day then
      insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, applied, by_emp, src, corr_of, dec_at)
      values (l.emp, l.type, l.from_d, p_day - 1, l.half, l.reason, l.st, l.applied, l.by_emp, 'split', l.id, l.dec_at); end if;
    if l.to_d > p_day then
      insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, applied, by_emp, src, corr_of, dec_at)
      values (l.emp, l.type, p_day + 1, l.to_d, l.half, l.reason, l.st, l.applied, l.by_emp, 'split', l.id, l.dec_at); end if;
  end loop;
  if p_set <> 'none' then
    perform hrms_leave_check(p_emp, p_type, p_day, p_day, case when p_set = 'full' then null else p_set end, null, false);
    insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, by_emp, src, corr_of, corr_reason, corr_by, corr_at, dec_at)
    values (p_emp, p_type, p_day, p_day, case when p_set = 'full' then null else p_set end, left(trim(p_reason), 200), 'approved', e.id,
            'correction', first_id, left(trim(p_reason), 300), e.id, now(), now());
  end if;
  txt := case p_set when 'none' then 'no leave' when 'full' then 'full-day ' || lower(p_type) || ' leave' else p_set || ' ' || lower(p_type) || ' leave (' ||
         case p_set when 'H1' then 'first' else 'second' end || ' half)' end;
  if p_emp <> e.id then perform hrms_note(p_emp, e.name || ' corrected ' || to_char(p_day, 'Dy DD Mon') || ' to ' || txt || ': ' || trim(p_reason) || '.', 'leaves'); end if;
end $$;

create or replace function public.hrms_update_call(p_token uuid, p_id bigint, p_lead text, p_phone text, p_out text, p_dur int, p_rev numeric, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin_hr(p_token);
begin
  if coalesce(trim(p_lead), '') = '' then raise exception 'Customer name is required'; end if;
  if p_out not in ('Connected','No answer','Callback','Converted') then raise exception 'Unknown outcome'; end if;
  update hrms_calls set lead = left(trim(p_lead), 80), phone = left(coalesce(p_phone, ''), 20), outcome = p_out,
         dur_sec = case when p_out = 'No answer' then 0 else greatest(0, coalesce(p_dur, 0)) end,
         rev = case when p_out = 'Converted' then greatest(0, coalesce(p_rev, 0)) else 0 end, note = left(coalesce(p_note, ''), 120)
   where id = p_id;
  if not found then raise exception 'Call not found'; end if;
end $$;

create or replace function public.hrms_delete_call(p_token uuid, p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin_hr(p_token);
begin
  delete from hrms_calls where id = p_id;
end $$;
-- ---------- Dec 14 (c): paid leave only after the probation period (default 3 months from joining) ----------
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'hrms_leave_types' and column_name = 'probation') then
    alter table public.hrms_leave_types add column probation boolean not null default false;
    update public.hrms_leave_types set probation = true where name in ('Casual','Sick','Earned');
  end if;
end $$;
alter table public.hrms_settings add column if not exists probation_months int not null default 3;
alter table public.hrms_settings drop constraint if exists hrms_settings_probation_check;
alter table public.hrms_settings add constraint hrms_settings_probation_check check (probation_months between 0 and 24);

-- first date this leave type can be used by this employee (null = no probation rule)
create or replace function public.hrms_leave_from(p_emp text, p_type text) returns date
language sql stable security definer set search_path = public as $$
  select case when t.probation and x.joined is not null and s.probation_months > 0 then (x.joined + make_interval(months => s.probation_months))::date end
    from hrms_leave_types t, hrms_employees x, hrms_settings s where t.name = p_type and x.id = p_emp and s.id = 1 $$;

create or replace function public.hrms_probation_check(p_emp text, p_type text, p_from date) returns void
language plpgsql stable security definer set search_path = public as $$
declare d date := hrms_leave_from(p_emp, p_type);
begin
  if d is not null and p_from < d then
    raise exception '% can be used from % (after % months'' probation from joining). Until then use Unpaid leave (LOP).',
      (select label from hrms_leave_types where name = p_type), to_char(d, 'DD Mon YYYY'), (select probation_months from hrms_settings where id = 1);
  end if;
end $$;

-- Admin: probation length and which leave types it applies to
create or replace function public.hrms_set_probation(p_token uuid, p_months int, p_types text[]) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_admin(p_token);
begin
  if p_months is null or p_months < 0 or p_months > 24 then raise exception 'Probation must be 0 to 24 months'; end if;
  update hrms_settings set probation_months = p_months where id = 1;
  update hrms_leave_types set probation = (name = any (coalesce(p_types, '{}'::text[]))) where name is not null;
end $$;

create or replace function public.hrms_leave_check(p_emp text, p_type text, p_from date, p_to date, p_half text, p_skip bigint, p_balance boolean) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare t public.hrms_leave_types; n numeric; left_ numeric; v_yr int := extract(year from p_from);
begin
  select * into t from hrms_leave_types where name = p_type and active;
  if t.name is null then raise exception 'Unknown leave type'; end if;
  perform hrms_probation_check(p_emp, p_type, p_from);
  if p_to < p_from then raise exception 'End date is before start date'; end if;
  if p_half is not null then
    if p_half not in ('H1','H2') then raise exception 'Choose first half (H1) or second half (H2)'; end if;
    if not t.half then raise exception '% cannot be taken as a half day', t.label; end if;
    if p_to <> p_from then raise exception 'A half-day leave is for one date'; end if;
    if hrms_is_off(p_emp, p_from) then raise exception '% is a weekly off', to_char(p_from, 'Dy DD Mon'); end if;
    n := 0.5;
  else
    n := hrms_emp_workdays(p_emp, p_from, p_to);
    if n = 0 then raise exception 'Those dates are all weekly offs'; end if;
  end if;
  if extract(year from p_to) <> v_yr then raise exception 'Split leave that crosses into the next year into two requests'; end if;
  -- the same date cannot be taken twice, except first half + second half
  if exists (select 1 from hrms_leaves l where l.emp = p_emp and l.st in ('pending','approved') and l.id is distinct from p_skip
               and l.from_d <= p_to and l.to_d >= p_from
               and not (l.half is not null and p_half is not null and l.half <> p_half)) then
    raise exception 'There is already a leave on % for those dates', case when p_from = p_to then to_char(p_from, 'Dy DD Mon') else 'some of' end; end if;
  if p_balance then
    if p_type = 'Comp off' then
      left_ := hrms_comp_left(p_emp) + coalesce((select hrms_leave_units(l) from hrms_leaves l where l.id = p_skip and l.type = 'Comp off' and l.st in ('approved','pending')), 0);
      if left_ < n then raise exception 'Not enough comp off: % day(s) left', hrms_num(greatest(left_, 0)); end if;
    elsif t.quota is not null then
      left_ := t.quota + coalesce((select opening from hrms_leave_open where emp = p_emp and type = p_type and yr = extract(year from p_from)), 0)
             - hrms_leave_used(p_emp, p_type, v_yr, true)
             + coalesce((select hrms_leave_units(l) from hrms_leaves l where l.id = p_skip and l.st in ('approved','pending')), 0);
      if left_ < n then raise exception 'Not enough % left: % day(s) available', lower(t.label), hrms_num(greatest(left_, 0)); end if;
    end if;
  end if;
  return n;
end $$;

create or replace function public.hrms_decide_leave(p_token uuid, p_id bigint, p_st text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); l public.hrms_leaves; owner public.hrms_employees; t public.hrms_leave_types;
begin
  if p_st not in ('approved','rejected') then raise exception 'Unknown decision'; end if;
  select * into l from hrms_leaves where id = p_id;
  if l.id is null then raise exception 'Leave request not found'; end if;
  if l.st <> 'pending' then raise exception 'This request is already %', l.st; end if;
  select * into owner from hrms_employees where id = l.emp;
  select * into t from hrms_leave_types where name = l.type;
  if l.emp = e.id or not (e.role in ('admin','hr') or (e.role = 'manager' and owner.mgr = e.id)) then
    raise exception 'You cannot decide this request'; end if;
  if p_st = 'approved' then perform hrms_probation_check(l.emp, l.type, l.from_d); end if;
  update hrms_leaves set st = p_st, by_emp = e.id, dec_at = now() where id = p_id;
  perform hrms_note(l.emp, e.name || ' ' || p_st || ' your ' || lower(coalesce(t.label, l.type)) || ' for ' || to_char(l.from_d, 'Dy DD Mon') ||
     case when l.half is not null then ' (' || l.half || ')' when l.to_d <> l.from_d then ' to ' || to_char(l.to_d, 'Dy DD Mon') else '' end || '.' ||
     case when p_st = 'approved' then case when coalesce(t.paid, true) then ' It is paid and shows in attendance.' else ' It is unpaid: salary for it is deducted.' end else '' end, 'leaves');
end $$;

create or replace function public.hrms_ovr_put(e public.hrms_employees, p_emp text, p_day date, p_set text, p_type text, p_reason text, p_req bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare x public.hrms_employees; cur public.hrms_day_override; base_off boolean; orig text; lid bigint; oid bigint; lv record; h text;
begin
  select * into x from hrms_employees where id = p_emp;
  if x.id is null then raise exception 'Employee not found'; end if;
  if p_set not in ('off','work','leave_full','H1','H2') then raise exception 'Choose what the date becomes'; end if;
  if p_day is null or p_day < hrms_today() then raise exception 'One-day overrides are for today or future dates. For earlier dates use Past-date correction.'; end if;
  if x.joined is not null and p_day < x.joined then raise exception '% is before % joined', to_char(p_day, 'Dy DD Mon YYYY'), x.name; end if;
  if x.exit_date is not null and p_day > x.exit_date then raise exception '% is after % leaves (%)', to_char(p_day, 'Dy DD Mon YYYY'), x.name, to_char(x.exit_date, 'DD Mon YYYY'); end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Please enter the reason'; end if;
  if exists (select 1 from hrms_payroll where emp = p_emp and ym = to_char(p_day, 'YYYY-MM') and st = 'approved') then
    raise exception 'The % payroll is approved and locked', hrms_ym_label(to_char(p_day, 'YYYY-MM')); end if;
  if exists (select 1 from hrms_payouts where emp = p_emp and ym = to_char(p_day, 'YYYY-MM')) then
    raise exception '%''s salary for % is already paid, so that month''s roster cannot change', x.name, hrms_ym_label(to_char(p_day, 'YYYY-MM')); end if;
  select * into cur from hrms_day_override where emp = p_emp and day = p_day and st = 'active' for update;
  base_off := hrms_is_off_base(p_emp, p_day);
  -- what the date was before any override: weekly off / working day, plus leave already on it
  select string_agg(case when l.half is null then 'full-day ' else l.half || ' ' end || lower(l.type) || ' leave (' || l.st || ')', ', ') into h
    from hrms_leaves l where l.emp = p_emp and l.st in ('approved','pending') and l.from_d <= p_day and l.to_d >= p_day and (cur.leave_id is null or l.id <> cur.leave_id);
  orig := case when base_off then 'Weekly off' else 'Working day' end || coalesce(' with ' || h, '');
  if p_set = 'off' and h is not null then raise exception '% already has %. Cancel or correct that leave first.', to_char(p_day, 'Dy DD Mon'), h; end if;
  if p_set in ('leave_full','H1','H2') then
    if p_type is null or not exists (select 1 from hrms_leave_types where name = p_type and active) then raise exception 'Choose the leave type'; end if;
    perform hrms_probation_check(p_emp, p_type, p_day);
    if p_set in ('H1','H2') and not (select half from hrms_leave_types where name = p_type) then raise exception '% cannot be taken as a half day', p_type; end if;
    if h is not null then raise exception '% already has %. Cancel or correct that leave first.', to_char(p_day, 'Dy DD Mon'), h; end if;
    if base_off then raise exception '% is a weekly off. Make it a working day instead, or choose a working date.', to_char(p_day, 'Dy DD Mon'); end if;
  end if;
  if p_set = 'off' and base_off and cur.id is null then raise exception '% is already a weekly off', to_char(p_day, 'Dy DD Mon'); end if;
  if p_set = 'work' and not base_off and cur.id is null then raise exception '% is already a working day', to_char(p_day, 'Dy DD Mon'); end if;
  if cur.id is not null and cur.set_to = p_set and coalesce(cur.ltype, '') = coalesce(p_type, '') then raise exception 'This override is already in place'; end if;
  if cur.id is not null then perform hrms_ovr_end(e.id, cur, 'replaced', p_reason); end if;
  if p_set in ('leave_full','H1','H2') then
    insert into hrms_leaves(emp, type, from_d, to_d, half, reason, st, by_emp, src, corr_reason, corr_by, corr_at, dec_at)
    values (p_emp, p_type, p_day, p_day, case when p_set = 'leave_full' then null else p_set end, left(trim(p_reason), 200), 'approved', e.id,
            'override', 'One-day override by ' || e.name, e.id, now(), now()) returning id into lid;
  end if;
  insert into hrms_day_override(emp, day, set_to, ltype, orig, leave_id, reason, by_emp, req_id)
  values (p_emp, p_day, p_set, case when p_set in ('leave_full','H1','H2') then p_type end, orig, lid, left(trim(p_reason), 300), e.id, p_req) returning id into oid;
  if cur.id is not null then update hrms_day_override set replaced_by = oid where id = cur.id; end if;
  if p_emp <> e.id then
    perform hrms_note(p_emp, e.name || ' changed ' || to_char(p_day, 'Dy DD Mon') || ' to ' || hrms_ovr_word(p_set, p_type) ||
      ' (that date only; your regular weekly off is unchanged). Reason: ' || left(trim(p_reason), 120), 'roster');
  end if;
  return oid;
end $$;

create or replace function public.hrms_hr_data(p_token uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare e public.hrms_employees := hrms_me(p_token); boss boolean := e.role in ('admin','hr');
begin
  return json_build_object(
    'leave_types', (select coalesce(json_agg(json_build_object('name', t.name, 'label', t.label, 'paid', t.paid, 'quota', t.quota, 'half', t.half, 'active', t.active, 'probation', t.probation) order by t.sort, t.name), '[]') from hrms_leave_types t),
    'probation_months', (select probation_months from hrms_settings where id = 1),
    'leaves', (select coalesce(json_agg(json_build_object('id', l.id, 'emp', l.emp, 'type', l.type, 'from', l.from_d, 'to', l.to_d, 'half', l.half,
        'reason', l.reason, 'st', l.st, 'applied', l.applied, 'by', l.by_emp, 'src', l.src, 'corr_of', l.corr_of, 'corr_reason', l.corr_reason,
        'corr_by', l.corr_by, 'corr_at', l.corr_at, 'dec_at', l.dec_at) order by l.id desc), '[]')
        from hrms_leaves l where l.emp in (select hrms_scope(e))),
    'leave_open', (select coalesce(json_agg(json_build_object('emp', o.emp, 'type', o.type, 'yr', o.yr, 'opening', o.opening, 'note', o.note)), '[]')
        from hrms_leave_open o where o.emp in (select hrms_scope(e))),
    'adj', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'ym', a.ym, 'amt', a.amt, 'reason', a.reason, 'kind', a.kind, 'st', a.st,
        'by', a.by_emp, 'at', a.at, 'dec_by', a.dec_by, 'dec_at', a.dec_at, 'dec_note', a.dec_note) order by a.at), '[]')
        from hrms_adj a where boss or a.emp = e.id),
    'arrears', (select coalesce(json_agg(json_build_object('id', a.id, 'emp', a.emp, 'of', a.of_ym, 'pay', a.pay_ym, 'approved_gross', a.approved_gross,
        'revised_gross', a.revised_gross, 'amt', a.amt, 'rev', a.rev_id, 'reason', a.reason, 'st', a.st, 'by', a.by_emp, 'at', a.at) order by a.at), '[]')
        from hrms_arrears a where boss or a.emp = e.id),
    'runs', (select coalesce(json_agg(row_to_json(r)), '[]') from hrms_payroll_run r),
    'slips', (select coalesce(json_agg(json_build_object('emp', p.emp, 'ym', p.ym, 'version', p.version, 'net', p.net, 'by', p.by_emp, 'at', p.at)), '[]')
        from hrms_payslips p where boss or p.emp = e.id),
    'exits', (select coalesce(json_object_agg(x.id, json_build_object('date', x.exit_date, 'reason', x.exit_reason)), '{}')
        from hrms_employees x where x.exit_date is not null and x.id in (select hrms_scope(e))),
    'rules', (select pay_rules from hrms_settings where id = 1),
    'roster_reqs', hrms_roster_reqs(p_token),
    'overrides', hrms_overrides(p_token));
end $$;

do $$ declare f text; begin
  foreach f in array array['hrms_leave_from(text,text)','hrms_probation_check(text,text,date)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  execute 'revoke all on function public.hrms_set_probation(uuid,integer,text[]) from public';
  execute 'grant execute on function public.hrms_set_probation(uuid,integer,text[]) to anon, authenticated';
end $$;
-- Starting data: settings + the Chefpy team (sample people; replace with real staff in the Team screen)
insert into public.hrms_settings(id) values (1) on conflict (id) do nothing;
insert into public.hrms_employees(id,name,role,dept,title,salary,mgr,phone,bank,pw_hash) values
 ('E01','Ananya Rao','admin','Management','Operations Head',90000,null,'98450 11201','HDFC Bank ••4521',extensions.crypt('admin123',extensions.gen_salt('bf'))),
 ('E02','Kavya Menon','hr','HR','HR Manager',55000,null,'98450 11202','ICICI Bank ••0917',extensions.crypt('hr123',extensions.gen_salt('bf'))),
 ('E03','Rohit Sharma','manager','Sales','Sales Manager',60000,null,'98450 11203','Axis Bank ••3310',extensions.crypt('sales123',extensions.gen_salt('bf')))
on conflict (id) do nothing;
insert into public.hrms_employees(id,name,role,dept,title,salary,mgr,phone,bank,pw_hash) values
 ('E04','Priya Nair','sales','Sales','Sales Executive',28000,'E03','98450 11204','UPI priya.nair@okhdfc',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E05','Arjun Patil','sales','Sales','Sales Executive',26000,'E03','98450 11205','SBI ••8842',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E06','Sneha Kulkarni','sales','Sales','Senior Sales Executive',32000,'E03','98450 11206','Kotak ••1206',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E07','Vikram Joshi','sales','Sales','Sales Executive',25000,'E03','98450 11207','UPI vikramj@ybl',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E08','Meera Iyer','sales','Sales','Sales Executive',27000,'E03','98450 11208','HDFC Bank ••5570',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E09','Farhan Shaikh','ops','Chef Operations','Chef Coordinator',32000,'E01','98450 11209','SBI ••4418',extensions.crypt('emp123',extensions.gen_salt('bf'))),
 ('E10','Divya Reddy','ops','Chef Operations','Booking Coordinator',30000,'E01','98450 11210','UPI divya.r@oksbi',extensions.crypt('emp123',extensions.gen_salt('bf')))
on conflict (id) do nothing;
insert into public.hrms_targets(emp,calls,talk,conv,rev) values
 ('E04',900,2400,24,450000),('E05',900,2400,22,400000),('E06',1000,2700,30,550000),('E07',850,2200,20,350000),('E08',900,2400,24,420000)
on conflict (emp) do nothing;

-- starting roster: each person's weekly off applies from the beginning
insert into public.hrms_roster(emp, eff_from, off, note, src)
select x.id, date '2000-01-01', x.weekly_off, 'Weekly off when roster history started', 'initial'
  from public.hrms_employees x where not exists (select 1 from public.hrms_roster r where r.emp = x.id);
