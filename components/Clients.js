'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/supabase';
import { money, num, mapsLink } from '../lib/format';

const PAGE = 50;

// ALL the clients, no cap: the database searches/filters/sorts and sends one page at a time.
export default function Clients({ mine = false }) {
  const [rows, setRows] = useState([]);
  const [total, setTotal] = useState(0);
  const [debt, setDebt] = useState(0);
  const [q, setQ] = useState('');
  const [onlyDebt, setOnlyDebt] = useState(false);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState('');
  const seq = useRef(0);

  const load = useCallback(async (offset, replace) => {
    const my = ++seq.current;
    setLoading(true);
    const { data, error } = await supabase.rpc(mine ? 'rep_clients_page' : 'clients_page', { p_q: q.trim() || null, p_only_debt: onlyDebt, p_limit: PAGE, p_offset: offset });
    if (my !== seq.current) return;               // an older request finished late
    setLoading(false);
    if (error) return setErr(error.message);
    setErr('');
    setRows((old) => (replace ? data : old.concat(data)));
    setTotal(data.length ? Number(data[0].total_count) : 0);
    setDebt(data.length ? Number(data[0].total_debt) : 0);
    if (!data.length && replace) { setTotal(0); setDebt(0); }
  }, [q, onlyDebt, mine]);

  useEffect(() => { const t = setTimeout(() => load(0, true), 300); return () => clearTimeout(t); }, [load]);

  if (err) return <div className="card err">{err}</div>;

  return (
    <div className="card">
      <div className="row">
        <input placeholder="بحث باسم العميل" value={q} onChange={(e) => setQ(e.target.value)} />
        <label><input type="checkbox" checked={onlyDebt} onChange={(e) => setOnlyDebt(e.target.checked)} /> اللي عليهم مديونية بس</label>
        <span className="muted">العملاء: <b>{num(total)}</b> · إجمالي المديونية: <b>{money(debt)}</b></span>
      </div>
      <div className="scroll"><table className="table stack">
        <thead><tr><th>العميل</th><th>المبيعات</th><th>المدفوع</th><th>المديونية</th><th></th></tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.client_id}>
              <td data-label=""><b>{r.name}</b>{r.type && <div className="muted" style={{ fontSize: 13 }}>{r.type}</div>}</td>
              <td data-label="المبيعات">{num(r.total_sales)}</td>
              <td data-label="المدفوع">{num(r.total_paid)}</td>
              <td data-label="المديونية" className={Number(r.balance) > 0 ? 'neg' : ''}>{num(r.balance)}</td>
              <td data-label="">
                {r.phone && <a href={'tel:' + r.phone}>📞</a>}{' '}
                {mapsLink(r.lat, r.lng) && <a href={mapsLink(r.lat, r.lng)} target="_blank" rel="noreferrer">📍</a>}
              </td>
            </tr>
          ))}
        </tbody>
      </table></div>
      {loading && <div className="muted">جاري التحميل…</div>}
      {!loading && rows.length === 0 && <div className="muted">مفيش عملاء.</div>}
      {!loading && rows.length < total && <button className="btn" onClick={() => load(rows.length, false)}>تحميل المزيد ({num(total - rows.length)} متبقي)</button>}
    </div>
  );
}
