'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/supabase';
import { money, num, dateTime, unitAr, STATUS_LABEL } from '../lib/format';
import InvoicePhoto from './InvoicePhoto';
import VoicePlayer from './VoicePlayer';

const SELECT = 'id,created_at,kind,source,invoice_no,invoice_date,declared_total,status,notes,photo_path,voice_path,transcript,reps(name),stock_issue_items(product_text,quantity,unit,unit_price,line_total)';
const PAGE = 50;

// Custody per rep: exact totals come from the database (one row per rep), the items of a rep load when you open him.
// Invoices: every invoice ever, 50 per page, filtered by rep in the database.
export default function Stock({ mine = false }) {
  const [custody, setCustody] = useState(null);
  const [reps, setReps] = useState([]);
  const [drafts, setDrafts] = useState(0);
  const [openRep, setOpenRep] = useState(null);
  const [items, setItems] = useState({});            // rep_id -> rows of rep_stock
  const [issues, setIssues] = useState([]);
  const [more, setMore] = useState(false);
  const [loadingI, setLoadingI] = useState(true);
  const [err, setErr] = useState('');
  const [open, setOpen] = useState(null);
  const [view, setView] = useState('custody');
  const [repFilter, setRepFilter] = useState('');
  const seq = useRef(0);

  useEffect(() => {
    (async () => {
      const [c, r, d] = await Promise.all([
        supabase.rpc('custody_by_rep'),
        supabase.from('reps').select('id,name').order('name'),
        supabase.from('stock_issues').select('id', { count: 'exact', head: true }).eq('status', 'draft'),
      ]);
      const e = c.error || r.error || d.error;
      if (e) return setErr(e.message);
      setCustody(c.data); setReps(r.data); setDrafts(d.count || 0);
      if (mine && c.data.length === 1) setOpenRep(c.data[0].rep_id);     // a rep sees his own list opened
    })();
  }, [mine]);

  useEffect(() => {
    if (!openRep || items[openRep]) return;
    supabase.from('rep_stock').select('item,unit,received,sold,on_hand,on_hand_value').eq('rep_id', openRep).order('item').then(({ data, error }) => {
      if (error) return setErr(error.message);
      setItems((m) => ({ ...m, [openRep]: data.filter((x) => Number(x.received) !== 0 || Number(x.sold) !== 0) }));
    });
  }, [openRep, items]);

  const loadIssues = useCallback(async (offset, replace) => {
    const my = ++seq.current;
    setLoadingI(true);
    let q = supabase.from('stock_issues').select(SELECT).order('created_at', { ascending: false }).range(offset, offset + PAGE);
    if (repFilter) q = q.eq('rep_id', repFilter);
    const { data, error } = await q;
    if (my !== seq.current) return;
    setLoadingI(false);
    if (error) return setErr(error.message);
    setMore(data.length > PAGE);
    const page = data.slice(0, PAGE);
    setIssues((old) => (replace ? page : old.concat(page)));
  }, [repFilter]);
  useEffect(() => { if (view === 'invoices') loadIssues(0, true); }, [view, loadIssues]);

  if (err) return <div className="card err">{err}</div>;
  if (!custody) return <div className="muted">جاري التحميل…</div>;

  const shownCustody = custody.filter((r) => !repFilter || r.rep_id === repFilter);
  const totalValue = shownCustody.reduce((s, r) => s + Number(r.value), 0);
  const totalNeg = shownCustody.reduce((s, r) => s + Number(r.negative_items), 0);
  const issueTotal = (x) => (x.stock_issue_items || []).reduce((s, i) => s + Number(i.line_total || 0), 0);

  return (
    <>
      <div className="kpis">
        <div className="kpi"><div className="l">{mine ? 'قيمة عهدتي' : 'قيمة العهدة عند المناديب'}</div><div className="v">{money(totalValue)}</div></div>
        <div className={'kpi' + (totalNeg ? ' danger' : '')}><div className="l">أصناف رصيدها سالب</div><div className="v">{num(totalNeg)}</div></div>
        <div className="kpi"><div className="l">فواتير غير مؤكدة</div><div className="v">{num(drafts)}</div></div>
      </div>

      <div className="row">
        <button className={'btn' + (view === 'custody' ? ' primary' : '')} onClick={() => setView('custody')}>العهدة الحالية</button>
        <button className={'btn' + (view === 'invoices' ? ' primary' : '')} onClick={() => setView('invoices')}>الفواتير</button>
        {!mine && (
          <select value={repFilter} onChange={(e) => setRepFilter(e.target.value)}>
            <option value="">كل المناديب</option>
            {reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
          </select>
        )}
      </div>

      {view === 'custody' && (
        <>
          {shownCustody.length === 0 && <div className="card muted">مفيش عهدة مسجّلة لسه. أول ما مندوب يأكّد فاتورة استلام هتظهر هنا.</div>}
          {shownCustody.map((r) => (
            <div className="card" key={r.rep_id}>
              <h2 style={{ cursor: 'pointer' }} onClick={() => setOpenRep(openRep === r.rep_id ? null : r.rep_id)}>
                {openRep === r.rep_id ? '▾ ' : '▸ '}{mine ? 'عهدتي' : r.rep_name} — {money(r.value)}
                {Number(r.negative_items) > 0 && <span className="chip cancelled" style={{ marginInlineStart: 8 }}>{num(r.negative_items)} رصيد سالب</span>}
                <span className="muted" style={{ fontSize: 13, fontWeight: 400 }}> · {num(r.items)} صنف</span>
              </h2>
              {openRep === r.rep_id && !items[r.rep_id] && <div className="muted">جاري التحميل…</div>}
              {openRep === r.rep_id && items[r.rep_id] && (
                <>
                  <div className="scroll"><table className="table stack">
                    <thead><tr><th>الصنف</th><th>استلم</th><th>باع</th><th>معاه</th><th>القيمة</th></tr></thead>
                    <tbody>
                      {items[r.rep_id].map((x, k) => (
                        <tr key={k}>
                          <td data-label="">{x.item}</td>
                          <td data-label="استلم">{num(x.received)} {unitAr(x.unit)}</td>
                          <td data-label="باع">{num(x.sold)}</td>
                          <td data-label="معاه" className={Number(x.on_hand) < 0 ? 'neg' : ''}>{num(x.on_hand)}</td>
                          <td data-label="القيمة">{num(x.on_hand_value)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table></div>
                  {Number(r.negative_items) > 0 && <div className="muted" style={{ fontSize: 13, marginTop: 6 }}>{mine ? '⚠️ الرصيد السالب معناه إنك بعت أكتر من اللي استلمته في الفواتير المؤكدة: غالبًا فاتورة ناقصة، ابعتها للبوت.' : '⚠️ الرصيد السالب معناه إن المندوب باع أكتر من اللي استلمه في الفواتير المؤكدة: غالبًا فاتورة ناقصة أو كمية غلط.'}</div>}
                </>
              )}
            </div>
          ))}
        </>
      )}

      {view === 'invoices' && (
        <div className="card">
          {!loadingI && issues.length === 0 && <div className="muted">مفيش فواتير.</div>}
          {issues.map((x) => (
            <div key={x.id} className="visit" onClick={() => setOpen(open === x.id ? null : x.id)}>
              <div className="head">
                <div>
                  <b>{x.kind === 'return' ? '↩️ مرتجع' : '📦 استلام'}{x.invoice_no ? ' — فاتورة ' + x.invoice_no : ''}</b> <span className="muted">— {(x.reps && x.reps.name) || '—'}</span>
                  <div className="muted" style={{ fontSize: 13 }}>{dateTime(x.created_at)}{x.invoice_date ? ' · تاريخ الفاتورة ' + x.invoice_date : ''}</div>
                </div>
                <div style={{ textAlign: 'left' }}>
                  <span className={'chip ' + x.status}>{STATUS_LABEL[x.status]}</span>
                  <div>{issueTotal(x) > 0 ? money(issueTotal(x)) : ''}</div>
                </div>
              </div>
              {open === x.id && (
                <div className="detail" onClick={(e) => e.stopPropagation()}>
                  {(x.stock_issue_items || []).length > 0 && (
                    <div className="scroll"><table className="table">
                      <thead><tr><th>الصنف</th><th>الكمية</th><th>السعر</th><th>الإجمالي</th></tr></thead>
                      <tbody>{x.stock_issue_items.map((i, k) => (
                        <tr key={k}><td>{i.product_text}</td><td>{num(i.quantity)} {unitAr(i.unit)}</td><td>{i.unit_price != null ? num(i.unit_price) : '—'}</td><td>{i.line_total != null ? num(i.line_total) : '—'}</td></tr>
                      ))}</tbody>
                    </table></div>
                  )}
                  {x.declared_total != null && <div>🧾 الإجمالي المكتوب على الفاتورة: {money(x.declared_total)}</div>}
                  {x.notes && <div>📝 {x.notes}</div>}
                  {x.transcript && <div className="muted">«{x.transcript}»</div>}
                  {x.photo_path && <InvoicePhoto path={x.photo_path} />}
                  {x.voice_path && <VoicePlayer path={x.voice_path} />}
                </div>
              )}
            </div>
          ))}
          {loadingI && <div className="muted">جاري التحميل…</div>}
          {!loadingI && more && <button className="btn" onClick={() => loadIssues(issues.length, false)}>تحميل المزيد</button>}
        </div>
      )}
    </>
  );
}
