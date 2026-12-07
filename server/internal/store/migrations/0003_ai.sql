-- 划词提问：每个用户每天向 AI 提问的次数，用来限制花费。
-- 提问和回答本身不存在这里：它们是学习数据的一种（sync_records 里 kind = ask）。
create table ai_usage (
  user_id  uuid not null references users (id) on delete cascade,
  day      date not null,             -- 按配置时区算的那一天
  requests integer not null default 0,
  primary key (user_id, day)
);
