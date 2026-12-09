-- Kumaly (9/12/2026): el estudio elige en Kumaly qué clases le da a Aura y
-- Kumaly nos manda la LISTA COMPLETA de esas clases, con fecha. Aura las crea,
-- las cambia y las saca sola. Decisiones de Sofía (9/12):
--   · Clases concretas con fecha, no el patrón semanal: así no generamos
--     clases que del lado de Kumaly no existen (feriados, días cerrados).
--   · El tipo de clase viene aparte del nombre ("LUNES 8HS" no sirve). El
--     tipo decide la foto y la categoría, que el estudio carga UNA vez en
--     el panel (estudio_tipos_clase). La categoría decide el precio.
--   · PHS comparte la capacidad entera con Aura (lugares_aura = capacidad).
--   · Ocupación de una clase que todavía no generamos: 503 (Kumaly reintenta
--     cada 15 min, máx. 24 h) SÓLO si cae después de la última lista
--     recibida. Si está dentro de lo que ya nos mandaron y no la tenemos,
--     no está cedida: 404 y no se reintenta.
--   · Una sola fuente por estudio: un estudio que recibe clases de Kumaly no
--     carga clases ni grilla a mano en el panel (sí workshops).
--
-- Formato del mensaje (lo documentamos nosotros; ver docs/kumaly_clases.md):
--   {"evento": "clases", "estudio_id": "70",
--    "desde": "2026-12-10", "hasta": "2026-12-24",        -- opcionales
--    "clases": [{"clase_id": "...", "inicio": "2026-12-14T08:00:00-03:00",
--                "fin": "2026-12-14T08:50:00-03:00",       -- o duracion_min
--                "tipo": "Reformer", "nombre": "LUNES 8HS",
--                "capacidad": 5, "lugares_aura": 5,
--                "ocupados": 2, "sala": null, "cancelada": false}]}
-- También se acepta "evento": "horarios" con la lista en "horarios", si cada
-- elemento trae fecha y hora completas. El patrón semanal ("dia": "lunes")
-- se rechaza con 422.

-- 1. Columnas ----------------------------------------------------------------

alter table public.clases
  add column if not exists kumaly_clase_id text,
  add column if not exists kumaly_tipo text;

comment on column public.clases.kumaly_clase_id is
  'Id de la clase en Kumaly. Sólo en clases que creó la integración (o que adoptó al prenderla). Ver 20261209170000_kumaly_clases.sql';
comment on column public.clases.kumaly_tipo is
  'Tipo de clase de Kumaly, normalizado (_kumaly_norm). Clave de estudio_tipos_clase.';

create unique index if not exists clases_kumaly_clase_id_uniq
  on public.clases (estudio_id, kumaly_clase_id)
  where kumaly_clase_id is not null;

alter table public.estudios
  add column if not exists clases_desde_kumaly boolean not null default false;

comment on column public.estudios.clases_desde_kumaly is
  'Las clases de este estudio las crea la integración con Kumaly. El panel no deja cargar clases ni grilla a mano (workshops sí). Se cambia con admin_kumaly_recibir_clases.';

alter table public.kumaly_estudios
  add column if not exists clases_hasta date,
  add column if not exists clases_recibidas_at timestamptz;

-- 2. Foto y categoría por tipo de clase ---------------------------------------

create table if not exists public.estudio_tipos_clase (
  estudio_id   bigint not null references public.estudios(id) on delete cascade,
  tipo_norm    text   not null,
  tipo         text   not null,
  imagen_url   text,
  categorias   text[],
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (estudio_id, tipo_norm)
);

comment on table public.estudio_tipos_clase is
  'Foto y categorías por tipo de clase de Kumaly. Las filas las crea la integración cuando llega un tipo nuevo; el estudio completa foto y categorías en el panel (estudio_guardar_tipo_clase). Sin foto, la app muestra la portada del estudio.';

alter table public.estudio_tipos_clase enable row level security;

drop policy if exists "estudio_tipos_clase select" on public.estudio_tipos_clase;
create policy "estudio_tipos_clase select"
  on public.estudio_tipos_clase for select
  using (public.rol_en_estudio(estudio_id) is not null or public.is_admin());

-- Las escrituras van sólo por RPC (security definer).

-- 3. Ayudas -------------------------------------------------------------------

create or replace function public._kumaly_norm(p text)
returns text
language sql
immutable
as $$
  select nullif(
    translate(lower(btrim(regexp_replace(coalesce(p, ''), '\s+', ' ', 'g'))),
              'áéíóúüñàèìòù', 'aeiouunaeiou'),
    '')
$$;

-- Precio de una clase de la integración. Es lo mismo que hace el trigger
-- clases_fija_precio, que NO corre acá: sólo corre para usuarios del panel
-- (current_user authenticated/anon), y estas funciones corren como dueño.
-- Con dos servicios de precio fijo en las categorías, servicio_precio_fijo
-- lanza; ese error se deja subir.
create or replace function public._kumaly_precio(
  p_estudio_id bigint,
  p_categorias text[],
  p_fecha timestamp,
  out creditos int,
  out tipo_precio text
)
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_serv record;
  v_res  json;
