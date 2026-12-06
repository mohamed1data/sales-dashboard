'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase, TZ } from '../lib/supabase';
import { money, num, dateTime, mapsLink } from '../lib/format';

const PAGE = 50;
const GROUPS = [['overdue', 'متأخرة'], ['today', 'النهارده'], ['upcoming', 'قادمة'], ['all', 'الكل']];

// ALL the pending collections: exact totals come from the database, the list is loaded 50 at a time per group.
export default function Collections() {
  const [group, setGroup] = useState('overdue');
  const [sum, setSum] = useState(null);
  const [rows, setRows] = useState([]);
  const [more, setMore] = useState(false);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState('');
  const seq = useRef(0);

  const loadSummary = useCallback(async () => {
    const { data, error } = await supabase.rpc('collections_summary', { p_timezone: TZ });
    if (error) return setErr(error.message);
    setSum(data);
  }, []);

  const load = useCallback(async (offset, replace) => {
    const my = ++seq.current;
    setLoading(true);
    const { data, error } = await supabase.rpc('collections_page', { p_group: group, p_timezone: TZ, p_limit: PAGE + 1, p_offset: offset });
    if (my !== seq.current) return;
    setLoading(false);
    if (error) return setErr(error.message);
    setErr('');
    setMore(data.length > PAGE);
    const page = data.slice(0, PAGE);
    setRows((old) => (replace ? page : old.concat(page)));
  }, [group]);

  useEffect(() => { loadSummary(); }, [loadSummary]);
  useEffect(() => { load(0, true); }, [load]);

  async function setStatus(id, status) {
    if (!confirm(status === 'done' ? 'تأكيد: تم التحصيل؟' : 'إلغاء التحصيل ده؟')) return;
    const { error } = await supabase.from('collections').update({ status }).eq('id', id);
    if (error) return alert(error.message);
    loadSummary(); load(0, true);
  }

  if (err) return <div className="card err">{err}</div>;

  return (
    <div className="card">
      <h2>التحصيلات المنتظرة{sum ? ' — إجمالي ' + money(sum.all.sum) : ''}</h2>
      <div className="row">
        {GROUPS.map(([k, l]) => (
          <button key={k} className={'btn' + (group === k ? ' primary' : '')} onClick={() => setGroup(k)}>
            {l}{sum ? ' (' + num(sum[k].n) + ')' : ''}
          </button>
        ))}
        {sum && <span className="muted">مبلغ المجموعة: <b>{money(sum[group].sum)}</b></span>}
      </div>
      {!loading && rows.length === 0 && <div className="muted">مفيش تحصيلات منتظرة هنا 🎉</div>}
      <div className="scroll"><table className="table stack"><tbody>
        {rows.map((r) => (
          <tr key={r.id}>
            <td data-label=""><b>{r.client_name}</b><div className="muted" style={{ fontSize: 13 }}>{r.rep_name} · {dateTime(r.due_at)}</div></td>
            <td data-label="المطلوب">{r.amount_due ? money(r.amount_due) : '—'}</td>
            <td data-label="">
              {r.phone && <a href={'tel:' + r.phone}>📞</a>}{' '}
              {mapsLink(r.lat, r.lng) && <a href={mapsLink(r.lat, r.lng)} target="_blank" rel="noreferrer">📍</a>}
            </td>
            <td data-label="" style={{ whiteSpace: 'nowrap' }}>
              <button className="btn ok" onClick={() => setStatus(r.id, 'done')}>تم</button>{' '}
              <button className="btn bad" onClick={() => setStatus(r.id, 'cancelled')}>إلغاء</button>
            </td>
          </tr>
        ))}
      </tbody></table></div>
      {loading && <div className="muted">جاري التحميل…</div>}
      {!loading && more && <button className="btn" onClick={() => load(rows.length, false)}>تحميل المزيد</button>}
    </div>
  );
}
