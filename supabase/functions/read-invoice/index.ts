// قراءة الفواتير (مصروفات / مشتريات) بواسطة Google Gemini.
// المفتاح محفوظ كـ Secret على السيرفر باسم GEMINI_API_KEY ولا يصل للمتصفح.
// المدخل: { kind: 'exp' | 'pur', mime, data(base64) }  — المخرج: { text } (نص JSON من النموذج)
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

// نفس تعليمات القراءة المستخدمة في الواجهة
const RULES=`أعد كائن JSON صالحاً واحداً فقط بلا أي شرح أو علامات markdown. حوّل كل الأرقام (حتى الهندية ٠١٢٣) إلى أرقام غربية. لا تخمّن: إن لم يظهر رقم ضع null. التاريخ بصيغة YYYY-MM-DD (الفواتير السعودية غالباً تكتبه يوم/شهر/سنة أو يوم-شهر-سنة، يعني 02-12-2026 هو 2 ديسمبر مش 12 فبراير، فحوّله صح؛ وإن كان هجرياً فحوّله لميلادي).`;
const MULTI=`مهم: قد يحتوي الملف على عدة فواتير منفصلة (حتى في صفحة واحدة، أو فواتير متتالية من نفس المورد). أعد عنصراً مستقلاً لكل فاتورة بحسب رقمها، ولا تدمج فاتورتين، ولا تكتفِ بالأولى، ولا تكرر الفاتورة نفسها. الفاتورة الممتدة على عدة صفحات عنصر واحد. ضع "complete":false إن لم تظهر بداية الفاتورة أو إجمالياتها النهائية ضمن الصفحات المرسلة، وإلا true.`;
const PROMPT: Record<string,string>={
  exp:`أنت تقرأ فواتير مصروفات (عربية أو إنجليزية، ضريبة القيمة المضافة غالباً 15%).\n${MULTI}\nالشكل المطلوب (القيم للتوضيح فقط):\n{"invoices":[{"date":"2026-10-12","invoice_no":"INV-1001","supplier":"اسم البائع","total_incl_tax":1150.00,"total_tax":150.00,"total_excl_tax":1000.00,"complete":true}]}\nحيث total_incl_tax هو الإجمالي النهائي المستحق شاملاً الضريبة.\n${RULES}`,
  pur:`أنت تقرأ فواتير مشتريات لكافيه (عربية أو إنجليزية، ضريبة القيمة المضافة غالباً 15%). استخرج كل بنود كل فاتورة كما هي دون دمج أو إضافة، وتجاهل صفوف المجاميع والخصم العام.\n${MULTI}\nالشكل المطلوب (القيم للتوضيح فقط):\n{"invoices":[{"date":"2026-10-12","invoice_no":"INV-1001","supplier":"اسم المورد","total_incl_tax":3220.00,"total_tax":420.00,"total_excl_tax":2800.00,"complete":true,"lines":[{"name":"بن برازيلي","qty":10,"unit":"كجم","net":1800.00,"tax":null,"total":null}]}]}\nحيث net مبلغ البند قبل الضريبة، وtax ضريبة البند إن ظهرت، وtotal إجمالي البند شاملاً الضريبة إن ظهر، وإلا null.\n${RULES}`
};