begin
  select * into v_serv
    from public.servicio_precio_fijo(p_estudio_id, coalesce(p_categorias, '{}'::text[]));
  v_res := public.calcular_precio_clase(
    p_estudio_id,
    v_serv.servicio,
    extract(isodow from p_fecha)::int,
    to_char(p_fecha, 'HH24:MI')
  );
  if coalesce((v_res ->> 'ok')::boolean, false) then
    creditos    := (v_res ->> 'creditos')::int;
    tipo_precio := v_res ->> 'tipo';
  end if;
end;
$$;

-- Saca una clase de la integración que dejó de estar en la lista.
--   · Con alumnas anotadas: suspensión (devuelve créditos y avisa).
--   · Con reservas pero ninguna activa: queda cancelada, para no perder el
--     historial.
--   · Sin ninguna reserva: se borra.
-- Devuelve 'cancelada' | 'archivada' | 'borrada'.
create or replace function public._kumaly_sacar_clase(p_clase_id bigint)
returns text
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_activas int;
  v_todas   int;
begin
  select count(*) filter (where coalesce(estado, '') in ('confirmada', 'pre_confirmada', 'presente')),
         count(*)
    into v_activas, v_todas
    from public.reservas
   where clase_id = p_clase_id;

  if v_activas > 0 then
    perform set_config('aura.origen', 'kumaly', true);
    perform public._cancelar_clase_y_devolver(p_clase_id);
    perform set_config('aura.origen', '', true);
    return 'cancelada';
  end if;
  if v_todas > 0 then
    update public.clases set cancelada = true where id = p_clase_id;
    return 'archivada';
  end if;
  delete from public.clases where id = p_clase_id;
  return 'borrada';
end;
$$;

-- 4. La lista de clases -------------------------------------------------------

