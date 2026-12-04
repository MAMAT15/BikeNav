-- Allow each rider to save multiple bike profiles.
-- Keep existing bike profiles and make them active by default.

alter table account.bike_profiles
  drop constraint bike_profiles_pkey;

alter table account.bike_profiles
  add column id bigint generated always as identity;

alter table account.bike_profiles
  add column is_active boolean not null default true;

alter table account.bike_profiles
  add constraint bike_profiles_pkey primary key (id);

-- Each rider can only have one active bike.
create unique index bike_profiles_one_active_per_user_idx
  on account.bike_profiles (user_id)
  where is_active;

-- Keep lookups by rider fast after changing the primary key.
create index bike_profiles_user_id_idx
  on account.bike_profiles (user_id);