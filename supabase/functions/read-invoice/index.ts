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
const RULES=`أعد كائن JSON صالحاً واحداً فقط بلا أي شرح أو علامات markdown. حوّل كل الأرقام (حتى الهندية ٠١٢٣) إلى أرقام غربية. لا تخمّن: إن لم يظهر رقم ضع null. التاريخ بصيغة YYYY-MM-DD.`;
const MULTI=`مهم: قد يحتوي الملف على عدة فواتير منفصلة (حتى في صفحة واحدة، أو فواتير متتالية من نفس المورد). أعد عنصراً مستقلاً لكل فاتورة بحسب رقمها، ولا تدمج فاتورتين، ولا تكتفِ بالأولى، ولا تكرر الفاتورة نفسها. الفاتورة الممتدة على عدة صفحات عنصر واحد. ضع "complete":false إن لم تظهر بداية الفاتورة أو إجمالياتها النهائية ضمن الصفحات المرسلة، وإلا true.`;
const PROMPT: Record<string,string>={
  exp:`أنت تقرأ فواتير مصروفات (عربية أو إنجليزية، ضريبة القيمة المضافة غالباً 15%).\n${MULTI}\nالشكل المطلوب (القيم للتوضيح فقط):\n{"invoices":[{"date":"2026-10-12","invoice_no":"INV-1001","supplier":"اسم البائع","total_incl_tax":1150.00,"total_tax":150.00,"total_excl_tax":1000.00,"complete":true}]}\nحيث total_incl_tax هو الإجمالي النهائي المستحق شاملاً الضريبة.\n${RULES}`,
  pur:`أنت تقرأ فواتير مشتريات لكافيه (عربية أو إنجليزية، ضريبة القيمة المضافة غالباً 15%). استخرج كل بنود كل فاتورة كما هي دون دمج أو إضافة، وتجاهل صفوف المجاميع والخصم العام.\n${MULTI}\nالشكل المطلوب (القيم للتوضيح فقط):\n{"invoices":[{"date":"2026-10-12","invoice_no":"INV-1001","supplier":"اسم المورد","total_incl_tax":3220.00,"total_tax":420.00,"total_excl_tax":2800.00,"complete":true,"lines":[{"name":"بن برازيلي","qty":10,"unit":"كجم","net":1800.00,"tax":null,"total":null}]}]}\nحيث net مبلغ البند قبل الضريبة، وtax ضريبة البند إن ظهرت، وtotal إجمالي البند شاملاً الضريبة إن ظهر، وإلا null.\n${RULES}`
};

const MODELS = [...new Set([Deno.env.get('GEMINI_MODEL'), 'gemini-2.5-flash', 'gemini-flash-latest'].filter(Boolean) as string[])];
const TIMEOUT_MS = 50_000;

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
    let last = '';
    let timedOut = false;
    for (const model of MODELS) {
      // نقفل وضع التفكير في موديلات 2.5 علشان الرد يبقى سريع
      const gc = { ...body.generationConfig } as Record<string, unknown>;
      if (model.startsWith('gemini-2.5')) gc.thinkingConfig = { thinkingBudget: 0 };
      const ac = new AbortController();
      const tm = setTimeout(() => ac.abort(), TIMEOUT_MS);
      let r: Response, t: string;
      try {
        r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'x-goog-api-key': key },
          body: JSON.stringify({ ...body, generationConfig: gc }),
          signal: ac.signal,
        });
        t = await r.text();
      } catch (e) {
        clearTimeout(tm);
        if ((e as Error).name === 'AbortError') { timedOut = true; last = `${model}: timeout`; continue; }
        throw e;
      }
      clearTimeout(tm);
      if (r.ok) {
        let j: any = {};
        try { j = JSON.parse(t); } catch { /* */ }
        const text = (j?.candidates?.[0]?.content?.parts ?? []).map((p: any) => p?.text ?? '').join('').trim();
        if (!text) return json({ error: 'Gemini مارجّعش بيانات من الفاتورة. جرّب صورة أوضح.' }, 502);
        return json({ text, model });
      }
      if (r.status === 429) return json({ error: 'الحد المجاني لقراءة الفواتير خلص مؤقتاً. جرّب بعد شوية أو بكرة، أو اكتب الفاتورة يدوي.' }, 429);
      if (r.status === 401 || r.status === 403) return json({ error: 'مفتاح Gemini مش شغال (' + r.status + '). اعمل مفتاح جديد من Google AI Studio.' }, 502);
      last = `${model}: ${r.status} ${t.slice(0, 200)}`;
      if (r.status !== 404) break; // try the next model name only when this one doesn't exist
    }
    if (timedOut && last.endsWith('timeout')) return json({ error: 'Gemini اتأخر في الرد (أكتر من 50 ثانية). جرّب تاني بعد شوية، أو ارفع صورة أوضح/صفحات أقل.' }, 504);
    return json({ error: 'تعذّرت قراءة الفاتورة: ' + last }, 502);
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
