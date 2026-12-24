-- 예전 사이트의 사업자등록증 보관함(biz-certs)을 비공개로. 지금 사이트는 biz-docs(비공개)만 씀
update storage.buckets set public = false where id = 'biz-certs';
drop policy if exists public_read_biz_certs on storage.objects;
drop policy if exists own_read_biz_certs on storage.objects;
create policy own_read_biz_certs on storage.objects for select to authenticated
  using (bucket_id = 'biz-certs' and (storage.foldername(name))[1] = auth.uid()::text);
