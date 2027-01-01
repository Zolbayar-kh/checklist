// Oddo «Дурсамжаа өвлүүлэх» имэйл илгээгч.
// Deploy as Edge Function "legacy-mail" with JWT verification OFF (pg_cron calls it with the x-cron token from push_keys).
// Secrets (Edge Functions → Secrets):
//   SMTP_HOST  (smtp.gmail.com  эсвэл smtp-relay.brevo.com)
//   SMTP_PORT  465   ← Supabase Edge Functions 25, 587 портыг хаадаг тул 465 (SSL) ашиглана
//   SMTP_USER  SMTP нэвтрэх нэр
//   SMTP_PASS  Gmail App password эсвэл Brevo SMTP key
//   SMTP_FROM  Oddo <moigroup2k@gmail.com>
//   POST {run:true} + x-cron -> legacy_outbox дахь илгээгээгүй имэйлүүдийг илгээнэ
import { createClient } from "npm:@supabase/supabase-js@2";

const env = (k: string, d = "") => Deno.env.get(k) ?? d;
/* ---- minimal SMTP client over implicit TLS (port 465). No npm mailer: nodemailer's DNS lookup fails on Edge ("queryA UNKNOWN"). ---- */
const te = new TextEncoder(), td = new TextDecoder();
function b64(s: string | Uint8Array) {
  const u = typeof s === "string" ? te.encode(s) : s; let out = "";
  for (let i = 0; i < u.length; i += 0x8000) out += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(out);
}
const wrap76 = (s: string) => s.replace(/.{1,76}/g, "$&\r\n");
const hdr = (s: string) => /^[\x20-\x7e]*$/.test(s) ? s : "=?UTF-8?B?" + b64(s) + "?=";
const addrOf = (s: string) => (s.match(/<([^>]+)>/)?.[1] || s).trim();
function fromHdr(s: string) { const m = s.match(/^\s*(.*?)\s*<([^>]+)>\s*$/); return m ? (m[1] ? hdr(m[1].replace(/^"|"$/g, "")) + " " : "") + "<" + m[2] + ">" : s; }

class Smtp {
  private conn!: Deno.TlsConn; private buf = "";
  constructor(private host: string, private port: number) {}
  private async reply(): Promise<[number, string]> {
    const chunk = new Uint8Array(4096);
    for (;;) {
      const lines = this.buf.split("\r\n"); let acc = "";
      for (let i = 0; i < lines.length - 1; i++) {
        acc += lines[i] + "\n";
        if (/^\d{3} /.test(lines[i])) { this.buf = lines.slice(i + 1).join("\r\n"); return [+lines[i].slice(0, 3), acc.trim()]; }
      }
      const n = await this.conn.read(chunk); if (n === null) throw new Error("SMTP connection closed: " + this.buf.slice(0, 200));
      this.buf += td.decode(chunk.subarray(0, n));
    }
  }
  private async cmd(line: string | null, want: number, label = line || "") {
    if (line !== null) await this.conn.write(te.encode(line + "\r\n"));
    const [c, t] = await this.reply();
    if (c !== want) throw new Error(`SMTP ${label.split(" ")[0]} → ${t.slice(0, 300)}`);
    return t;
  }
  async open(user: string, pass: string) {
    this.conn = await Deno.connectTls({ hostname: this.host, port: this.port });
    await this.cmd(null, 220, "greeting");
    await this.cmd("EHLO oddo.app", 250);
    await this.cmd("AUTH LOGIN", 334);
    await this.cmd(b64(user), 334, "AUTH user");
    await this.cmd(b64(pass), 235, "AUTH password");
  }
  async send(from: string, to: string, subject: string, text: string, htmlBody: string) {
    const bd = "oddo" + crypto.randomUUID().replace(/-/g, "");
    const msg = [
      "From: " + fromHdr(from), "To: <" + to + ">", "Subject: " + hdr(subject), "Date: " + new Date().toUTCString(),
      "Message-ID: <" + crypto.randomUUID() + "@" + addrOf(from).split("@")[1] + ">", "MIME-Version: 1.0",
      `Content-Type: multipart/alternative; boundary="${bd}"`, "",
      "--" + bd, "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "", wrap76(b64(text)),
      "--" + bd, "Content-Type: text/html; charset=UTF-8", "Content-Transfer-Encoding: base64", "", wrap76(b64(htmlBody)),
      "--" + bd + "--", "",
    ].join("\r\n");
    await this.cmd("MAIL FROM:<" + addrOf(from) + ">", 250);
    await this.cmd("RCPT TO:<" + to + ">", 250);
    await this.cmd("DATA", 354);
    await this.cmd(msg.replace(/\r\n\./g, "\r\n..") + "\r\n.", 250, "DATA body");
  }
  async close() { try { await this.conn.write(te.encode("QUIT\r\n")); } catch { /* ignore */ } try { this.conn.close(); } catch { /* ignore */ } }
}

