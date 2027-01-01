-- =====================================================================
-- SPARRING v4.11 · Paquete de seguridad (bloquear / reportar / borrar)
-- Pegar completo en Supabase > SQL Editor y ejecutar una sola vez.
-- Es idempotente: se puede volver a ejecutar sin romper nada.
--
-- Qué activa en la app v4.11:
--   1. Tabla public.blocks con RLS: el bloqueo pasa a vivir en la
--      cuenta (vale en cualquier dispositivo). Los bloqueos que cada
--      persona ya hizo en su teléfono se migran solos al abrir la app.
--   2. RPC public.delete_own_account(): borrado completo de la cuenta
--      (perfil, foto, matches, mensajes, sesiones, valoraciones,
--      likes, bloqueos, reportes propios y el acceso por email).
--   3. Permisos para que el borrado de perfil/foto funcione también
--      como respaldo desde el cliente.
-- Los reportes ya usan la tabla public.reports existente; abajo se
-- asegura solo la política de inserción propia.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) BLOQUEOS
-- ---------------------------------------------------------------------
create table if not exists public.blocks (
  blocker_id uuid not null references auth.users (id) on delete cascade,
  blocked_id uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint blocks_no_self check (blocker_id <> blocked_id)
);

create index if not exists blocks_blocked_id_idx
  on public.blocks (blocked_id);

alter table public.blocks enable row level security;

drop policy if exists "blocks_select_own" on public.blocks;
create policy "blocks_select_own"
  on public.blocks for select
  to authenticated
  using (blocker_id = auth.uid());

drop policy if exists "blocks_insert_own" on public.blocks;
create policy "blocks_insert_own"
  on public.blocks for insert
  to authenticated
  with check (blocker_id = auth.uid() and blocked_id <> auth.uid());

drop policy if exists "blocks_update_own" on public.blocks;
create policy "blocks_update_own"
  on public.blocks for update
  to authenticated
  using (blocker_id = auth.uid())
  with check (blocker_id = auth.uid() and blocked_id <> auth.uid());

drop policy if exists "blocks_delete_own" on public.blocks;
create policy "blocks_delete_own"
  on public.blocks for delete
  to authenticated
  using (blocker_id = auth.uid());

grant select, insert, update, delete on public.blocks to authenticated;
revoke all on public.blocks from anon;

-- Ayuda para aplicar el bloqueo también del lado del servidor:
-- devuelve true si cualquiera de los dos bloqueó al otro.
create or replace function public.is_blocked_pair(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.blocks
    where (blocker_id = a and blocked_id = b)
       or (blocker_id = b and blocked_id = a)
  );
$$;

revoke all on function public.is_blocked_pair(uuid, uuid) from public, anon;
grant execute on function public.is_blocked_pair(uuid, uuid) to authenticated;

-- OPCIONAL pero recomendado (requiere ver las definiciones actuales,
-- por eso va comentado): sumar el filtro de bloqueos a la vista
-- perfiles_publicos y a las políticas/RPC existentes, por ejemplo:
--
--   -- En la vista perfiles_publicos, agregar al WHERE:
--   --   and not public.is_blocked_pair(auth.uid(), user_id)
--   -- En registrar_like(p_to_user), antes de insertar el like:
--   --   if public.is_blocked_pair(auth.uid(), p_to_user) then
--   --     raise exception 'blocked';
--   --   end if;
--   -- En la política de INSERT de messages, exigir además que el
--   -- otro participante del match no esté bloqueado.
-- La app ya filtra Descubrir/Matches/chat del lado del cliente; esto
-- cierra también el acceso directo por API.

-- ---------------------------------------------------------------------
-- 2) REPORTES (tabla existente: solo se asegura insertar los propios)
-- ---------------------------------------------------------------------
alter table public.reports enable row level security;

drop policy if exists "reports_insert_own" on public.reports;
create policy "reports_insert_own"
  on public.reports for insert
  to authenticated
  with check (reporter_id = auth.uid() and reported_id <> auth.uid());

grant insert on public.reports to authenticated;
revoke all on public.reports from anon;

-- ---------------------------------------------------------------------
-- 3) BORRADO DE PERFIL / FOTO / LIKES DESDE EL CLIENTE (respaldo)
-- ---------------------------------------------------------------------
drop policy if exists "perfiles_delete_own" on public.perfiles_atletas;
create policy "perfiles_delete_own"
  on public.perfiles_atletas for delete
  to authenticated
  using (user_id = auth.uid());
grant delete on public.perfiles_atletas to authenticated;

drop policy if exists "likes_delete_own" on public.likes;
create policy "likes_delete_own"
  on public.likes for delete
  to authenticated
  using (from_user = auth.uid());
grant delete on public.likes to authenticated;

-- Foto principal en el bucket "fotos", carpeta = user_id.
drop policy if exists "fotos_delete_own" on storage.objects;
create policy "fotos_delete_own"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'fotos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- ---------------------------------------------------------------------
-- 4) BORRAR LA CUENTA COMPLETA (lo que llama la app)
-- ---------------------------------------------------------------------
create or replace function public.delete_own_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;

  -- Valoraciones y reportes en los que participa.
  delete from public.session_ratings
   where rater_id = uid or rated_id = uid;
  delete from public.reports
   where reporter_id = uid or reported_id = uid;

  -- Mensajes de sus matches (ambos lados) y sesiones.
  delete from public.messages
   where match_id in (
     select id from public.matches where user_a = uid or user_b = uid
   );
  delete from public.sessions
   where proposed_by = uid or partner_id = uid;

  -- Matches, intereses y bloqueos en ambos sentidos.
  delete from public.matches where user_a = uid or user_b = uid;
  delete from public.likes   where from_user = uid or to_user = uid;
  delete from public.blocks  where blocker_id = uid or blocked_id = uid;

  -- Perfil y foto.
  delete from public.perfiles_atletas where user_id = uid;
  delete from storage.objects
   where bucket_id = 'fotos'
     and (storage.foldername(name))[1] = uid::text;

  -- Acceso por email (auth). Al final: si algo de arriba falla,
  -- la transacción entera se revierte y la cuenta queda intacta.
  delete from auth.users where id = uid;
end;
$$;

revoke all on function public.delete_own_account() from public, anon;
grant execute on function public.delete_own_account() to authenticated;

-- =====================================================================
-- Verificación rápida (opcional, como usuario autenticado):
--   select * from public.blocks;                 -- solo los propios
--   select public.is_blocked_pair(auth.uid(), auth.uid());  -- false
-- =====================================================================