// زي Cavida: موديل lite الأول (أسرع بكتير)، ولو اتأخر نروح للموديل اللي بعده على طول
const MODELS = [...new Set([Deno.env.get('GEMINI_MODEL'), 'gemini-flash-lite-latest', 'gemini-flash-latest', 'gemini-2.5-flash'].filter(Boolean) as string[])];
const ATTEMPT_MS = 25_000;
const DEADLINE_MS = 130_000; // حد Supabase 150 ثانية
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
    const caller = createClient(url, anon, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } });
    const { data: u } = await caller.auth.getUser();
    if (!u?.user) return json({ error: 'غير مصرّح' }, 401);
    const { data: role } = await caller.rpc('my_role');
    if (!['admin', 'manager'].includes(String(role))) return json({ error: 'قراءة الفواتير للمدير ومسؤول الفرع بس' }, 403);

    const b = await req.json();
    const prompt = PROMPT[String(b.kind ?? '')];
    if (!prompt) return json({ error: 'نوع غير معروف' }, 400);
    const mime = String(b.mime || 'application/pdf');
    const data = String(b.data || '');
    if (!data) return json({ error: 'الملف فاضي' }, 400);
    if (data.length > 9_000_000) return json({ error: 'الملف كبير جداً (الحد حوالي 6 ميجابايت)' }, 413);
    if (!/^(image\/(jpeg|png|webp|heic|heif)|application\/pdf)$/.test(mime)) return json({ error: 'نوع الملف مش مدعوم. ارفع صورة أو PDF.' }, 400);

    const key = Deno.env.get('GEMINI_API_KEY');
    if (!key) return json({ error: 'مفتاح Gemini مش متسجل على السيرفر (GEMINI_API_KEY).' }, 500);

    const body = {
      contents: [{ role: 'user', parts: [{ inline_data: { mime_type: mime, data } }, { text: prompt }] }],
      generationConfig: { temperature: 0, responseMimeType: 'application/json' } as Record<string, unknown>,
    };
    const t0 = Date.now();
    const seen: string[] = [];
    let busy = false, quota = false;
    for (const model of MODELS) {
      const gc = { ...body.generationConfig } as Record<string, unknown>;
      // التفكير بيبطّأ القراءة جداً: نقفله في 2.5، وأقل مستوى في الموديلات الأحدث
      gc.thinkingConfig = model.startsWith('gemini-2.5') ? { thinkingBudget: 0 } : { thinkingLevel: 'low' };
      for (let attempt = 0; attempt < 2; attempt++) {
        const left = DEADLINE_MS - (Date.now() - t0);
        if (left < 12_000) break;
        const ac = new AbortController();
        const tm = setTimeout(() => ac.abort(), Math.min(model.includes('lite') ? ATTEMPT_MS : 40_000, left - 5_000));
        const ta = Date.now();
        let st = 0, t = '';
        try {
          const r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'x-goog-api-key': key },
            body: JSON.stringify({ ...body, generationConfig: gc }),
            signal: ac.signal,
          });
          st = r.status; t = await r.text();
        } catch (e) {
          if ((e as Error).name !== 'AbortError') throw e;
          st = -1; // timeout
        } finally { clearTimeout(tm); }
        seen.push(`${model}:${st === -1 ? 'timeout' : st}:${Math.round((Date.now() - ta) / 1000)}s`);
        if (st >= 200 && st < 300) {
          let j: any = {};
          try { j = JSON.parse(t); } catch { /* */ }
          const text = (j?.candidates?.[0]?.content?.parts ?? []).map((p: any) => p?.text ?? '').join('').trim();
          if (text) { console.log('read', JSON.stringify({ model, ms: Date.now() - t0, attempts: seen })); return json({ text, model }); }
          break; // رد فاضي: جرّب الموديل اللي بعده
        }
        if (st === 401 || st === 403) return json({ error: 'مفتاح Gemini مش شغال (' + st + '). اعمل مفتاح جديد من Google AI Studio.' }, 502);
        if (st === 429) { quota = true; break; }
        if (st === -1) { busy = true; break; } // اتأخر: الموديل اللي بعده بدل ما نعيد نفس الموديل
        if (st === 503 || st === 500 || st === 504) { busy = true; if (attempt === 0) { await sleep(1500); continue; } break; }
        if (st === 400) console.log('read-invoice 400', model, t.slice(0, 300));
        break; // 404 أو غيره: الموديل اللي بعده
      }
    }
    console.log('read-invoice attempts', seen.join(' | '));
    if (busy) return json({ error: 'خدمة Gemini عليها ضغط دلوقتي. جرّب تاني بعد دقايق.' }, 503);
    if (quota) return json({ error: 'الحد المجاني لقراءة الفواتير خلص مؤقتاً. جرّب بعد شوية أو بكرة، أو اكتب الفاتورة يدوي.' }, 429);
    return json({ error: 'تعذّرت قراءة الفاتورة (' + seen.join('، ') + ').' }, 502);
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
