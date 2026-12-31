-- Zulo: «Миний дурсамж»-ийн зураг, бичлэг, дуу хоолой (Supabase Storage).
-- Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.
-- Файл бүр "<хэрэглэгчийн id>/<огноо>/<файл>" замаар хадгалагдаж, зөвхөн эзэн нь харж чадна.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('memories', 'memories', false, 52428800,
        array['video/mp4','video/quicktime','video/webm','video/x-m4v','image/jpeg','image/png','image/webp',
              'audio/webm','audio/mp4','audio/x-m4a','audio/m4a','audio/aac','audio/mpeg','audio/ogg','audio/wav'])
on conflict (id) do update
  set public = false,
      file_size_limit = greatest(coalesce(storage.buckets.file_size_limit, 0), excluded.file_size_limit),  -- Pro дээр нэмсэн хязгаарыг бууруулахгүй
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists mem_select on storage.objects;
create policy mem_select on storage.objects for select to authenticated
  using (bucket_id = 'memories' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists mem_insert on storage.objects;
create policy mem_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'memories' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists mem_update on storage.objects;
create policy mem_update on storage.objects for update to authenticated
  using (bucket_id = 'memories' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'memories' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists mem_delete on storage.objects;
create policy mem_delete on storage.objects for delete to authenticated
  using (bucket_id = 'memories' and (storage.foldername(name))[1] = auth.uid()::text);

-- Файл хавсралт (PDF, баримт бичиг гэх мэт) зөвшөөрөх
update storage.buckets set allowed_mime_types = null where id = 'memories';
