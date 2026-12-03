-- New players need a usable starting balance: the cheapest furniture costs 12,000 Kz
-- and the starter wallet previously contained only 500 Kz.
-- Existing wallets below the new starter floor receive a one-time, auditable top-up.
alter table public.player_wallets
  alter column balance set default 500000;

create table if not exists public.player_starter_grants (
  user_id uuid primary key references auth.users(id) on delete cascade,
  balance_before bigint not null,
  grant_amount bigint not null check (grant_amount > 0),
  created_at timestamptz not null default now()
);

alter table public.player_starter_grants enable row level security;
revoke all on table public.player_starter_grants from anon, authenticated;

-- All game RPCs that lazily create a wallet must use the same starter amount.
do $migration$
declare
  v_function record;
  v_definition text;
begin
  for v_function in
    select p.oid
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
      and (
        p.prosrc ilike '%values(v_uid,500)%'
        or p.prosrc ilike '%values(new.id,500)%'
        or p.prosrc ilike '%(v_to,500)%'
      )
  loop
    v_definition := pg_get_functiondef(v_function.oid);
    v_definition := replace(v_definition, 'values(v_uid,500)', 'values(v_uid,500000)');
    v_definition := replace(v_definition, 'values(new.id,500)', 'values(new.id,500000)');
    v_definition := replace(v_definition, '(v_to,500)', '(v_to,500000)');
    execute v_definition;
  end loop;
end;
$migration$;

-- Bring existing players up to the starter floor once, without resetting
-- anyone who already has a larger balance.
with grants as (
  insert into public.player_starter_grants (user_id, balance_before, grant_amount)
  select user_id, balance, 500000 - balance
  from public.player_wallets
  where balance < 500000
  on conflict (user_id) do nothing
  returning user_id, grant_amount
)
update public.player_wallets as wallet
set balance = wallet.balance + grants.grant_amount,
    updated_at = now()
from grants
where wallet.user_id = grants.user_id;
