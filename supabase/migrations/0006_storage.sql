-- MORPHIX 0006: buckets privados e políticas do Storage.
-- Convenção do caminho do arquivo: {workspace_id}/{arquivo}. O primeiro nível da pasta define o dono.
create function public.storage_workspace(object_name text) returns uuid language sql immutable set search_path = '' as $$
  select case when (string_to_array(object_name, '/'))[1] ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
              then ((string_to_array(object_name, '/'))[1])::uuid end
$$;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('printer-photos', 'printer-photos', false, 5242880, array['image/jpeg','image/png','image/webp']),
  ('product-photos', 'product-photos', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

create policy morphix_photos_select on storage.objects for select to authenticated
  using (bucket_id in ('printer-photos','product-photos') and (select public.is_member(public.storage_workspace(name))));
create policy morphix_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id in ('printer-photos','product-photos') and (select public.is_member(public.storage_workspace(name))));
create policy morphix_photos_update on storage.objects for update to authenticated
  using (bucket_id in ('printer-photos','product-photos') and (select public.is_member(public.storage_workspace(name))))
  with check (bucket_id in ('printer-photos','product-photos') and (select public.is_member(public.storage_workspace(name))));
create policy morphix_photos_delete on storage.objects for delete to authenticated
  using (bucket_id in ('printer-photos','product-photos') and (select public.is_member(public.storage_workspace(name))));
