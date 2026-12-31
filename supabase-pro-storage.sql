-- 📹 Supabase Pro авсны дараа: урт бичлэг (1–3 цаг) хуулах тохиргоо.
-- ДАРААЛАЛ:
--   1) Supabase → Storage → Settings → «Global file size limit»-ийг 10 GB болгож хадгална
--      (энэ нь доорх bucket-ийн хязгаараас бага байвал доорх тохиргоо ажиллахгүй).
--   2) Энэ файлыг SQL Editor дээр ажиллуулна.
--   3) config.js дотор STORAGE_PRO: true болгоно (эсвэл Claude-д «Pro авлаа» гэж хэлнэ).
-- Дахин ажиллуулахад аюулгүй. Буцаах бол 52428800 (50 MB) болгоно.

update storage.buckets set file_size_limit = 10737418240   -- 10 GB
 where id in ('memories', 'family');

-- (Сонголттой) Төлбөртэй хэрэглэгчийн суурь багтаамжийг 10 GB → 50 GB болгох:
-- 2 цагийн 1080p бичлэг 7–15 GB байдаг тул 10 GB хурдан дүүрнэ.
-- supabase-storage-quota.sql доторх my_storage() функцийн
--   v_base := case when coalesce(v_paid, false) then 10 else 1 end;
-- мөрийн 10-ыг 50 болгож тэр файлыг дахин ажиллуулна.

select id, file_size_limit / 1048576 as mb from storage.buckets where id in ('memories', 'family');