create or replace function public._kumaly_clases(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_estudio    bigint;
  v_lista      jsonb;
  v_item       jsonb;
  v_idx        int := 0;
  v_errores    jsonb := '[]'::jsonb;
  v_ahora      timestamp := (now() at time zone 'America/Argentina/Buenos_Aires');
  v_desde      date;
  v_hasta      date;
  v_max_fecha  timestamp;
  v_ids        text[] := '{}';
  v_kid        text;
  v_inicio     timestamptz;
  v_fin        timestamptz;
  v_fecha      timestamp;
  v_dur        int;
  v_lugares    int;
  v_ocupados   int;
  v_tipo       text;
  v_tipo_norm  text;
  v_sala       text;
  v_cancelada  boolean;
  v_map        public.estudio_tipos_clase%rowtype;
  v_clase      public.clases%rowtype;
  v_precio     record;
  v_activas    int;
  v_pendientes int;
  v_cats       text[];
  v_r          text;
  v_creadas    int := 0;
  v_actualizadas int := 0;
  v_adoptadas  int := 0;
  v_movidas    int := 0;
  v_pasadas    int := 0;
  v_suspendidas int := 0;
  v_sacadas    jsonb := '{}'::jsonb;
  v_sin_config text[] := '{}';
  v_sin_precio text[] := '{}';
begin
  v_estudio := public._kumaly_entero(p->'estudio_id');
  if v_estudio is null then
    return jsonb_build_object('http', 400, 'error', 'falta_estudio_id');
  end if;
  if not public._kumaly_activo(v_estudio)
     or not coalesce((select e.clases_desde_kumaly from public.estudios e where e.id = v_estudio), false) then
    return jsonb_build_object('http', 403, 'error', 'estudio_no_recibe_clases');
  end if;

  v_lista := coalesce(p->'clases', p->'horarios');
  if v_lista is null or jsonb_typeof(v_lista) <> 'array' then
    return jsonb_build_object('http', 400, 'error', 'falta_lista',
      'detalle', 'La lista va en "clases" (un array, vacío si no hay ninguna).');
  end if;

  if p ? 'desde' and p->>'desde' is not null then
    begin
      v_desde := (p->>'desde')::date;
    exception when others then
      return jsonb_build_object('http', 400, 'error', 'desde_invalido', 'detalle', 'AAAA-MM-DD');
    end;
  end if;
  if p ? 'hasta' and p->>'hasta' is not null then
    begin
      v_hasta := (p->>'hasta')::date;
    exception when others then
      return jsonb_build_object('http', 400, 'error', 'hasta_invalido', 'detalle', 'AAAA-MM-DD');
    end;
  end if;

  -- Validación entera ANTES de tocar nada. La lista es completa: si
  -- salteáramos una clase mal armada, la sacaríamos de Aura como si ya no
  -- estuviera cedida.
  for v_item in select value from jsonb_array_elements(v_lista) loop
    v_idx := v_idx + 1;
    if jsonb_typeof(v_item) <> 'object' then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'error', 'no_es_objeto');
      continue;
    end if;
    if v_item ? 'dia' and not (v_item ? 'inicio' and public._kumaly_parse_iso(v_item->>'inicio') is not null) then
      return jsonb_build_object('http', 422, 'error', 'formato_semanal',
        'detalle', 'Mandanos cada clase con su fecha y hora ("inicio" en ISO 8601), no el patrón semanal.');
    end if;
    v_kid := nullif(btrim(coalesce(v_item->>'clase_id', v_item->>'horario_id', '')), '');
    if v_kid is null then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'error', 'falta_clase_id');
      continue;
    end if;
    if v_kid = any(v_ids) then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'clase_id', v_kid, 'error', 'clase_id_repetido');
      continue;
    end if;
    v_ids := v_ids || v_kid;
    if public._kumaly_parse_iso(v_item->>'inicio') is null then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'clase_id', v_kid, 'error', 'inicio_invalido');
      continue;
    end if;
    if public._kumaly_parse_iso(v_item->>'fin') is null
       and coalesce(public._kumaly_entero(v_item->'duracion_min'), 0) <= 0 then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'clase_id', v_kid, 'error', 'falta_fin_o_duracion');
      continue;
    end if;
    if public._kumaly_entero(coalesce(v_item->'lugares_aura', 'null'::jsonb)) is null
       and public._kumaly_entero(coalesce(v_item->'capacidad', 'null'::jsonb)) is null then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'clase_id', v_kid, 'error', 'faltan_lugares');
      continue;
    end if;
    if public._kumaly_norm(coalesce(v_item->>'tipo', v_item->>'nombre')) is null then
      v_errores := v_errores || jsonb_build_object('posicion', v_idx, 'clase_id', v_kid, 'error', 'falta_tipo');
      continue;
    end if;
  end loop;

  if jsonb_array_length(v_errores) > 0 then
    return jsonb_build_object('http', 400, 'error', 'clases_invalidas',
      'detalle', 'No se aplicó nada. Corregí estas clases y mandá la lista de nuevo.',
      'errores', (select jsonb_agg(e) from (select e from jsonb_array_elements(v_errores) e limit 20) x));
  end if;

  -- Sin precio configurado no se puede crear ninguna clase.
  select * into v_precio from public._kumaly_precio(v_estudio, null, v_ahora);
  if v_precio.creditos is null then
    return jsonb_build_object('http', 409, 'error', 'estudio_sin_precio',
      'detalle', 'El estudio todavía no tiene precio en Aura. Avisale a Aura.');
  end if;

  -- Aplicar.
  for v_item in select value from jsonb_array_elements(v_lista) loop
    v_kid       := btrim(coalesce(v_item->>'clase_id', v_item->>'horario_id'));
    v_inicio    := public._kumaly_parse_iso(v_item->>'inicio');
    v_fin       := public._kumaly_parse_iso(v_item->>'fin');
    v_fecha     := v_inicio at time zone 'America/Argentina/Buenos_Aires';
    v_dur       := coalesce(
                     public._kumaly_entero(v_item->'duracion_min')::int,
                     (extract(epoch from (v_fin - v_inicio)) / 60)::int);
    v_lugares   := coalesce(
                     public._kumaly_entero(coalesce(v_item->'lugares_aura', 'null'::jsonb)),
                     public._kumaly_entero(coalesce(v_item->'capacidad', 'null'::jsonb)))::int;
    v_ocupados  := public._kumaly_entero(coalesce(v_item->'ocupados', 'null'::jsonb))::int;
    v_tipo      := btrim(coalesce(nullif(btrim(v_item->>'tipo'), ''), v_item->>'nombre'));
    v_tipo_norm := public._kumaly_norm(v_tipo);
    v_sala      := nullif(btrim(coalesce(v_item->>'sala', '')), '');
    v_cancelada := coalesce((v_item->>'cancelada')::boolean, false);

    if v_max_fecha is null or v_fecha > v_max_fecha then
      v_max_fecha := v_fecha;
    end if;

    -- Lo que ya empezó no se toca: ni se crea ni se cambia.
    if v_fecha <= v_ahora then
      v_pasadas := v_pasadas + 1;
      continue;
    end if;

    -- Tipo: si es nuevo, queda anotado para que el estudio le cargue foto y
    -- categoría.
    insert into public.estudio_tipos_clase (estudio_id, tipo_norm, tipo)
    values (v_estudio, v_tipo_norm, v_tipo)
    on conflict (estudio_id, tipo_norm) do nothing;
    select * into v_map from public.estudio_tipos_clase
     where estudio_id = v_estudio and tipo_norm = v_tipo_norm;
    if (v_map.imagen_url is null or coalesce(cardinality(v_map.categorias), 0) = 0)
       and not (v_map.tipo = any(v_sin_config)) then
      v_sin_config := v_sin_config || v_map.tipo;
    end if;

    select * into v_clase from public.clases
     where estudio_id = v_estudio and kumaly_clase_id = v_kid
     for update;

    -- Al prender la integración, una clase cargada a mano a la misma hora
    -- se adopta en vez de duplicarla (conserva sus reservas).
    if not found then
      select * into v_clase from public.clases
       where estudio_id = v_estudio
         and kumaly_clase_id is null
         and fecha = v_fecha
         and not coalesce(cancelada, false)
         and coalesce(tipo, 'clase') <> 'workshop'
       order by id
       limit 1
       for update;
      if found then
        update public.clases set kumaly_clase_id = v_kid, kumaly_tipo = v_tipo_norm
         where id = v_clase.id;
        v_clase.kumaly_clase_id := v_kid;
        v_adoptadas := v_adoptadas + 1;
      end if;
    end if;

    if v_clase.id is null then
      -- Clase nueva.
      if v_cancelada then
        continue;
      end if;
      v_cats := coalesce(v_map.categorias, '{}'::text[]);
      begin
        select * into v_precio from public._kumaly_precio(v_estudio, v_cats, v_fecha);
      exception when others then
        v_cats := '{}'::text[];
        select * into v_precio from public._kumaly_precio(v_estudio, null, v_fecha);
      end;
      if v_precio.creditos is null then
        v_sin_precio := v_sin_precio || v_kid;
        continue;
      end if;
      insert into public.clases (
        estudio_id, nombre, fecha, duracion_min, lugares_total, lugares_disponibles,
        sala, categorias, imagen_url, creditos, tipo_precio, tipo,
        kumaly_clase_id, kumaly_tipo
      ) values (
        v_estudio, v_map.tipo, v_fecha, v_dur, v_lugares, v_lugares,
        v_sala, v_cats, v_map.imagen_url, v_precio.creditos, v_precio.tipo_precio, 'clase',
        v_kid, v_tipo_norm
      ) returning * into v_clase;
      v_creadas := v_creadas + 1;
    else
      -- Clase que ya teníamos.
      if coalesce(v_clase.cancelada, false) then
        v_clase := null;
        continue;
      end if;
      if v_cancelada then
        perform set_config('aura.origen', 'kumaly', true);
        perform public._cancelar_clase_y_devolver(v_clase.id);
        perform set_config('aura.origen', '', true);
        v_suspendidas := v_suspendidas + 1;
        v_clase := null;
        continue;
      end if;

      select count(*) into v_activas
        from public.reservas
       where clase_id = v_clase.id
         and coalesce(estado, '') in ('confirmada', 'pre_confirmada', 'presente');

      -- Cambió el horario con alumnas anotadas: se suspende la vieja (devuelve
      -- y avisa) y se crea la nueva. Sin anotadas, se mueve.
      if v_clase.fecha is distinct from v_fecha and v_activas > 0 then
        update public.clases set kumaly_clase_id = null where id = v_clase.id;
        perform set_config('aura.origen', 'kumaly', true);
        perform public._cancelar_clase_y_devolver(v_clase.id);
        perform set_config('aura.origen', '', true);
        v_cats := coalesce(v_map.categorias, '{}'::text[]);
        begin
          select * into v_precio from public._kumaly_precio(v_estudio, v_cats, v_fecha);
        exception when others then
          v_cats := '{}'::text[];
          select * into v_precio from public._kumaly_precio(v_estudio, null, v_fecha);
        end;
        insert into public.clases (
          estudio_id, nombre, fecha, duracion_min, lugares_total, lugares_disponibles,
          sala, categorias, imagen_url, creditos, tipo_precio, tipo,
          kumaly_clase_id, kumaly_tipo
        ) values (
          v_estudio, v_map.tipo, v_fecha, v_dur, v_lugares, v_lugares,
          v_sala, v_cats, v_map.imagen_url, v_precio.creditos, v_precio.tipo_precio, 'clase',
          v_kid, v_tipo_norm
        ) returning * into v_clase;
        v_movidas := v_movidas + 1;
      else
        -- Tipo nuevo o precio que cambia con el horario: categorías y precio
        -- sólo sin anotadas (lo reservado queda sellado). La foto siempre,
        -- salvo que el estudio le haya puesto una propia a esa clase.
        if v_activas = 0
           and (v_clase.kumaly_tipo is distinct from v_tipo_norm
                or v_clase.fecha is distinct from v_fecha) then
          v_cats := coalesce(v_map.categorias, '{}'::text[]);
          begin
            select * into v_precio from public._kumaly_precio(v_estudio, v_cats, v_fecha);
          exception when others then
            v_cats := null;
            select * into v_precio from public._kumaly_precio(v_estudio, null, v_fecha);
          end;
          update public.clases
             set categorias = v_cats,
                 creditos = coalesce(v_precio.creditos, creditos),
                 tipo_precio = coalesce(v_precio.tipo_precio, tipo_precio)
           where id = v_clase.id;
        end if;
        update public.clases
           set fecha         = v_fecha,
               duracion_min  = v_dur,
               lugares_total = greatest(v_lugares, v_activas),
               sala          = v_sala,
               nombre        = v_map.tipo,
               kumaly_tipo   = v_tipo_norm,
               imagen_url    = case
                                 when v_clase.kumaly_tipo is distinct from v_tipo_norm
                                      or v_clase.imagen_url is null
                                   then v_map.imagen_url
                                 else imagen_url
                               end
         where id = v_clase.id
         returning * into v_clase;
        v_actualizadas := v_actualizadas + 1;
      end if;
    end if;

    -- Lugares libres con lo que dice Kumaly, si lo manda (misma cuenta que la
    -- ocupación: lo de Kumaly + lo nuestro que todavía no confirmó).
    if v_ocupados is not null and v_clase.id is not null then
      select count(*) into v_pendientes
        from public.reservas r
        join public.kumaly_envios e
          on e.reserva_id = r.id and e.evento = 'reserva' and e.estado = 'pendiente'
       where r.clase_id = v_clase.id and r.estado = 'confirmada';
      update public.clases
         set lugares_disponibles = greatest(0, coalesce(lugares_total, 0) - v_ocupados - v_pendientes)
       where id = v_clase.id;
    end if;
    v_clase := null;
  end loop;

  -- Lo que ya no está en la lista: ya no está cedido.
  for v_clase in
    select * from public.clases c
     where c.estudio_id = v_estudio
       and c.kumaly_clase_id is not null
       and not coalesce(c.cancelada, false)
       and c.fecha > v_ahora
       and (v_desde is null or c.fecha::date >= v_desde)
       and (v_hasta is null or c.fecha::date <= v_hasta)
       and not (c.kumaly_clase_id = any(v_ids))
     order by c.fecha
  loop
    v_r := public._kumaly_sacar_clase(v_clase.id);
    v_sacadas := jsonb_set(v_sacadas, array[v_r],
                           to_jsonb(coalesce((v_sacadas->>v_r)::int, 0) + 1));
  end loop;

  update public.kumaly_estudios
     set clases_hasta = coalesce(v_hasta, v_max_fecha::date, clases_hasta),
         clases_recibidas_at = now()
   where estudio_id = v_estudio;

  return jsonb_build_object(
    'http', 200, 'ok', true,
    'recibidas', jsonb_array_length(v_lista),
    'creadas', v_creadas,
    'actualizadas', v_actualizadas,
    'adoptadas', v_adoptadas,
    'movidas', v_movidas,
    'suspendidas', v_suspendidas,
    'ya_empezadas', v_pasadas,
    'sacadas', v_sacadas,
    'sin_precio', to_jsonb(v_sin_precio),
    'tipos_sin_configurar', to_jsonb(v_sin_config)
  );
