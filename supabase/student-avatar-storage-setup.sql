-- Student profile photo storage setup
-- Run once in Supabase Dashboard > SQL Editor.
-- The website uploads images into a private bucket and displays them using signed URLs.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'student-avatars',
  'student-avatars',
  false,
  3145728,
  array['image/jpeg','image/png','image/webp']
)
on conflict (id) do update
set public = false,
    file_size_limit = 3145728,
    allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists "Students upload own avatar" on storage.objects;
create policy "Students upload own avatar"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'student-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "Students read own avatar" on storage.objects;
create policy "Students read own avatar"
on storage.objects for select to authenticated
using (
  bucket_id = 'student-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "Students update own avatar" on storage.objects;
create policy "Students update own avatar"
on storage.objects for update to authenticated
using (
  bucket_id = 'student-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'student-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "Students delete own avatar" on storage.objects;
create policy "Students delete own avatar"
on storage.objects for delete to authenticated
using (
  bucket_id = 'student-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);
