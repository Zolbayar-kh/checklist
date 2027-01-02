/*
  Supabase тохиргоо.
  Supabase → Project Settings → API (эсвэл "Data API" / "API Keys") хэсгээс:
   - Project URL      → SUPABASE_URL
   - Publishable key (sb_publishable_...) эсвэл anon public key → SUPABASE_ANON_KEY
  Энэ "anon" түлхүүрийг нийтэд ил байлгахад болно: хүн бүр зөвхөн өөрийнхөө
  өгөгдлийг харах эрхтэй (supabase.sql дахь RLS дүрэм).
  "service_role" түлхүүрийг ЭНД ХЭЗЭЭ Ч БҮҮ ОРУУЛ.
*/
window.APP_CONFIG = {
  SUPABASE_URL: "https://ywiwvssodziuxmpssdnt.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_p3Ox3rA1VQNK7EAMiMGH2w_AbXgDI_2",

  // Холбоо барих имэйл (нууцлалын бодлого, төлбөрийн цонхонд харагдана)
  CONTACT_EMAIL: "moigroup2k@gmail.com",

  // Google / Apple-ээр нэвтрэх товчнууд. Supabase → Authentication → Providers-д идэвхжүүлсэн нэрсийг үлдээнэ.
  OAUTH: ["google", "apple"],

  // 📹 Урт бичлэг (README.md → «Урт бичлэг ба Supabase Pro»).
  // false (үнэгүй багц): файл бүр 50 MB хүртэл. Том бичлэгийг утсан дээр нь 720p болгож шахна, 10 минут хүртэл.
  // true  (Supabase Pro авсны дараа): бичлэгийг ШАХАХГҮЙ, анхны чанараар нь хэсэгчлэн (6 MB-аар) хуулна.
  //        Интернет тасарвал тасарсан газраасаа үргэлжилнэ. Эхлээд Supabase дээрх 2 тохиргоог хийсний дараа true болгоно.
  STORAGE_PRO: false,
  VIDEO_MAX_MB: 10240,   // нэг бичлэгийн дээд хэмжээ (MB). Supabase-ийн Global file size limit-ээс их байж болохгүй.
  VIDEO_MAX_MIN: 180,    // нэг бичлэгийн дээд урт (минут)

  // Жилийн эрхийн төлбөр. Данс бөглөөгүй бол "Төлбөрийн мэдээлэл удахгүй" гэж харагдана.
  PAY: {
    amount: 29900,
    bank: "Хаан банк",
    account: "5030413530",
    name: "Хишгээ Золбаяр",
    qpay: false    // QPay гэрээ хийгдэж, qpay функц ажиллаж эхэлмэгц true болгоно (эсвэл энэ мөрийг устгана)
  }
};