end;
$$;

-- 5. Ocupación: por clase_id y con 503 para lo que todavía no generamos -------

create or replace function public._kumaly_ocupacion(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_estudio    bigint;
  v_inicio     timestamptz;
  v_fecha      timestamp;
  v_sala       text;
  v_kid        text;
  v_ids        bigint[];
  v_clase      public.clases%rowtype;
  v_ahora      timestamp := (now() at time zone 'America/Argentina/Buenos_Aires');
  v_ocupados   int;
  v_pendientes int;
  v_libres     int;
  v_cancelacion jsonb;
  v_recibe     boolean;
  v_hasta      date;
begin
  v_estudio := public._kumaly_entero(p->'estudio_id');
  if v_estudio is null then
    return jsonb_build_object('http', 400, 'error', 'falta_estudio_id');
  end if;
  if not public._kumaly_activo(v_estudio) then
    return jsonb_build_object('http', 403, 'error', 'estudio_no_integrado');
  end if;

  v_inicio := public._kumaly_parse_iso(p->>'inicio');
  if v_inicio is null then
    return jsonb_build_object('http', 400, 'error', 'inicio_invalido',
      'detalle', 'ISO 8601 con el huso escrito, por ejemplo 2026-11-19T18:00:00-03:00');
  end if;
  v_fecha := v_inicio at time zone 'America/Argentina/Buenos_Aires';
  v_sala := public._kumaly_sala(p->>'sala');
  v_kid := nullif(btrim(coalesce(p->>'clase_id', '')), '');

  -- 9/12: si trae el id de Kumaly y la clase la creó la integración, es esa.
  if v_kid is not null then
    select array[c.id] into v_ids
      from public.clases c
     where c.estudio_id = v_estudio and c.kumaly_clase_id = v_kid;
  end if;

  if v_ids is null then
    -- Candidatas: las clases del estudio a esa hora. Primero las vigentes; si
    -- no hay ninguna, las canceladas (así un cancelada:true repetido sigue
    -- contestando ya_cancelada).
    select array_agg(c.id order by c.id) into v_ids
      from public.clases c
     where c.estudio_id = v_estudio
       and c.fecha = v_fecha
       and not coalesce(c.cancelada, false);
    if v_ids is null then
      select array_agg(c.id order by c.id) into v_ids
        from public.clases c
       where c.estudio_id = v_estudio
         and c.fecha = v_fecha;
      if v_ids is not null then
        if coalesce((p->>'cancelada')::boolean, false) then
          return jsonb_build_object('http', 200, 'ok', true, 'clases', v_ids, 'ya_cancelada', true);
        end if;
        return jsonb_build_object('http', 200, 'ok', true, 'clases', v_ids,
                                  'ignorado', 'clase_cancelada');
      end if;
    end if;
  end if;

  if v_ids is null then
    -- 9/12: en un estudio que recibe la lista de clases, una clase futura
    -- que cae DESPUÉS de lo último que nos mandaron puede estar cedida y
    -- todavía no generada: 503 para que Kumaly la reintente. Dentro de lo ya
    -- recibido, si no la tenemos es que no está cedida: 404 definitivo.
    select e.clases_desde_kumaly, k.clases_hasta
      into v_recibe, v_hasta
      from public.estudios e
      join public.kumaly_estudios k on k.estudio_id = e.id
     where e.id = v_estudio;
    if coalesce(v_recibe, false)
       and v_fecha > v_ahora
       and (v_hasta is null or v_fecha::date > v_hasta) then
      return jsonb_build_object('http', 503, 'error', 'clase_todavia_no_generada',
        'fecha', v_fecha, 'clases_hasta', v_hasta);
    end if;
    return jsonb_build_object('http', 404, 'error', 'clase_no_encontrada',
      'fecha', v_fecha, 'sala', p->>'sala');
  end if;

  -- Una sola a esa hora: es esa, diga lo que diga la sala (18/11: así no
  -- dependemos de que el estudio escriba el nombre igual que su sistema de
  -- turnos). Dos o más: la sala desempata.
  if array_length(v_ids, 1) > 1 then
    select array_agg(c.id order by c.id) into v_ids
      from public.clases c
     where c.id = any(v_ids)
       and public._kumaly_sala(c.sala) is not distinct from v_sala;
    if v_ids is null then
      return jsonb_build_object('http', 404, 'error', 'clase_no_encontrada',
        'fecha', v_fecha, 'sala', p->>'sala',
        'detalle', 'hay varias clases a esa hora y ninguna tiene esa sala');
    end if;
    if array_length(v_ids, 1) > 1 then
      return jsonb_build_object('http', 409, 'error', 'clase_ambigua', 'clases', v_ids);
    end if;
  end if;

  select * into v_clase from public.clases where id = v_ids[1] for update;

  -- Clase suspendida por el estudio.
  if coalesce((p->>'cancelada')::boolean, false) then
    if coalesce(v_clase.cancelada, false) then
      return jsonb_build_object('http', 200, 'ok', true, 'clase_id', v_clase.id, 'ya_cancelada', true);
    end if;
    if v_clase.fecha <= v_ahora then
      return jsonb_build_object('http', 422, 'error', 'clase_ya_empezo', 'clase_id', v_clase.id);
    end if;
    perform set_config('aura.origen', 'kumaly', true);
    v_cancelacion := public._cancelar_clase_y_devolver(v_clase.id);
    perform set_config('aura.origen', '', true);
    return jsonb_build_object('http', 200, 'clase_id', v_clase.id) || v_cancelacion;
  end if;

  if public._kumaly_entero(p->'ocupados') is null
     or public._kumaly_entero(p->'ocupados') < 0 then
    return jsonb_build_object('http', 400, 'error', 'ocupados_invalido');
  end if;
  v_ocupados := public._kumaly_entero(p->'ocupados')::int;

  if coalesce(v_clase.cancelada, false) then
    return jsonb_build_object('http', 200, 'ok', true, 'clase_id', v_clase.id,
                              'ignorado', 'clase_cancelada');
  end if;

  -- Nuestras reservas que Kumaly todavía no confirmó: no están en su total.
  select count(*) into v_pendientes
    from public.reservas r
    join public.kumaly_envios e
      on e.reserva_id = r.id and e.evento = 'reserva' and e.estado = 'pendiente'
   where r.clase_id = v_clase.id and r.estado = 'confirmada';

  v_libres := greatest(0, coalesce(v_clase.lugares_total, 0)::int - v_ocupados - v_pendientes);
  update public.clases set lugares_disponibles = v_libres where id = v_clase.id;

  return jsonb_build_object('http', 200, 'ok', true, 'clase_id', v_clase.id,
    'lugares_total', v_clase.lugares_total, 'ocupados', v_ocupados,
    'pendientes', v_pendientes, 'lugares_disponibles', v_libres);
end;
$function$;

-- 6. Entrada: suma el evento de clases ----------------------------------------

create or replace function public.kumaly_recibir(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_res jsonb;
  v_recibido timestamptz := now();
begin
  begin
    if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
      v_res := jsonb_build_object('http', 400, 'error', 'cuerpo_invalido');
    elsif p_payload->>'evento' = 'asistencia' then
      v_res := public._kumaly_asistencia(p_payload, v_recibido);
    elsif p_payload->>'evento' in ('clases', 'horarios') then
      v_res := public._kumaly_clases(p_payload);
    elsif p_payload ? 'estudio_id' and (p_payload ? 'ocupados' or p_payload ? 'cancelada') then
      v_res := public._kumaly_ocupacion(p_payload);
    else
      v_res := jsonb_build_object('http', 400, 'error', 'evento_desconocido');
    end if;
  exception when others then
    -- Lo que haya hecho a medias se deshace (subtransacción). Queda anotado.
    v_res := jsonb_build_object('http', 500, 'error', 'error_interno',
                                'detalle', sqlstate || ' ' || sqlerrm);
  end;

  insert into public.kumaly_eventos (recibido_at, payload, http_status, resultado)
  values (v_recibido, p_payload, (v_res->>'http')::int, v_res);
  return v_res;
end;
$function$;

-- 7. Una sola fuente: el panel no carga clases a mano -------------------------

-- Los guards corren con los permisos del usuario del panel (tienen que mirar
-- current_user), y con esos permisos la fila del estudio puede no verse.
create or replace function public._estudio_clases_desde_kumaly(p_estudio_id bigint)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select clases_desde_kumaly from public.estudios where id = p_estudio_id), false)
$$;

