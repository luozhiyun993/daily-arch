-- M0：用户、设备、关联码、令牌、一卒 / 日读、推送日志。

create table users (
  id             uuid primary key default gen_random_uuid(),
  kind           text not null default 'person' check (kind in ('person', 'system')),
  recovery_hash  bytea unique,
  created_at     timestamptz not null default now(),
  last_active_at timestamptz,
  disabled_at    timestamptz
);

-- 预留：以后加邮箱 / 手机登录时，往同一个用户上挂身份。
create table identities (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references users (id) on delete cascade,
  type       text not null,
  identifier text not null,
  created_at timestamptz not null default now(),
  unique (type, identifier)
);

create table devices (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references users (id) on delete cascade,
  name            text not null,
  platform        text not null,
  credential_hash bytea not null unique,
  created_at      timestamptz not null default now(),
  last_seen_at    timestamptz,
  revoked_at      timestamptz
);
create index devices_user on devices (user_id);

create table sessions (
  token_hash bytea primary key,
  device_id  uuid not null references devices (id) on delete cascade,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index sessions_device on sessions (device_id);

create table link_codes (
  code_hash  bytea primary key,
  user_id    uuid not null references users (id) on delete cascade,
  expires_at timestamptz not null,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);
create index link_codes_user on link_codes (user_id);

create table api_tokens (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references users (id) on delete cascade,
  name         text not null,
  token_hash   bytea not null unique,
  hint         text not null,
  scopes       text[] not null,
  role         text not null default 'user' check (role in ('user', 'admin')),
  created_at   timestamptz not null default now(),
  last_used_at timestamptz,
  revoked_at   timestamptz
);
create index api_tokens_user on api_tokens (user_id);

-- 一卒（brief）和日读（article）。实战项目结构不同，M4 单独建表。
create table contents (
  id            uuid primary key default gen_random_uuid(),
  kind          text not null check (kind in ('brief', 'article')),
  scope         text not null check (scope in ('broadcast', 'personal')),
  owner_user_id uuid not null references users (id) on delete cascade,
  token_id      uuid references api_tokens (id) on delete set null,
  external_id   text not null,
  day           date not null,
  publish_at    timestamptz not null,
  category      text,
  level         text,
  title         text,
  body          text not null,
  meta          jsonb not null default '{}',
  notify        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  unique (owner_user_id, kind, external_id)
);
create index contents_day on contents (day, kind) where deleted_at is null;
create index contents_owner on contents (owner_user_id) where deleted_at is null;
create index contents_publish on contents (publish_at) where deleted_at is null;

create table push_logs (
  id          bigint generated always as identity primary key,
  token_id    uuid references api_tokens (id) on delete set null,
  user_id     uuid not null references users (id) on delete cascade,
  kind        text not null,
  status      text not null check (status in ('created', 'updated', 'deleted', 'rejected')),
  reason      text,
  content_id  uuid,
  external_id text,
  created_at  timestamptz not null default now()
);
create index push_logs_user on push_logs (user_id, created_at desc);
