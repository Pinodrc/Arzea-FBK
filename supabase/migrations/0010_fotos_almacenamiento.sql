-- Arzea: fotos de jugadores (parte 2: almacenamiento). Ejecutar despues de la parte 1.
-- Si este archivo da error, avisame con el mensaje: el resto de la web funciona igual, solo faltan las fotos.

insert into storage.buckets (id, name, public) values ('player-photos', 'player-photos', true)
on conflict (id) do update set public = true;

drop policy if exists player_photos_insert on storage.objects;
create policy player_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'player-photos' and public.is_any_coach());

drop policy if exists player_photos_read on storage.objects;
create policy player_photos_read on storage.objects for select to anon, authenticated
  using (bucket_id = 'player-photos');
