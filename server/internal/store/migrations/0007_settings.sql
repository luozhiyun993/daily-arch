-- 运营者在后台改的设置。一行一项，值是 JSON。
-- 现在只有一项：ai（对话接口的地址、密钥、模型名这些）。有这一行时以它为准，没有时用环境变量里的。
create table settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
