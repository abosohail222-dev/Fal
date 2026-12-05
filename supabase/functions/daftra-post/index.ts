// ترحيل من داشبورد Fal Plus إلى دفترة (بضغطة من المدير فقط).
// المفتاح محفوظ كـ Secret على السيرفر باسم DAFTRA_API_KEY ولا يصل للمتصفح.
// المدخل: { kind: 'expense' | 'journal', branch: <رقم فرع دفترة>, items: [...] }
//  expense item: { uid, date, amount, tax(bool), treasury_id, account_id, note, vendor }
//  journal item: { uid, date, desc, lines: [{ a: account_id, d: debit, c: credit, desc }] }
// المخرج: { results: [{ uid, ok, id, number, err }] }
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const SITE = Deno.env.get('DAFTRA_SITE') || 'fal1';
const BASE = `https://${SITE}.daftra.com/api2`;
const VAT_TAX_ID = 1; // القيمة المضافة 15%
const r2 = (n: number) => Math.round(n * 100) / 100;

function errText(t: string, status: number) {
  try {
    const j = JSON.parse(t);
    const v = j.validation_errors ? ' ' + JSON.stringify(j.validation_errors) : '';
    return `${j.message || 'خطأ'} (${status})${v}`.slice(0, 400);
  } catch { return `(${status}) ${t.slice(0, 300)}`; }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
    const caller = createClient(url, anon, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } });
    const { data: u } = await caller.auth.getUser();
    if (!u?.user) return json({ error: 'غير مصرّح' }, 401);
    const { data: role } = await caller.rpc('my_role');
    if (String(role) !== 'admin') return json({ error: 'الترحيل لدفترة للمدير بس' }, 403);

    const key = Deno.env.get('DAFTRA_API_KEY');
    if (!key) return json({ error: 'مفتاح دفترة مش متسجل على السيرفر (DAFTRA_API_KEY).' }, 500);
    const hd = { apikey: key, Accept: 'application/json', 'Content-Type': 'application/json' };

    const b = await req.json();
    const kind = String(b.kind || '');
    const branch = parseInt(b.branch);
    const items = Array.isArray(b.items) ? b.items : [];
    if (!['expense', 'journal'].includes(kind)) return json({ error: 'نوع غير معروف' }, 400);
    if (!branch) return json({ error: 'فرع دفترة مش محدد' }, 400);
    if (!items.length) return json({ results: [] });
    if (items.length > 80) return json({ error: 'أقصى عدد في المرة الواحدة 80 سطر' }, 400);

    const q = `request_branch_id=${branch}`;
    const results: unknown[] = [];
    const t0 = Date.now();
    for (const it of items) {
      const uid = String(it.uid || '');
      if (Date.now() - t0 > 120_000) { results.push({ uid, ok: false, err: 'الوقت خلص قبل السطر ده، رحّله تاني' }); continue; }
      try {
        if (kind === 'expense') {
          const amount = r2(+it.amount);
          if (!(amount > 0) || !it.date || !it.account_id || !it.treasury_id) { results.push({ uid, ok: false, err: 'بيانات ناقصة' }); continue; }
          const Expense: Record<string, unknown> = {
            amount, date: it.date, currency_code: 'SAR', treasury_id: +it.treasury_id, journal_account_id: +it.account_id,
            note: String(it.note || '').slice(0, 1000), vendor: String(it.vendor || '').slice(0, 200), unique_id: uid,
          };
          if (it.tax) Object.assign(Expense, { tax1_id: VAT_TAX_ID, tax1_value: 15, tax1_included: 1 });
          const r = await fetch(`${BASE}/expenses.json?${q}`, { method: 'POST', headers: hd, body: JSON.stringify({ Expense }) });
          const t = await r.text();
          if (r.ok) { const j = JSON.parse(t); results.push({ uid, ok: true, id: j.id, number: j.expense_number, dup: j.result === 'duplicated' }); }
          else results.push({ uid, ok: false, err: errText(t, r.status) });
        } else {
          const lines = (it.lines || []).filter((l: any) => r2(+l.d || 0) || r2(+l.c || 0));
          const dr = r2(lines.reduce((a: number, l: any) => a + r2(+l.d || 0), 0));
          const cr = r2(lines.reduce((a: number, l: any) => a + r2(+l.c || 0), 0));
          if (!lines.length || Math.abs(dr - cr) > 0.009 || !it.date) { results.push({ uid, ok: false, err: `القيد مش متوازن أو ناقص (مدين ${dr} / دائن ${cr})` }); continue; }
          const tag = `[FP:${uid}]`;
          // حماية من التكرار: لو فيه قيد بنفس العلامة اتعمل قبل كده نرجّعه
          const s = await fetch(`${BASE}/journals.json?${q}&limit=5&description=${encodeURIComponent(tag)}`, { headers: hd });
          if (s.ok) {
            try {
              const sj = await s.json();
              const hit = (sj.data || []).map((x: any) => x.Journal || x).find((x: any) => String(x.description || '').includes(tag));
              if (hit) { results.push({ uid, ok: true, id: hit.id, number: hit.number, dup: true }); continue; }
            } catch { /* */ }
          }
          const body = {
            Journal: { date: it.date, description: `${String(it.desc || '').slice(0, 450)} ${tag}`, currency_code: 'SAR' },
            JournalTransaction: lines.map((l: any) => ({ journal_account_id: +l.a, currency_debit: r2(+l.d || 0), currency_credit: r2(+l.c || 0), description: String(l.desc || it.desc || '').slice(0, 250) })),
          };
          const r = await fetch(`${BASE}/journals.json?${q}`, { method: 'POST', headers: hd, body: JSON.stringify(body) });
          const t = await r.text();
          if (r.ok) { const j = JSON.parse(t); results.push({ uid, ok: true, id: j.id, number: j.number }); }
          else results.push({ uid, ok: false, err: errText(t, r.status) });
        }
      } catch (e) { results.push({ uid, ok: false, err: String((e as Error).message ?? e).slice(0, 300) }); }
    }
    return json({ results });
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
