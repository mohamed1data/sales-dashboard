'use client';

import { useEffect, useState } from 'react';
import { supabase, TZ } from '../lib/supabase';
import { money, num } from '../lib/format';

const RANGES = [
  ['d7', 'آخر 7 أيام'], ['d10', 'آخر 10 أيام'], ['d14', 'آخر 14 يوم'], ['d30', 'آخر 30 يوم'],
  ['w13', 'آخر 13 أسبوع (3 شهور)'], ['m6', 'آخر 6 شهور'], ['m12', 'آخر 12 شهر'],
];
const wdShort = new Intl.DateTimeFormat('ar-EG', { weekday: 'short', timeZone: 'UTC' });
const monShort = new Intl.DateTimeFormat('ar-EG', { month: 'short', timeZone: 'UTC' });

// The sales chart has its own period picker: one bar per day / week / month, zeros included, computed in the database.
function SalesChart() {
  const [r, setR] = useState('d14');
  const [rows, setRows] = useState(null);
  const [err, setErr] = useState('');

  useEffect(() => {
    let live = true;
    setRows(null); setErr('');
    supabase.rpc('sales_series', { p_range: r, p_timezone: TZ }).then(({ data, error }) => {
      if (!live) return;
      if (error) return setErr(error.message);
      setRows(data.map((x) => ({ k: x.k, val: Number(x.val || 0), visits: Number(x.visits || 0) })));
    });
    return () => { live = false; };
  }, [r]);

  const unit = r[0];
  const title = (RANGES.find((x) => x[0] === r) || ['', ''])[1];
  const label = (k) => {
    const dt = new Date(k + 'T12:00:00Z');
    if (unit === 'd') return { a: Number(k.slice(8, 10)), b: wdShort.format(dt) };
    if (unit === 'w') return { a: Number(k.slice(8, 10)) + '/' + Number(k.slice(5, 7)), b: 'أسبوع' };
    return { a: monShort.format(dt), b: k.slice(0, 4) };
  };
  const max = rows ? Math.max(...rows.map((x) => x.val), 1) : 1;
  const total = rows ? rows.reduce((s, x) => s + x.val, 0) : 0;
  const best = rows && rows.length ? rows.reduce((a, b) => (b.val > a.val ? b : a)) : null;
  const every = rows ? (rows.length > 20 ? 3 : rows.length > 14 ? 2 : 1) : 1;   // 30 bars: a label under every 3rd one so nothing overlaps
  const unitWord = unit === 'd' ? 'يوم' : unit === 'w' ? 'أسبوع' : 'شهر';

  return (
    <div className="card">
      <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
        <h2 style={{ margin: 0 }}>مبيعات {title}</h2>
        <select value={r} onChange={(e) => setR(e.target.value)}>
          {RANGES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
        </select>
      </div>
      {err && <div className="err">{err}</div>}
      {!rows && !err && <div className="muted">جاري التحميل…</div>}
      {rows && (
        <>
          <div className="muted" style={{ fontSize: 13, marginBottom: 6 }}>
            الإجمالي <b>{money(total)}</b> · المتوسط لكل {unitWord} <b>{money(total / Math.max(rows.length, 1))}</b>
            {best && best.val > 0 ? <> · أعلى {unitWord} <b>{money(best.val)}</b> ({best.k})</> : null}
          </div>
          <div className="barwrap">
            <div className="bars">
              {rows.map((d, i) => {
                const l = label(d.k);
                return (
                  <div key={d.k} className="bar" style={{ height: (d.val / max) * 100 + '%' }} title={d.k + ' — ' + money(d.val) + ' (' + num(d.visits) + ' زيارة)'}>
                    {i % every === 0 && <span><b>{l.a}</b><i>{l.b}</i></span>}
                  </div>
                );
              })}
            </div>
          </div>
        </>
      )}
    </div>
  );
}

// Aggregation happens in PostgreSQL (dashboard_overview RPC), rather than downloading
// raw visits to the browser. This stays accurate beyond the old 1,000-row limit.
export default function Overview() {
  const [range, setRange] = useState('today');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [stats, setStats] = useState(null);
  const [err, setErr] = useState('');

  useEffect(() => {
    let live = true;
    if (range === 'custom' && !(from && to && to >= from)) return undefined;     // wait until both dates are picked
    setStats(null); setErr('');
    supabase.rpc('dashboard_overview_v2', range === 'custom' ? { p_range: range, p_from: from, p_to: to } : { p_range: range }).then(({ data, error }) => {
      if (!live) return;
      if (error) return setErr(error.message);
      setStats(data);
    });
    return () => { live = false; };
  }, [range, from, to]);

  if (err) return <div className="card err">حصل خطأ في تحميل البيانات: {err}</div>;
  if (!stats) return <div className="muted">{range === 'custom' ? 'اختار تاريخ البداية والنهاية.' : 'جاري التحميل…'}</div>;

  const byRep = stats.byRep || [];

  return (
    <>
      <div className="row">
        {[['today', 'النهارده'], ['week', 'آخر 7 أيام'], ['month', 'الشهر ده'], ['year', 'السنة دي'], ['all', 'كل الفترة'], ['custom', 'من تاريخ لتاريخ']].map(([k, l]) => (
          <button key={k} className={'btn' + (range === k ? ' primary' : '')} onClick={() => setRange(k)}>{l}</button>
        ))}
        {range === 'custom' && (
          <>
            <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} title="من" />
            <input type="date" value={to} onChange={(e) => setTo(e.target.value)} title="إلى" />
          </>
        )}
      </div>
      <div className="kpis">
        <div className="kpi"><div className="l">عدد الزيارات المؤكدة</div><div className="v">{num(stats.visits)}</div></div>
        <div className="kpi"><div className="l">المبيعات</div><div className="v">{money(stats.sales)}</div></div>
        <div className="kpi"><div className="l">المحصّل</div><div className="v">{money(stats.collected)}</div></div>
        <div className="kpi"><div className="l">مديونيات العملاء (الكل)</div><div className="v">{money(stats.outstanding)}</div></div>
        <div className="kpi"><div className="l">تحصيلات منتظرة</div><div className="v">{num(stats.pending)}</div></div>
        <div className={'kpi' + (Number(stats.overdue) ? ' danger' : '')}><div className="l">متأخرة</div><div className="v">{num(stats.overdue)}</div></div>
        <div className="kpi"><div className="l">زيارات غير مؤكدة</div><div className="v">{num(stats.drafts)}</div></div>
      </div>

      <SalesChart />

      <div className="card">
        <h2>أداء المناديب</h2>
        {byRep.length === 0 ? <div className="muted">مفيش زيارات مؤكدة في الفترة دي.</div> : (
          <div className="scroll"><table className="table">
            <thead><tr><th>المندوب</th><th>الزيارات</th><th>المبيعات</th></tr></thead>
            <tbody>{byRep.map((s, i) => <tr key={(s.name || '—') + i}><td>{s.name || '—'}</td><td>{num(s.visits)}</td><td>{money(s.sales)}</td></tr>)}</tbody>
          </table></div>
        )}
      </div>
    </>
  );
}
