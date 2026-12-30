// Oddo push: sends Web Push notifications (RFC 8291 encryption + VAPID, WebCrypto only).
// Deploy as Edge Function "push" with JWT verification OFF. It authenticates callers itself:
//   GET  ?pub=1                      -> { key }  public VAPID key for the app (safe to expose)
//   POST {test:true}  + user's JWT   -> sends a test notification to that user's devices
//   POST {run:true}   + x-cron token -> scheduled run (pg_cron, every 5 minutes)
import { createClient } from "npm:@supabase/supabase-js@2";

const CONTACT = "https://zolbayar-kh.github.io/checklist/";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

/* ---------- bytes ---------- */
const enc = new TextEncoder();
export const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export const unb64u = (s: string) => { const p = s.replace(/-/g, "+").replace(/_/g, "/"); const r = atob(p + "===".slice((p.length + 3) % 4)); return Uint8Array.from(r, (c) => c.charCodeAt(0)); };
const cat = (...a: Uint8Array[]) => { const o = new Uint8Array(a.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of a) { o.set(x, i); i += x.length; } return o; };
async function hkdf(salt: Uint8Array, ikm: Uint8Array, info: Uint8Array, len: number) {
  const k = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, len * 8));
}

/* ---------- RFC 8291 (aes128gcm) payload encryption ---------- */
export async function encrypt(p256dh: string, authSecret: string, text: string) {
  const ua = unb64u(p256dh), auth = unb64u(authSecret);
  const eph = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  const asPub = new Uint8Array(await crypto.subtle.exportKey("raw", eph.publicKey));
  const uaKey = await crypto.subtle.importKey("raw", ua, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: uaKey }, eph.privateKey, 256));
  const ikm = await hkdf(auth, shared, cat(enc.encode("WebPush: info\0"), ua, asPub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);
  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, cat(enc.encode(text), new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 0x10, 0]); // record size 4096
  return cat(salt, rs, new Uint8Array([asPub.length]), asPub, ct);
}

/* ---------- VAPID ---------- */
export async function newVapid() {
  const k = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  return { jwk: await crypto.subtle.exportKey("jwk", k.privateKey), pub: b64u(new Uint8Array(await crypto.subtle.exportKey("raw", k.publicKey))) };
}
export async function vapidAuth(endpoint: string, jwk: JsonWebKey, pub: string) {
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const h = b64u(enc.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const c = b64u(enc.encode(JSON.stringify({ aud: new URL(endpoint).origin, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: CONTACT })));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(h + "." + c)));
  return `vapid t=${h}.${c}.${b64u(sig)}, k=${pub}`;
}
type Sub = { id: string; user_id: string; endpoint: string; p256dh: string; auth: string; tz: string };
export async function sendOne(sub: Sub, msg: Record<string, unknown>, jwk: JsonWebKey, pub: string, urgency = "high") {
  const body = await encrypt(sub.p256dh, sub.auth, JSON.stringify(msg));
  const r = await fetch(sub.endpoint, {
    method: "POST",
    headers: { Authorization: await vapidAuth(sub.endpoint, jwk, pub), "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream", TTL: "43200", Urgency: urgency },
    body,
  });
  return r.status;
}

