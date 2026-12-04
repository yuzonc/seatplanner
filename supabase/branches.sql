-- Seat The Plan: family playgrounds (branches) and proposals.
-- Run once in the Supabase SQL editor, after setup.sql. No guest data here.
--
-- A branch is a frozen copy of one scenario that the couple shares with
-- family through a secret link. Family can't touch these tables directly:
-- they open a branch and send a proposal only through the two functions
-- below, and only while the link is switched on. Proposals hold seats only.

create table public.branches (
  id uuid primary key default gen_random_uuid(),
  plan_id text not null references public.plans(id) on delete cascade,
  token text not null unique check (length(token) >= 24),
  name text not null,
  doc jsonb not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  created_by text
);
create table public.proposals (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.branches(id) on delete cascade,
  author text not null,
  note text not null default '',
  seating jsonb not null,
  status text not null default 'new',
  created_at timestamptz not null default now()
);
alter table public.branches enable row level security;
alter table public.proposals enable row level security;

-- The couple (plan members) manage branches and read proposals.
create policy "members manage branches" on public.branches
  for all to authenticated
  using (exists (select 1 from public.plan_members m where m.plan_id = branches.plan_id and m.email = lower(auth.jwt() ->> 'email')))
  with check (exists (select 1 from public.plan_members m where m.plan_id = branches.plan_id and m.email = lower(auth.jwt() ->> 'email')));
create policy "members read proposals" on public.proposals
  for select to authenticated
  using (exists (select 1 from public.branches b join public.plan_members m on m.plan_id = b.plan_id where b.id = proposals.branch_id and m.email = lower(auth.jwt() ->> 'email')));
create policy "members update proposals" on public.proposals
  for update to authenticated
  using (exists (select 1 from public.branches b join public.plan_members m on m.plan_id = b.plan_id where b.id = proposals.branch_id and m.email = lower(auth.jwt() ->> 'email')))
  with check (exists (select 1 from public.branches b join public.plan_members m on m.plan_id = b.plan_id where b.id = proposals.branch_id and m.email = lower(auth.jwt() ->> 'email')));
create policy "members delete proposals" on public.proposals
  for delete to authenticated
  using (exists (select 1 from public.branches b join public.plan_members m on m.plan_id = b.plan_id where b.id = proposals.branch_id and m.email = lower(auth.jwt() ->> 'email')));
-- No insert policy on proposals: family send them through branch_submit().

-- Family: open a playground by its secret link.
create or replace function public.branch_open(p_token text)
returns table (name text, doc jsonb, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select b.name, b.doc, b.created_at from public.branches b
  where b.token = p_token and b.active and length(p_token) >= 24;
$$;

-- Family: send a proposal (seats only) for an open playground.
create or replace function public.branch_submit(p_token text, p_author text, p_note text, p_seating jsonb)
returns uuid
language plpgsql security definer set search_path = public as $$
declare b_id uuid; new_id uuid;
begin
  select b.id into b_id from public.branches b where b.token = p_token and b.active and length(p_token) >= 24;
  if b_id is null then raise exception 'playground closed' using errcode = 'P0002'; end if;
  if p_seating is null or jsonb_typeof(p_seating) <> 'object' or pg_column_size(p_seating) > 200000 then
    raise exception 'bad seating' using errcode = '22023';
  end if;
  if (select count(*) from public.proposals p where p.branch_id = b_id) >= 200 then
    raise exception 'too many proposals' using errcode = '54000';
  end if;
  insert into public.proposals (branch_id, author, note, seating)
  values (b_id, left(coalesce(nullif(btrim(p_author), ''), 'Family'), 60), left(coalesce(p_note, ''), 1000), p_seating)
  returning id into new_id;
  return new_id;
end $$;

revoke all on function public.branch_open(text) from public;
revoke all on function public.branch_submit(text, text, text, jsonb) from public;
grant execute on function public.branch_open(text) to anon, authenticated;
grant execute on function public.branch_submit(text, text, text, jsonb) to anon, authenticated;

-- New proposals show up on the couple's screen without a reload.
alter publication supabase_realtime add table public.proposals;
