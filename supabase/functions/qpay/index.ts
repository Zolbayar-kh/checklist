// Oddo QPay: yearly plan payment through QPay merchant API v2.
// Deploy as Edge Function "qpay" with JWT verification OFF (it checks the user's token itself).
// Secrets (Edge Functions → Secrets): QPAY_USERNAME, QPAY_PASSWORD, QPAY_INVOICE_CODE,
//   optional QPAY_SANDBOX=1 (test environment), ZULO_PRICE (default 29000), ZULO_MONTHS (default 12).
//   POST {action:"create"}           + user JWT -> invoice with QR and bank app links (reuses a fresh unpaid one)
//   POST {action:"check", id}        + user JWT -> asks QPay; when paid, extends the plan once
//   GET/POST ?cb=<invoice row id>    (QPay callback) -> same check; the callback itself is never trusted
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const env = (k: string, d = "") => Deno.env.get(k) ?? d;
export const qpayBase = () => env("QPAY_BASE") || (env("QPAY_SANDBOX") === "1" ? "https://merchant-sandbox.qpay.mn" : "https://merchant.qpay.mn");

/* ---------- QPay API ---------- */
let tok: { v: string; exp: number } | null = null;
export async function qpayToken(force = false) {
  if (!force && tok && tok.exp > Date.now() + 60_000) return tok.v;
  const r = await fetch(qpayBase() + "/v2/auth/token", {
    method: "POST",
    headers: { Authorization: "Basic " + btoa(env("QPAY_USERNAME") + ":" + env("QPAY_PASSWORD")), "Content-Type": "application/json" },
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.access_token) throw new Error("QPay нэвтрэлт амжилтгүй (" + r.status + "): " + (j.message || j.error || ""));
  const ttl = typeof j.expires_in === "number" ? (j.expires_in > 1e9 ? j.expires_in * 1000 - Date.now() : j.expires_in * 1000) : 3_000_000;
  tok = { v: j.access_token, exp: Date.now() + Math.max(60_000, ttl) };
  return tok.v;
}
async function qpay(path: string, body: unknown, retry = true): Promise<any> {
  const r = await fetch(qpayBase() + path, { method: "POST", headers: { Authorization: "Bearer " + await qpayToken(), "Content-Type": "application/json" }, body: JSON.stringify(body) });
  if (r.status === 401 && retry) { tok = null; return qpay(path, body, false); }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error("QPay " + path + " (" + r.status + "): " + (j.message || j.error || JSON.stringify(j).slice(0, 200)));
  return j;
}
export async function createInvoice(o: { ref: string; amount: number; desc: string; receiver: string; callback: string }) {
  const j = await qpay("/v2/invoice", {
    invoice_code: env("QPAY_INVOICE_CODE"), sender_invoice_no: o.ref, invoice_receiver_code: o.receiver || "terminal",
    invoice_description: o.desc, amount: o.amount, callback_url: o.callback,
  });
  return { invoice_id: j.invoice_id as string, qr_text: j.qr_text as string, qr_image: j.qr_image as string, short_url: (j.qPay_shortUrl || j.qpay_shortUrl || "") as string, urls: Array.isArray(j.urls) ? j.urls : [] };
}
export async function paidAmount(invoiceId: string) {
  const j = await qpay("/v2/payment/check", { object_type: "INVOICE", object_id: invoiceId, offset: { page_number: 1, page_limit: 100 } });
  // deno-lint-ignore no-explicit-any
  const rows = (j.rows || []).filter((p: any) => String(p.payment_status || "").toUpperCase() === "PAID");
  // deno-lint-ignore no-explicit-any
  return { paid: rows.reduce((n: number, p: any) => n + (+p.payment_amount || 0), 0), rows };
}

/* ---------- server ---------- */
function serverKey() {
  try { const k = JSON.parse(env("SUPABASE_SECRET_KEYS", "{}")); const v = k.default || Object.values(k)[0]; if (v) return v as string; } catch { /* not set */ }
  return env("SUPABASE_SERVICE_ROLE_KEY");
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const db = createClient(env("SUPABASE_URL"), serverKey(), { auth: { persistSession: false } });
  const url = new URL(req.url), fnUrl = env("SUPABASE_URL").replace(/\/$/, "") + "/functions/v1/qpay";
  // deno-lint-ignore no-explicit-any
  const check = async (row: any) => {
    if (row.status === "paid") return { paid: true, until: row.paid_until };
    if (!row.qpay_invoice_id) return { paid: false };
    const { paid, rows } = await paidAmount(row.qpay_invoice_id);
    if (paid + 0.5 < row.amount) return { paid: false };
    const { data: until, error } = await db.rpc("qpay_mark_paid", { p_id: row.id, p_raw: { rows } });
    if (error) throw new Error(error.message);
    return { paid: true, until };
  };
  try {
    const cb = url.searchParams.get("cb");
    if (cb) { // QPay callback: verify with QPay, never trust the request itself
      const { data: row } = await db.from("qpay_invoices").select("*").eq("id", cb).maybeSingle();
      if (row) await check(row).catch((e) => console.log("callback check", String(e)));
      return new Response("SUCCESS", { headers: cors });
    }
    if (req.method !== "POST") return json({ ok: true, sandbox: env("QPAY_SANDBOX") === "1", configured: !!(env("QPAY_USERNAME") && env("QPAY_INVOICE_CODE")) });
    const tokU = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: u } = await db.auth.getUser(tokU);
    if (!u?.user) return json({ error: "Нэвтэрнэ үү" }, 401);
    const body = await req.json().catch(() => ({}));

    if (body.action === "create") {
      if (!env("QPAY_USERNAME") || !env("QPAY_INVOICE_CODE")) return json({ error: "QPay тохируулагдаагүй байна" }, 503);
      // хадгалалтын багц: GB -> үнэ (₮). Өөрчлөх бол ZULO_STORAGE_PACKS="10:14900,50:49900,100:89900"
      const packs: Record<string, number> = Object.fromEntries(env("ZULO_STORAGE_PACKS", "10:14900,50:49900,100:89900").split(",").map((x) => x.split(":")).map(([g, p]) => [g.trim(), Math.round(+p)]));
      const isSto = body.kind === "storage", gb = isSto ? Math.round(+body.pack || 0) : 0;
      if (isSto && !packs[String(gb)]) return json({ error: "Ийм багц алга" }, 400);
      const amount = isSto ? packs[String(gb)] : (Math.round(+env("ZULO_PRICE", "29000")) || 29000), months = isSto ? 12 : (Math.round(+env("ZULO_MONTHS", "12")) || 12);
      const { data: old } = await db.from("qpay_invoices").select("*").eq("user_id", u.user.id).eq("status", "pending").eq("amount", amount).eq("kind", isSto ? "storage" : "plan")
        .gt("created_at", new Date(Date.now() - 20 * 60_000).toISOString()).order("created_at", { ascending: false }).limit(1);
      if (old && old[0]?.qpay_invoice_id) { const o = old[0]; return json({ id: o.id, amount: o.amount, qr_image: o.qr_image, qr_text: o.qr_text, short_url: o.short_url, urls: o.urls }); }
      const { data: row, error } = await db.from("qpay_invoices").insert({ user_id: u.user.id, amount, months, kind: isSto ? "storage" : "plan", gb }).select().single();
      if (error) throw new Error(error.message);
      const inv = await createInvoice({ ref: "ZULO" + row.id.replace(/-/g, "").slice(0, 20).toUpperCase(), amount, desc: isSto ? `Oddo хадгалалт +${gb} GB (12 сар)` : `Oddo жилийн эрх (${months} сар)`, receiver: u.user.email || "terminal", callback: fnUrl + "?cb=" + row.id });
      await db.from("qpay_invoices").update({ qpay_invoice_id: inv.invoice_id, qr_text: inv.qr_text, qr_image: inv.qr_image, short_url: inv.short_url, urls: inv.urls }).eq("id", row.id);
      return json({ id: row.id, amount, kind: isSto ? "storage" : "plan", gb, ...inv });
    }
    if (body.action === "check") {
      const { data: row } = await db.from("qpay_invoices").select("*").eq("id", body.id).eq("user_id", u.user.id).maybeSingle();
      if (!row) return json({ error: "Нэхэмжлэл олдсонгүй" }, 404);
      return json(await check(row));
    }
    return json({ error: "unknown action" }, 400);
  } catch (e) {
    console.log("qpay error", String(e));
    return json({ error: String(e instanceof Error ? e.message : e) }, 500);
  }
});
