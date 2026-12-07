-- 选中文字时的翻译：和提问分开计数。翻译用得比提问勤得多，不该占掉提问的额度。
alter table ai_usage add column translations integer not null default 0;
