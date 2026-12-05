'use client';

import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import { money, num } from '../lib/format';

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

  const wdName = new Intl.DateTimeFormat('ar-EG', { weekday: 'short', timeZone: 'UTC' });
  const days = (stats.days || []).map((d) => ({ ...d, val: Number(d.val || 0), n: Number(String(d.k).slice(8, 10)), w: wdName.format(new Date(d.k + 'T12:00:00Z')) }));
  const byRep = stats.byRep || [];
  const max = Math.max(...days.map((d) => d.val), 1);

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

      <div className="card">
        <h2>مبيعات آخر 14 يوم</h2>
        <div className="barwrap">
          <div className="bars">
            {days.map((d) => (
              <div key={d.k} className="bar" style={{ height: (d.val / max) * 100 + '%' }} title={d.k + ' — ' + money(d.val)}>
                <span><b>{d.n}</b><i>{d.w}</i></span>
              </div>
            ))}
          </div>
        </div>
      </div>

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
