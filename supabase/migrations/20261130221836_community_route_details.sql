-- Fields the app already records for community paths (lib/screens/path_service.dart)
alter table navigation.community_routes
  add column duration_seconds real not null default 0
    check (duration_seconds >= 0),
  add column bike_type text not null default '',
  add column one_way boolean not null default false;