create or replace function public.clases_guard_kumaly()
returns trigger
language plpgsql
set search_path to 'public'
as $$
declare
  v_desde_kumaly boolean;
begin
  -- Sólo el panel (usuarios). La integración y los crons corren como dueño.
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    v_desde_kumaly := public._estudio_clases_desde_kumaly(new.estudio_id);
    if v_desde_kumaly
       and coalesce(new.tipo, 'clase') <> 'workshop' then
      raise exception 'Las clases de tu estudio llegan solas desde Kumaly. Para sumar o cambiar una clase, hacelo en Kumaly. Workshops sí podés cargarlos acá.';
    end if;
    if new.kumaly_clase_id is not null or new.kumaly_tipo is not null then
      raise exception 'No se puede cargar una clase de Kumaly a mano.';
    end if;
    return new;
  end if;

  if old.kumaly_clase_id is not null
     and (new.fecha is distinct from old.fecha
          or new.duracion_min is distinct from old.duracion_min
          or new.lugares_total is distinct from old.lugares_total
          or new.estudio_id is distinct from old.estudio_id) then
    raise exception 'Esta clase viene de Kumaly: el día, el horario, la duración y los lugares se cambian en Kumaly.';
  end if;
  if new.kumaly_clase_id is distinct from old.kumaly_clase_id
     or new.kumaly_tipo is distinct from old.kumaly_tipo then
    raise exception 'No se puede cambiar el vínculo de una clase con Kumaly.';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_clases_guard_kumaly on public.clases;
