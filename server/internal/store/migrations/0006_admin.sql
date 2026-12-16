-- 看板用的两样东西。
-- AI 花掉的 token：上游在回答结束时报的用量，按用户按天累加。上游没报（或者回答到一半断了）就记不到。
alter table ai_usage
  add column prompt_tokens     bigint not null default 0,
  add column completion_tokens bigint not null default 0;

-- 运营者给用户写的备注（这个人是谁、什么时候开通的）。只有看板看得到，用户自己看不到。
alter table users add column note text not null default '';
