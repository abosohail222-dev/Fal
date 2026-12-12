// دالة إدارة المستخدمين (للمدير فقط): إضافة مستخدم بصلاحياته، تغيير كلمة المرور، حذف مستخدم،
// وإنشاء دخول للموظف بكود وكلمة مرور (لطلبات السلف أونلاين).
// تعمل بصلاحية service_role على السيرفر، ولا يصل المفتاح للمتصفح أبداً.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

const ROLES = ['admin', 'manager', 'owner'];
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const CODE = /^[a-z0-9][a-z0-9_-]{1,23}$/;
const EMP_DOMAIN = 'emp.falplus.app';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const keys = (n: string) => { try { return JSON.parse(Deno.env.get(n) ?? '{}')?.default as string | undefined; } catch { return undefined; } };
    const anon = keys('SUPABASE_PUBLISHABLE_KEYS') || Deno.env.get('SUPABASE_ANON_KEY')!;
    const svc = keys('SUPABASE_SECRET_KEYS') || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const authz = req.headers.get('Authorization') ?? '';

    // 1) من المتصل؟
    const caller = createClient(url, anon, { global: { headers: { Authorization: authz } } });
    const { data: u } = await caller.auth.getUser();
    if (!u?.user) return json({ error: 'غير مصرّح' }, 401);

    // 2) هل هو مدير؟ (نقرأ دوره من قاعدة البيانات، لا من الطلب)
    const admin = createClient(url, svc, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: role, error: re } = await caller.rpc('my_role');
    if (re) return json({ error: 'تعذّر التحقق من الصلاحية: ' + re.message }, 500);
    if (role !== 'admin') return json({ error: 'هذه العملية للمدير فقط' }, 403);
    const me = { email: u.user.email ?? '' };

    const b = await req.json();
    const log = (action: string, detail: unknown, branch_id: string | null = null) =>
      admin.from('audit_log').insert({ user_id: u.user.id, email: me.email, branch_id, action, detail });

    if (b.action === 'create') {
      const email = String(b.email ?? '').trim().toLowerCase();
      const password = String(b.password ?? '');
      const role = String(b.role ?? '');
      const branch_id = b.branch_id || null;
      if (!EMAIL.test(email)) return json({ error: 'البريد الإلكتروني غير صحيح' }, 400);
      if (password.length < 8) return json({ error: 'كلمة المرور 8 أحرف على الأقل' }, 400);
      if (!ROLES.includes(role)) return json({ error: 'الدور غير صحيح' }, 400);
      if (role === 'manager' && !branch_id) return json({ error: 'اختر الفرع لمسؤول الفرع' }, 400);

      const { data: created, error } = await admin.auth.admin.createUser({
        email, password, email_confirm: true, user_metadata: { full_name: b.full_name ?? '' },
      });
      if (error) return json({ error: error.message }, 400);

      const { error: e2 } = await admin.from('profiles').update({
        role, branch_id: role === 'manager' ? branch_id : null, full_name: String(b.full_name ?? '').trim() || null,
      }).eq('id', created.user.id);
      if (e2) {
        await admin.auth.admin.deleteUser(created.user.id);
        return json({ error: e2.message }, 400);
      }
      await log('user_create', { email, role }, role === 'manager' ? branch_id : null);
      return json({ ok: true, id: created.user.id });
    }

    // دخول موظف بكود + كلمة مرور
    if (b.action === 'emp_account') {
      const emp_id = String(b.emp_id ?? '');
      const code = String(b.code ?? '').trim().toLowerCase();
      const password = String(b.password ?? '');
      if (!CODE.test(code)) return json({ error: 'الكود من 2 لـ 24 حرف إنجليزي أو رقم (من غير مسافات)' }, 400);
      if (password.length < 8) return json({ error: 'كلمة المرور 8 أحرف على الأقل' }, 400);
      const { data: emp } = await admin.from('employees').select('id,name,branch_id,user_id').eq('id', emp_id).single();
      if (!emp) return json({ error: 'الموظف مش موجود، احفظ بياناته الأول' }, 400);
      if (emp.user_id) return json({ error: 'الموظف ده عنده دخول بالفعل' }, 400);
      const { data: dup } = await admin.from('employees').select('id').eq('code', code).maybeSingle();
      if (dup) return json({ error: 'الكود ده مستخدم لموظف تاني' }, 400);

      const email = `${code}@${EMP_DOMAIN}`;
      const { data: created, error } = await admin.auth.admin.createUser({
        email, password, email_confirm: true, user_metadata: { full_name: emp.name ?? '' },
      });
      if (error) return json({ error: error.message }, 400);
      const { error: e2 } = await admin.from('profiles').update({
        role: 'employee', emp_id: emp.id, branch_id: emp.branch_id, full_name: emp.name || null,
      }).eq('id', created.user.id);
      const { error: e3 } = e2 ? { error: e2 } :
        await admin.from('employees').update({ code, user_id: created.user.id }).eq('id', emp.id);
      if (e2 || e3) {
        await admin.auth.admin.deleteUser(created.user.id);
        return json({ error: (e2 || e3)!.message }, 400);
      }
      await log('emp_account', { emp: emp.name, code }, emp.branch_id);
      return json({ ok: true, id: created.user.id });
    }

    if (b.action === 'set_password') {
      const password = String(b.password ?? '');
      if (password.length < 8) return json({ error: 'كلمة المرور 8 أحرف على الأقل' }, 400);
      const { error } = await admin.auth.admin.updateUserById(String(b.id), { password });
      if (error) return json({ error: error.message }, 400);
      await log('user_password', { id: b.id });
      return json({ ok: true });
    }

    if (b.action === 'delete') {
      if (b.id === u.user.id) return json({ error: 'لا يمكنك حذف حسابك' }, 400);
      const { data: t } = await admin.from('profiles').select('email').eq('id', String(b.id)).single();
      await admin.from('employees').update({ code: null, user_id: null }).eq('user_id', String(b.id));
      const { error } = await admin.auth.admin.deleteUser(String(b.id));
      if (error) return json({ error: error.message }, 400);
      await log('user_delete', { email: t?.email });
      return json({ ok: true });
    }

    return json({ error: 'عملية غير معروفة' }, 400);
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