const APP = "https://zolbayar-kh.github.io/checklist/?n=mem";
const LOGO = "https://zolbayar-kh.github.io/checklist/icons/icon-192.png";
const esc = (s: string) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]!));

function serverKey() {
  try { const k = JSON.parse(env("SUPABASE_SECRET_KEYS", "{}")); const v = k.default || Object.values(k)[0]; if (v) return v as string; } catch { /* not set */ }
  return env("SUPABASE_SERVICE_ROLE_KEY");
}

export function html(title: string, body: string, cta: string) {
  return `<!DOCTYPE html><html lang="mn"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:0;background:#FFF6EE;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Arial,sans-serif;color:#2b1d14">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#FFF6EE;padding:32px 12px"><tr><td align="center">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#fff;border-radius:24px;overflow:hidden">
<tr><td align="center" style="background-color:#FF8A1F;background:linear-gradient(135deg,#FFC27A,#FF8A1F);padding:26px 24px 20px">
<img src="${LOGO}" width="60" height="60" alt="" style="display:block;border-radius:16px;border:0">
<div style="font-size:24px;font-weight:800;color:#fff;margin-top:8px">oddo</div></td></tr>
<tr><td style="padding:28px">
<div style="font-size:34px;line-height:1">🌳</div>
<h1 style="margin:12px 0 10px;font-size:21px;line-height:1.35">${esc(title)}</h1>
<p style="margin:0 0 22px;font-size:15.5px;line-height:1.6;color:#5c4a3d">${esc(body)}</p>
<a href="${APP}" style="display:inline-block;background:#2b1d14;color:#fff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 30px;border-radius:999px">${esc(cta)}</a>
</td></tr>
<tr><td style="padding:18px 28px 24px;border-top:1px solid #F3E3CF;font-size:12px;color:#b0a093;text-align:center">Oddo · Дурсамжаа өвлүүлэх</td></tr>
</table></td></tr></table></body></html>`;
}

Deno.serve(async (req) => {
  const db = createClient(env("SUPABASE_URL"), serverKey(), { auth: { persistSession: false } });
  try {
    const body = await req.json().catch(() => ({}));
    const { data: K } = await db.from("push_keys").select("cron_token").eq("id", 1).maybeSingle();
    if (!body.run || !K?.cron_token || req.headers.get("x-cron") !== K.cron_token) return new Response("forbidden", { status: 403 });
    if (!env("SMTP_HOST") || !env("SMTP_USER") || !env("SMTP_PASS")) return Response.json({ error: "SMTP secrets missing" }, { status: 503 });

    const { data: rows } = await db.from("legacy_outbox").select("*").is("sent_at", null).lt("tries", 5).order("id").limit(40);
    if (!rows?.length) return Response.json({ ok: true, sent: 0 });
    const port = +env("SMTP_PORT", "465");
    if (port !== 465) return Response.json({ error: "SMTP_PORT must be 465 (SSL)" }, { status: 503 });
    const from = env("SMTP_FROM", `Oddo <${env("SMTP_USER")}>`);
    const mail = new Smtp(env("SMTP_HOST").trim(), port);
    try { await mail.open(env("SMTP_USER").trim(), env("SMTP_PASS").replace(/\s+/g, "")); }
    catch (e) {
      const m = String(e).slice(0, 500);
      for (const r of rows) await db.from("legacy_outbox").update({ tries: r.tries + 1, err: m }).eq("id", r.id);
      return Response.json({ error: m }, { status: 502 });
    }
    let sent = 0;
    for (const r of rows) {
      try {
        await mail.send(from, r.to_email, r.subject, r.title + "\n\n" + r.body + "\n\n" + APP, html(r.title, r.body, r.cta || "Oddo нээх"));
        await db.from("legacy_outbox").update({ sent_at: new Date().toISOString(), tries: r.tries + 1, err: null }).eq("id", r.id);
        sent++;
      } catch (e) {
        await db.from("legacy_outbox").update({ tries: r.tries + 1, err: String(e).slice(0, 500) }).eq("id", r.id);
      }
    }
    await mail.close();
    await db.from("legacy_outbox").delete().lt("created_at", new Date(Date.now() - 90 * 864e5).toISOString());
    return Response.json({ ok: true, sent, of: rows.length });
  } catch (e) {
    return Response.json({ error: String(e) }, { status: 500 });
  }
});
