// 看板的脚本。没有依赖：数据从 /v1/admin/… 取，图是自己画的 SVG。
// 页面的内容安全策略不许内联脚本和内联样式，所以样式都走 class，文字都走 textContent。
'use strict';
(() => {
  const $ = (id) => document.getElementById(id);
  const KEY = 'da-admin-token';
  const SVG = 'http://www.w3.org/2000/svg';

  let token = '';
  try { token = sessionStorage.getItem(KEY) || ''; } catch (_) { /* 浏览器不让存就每次都填 */ }

  const state = {
    overview: null,
    users: [],
    more: false,
    days: 1,          // 用户表的用量算多少天
    tier: '',         // 用户表只看哪一级
    query: '',
    sort: { key: 'active', dir: -1 },
    loadedAt: 0,
  };
  // 每发一次取数、每退出一次都加一。请求回来时号码对不上，说明后来又取了一次或者已经退出了，结果作废。
  let epoch = 0;

  // ---- 小工具 ----

  // el 建一个元素。props 里 class、text 之外的都当成属性；值是 null 或 false 的不设。
  function el(tag, props, ...kids) {
    const node = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) {
      if (v == null || v === false) continue;
      if (k === 'class') node.className = v;
      else if (k === 'text') node.textContent = v;
      else node.setAttribute(k, v === true ? '' : v);
    }
    for (const kid of kids) if (kid != null) node.append(kid);
    return node;
  }

  function svg(tag, attrs, text) {
    const node = document.createElementNS(SVG, tag);
    for (const [k, v] of Object.entries(attrs || {})) node.setAttribute(k, v);
    if (text != null) node.textContent = text;
    return node;
  }

  const fmtInt = (n) => Math.round(n).toLocaleString('en-US');

  // 大数用「万」「亿」，一万以内写全。
  function fmtBig(n) {
    if (n < 10000) return fmtInt(n);
    if (n < 1e8) return trimZero((n / 1e4).toFixed(n < 1e6 ? 1 : 0)) + ' 万';
    return trimZero((n / 1e8).toFixed(2)) + ' 亿';
  }
  const trimZero = (s) => (s.includes('.') ? s.replace(/\.?0+$/, '') : s);

  const WEEK = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  function parseDay(day) {
    const [y, m, d] = day.split('-').map(Number);
    return new Date(y, m - 1, d);
  }
  const shortDay = (day) => { const d = parseDay(day); return (d.getMonth() + 1) + '/' + d.getDate(); };
  const longDay = (day) => { const d = parseDay(day); return (d.getMonth() + 1) + ' 月 ' + d.getDate() + ' 日 ' + WEEK[d.getDay()]; };

  function ago(iso) {
    if (!iso) return '从没用过';
    const t = new Date(iso);
    const min = Math.floor((Date.now() - t.getTime()) / 60000);
    if (min < 1) return '刚刚';
    if (min < 60) return min + ' 分钟前';
    if (min < 24 * 60) return Math.floor(min / 60) + ' 小时前';
    if (min < 30 * 24 * 60) return Math.floor(min / 1440) + ' 天前';
    return dateOf(iso);
  }
  function dateOf(iso) {
    const t = new Date(iso);
    const p = (n) => String(n).padStart(2, '0');
    return t.getFullYear() + '-' + p(t.getMonth() + 1) + '-' + p(t.getDate());
  }
  function timeOf(iso) {
    const t = new Date(iso);
    const p = (n) => String(n).padStart(2, '0');
    return dateOf(iso) + ' ' + p(t.getHours()) + ':' + p(t.getMinutes());
  }

  let toastTimer = 0;
  function toast(text, bad) {
    const node = $('toast');
    node.textContent = text;
    node.classList.toggle('bad', !!bad);
    node.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { node.hidden = true; }, bad ? 5000 : 2500);
  }

  // ---- 取数据 ----

  class APIError extends Error {
    constructor(status, message) { super(message); this.status = status; }
  }

  async function api(path, options) {
    let resp;
    try {
      resp = await fetch(path, {
        ...options,
        cache: 'no-store',
        headers: { Authorization: 'Bearer ' + token, ...(options && options.headers) },
      });
    } catch (_) {
      throw new APIError(0, '连不上服务器。');
    }
    let body = null;
    try { body = await resp.json(); } catch (_) { /* 不是 JSON 就只看状态码 */ }
    if (resp.ok) return body;
    const said = body && body.error && body.error.message;
    const text = {
      401: '令牌无效，或者已经被吊销。',
      403: '这不是管理员令牌。看板要用 dailyarch admin-token 建的令牌。',
      404: '这台服务器没有看板的接口，可能还是旧版本。',
      429: '请求太频繁，等一会儿再试。',
    }[resp.status] || ('服务器返回 ' + resp.status + (said ? '：' + said : ''));
    throw new APIError(resp.status, text);
  }

  // load 取一次数据并画出来。days 是用户表的用量算多少天：取成功了才记进 state，
  // 所以取失败时页面上的数字、按钮和说明仍然是同一个范围的。
  // 返回 false 表示这次的结果作废了（后来又取了一次，或者已经退出），调用的人什么都不用做。
  async function load(days) {
    const mine = ++epoch;
    $('refresh').disabled = true;
    setStale(true);
    try {
      const [overview, list] = await Promise.all([
        api('/v1/admin/overview'),
        api('/v1/admin/users?days=' + days),
      ]);
      if (mine !== epoch) return false;
      state.overview = overview;
      state.users = list.users || [];
      state.more = !!list.more;
      state.days = days;
      state.loadedAt = Date.now();
      $('banner').hidden = true;
      renderAll();
      return true;
    } catch (err) {
      if (mine !== epoch) return false;
      throw err;
    } finally {
      if (mine === epoch) {
        $('refresh').disabled = false;
        setStale(false);
      }
    }
  }

  // 重新取数的时候旧的画面留着，只是变淡，不闪也不跳。
  function setStale(on) {
    for (const id of ['tiles', 'charts', 'daily-table', 'users']) $(id).classList.toggle('stale', on);
  }

  async function refresh(days = state.days) {
    try {
      await load(days);
    } catch (err) {
      if (err.status === 401 || err.status === 403) return signOut(err.message);
      const banner = $('banner');
      banner.textContent = '没有刷新成功：' + err.message;
      banner.hidden = false;
      syncRange(); // 想换的范围没换成，按钮回到数据实际的范围
    }
  }

  // 「今天 / 最近 7 天 / 最近 30 天」哪个按下去，跟着数据实际的范围走。
  function syncRange() {
    for (const button of $('range').children) {
      button.setAttribute('aria-pressed', String(Number(button.dataset.days) === state.days));
    }
  }

  // ---- 登录 ----

  function showLogin(message) {
    $('app').hidden = true;
    $('login').hidden = false;
    const err = $('login-error');
    err.textContent = message || '';
    err.hidden = !message;
    $('token').value = '';
    $('token').focus();
  }

  // 退出：令牌和数据都不留。页面上已经画出来的也清掉，不能只是藏起来；
  // 还在路上的请求作废（epoch 加一），回来以后不会再画。
  // forget 为 false 时留着存在标签页里的令牌：服务器一时连不上不该让人重新填一遍，刷新页面会再试。
  function signOut(message, forget = true) {
    epoch++;
    token = '';
    if (forget) {
      try { sessionStorage.removeItem(KEY); } catch (_) { /* 没存进去过 */ }
    }
    state.overview = null;
    state.users = [];
    state.more = false;
    state.days = 1;
    state.tier = '';
    state.query = '';
    state.loadedAt = 0;
    for (const id of ['tiles', 'charts', 'daily-table', 'users']) $(id).replaceChildren();
    for (const id of ['server-line', 'today-date', 'updated', 'user-count', 'banner', 'toast']) $(id).textContent = '';
    $('banner').hidden = true;
    $('toast').hidden = true;
    $('search').value = '';
    $('refresh').disabled = false;
    setStale(false);
    syncRange();
    pressOne($('tier-filter'), $('tier-filter').children[0]);
    showLogin(message);
  }

  async function signIn(candidate) {
    token = candidate;
    const button = $('login-submit');
    button.disabled = true;
    try {
      // 取到了数据才算登录成功，令牌这时才存下来
      if (!(await load(state.days))) return;
      try { sessionStorage.setItem(KEY, token); } catch (_) { /* 存不了就只在这次有效 */ }
      $('login').hidden = true;
      $('app').hidden = false;
      drawCharts(); // 刚才画的时候页面还藏着，量不到宽度
    } catch (err) {
      // 令牌不对才忘掉它；连不上、太频繁之类的留着
      signOut(err.message, err.status === 401 || err.status === 403);
    } finally {
      button.disabled = false;
    }
  }

  // ---- 渲染 ----

  function renderAll() {
    syncRange();
    renderHeader();
    renderTiles();
    renderCharts();
    renderDailyTable();
    renderTierCounts();
    renderUsers();
  }

  function planText(plan) {
    const parts = [];
    parts.push(plan.push_per_day == null ? '推送不限' : '每天最多推 ' + plan.push_per_day + ' 条');
    if (plan.ai && plan.translate) parts.push('能用 AI');
    else if (plan.ai) parts.push('能提问，不能翻译');
    else if (plan.translate) parts.push('不能提问，能翻译');
    else parts.push('不能用 AI');
    return parts.join('，');
  }

  function renderHeader() {
    const o = state.overview;
    const srv = o.server;
    const reg = { open: '开放注册', code: '注册要口令', closed: '不收新用户' }[srv.registration] || srv.registration;
    let line = reg;
    if (srv.registration !== 'closed') {
      line += srv.default_tier === 'free'
        ? '，新用户是免费账户（' + planText(srv.free_plan) + '）'
        : '，新用户是付费账户';
    } else if (srv.default_tier === 'free' || o.users.free > 0) {
      line += '；免费账户：' + planText(srv.free_plan);
    }
    line += srv.ai_configured ? '。AI 模型：' + (srv.ai_model || '已配置') : '。没有配 AI';
    $('server-line').textContent = line;
    $('today-date').textContent = longDay(o.date) + '（' + o.timezone + '）';
    $('updated').textContent = '更新于 ' + timeOf(new Date(state.loadedAt).toISOString()).slice(11);
  }

  function tile(label, value, sub) {
    return el('div', { class: 'card tile' },
      el('div', { class: 'tile-label', text: label }),
      el('div', { class: 'tile-value', text: value }),
      el('div', { class: 'tile-sub', text: sub }));
  }

  function renderTiles() {
    const o = state.overview;
    const today = o.daily[o.daily.length - 1] || {};
    const prev = o.daily[o.daily.length - 2] || {};
    const tokens = (d) => (d.prompt_tokens || 0) + (d.completion_tokens || 0);
    const pushSub = ['昨天 ' + fmtInt(prev.pushes || 0)];
    if (today.push_rejected) pushSub.push('今天被拒 ' + fmtInt(today.push_rejected));
    const userSub = ['免费 ' + fmtInt(o.users.free), '付费 ' + fmtInt(o.users.paid)];
    if (o.users.disabled) userSub.push('已禁用 ' + fmtInt(o.users.disabled));
    $('tiles').replaceChildren(
      tile('用户', fmtInt(o.users.total), userSub.join(' · ')),
      tile('今天活跃', fmtInt(today.active_users || 0),
        '推过内容或用过 AI 的人 · 新注册 ' + fmtInt(today.new_users || 0)),
      tile('推送', fmtInt(today.pushes || 0), pushSub.join(' · ')),
      tile('AI 提问', fmtInt(today.asks || 0), '昨天 ' + fmtInt(prev.asks || 0)),
      tile('选中翻译', fmtInt(today.translations || 0), '昨天 ' + fmtInt(prev.translations || 0)),
      tile('Token', fmtBig(tokens(today)),
        '输入 ' + fmtBig(today.prompt_tokens || 0) + ' · 输出 ' + fmtBig(today.completion_tokens || 0) +
        ' · 昨天 ' + fmtBig(tokens(prev))));
  }

  // 三张图。一种数据一个颜色（class 里的名字），整页不变。
  const CHARTS = [
    {
      title: '推送',
      sub: '用户的 Agent 每天新建的内容（条）',
      series: [{ key: 'pushes', name: '新建', color: 'push' }],
      extra: (d) => [['更新', d.push_updated], ['被拒', d.push_rejected]],
      fmt: fmtInt,
    },
    {
      title: 'AI 调用',
      sub: '每天的次数',
      series: [
        { key: 'asks', name: '提问', color: 'ask' },
        { key: 'translations', name: '翻译', color: 'translate' },
      ],
      fmt: fmtInt,
    },
    {
      title: 'Token',
      sub: '上游报的用量',
      series: [
        { key: 'prompt_tokens', name: '输入', color: 'prompt' },
        { key: 'completion_tokens', name: '输出', color: 'completion' },
      ],
      fmt: fmtBig,
    },
  ];

  function renderCharts() {
    const box = $('charts');
    if (!box.children.length) {
      for (const spec of CHARTS) {
        const fig = el('figure', { class: 'card chart' },
          el('figcaption', null,
            el('div', { class: 'chart-title', text: spec.title }),
            el('div', { class: 'chart-sub', text: spec.sub })));
        // 只有一种数据的图不用图例，标题已经说了画的是什么
        if (spec.series.length > 1) {
          const legend = el('div', { class: 'legend' });
          for (const s of spec.series) {
            legend.append(el('span', { class: 'legend-item' },
              el('span', { class: 'swatch bg-' + s.color }), el('span', { text: s.name })));
          }
          fig.append(legend);
        }
        fig.append(el('div', { class: 'plot' }), el('div', { class: 'tip', hidden: true }));
        fig.spec = spec;
        box.append(fig);
      }
    }
    drawCharts();
  }

  function drawCharts() {
    if (!state.overview) return;
    for (const fig of $('charts').children) drawChart(fig, fig.spec, state.overview.daily);
  }

  // 刻度取整：最多四五条线，步长是 1、2、5 乘 10 的几次方。
  function niceTop(max) {
    if (max <= 0) return { top: 1, step: 1 };
    const raw = max / 4;
    const pow = Math.pow(10, Math.floor(Math.log10(raw)));
    let step = [1, 2, 5, 10].map((m) => m * pow).find((s) => s >= raw);
    step = Math.max(1, step);
    return { top: Math.ceil(max / step) * step, step };
  }

  const textWidth = (s) => [...s].reduce((w, c) => w + (c.charCodeAt(0) > 255 ? 11 : 6.3), 0);

  function drawChart(fig, spec, data) {
    const plot = fig.querySelector('.plot');
    const tip = fig.querySelector('.tip');
    const W = plot.clientWidth;
    if (!W || !data.length) return;
    tip.hidden = true;

    const total = (d) => spec.series.reduce((sum, s) => sum + (d[s.key] || 0), 0);
    const max = Math.max(...data.map(total));
    const { top, step } = niceTop(max);
    const ticks = [];
    for (let v = 0; v <= top + step / 2; v += step) ticks.push(v);

    const H = 190, mt = 8, mb = 22, mr = 4;
    const ml = Math.ceil(Math.max(...ticks.map((v) => textWidth(spec.fmt(v))))) + 8;
    const ph = H - mt - mb;
    const base = mt + ph;
    const band = (W - ml - mr) / data.length;
    const bw = Math.min(24, Math.max(2, band - 2));
    const y = (v) => base - (v / top) * ph;

    const root = svg('svg', { height: H, role: 'img' });
    root.setAttribute('aria-label',
      spec.title + '：最近 ' + data.length + ' 天每天的' + spec.series.map((s) => s.name).join('和') +
      '。数字在「看表格」里。');

    for (const v of ticks) {
      root.append(svg('line', { class: v === 0 ? 'baseline' : 'gridline', x1: ml, x2: W - mr, y1: y(v), y2: y(v) }));
      root.append(svg('text', { x: ml - 6, y: y(v) + 4, 'text-anchor': 'end' }, spec.fmt(v)));
    }

    const bands = [];
    data.forEach((d, i) => {
      const x = ml + i * band + (band - bw) / 2;
      // 从下往上叠。段和段之间留 2px 的底色；最上面一段的顶是圆角，贴着基线的一头是方的。
      const parts = spec.series.filter((s) => (d[s.key] || 0) > 0);
      let bottom = base;
      parts.forEach((s, k) => {
        const hpx = Math.max(1.5, (d[s.key] / top) * ph);
        const gap = k > 0 ? Math.min(2, hpx - 1) : 0;
        const yb = bottom - gap, yt = bottom - hpx;
        if (k === parts.length - 1) {
          const r = Math.min(4, bw / 2, yb - yt);
          root.append(svg('path', {
            class: 'fill-' + s.color,
            d: `M${x},${yb}V${yt + r}Q${x},${yt} ${x + r},${yt}H${x + bw - r}Q${x + bw},${yt} ${x + bw},${yt + r}V${yb}Z`,
          }));
        } else {
          root.append(svg('rect', { class: 'fill-' + s.color, x, y: yt, width: bw, height: yb - yt }));
        }
        bottom = yt;
      });
      // 日期隔七天标一个，最后一天（今天）一定标
      if ((data.length - 1 - i) % 7 === 0) {
        root.append(svg('text', { x: x + bw / 2, y: H - 6, 'text-anchor': 'middle' }, shortDay(d.date)));
      }
      const hit = svg('rect', { class: 'band', x: ml + i * band, y: mt, width: band, height: ph });
      hit.addEventListener('pointerenter', () => showTip(i));
      hit.addEventListener('pointerdown', () => showTip(i));
      bands.push(hit);
    });
    if (max === 0) {
      root.append(svg('text', { class: 'empty-note', x: ml + (W - ml - mr) / 2, y: mt + ph / 2, 'text-anchor': 'middle' },
        '这 ' + data.length + ' 天没有数据'));
    }
    for (const hit of bands) root.append(hit); // 命中区放在最上面
    root.addEventListener('pointerleave', hideTip);

    function hideTip() {
      tip.hidden = true;
      for (const hit of bands) hit.classList.remove('on');
    }

    // 一个提示框里列出这一天的每一种数据：数字在前，名字在后。
    function showTip(i) {
      const d = data[i];
      bands.forEach((hit, k) => hit.classList.toggle('on', k === i));
      const rows = [el('div', { class: 'tip-date', text: longDay(d.date) })];
      const row = (color, value, name) => el('div', { class: 'tip-row' },
        el('span', { class: 'tip-key ' + (color ? 'bg-' + color : 'none') }),
        el('span', { class: 'tip-value', text: value }),
        el('span', { class: 'tip-name', text: name }));
      for (const s of spec.series) rows.push(row(s.color, spec.fmt(d[s.key] || 0), s.name));
      if (spec.series.length > 1) rows.push(row('', spec.fmt(total(d)), '合计'));
      for (const [name, value] of (spec.extra ? spec.extra(d) : [])) {
        if (value) rows.push(row('', spec.fmt(value), name));
      }
      tip.replaceChildren(...rows);
      tip.hidden = false;
      const cx = plot.offsetLeft + ml + (i + 0.5) * band;
      let left = cx + band / 2 + 8;
      if (left + tip.offsetWidth > fig.clientWidth - 4) left = cx - band / 2 - 8 - tip.offsetWidth;
      tip.style.left = Math.max(4, left) + 'px';
      tip.style.top = (plot.offsetTop + mt) + 'px';
    }

    plot.replaceChildren(root);
  }

  // 图的表格版：同样的数字，不用把鼠标移上去也能看。
  function renderDailyTable() {
    const cols = [
      ['日期', (d) => d.date + ' ' + WEEK[parseDay(d.date).getDay()], false],
      ['新注册', (d) => fmtInt(d.new_users), true],
      ['活跃用户', (d) => fmtInt(d.active_users), true],
      ['推送：新建', (d) => fmtInt(d.pushes), true],
      ['更新', (d) => fmtInt(d.push_updated), true],
      ['被拒', (d) => fmtInt(d.push_rejected), true],
      ['提问', (d) => fmtInt(d.asks), true],
      ['翻译', (d) => fmtInt(d.translations), true],
      ['输入 token', (d) => fmtInt(d.prompt_tokens), true],
      ['输出 token', (d) => fmtInt(d.completion_tokens), true],
    ];
    const head = el('tr');
    for (const [name, , num] of cols) head.append(el('th', { class: num ? 'num' : null, scope: 'col', text: name }));
    const body = el('tbody');
    for (const d of [...state.overview.daily].reverse()) {
      const tr = el('tr');
      for (const [, get, num] of cols) tr.append(el('td', { class: num ? 'num' : null, text: get(d) }));
      body.append(tr);
    }
    $('daily-table').replaceChildren(el('table', null, el('thead', null, head), body));
  }

  // ---- 用户表 ----

  const COLUMNS = [
    { key: 'user', name: '用户', get: (u) => (u.note || '￿') + u.id, text: true },
    { key: 'tier', name: '等级', get: (u) => u.tier, text: true },
    { key: 'pushes', name: '推送', num: true, get: (u) => u.pushes },
    { key: 'asks', name: '提问', num: true, get: (u) => u.asks },
    { key: 'translations', name: '翻译', num: true, get: (u) => u.translations },
    { key: 'tokens', name: 'Token', num: true, get: (u) => u.prompt_tokens + u.completion_tokens },
    { key: 'active', name: '最近活跃', get: (u) => (u.last_active_at ? Date.parse(u.last_active_at) : 0) },
    { key: 'created', name: '注册', get: (u) => Date.parse(u.created_at) },
  ];

  function renderTierCounts() {
    const counts = state.overview.users;
    for (const button of $('tier-filter').children) {
      const tier = button.dataset.tier;
      button.textContent = tier === 'free' ? '免费 ' + fmtInt(counts.free)
        : tier === 'paid' ? '付费 ' + fmtInt(counts.paid) : '全部 ' + fmtInt(counts.total);
    }
  }

  function visibleUsers() {
    const q = state.query.trim().toLowerCase();
    const col = COLUMNS.find((c) => c.key === state.sort.key);
    const list = state.users.filter((u) => {
      if (state.tier && u.tier !== state.tier) return false;
      if (!q) return true;
      return u.id.toLowerCase().includes(q) || u.note.toLowerCase().includes(q) ||
        (u.devices || []).some((name) => name.toLowerCase().includes(q));
    });
    list.sort((a, b) => {
      const x = col.get(a), y = col.get(b);
      const cmp = col.text ? String(x).localeCompare(String(y), 'zh-CN') : x - y;
      return cmp * state.sort.dir || a.id.localeCompare(b.id);
    });
    return list;
  }

  function renderUsers() {
    const list = visibleUsers();
    const range = state.days === 1 ? '今天' : '最近 ' + state.days + ' 天';

    const head = el('tr');
    for (const col of COLUMNS) {
      const sorted = state.sort.key === col.key;
      const th = el('th', {
        scope: 'col', class: col.num ? 'num' : null,
        'aria-sort': sorted ? (state.sort.dir > 0 ? 'ascending' : 'descending') : null,
      });
      const button = el('button', { type: 'button', text: col.name });
      button.title = col.num ? range + '的' + col.name + '，点一下排序' : '点一下排序';
      button.addEventListener('click', () => {
        // 数字和时间第一下从大到小，文字第一下从小到大
        state.sort = sorted ? { key: col.key, dir: -state.sort.dir } : { key: col.key, dir: col.text ? 1 : -1 };
        renderUsers();
      });
      th.append(button);
      head.append(th);
    }

    const body = el('tbody');
    for (const u of list) body.append(userRow(u));
    if (!list.length) {
      const text = state.users.length ? '没有符合条件的用户' : '还没有用户';
      body.append(el('tr', { class: 'empty-row' }, el('td', { colspan: COLUMNS.length, text })));
    }
    $('users').replaceChildren(el('table', null, el('thead', null, head), body));

    let count = list.length === state.users.length ? '共 ' + fmtInt(list.length) + ' 人'
      : fmtInt(list.length) + ' / ' + fmtInt(state.users.length) + ' 人';
    if (state.more) count += '（只列出了最近活跃的 ' + fmtInt(state.users.length) + ' 人）';
    $('user-count').textContent = count + ' · 用量是' + range + '的';
  }

  function userRow(u) {
    const freeLimit = state.overview.server.free_plan.push_per_day;

    // 备注：这个人是谁。点「改」变成输入框，回车保存，Esc 取消。
    const noteBox = el('div', { class: 'user-note' });
    const showNote = () => {
      const edit = el('button', { type: 'button', class: 'link', text: u.note ? '改' : '加备注' });
      edit.setAttribute('aria-label', (u.note ? '改备注：' : '加备注：') + u.id);
      edit.addEventListener('click', editNote);
      noteBox.replaceChildren(
        el('span', { class: 'note-text' + (u.note ? '' : ' none'), text: u.note || '没有备注' }), edit);
    };
    const editNote = () => {
      const input = el('input', { type: 'text', maxlength: 200, 'aria-label': '备注', placeholder: '这个人是谁' });
      input.value = u.note;
      const save = el('button', { type: 'button', class: 'link', text: '保存' });
      const cancel = el('button', { type: 'button', class: 'link', text: '取消' });
      const commit = async () => {
        save.disabled = true;
        try {
          const out = await api('/v1/admin/users/' + u.id, {
            method: 'PATCH', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ note: input.value }),
          });
          u.note = out.note;
          toast('备注已保存');
          showNote();
        } catch (err) {
          save.disabled = false;
          failed(err);
        }
      };
      save.addEventListener('click', commit);
      cancel.addEventListener('click', showNote);
      input.addEventListener('keydown', (e) => {
        if (e.isComposing) return; // 输入法选字时的回车不算
        if (e.key === 'Enter') commit();
        if (e.key === 'Escape') showNote();
      });
      noteBox.replaceChildren(input, save, cancel);
      input.focus();
    };
    showNote();

    const copy = el('button', { type: 'button', class: 'link', text: '复制' });
    copy.setAttribute('aria-label', '复制用户 ID ' + u.id);
    copy.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(u.id);
        toast('已复制用户 ID');
      } catch (_) {
        toast('复制不了，请手动选中', true);
      }
    });
    const devices = (u.devices || []).length ? u.devices.join('、') : '没有设备';
    const tokens = u.tokens ? ' · ' + u.tokens + ' 个 Agent 令牌' : '';
    const userCell = el('td', { class: 'user-cell' },
      noteBox,
      el('div', { class: 'user-id' }, el('code', { text: u.id }), copy,
        u.disabled ? el('span', { class: 'badge', text: '已禁用' }) : null),
      el('div', { class: 'user-devices', text: devices + tokens }));

    // 等级：两个按钮，按下去的那个是现在的等级，点另一个就改。
    const seg = el('div', { class: 'seg', role: 'group', 'aria-label': '账户等级' });
    for (const [tier, name] of [['free', '免费'], ['paid', '付费']]) {
      const button = el('button', { type: 'button', text: name, 'aria-pressed': String(u.tier === tier) });
      button.addEventListener('click', () => { if (u.tier !== tier) setTier(u, tier, seg); });
      seg.append(button);
    }

    const pushCell = el('td', { class: 'num' });
    pushCell.append(fmtInt(u.pushes));
    if (state.days === 1 && u.tier === 'free' && freeLimit != null) {
      pushCell.append(el('span', { class: 'limit', text: ' / ' + freeLimit }));
    }
    if (u.push_rejected) pushCell.append(el('div', { class: 'muted small', text: '被拒 ' + fmtInt(u.push_rejected) }));

    const total = u.prompt_tokens + u.completion_tokens;
    const tokenCell = el('td', { class: 'num', text: fmtBig(total) });
    if (total) {
      tokenCell.append(el('div', { class: 'muted small',
        text: '入 ' + fmtBig(u.prompt_tokens) + ' · 出 ' + fmtBig(u.completion_tokens) }));
    }

    const active = el('td', { text: ago(u.last_active_at) });
    if (u.last_active_at) active.title = timeOf(u.last_active_at);

    return el('tr', null,
      userCell,
      el('td', { class: 'tier-cell' }, seg),
      pushCell,
      el('td', { class: 'num', text: fmtInt(u.asks) }),
      el('td', { class: 'num', text: fmtInt(u.translations) }),
      tokenCell,
      active,
      el('td', { text: dateOf(u.created_at) }));
  }

  async function setTier(u, tier, seg) {
    for (const button of seg.children) button.disabled = true;
    try {
      const out = await api('/v1/admin/users/' + u.id, {
        method: 'PATCH', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ tier }),
      });
      const counts = state.overview.users;
      counts[u.tier] -= 1;
      counts[out.tier] += 1;
      u.tier = out.tier;
      toast((u.note || u.id.slice(0, 8)) + ' 已设为' + (u.tier === 'paid' ? '付费账户' : '免费账户'));
      renderTiles();
      renderTierCounts();
      renderUsers();
    } catch (err) {
      for (const button of seg.children) button.disabled = false;
      failed(err);
    }
  }

  function failed(err) {
    if (err.status === 401 || err.status === 403) return signOut(err.message);
    toast('没有改成：' + err.message, true);
  }

  // ---- 接上事件 ----

  function pressOne(group, picked) {
    for (const button of group.children) button.setAttribute('aria-pressed', String(button === picked));
  }

  $('login-form').addEventListener('submit', (e) => {
    e.preventDefault();
    const value = $('token').value.trim();
    if (value) signIn(value);
  });
  $('signout').addEventListener('click', () => signOut(''));
  $('refresh').addEventListener('click', () => refresh()); // 不能直接传 refresh：点击事件会被当成天数
  $('table-toggle').addEventListener('click', () => {
    const table = $('daily-table');
    table.hidden = !table.hidden;
    $('table-toggle').setAttribute('aria-expanded', String(!table.hidden));
    $('table-toggle').textContent = table.hidden ? '看表格' : '收起表格';
  });
  $('range').addEventListener('click', (e) => {
    const button = e.target.closest('button');
    if (!button) return;
    pressOne($('range'), button); // 先按下去，取数失败时 refresh 会把它弹回来
    refresh(Number(button.dataset.days));
  });
  $('tier-filter').addEventListener('click', (e) => {
    const button = e.target.closest('button');
    if (!button) return;
    pressOne($('tier-filter'), button);
    state.tier = button.dataset.tier;
    renderUsers();
  });
  $('search').addEventListener('input', (e) => {
    state.query = e.target.value;
    renderUsers();
  });
  // 切回这个标签页时，数据超过一分钟就自己刷新一次
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && token && state.overview && Date.now() - state.loadedAt > 60000) refresh();
  });

  new ResizeObserver(drawCharts).observe($('charts'));

  if (token) signIn(token);
  else showLogin('');
})();