/* ---------- what to notify (pure, testable) ---------- */
type Ev = { key: string; title: string; body: string; url: string };
export function localNow(tz: string, at = new Date()) {
  let p: Record<string, string>;
  try { p = Object.fromEntries(new Intl.DateTimeFormat("en-CA", { timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(at).map((x) => [x.type, x.value])); }
  catch { return localNow("Asia/Ulaanbaatar", at); }
  return { d: `${p.year}-${p.month}-${p.day}`, min: +p.hour * 60 + +p.minute };
}
const dnum = (s: string) => Date.UTC(+s.slice(0, 4), +s.slice(5, 7) - 1, +s.slice(8, 10)) / 864e5;
const toMin = (t: string) => { const m = /^(\d\d):(\d\d)$/.exec(t || ""); return m ? +m[1] * 60 + +m[2] : -1; };
// deno-lint-ignore no-explicit-any
export function hitsToday(i: any, d: string) {
  if (i.due === d) return true;
  if (!i.repeat || i.spawned || !i.due || d <= i.due) return false;
  const n = dnum(d) - dnum(i.due);
  if (i.repeat === "daily") return true;
  if (i.repeat === "weekly") return n % 7 === 0;
  if (i.repeat === "monthly") return i.due.slice(8) === d.slice(8);
  return false;
}
// deno-lint-ignore no-explicit-any
export function events(st: any, tz: string, team: { late: number; today: number } = { late: 0, today: 0 }, at = new Date()): Ev[] {
  if (!st || !Array.isArray(st.items)) return [];
  const { d, min } = localNow(tz, at), out: Ev[] = [];
  const prefs = st.push || {};
  // deno-lint-ignore no-explicit-any
  const open = st.items.filter((i: any) => !i.sample && i.status !== "done");
  // deno-lint-ignore no-explicit-any
  const today = open.filter((i: any) => hitsToday(i, d));
  // deno-lint-ignore no-explicit-any
  const late = open.filter((i: any) => i.due && i.due < d && !i.repeat);
  if (prefs.tasks !== false) for (const i of today) {
    const t = toMin(i.time);
    if (t < 0 || min < t - 10 || min > t + 3) continue;
    out.push({ key: `t:${i.id}:${d}`, title: `${i.time} · ${i.title}`.slice(0, 120), body: t - min > 1 ? `${t - min} минутын дараа эхэлнэ` : "Эхлэх цаг боллоо", url: `?n=task:${i.id}` });
  }
  if (prefs.morning !== false && min >= 8 * 60 + 30 && min < 11 * 60) {
    const parts = [today.length && `${today.length} ажил`, late.length && `${late.length} хоцорсон`, team.today + team.late && `багийн ${team.today + team.late} ажил`].filter(Boolean);
    if (parts.length) out.push({ key: `am:${d}`, title: "Өглөөний мэнд! Өнөөдрийн төлөвлөгөө", body: parts.join(" · "), url: "?n=home" });
  }
  // deno-lint-ignore no-explicit-any
  const ch = (st.challenges || []).filter((c: any) => !c.sample && !c.archived && c.start <= d && dnum(d) - dnum(c.start) < (c.days || 30) && !(c.checks || []).includes(d));
  if (prefs.challenge !== false && ch.length && min >= 20 * 60 && min < 23 * 60)
    out.push({ key: `ch:${d}`, title: ch.length === 1 ? `«${ch[0].title}» өнөөдөр тэмдэглээгүй` : `${ch.length} challenge өнөөдөр тэмдэглээгүй`, body: "Цувралаа бүү тасалаарай", url: "?n=ch" });
  if (prefs.review !== false && min >= 21 * 60 && min < 23 * 60 + 30 && !(st.days && st.days[d] && st.days[d].mood))
    out.push({ key: `ev:${d}`, title: "Өнөөдрөө дүгнэх цаг боллоо", body: "Өдөр ямар байсан бэ? Тэмдэглэл, видео дурсамжаа үлдээгээрэй", url: "?n=day" });
  const dow = new Date(dnum(d) * 864e5).getUTCDay(), wk = new Date((dnum(d) - ((dow + 6) % 7)) * 864e5).toISOString().slice(0, 10);
  // deno-lint-ignore no-explicit-any
  if (prefs.week !== false && dow === 1 && min >= 9 * 60 && min < 12 * 60 && !(st.wgoals || []).some((g: any) => g.wk === wk))
    out.push({ key: `wg:${wk}`, title: "Шинэ 7 хоног эхэллээ", body: "Энэ 7 хоногийн 3 гол зорилгоо тавиарай", url: "?n=cal" });
  // time capsule letters to the future self: 7 days before, and on the day they open (content never sent)
  if (prefs.capsule !== false && min >= 9 * 60 && min < 21 * 60) {
    // deno-lint-ignore no-explicit-any
    const caps = (st.mems || []).filter((m: any) => m && m.lock && !m.op && /^\d{4}-\d\d-\d\d$/.test(m.lock));
    const ago = (m: { d: string; lock: string }) => { const n = dnum(m.lock) - dnum(m.d); return n >= 360 ? `${Math.round(n / 365)} жилийн` : n >= 28 ? `${Math.round(n / 30)} сарын` : `${n} хоногийн`; };
    for (const m of caps) {
      const left = dnum(m.lock) - dnum(d);
      if (left === 7) out.push({ key: `cap7:${m.id}`, title: "Долоо хоногийн дараа өөрөөсөө захидал ирнэ ✨", body: `${ago(m)} өмнө бичсэн захидал тань ${+m.lock.slice(5, 7)}-р сарын ${+m.lock.slice(8)}-нд нээгдэнэ`, url: "?n=mem" });
      else if (left <= 0 && left > -3) out.push({ key: `cap:${m.id}`, title: "💌 Өнгөрсөн өөрөөсөө захидал ирлээ", body: `${ago(m)} өмнөх чи танд захидал үлдээжээ. Нээгээд үзээрэй`, url: `?n=cap:${m.id}` });
    }
  }
  return out;
}

/* ---------- server ---------- */
// deno-lint-ignore no-explicit-any
async function keys(db: any) {
  const { data, error } = await db.from("push_keys").select("*").eq("id", 1).maybeSingle();
  if (error) throw new Error("push_keys: " + error.message);
  if (!data) throw new Error("push_keys is empty: run supabase-push.sql");
  if (data.vapid_private && data.vapid_public) return data;
  const v = await newVapid();
  const { error: e2 } = await db.from("push_keys").update({ vapid_private: v.jwk, vapid_public: v.pub }).eq("id", 1).is("vapid_public", null);
  if (e2) throw new Error("push_keys update: " + e2.message);
  const { data: again, error: e3 } = await db.from("push_keys").select("*").eq("id", 1).single();
  if (e3) throw new Error("push_keys: " + e3.message);
  return again;
}

// service-role key (legacy) or the new secret key, whichever the project provides
function serverKey() {
  try { const k = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}"); const v = k.default || Object.values(k)[0]; if (v) return v as string; } catch { /* not set */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const db = createClient(Deno.env.get("SUPABASE_URL")!, serverKey(), { auth: { persistSession: false } });
  try {
    const K = await keys(db);
    if (!K?.vapid_public) return json({ error: "VAPID key missing" }, 500);
    const url = new URL(req.url);
    if (req.method === "GET") return json({ key: K.vapid_public });
    const body = await req.json().catch(() => ({}));
    // deno-lint-ignore no-explicit-any
    const deliver = async (subs: Sub[], msg: any) => {
      let ok = 0;
      for (const s of subs) {
        try {
          const st = await sendOne(s, msg, K.vapid_private, K.vapid_public);
          if (st === 404 || st === 410) await db.from("push_subs").delete().eq("id", s.id);
          else if (st < 300) { ok++; await db.from("push_subs").update({ last_ok: new Date().toISOString() }).eq("id", s.id); }
          else console.log("push status", st, new URL(s.endpoint).host);
        } catch (e) { console.log("push error", String(e)); }
      }
      return ok;
    };

    if (body.test) {
      const tok = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const { data: u } = await db.auth.getUser(tok);
      if (!u?.user) return json({ error: "sign in" }, 401);
      const { data: subs } = await db.from("push_subs").select("*").eq("user_id", u.user.id);
      const ok = await deliver(subs || [], { title: "Oddo мэдэгдэл ажиллаж байна 🎉", body: "Цаг нь болсон ажлаа энд сануулна.", url: "?n=home", tag: "test" });
      return json({ sent: ok, devices: (subs || []).length });
    }

    if (!body.run || req.headers.get("x-cron") !== K.cron_token) return json({ error: "forbidden" }, 403);
    const { data: subs } = await db.from("push_subs").select("*");
    const by = new Map<string, Sub[]>();
    for (const s of subs || []) by.set(s.user_id, [...(by.get(s.user_id) || []), s]);
    let sent = 0;

    // queued (assignments, comments)
    const { data: q } = await db.from("push_queue").select("*").order("id").limit(200);
    for (const m of q || []) {
      if (by.has(m.user_id)) sent += await deliver(by.get(m.user_id)!, { title: m.title, body: m.body, url: m.url, tag: "q" + m.id });
      await db.from("push_queue").delete().eq("id", m.id);
    }
    await db.from("push_queue").delete().lt("created_at", new Date(Date.now() - 864e5).toISOString());

    // scheduled
    for (const [uid, list] of by) {
      const { data: row } = await db.from("app_state").select("data").eq("user_id", uid).maybeSingle();
      const tz = list[list.length - 1].tz || "Asia/Ulaanbaatar", { d } = localNow(tz);
      let team = { late: 0, today: 0 };
      const { data: pt } = await db.from("project_tasks").select("due_date,status").eq("assignee", uid).neq("status", "done").lte("due_date", d);
      if (pt) team = { late: pt.filter((t: { due_date: string }) => t.due_date < d).length, today: pt.filter((t: { due_date: string }) => t.due_date === d).length };
      for (const ev of events(row?.data, tz, team)) {
        const { error } = await db.from("push_log").insert({ user_id: uid, key: ev.key });
        if (error) continue; // already sent
        sent += await deliver(list, { title: ev.title, body: ev.body, url: ev.url, tag: ev.key });
      }
    }
    await db.from("push_log").delete().lt("sent_at", new Date(Date.now() - 8 * 864e5).toISOString());
    return json({ ok: true, sent, users: by.size, at: url.pathname });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});
