-- 用户分级：免费（free）和付费（paid）。免费用户每天能推的内容有上限，默认不能用 AI，
-- 具体数值在服务端配置里（DA_FREE_*）。新用户是哪一级由 DA_DEFAULT_TIER 决定。
alter table users add column tier text not null default 'free' check (tier in ('free', 'paid'));

-- 加这一列之前就在的用户保持原来的待遇。
update users set tier = 'paid';
