-- "¿Cómo nos conociste?" (9/12/2026, pedido de Sofía).
--
-- Por qué: la atribución (clic de Meta, campaña de GA) sólo existe en la web.
-- Quien se registra y compra desde la app no deja rastro: el 2/12 una alumna
-- nueva se registró con Google en iPhone y compró dos packs, y no había forma
-- de saber si vino de un anuncio.
--
-- Se pregunta UNA vez, en el Inicio de la app, a cuentas de menos de 7 días
-- que no son de un estudio. "Prefiero no decir" también cuenta como
-- respuesta ('omitido'), para no volver a preguntar.

alter table public.usuarios
  add column if not exists como_nos_conociste text,
  add column if not exists como_nos_conociste_detalle text,
  add column if not exists como_nos_conociste_at timestamptz;

alter table public.usuarios
  drop constraint if exists usuarios_como_nos_conociste_check;
alter table public.usuarios
  add constraint usuarios_como_nos_conociste_check
  check (como_nos_conociste is null or como_nos_conociste in (
    'publicidad', 'instagram', 'tiktok', 'busqueda', 'recomendacion',
    'estudio', 'otro', 'omitido'));

comment on column public.usuarios.como_nos_conociste is
  'Respuesta a "¿Cómo nos conociste?": publicidad (anuncio en Instagram/Facebook), instagram (perfil de Aura), tiktok, busqueda (Google o tienda de apps), recomendacion, estudio, otro (ver _detalle) u omitido.';

create or replace function public.debo_preguntar_como_nos_conociste()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
      from public.usuarios u
      join auth.users au on au.id = u.id
     where u.id = auth.uid()
       and u.como_nos_conociste is null
       and au.created_at > now() - interval '7 days'
       and not exists (select 1 from public.estudio_admins ea where ea.usuario_id = u.id)
  )
$$;

create or replace function public.guardar_como_nos_conociste(p_opcion text, p_detalle text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_opcion  text := lower(btrim(coalesce(p_opcion, '')));
  v_detalle text := nullif(left(btrim(coalesce(p_detalle, '')), 200), '');
  v_n       int;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'error', 'no_auth');
  end if;
  if v_opcion not in ('publicidad', 'instagram', 'tiktok', 'busqueda',
                      'recomendacion', 'estudio', 'otro', 'omitido') then
    return jsonb_build_object('ok', false, 'error', 'opcion_invalida');
  end if;
  -- Una sola vez: la primera respuesta queda.
  update public.usuarios
     set como_nos_conociste = v_opcion,
         como_nos_conociste_detalle = case when v_opcion in ('otro', 'recomendacion', 'estudio') then v_detalle end,
         como_nos_conociste_at = now()
   where id = auth.uid()
     and como_nos_conociste is null;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'guardado', v_n = 1);
end;
$$;

revoke all on function public.debo_preguntar_como_nos_conociste() from public, anon;
revoke all on function public.guardar_como_nos_conociste(text, text) from public, anon;
grant execute on function public.debo_preguntar_como_nos_conociste() to authenticated;
grant execute on function public.guardar_como_nos_conociste(text, text) to authenticated;
