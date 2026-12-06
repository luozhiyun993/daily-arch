-- M2–M4：词典、实战项目、学习数据同步。

-- 词典（ECDICT）。数据用 `dailyarch import-dict` 导入，不随迁移带入。
create table dict_entries (
  word        text primary key,          -- 原样大小写
  lower       text not null,             -- 查询用
  phonetic    text not null default '',
  translation text not null default '',  -- 中文释义，多行
  definition  text not null default '',  -- 英文释义，多行
  tag         text not null default '',  -- zk gk cet4 cet6 ky toefl ielts gre
  collins     smallint not null default 0,
  oxford      boolean not null default false,
  bnc         integer not null default 0,
  frq         integer not null default 0,
  exchange    text not null default ''   -- 词形变化，如 p:ran/d:run/i:running/3:runs
);
create index dict_entries_lower on dict_entries (lower);

-- 实战项目。栏目不单独建表：每个项目带着栏目的 key 和名字，读取时按 key 归组。
create table scenes (
  id            uuid primary key default gen_random_uuid(),
  scope         text not null check (scope in ('broadcast', 'personal')),
  owner_user_id uuid not null references users (id) on delete cascade,
  token_id      uuid references api_tokens (id) on delete set null,
  external_id   text not null,
  track_key     text not null,
  track_title   text not null,
  title         text not null,
  title_zh      text not null,
  summary       text not null,
  level         text not null,
  minutes       integer,
  schema        integer not null,
  doc           jsonb not null,           -- 全部节和内容块
  notify        boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  unique (owner_user_id, external_id)
);
create index scenes_owner on scenes (owner_user_id) where deleted_at is null;

-- 学习数据同步：记忆本条目、复习日志、进度、足迹，都是「一条带更新时间的 JSON 记录」。
-- 服务端不解释 data 的内容，只负责按更新时间后写覆盖，和按 seq 增量下发。
create sequence sync_seq;
create table sync_records (
  user_id    uuid not null references users (id) on delete cascade,
  kind       text not null,               -- item / log / progress / activity
  id         text not null,
  data       jsonb not null,
  updated_at timestamptz not null,
  deleted    boolean not null default false,
  seq        bigint not null,
  primary key (user_id, kind, id)
);
create index sync_records_seq on sync_records (user_id, seq);