create trigger trg_clases_guard_kumaly
  before insert or update on public.clases
  for each row execute function public.clases_guard_kumaly();

create or replace function public.horarios_fijos_guard_kumaly()
returns trigger
language plpgsql
set search_path to 'public'
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if coalesce(new.activo, true)
     and public._estudio_clases_desde_kumaly(new.estudio_id) then
    raise exception 'Las clases de tu estudio llegan solas desde Kumaly, así que la grilla de Aura queda apagada.';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_horarios_fijos_guard_kumaly on public.horarios_fijos;
create trigger trg_horarios_fijos_guard_kumaly
  before insert or update on public.horarios_fijos
  for each row execute function public.horarios_fijos_guard_kumaly();

-- 8. Admin: prender o apagar "las clases llegan de Kumaly" --------------------

create or replace function public.admin_kumaly_recibir_clases(p_estudio_id bigint, p_activo boolean)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_grilla int := 0;
begin
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'No autorizado';
  end if;
  if not exists (select 1 from public.kumaly_estudios where estudio_id = p_estudio_id) then
    raise exception 'El estudio % no está en la integración con Kumaly.', p_estudio_id;
  end if;
  update public.estudios set clases_desde_kumaly = p_activo where id = p_estudio_id;
  -- La grilla de Aura generaría clases que no existen en Kumaly.
  if p_activo then
    update public.horarios_fijos set activo = false
     where estudio_id = p_estudio_id and coalesce(activo, true);
    get diagnostics v_grilla = row_count;
  end if;
  return jsonb_build_object('ok', true, 'estudio_id', p_estudio_id,
                            'clases_desde_kumaly', p_activo,
                            'horarios_fijos_apagados', v_grilla);
end;
$$;

revoke all on function public.admin_kumaly_recibir_clases(bigint, boolean) from public, anon;
grant execute on function public.admin_kumaly_recibir_clases(bigint, boolean) to authenticated;

-- 9. Panel: foto y categorías de un tipo --------------------------------------

create or replace function public.estudio_guardar_tipo_clase(
  p_estudio_id bigint,
  p_tipo_norm text,
  p_imagen_url text,
  p_categorias text[],
  p_solo_preview boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_map      public.estudio_tipos_clase%rowtype;
  v_cats     text[];
  v_url      text := nullif(btrim(coalesce(p_imagen_url, '')), '');
  v_c        record;
  v_precio   record;
  v_foto     int := 0;
  v_precio_n int := 0;
  v_selladas int := 0;
  v_ahora    timestamp := (now() at time zone 'America/Argentina/Buenos_Aires');
begin
  if not public.es_admin_de_estudio(p_estudio_id) then
    raise exception 'No autorizado';
  end if;

  select * into v_map from public.estudio_tipos_clase
   where estudio_id = p_estudio_id and tipo_norm = p_tipo_norm
   for update;
  if not found then
    raise exception 'Ese tipo de clase no existe en tu estudio.';
  end if;

  if v_url is not null and v_url !~ '^https?://' then
    raise exception 'La foto tiene que ser un link https.';
  end if;

  select coalesce(array_agg(distinct btrim(c)), '{}'::text[]) into v_cats
    from unnest(coalesce(p_categorias, '{}'::text[])) c
   where btrim(c) <> '';
  if coalesce(cardinality(v_cats), 0) > 5 then
    raise exception 'Máximo 5 categorías por tipo de clase.';
  end if;
  if exists (
    select 1 from unnest(coalesce(v_cats, '{}'::text[])) c
     where not exists (select 1 from public.study_categories sc
                        where sc.nombre = c and sc.activa)
  ) then
    raise exception 'Alguna de las categorías no existe en Aura.';
  end if;
  -- Dos servicios de precio fijo juntos: servicio_precio_fijo lanza con el
  -- mismo texto que ve el estudio al editar una clase.
  perform * from public.servicio_precio_fijo(p_estudio_id, coalesce(v_cats, '{}'::text[]));

  -- Clases futuras de ese tipo. La foto cambia en todas las que tenían la
  -- del tipo (o ninguna). Categorías y precio sólo sin alumnas anotadas.
  for v_c in
    select c.*,
           exists (select 1 from public.reservas r
                    where r.clase_id = c.id
                      and coalesce(r.estado, '') in ('confirmada', 'pre_confirmada', 'presente')) as anotadas
      from public.clases c
     where c.estudio_id = p_estudio_id
       and c.kumaly_tipo = p_tipo_norm
       and c.fecha > v_ahora
       and not coalesce(c.cancelada, false)
  loop
    if v_c.imagen_url is null or v_c.imagen_url is not distinct from v_map.imagen_url then
      if v_url is distinct from v_c.imagen_url then
        v_foto := v_foto + 1;
        if not p_solo_preview then
          update public.clases set imagen_url = v_url where id = v_c.id;
        end if;
      end if;
    end if;
    if coalesce(v_c.categorias, '{}'::text[]) is distinct from v_cats then
      if v_c.anotadas then
        v_selladas := v_selladas + 1;
      else
        v_precio_n := v_precio_n + 1;
        if not p_solo_preview then
          select * into v_precio from public._kumaly_precio(p_estudio_id, v_cats, v_c.fecha);
          update public.clases
             set categorias = v_cats,
                 creditos = coalesce(v_precio.creditos, creditos),
                 tipo_precio = coalesce(v_precio.tipo_precio, tipo_precio)
           where id = v_c.id;
        end if;
      end if;
    end if;
  end loop;

  if not p_solo_preview then
    update public.estudio_tipos_clase
       set imagen_url = v_url, categorias = nullif(v_cats, '{}'::text[]), updated_at = now()
     where estudio_id = p_estudio_id and tipo_norm = p_tipo_norm;
  end if;

  return jsonb_build_object('ok', true, 'preview', p_solo_preview,
    'clases_foto', v_foto, 'clases_categoria', v_precio_n,
    'clases_selladas', v_selladas);
end;
$$;

revoke all on function public.estudio_guardar_tipo_clase(bigint, text, text, text[], boolean) from public, anon;
grant execute on function public.estudio_guardar_tipo_clase(bigint, text, text, text[], boolean) to authenticated;

-- Las funciones internas no se llaman desde afuera.
revoke all on function public._kumaly_clases(jsonb) from public, anon, authenticated;
revoke all on function public._kumaly_sacar_clase(bigint) from public, anon, authenticated;
revoke all on function public._kumaly_precio(bigint, text[], timestamp) from public, anon, authenticated;
