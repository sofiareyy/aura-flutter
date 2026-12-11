-- Kumaly: la lista de clases no pisa la ocupación (11/12/2026).
--
-- Kumaly manda la lista todos los días a medianoche y la ocupación aparte.
-- Rodrigo pidió que la lista CONSERVE el último ocupados de cada clase.
-- Ya se conservaba mientras la capacidad no cambiara, pero:
--   · si cambia la capacidad, clases_resync_cupo recalcula los libres
--     sólo con las reservas de Aura y se pierde lo ocupado en Kumaly;
--   · si una clase con anotadas cambia de hora, la nueva nacía vacía.
-- Ahora el último ocupados se guarda en clases.kumaly_ocupados y la lista
-- lo vuelve a aplicar en esos dos casos.

alter table public.clases
  add column if not exists kumaly_ocupados int,
  add column if not exists kumaly_ocupados_at timestamptz;

comment on column public.clases.kumaly_ocupados is
  'Último "ocupados" que mandó Kumaly para esta clase (evento de ocupación o lista). La lista de clases lo conserva.';

-- Lo que ya llegó: el último evento de ocupación aceptado de cada clase.
update public.clases c
   set kumaly_ocupados = u.oc, kumaly_ocupados_at = u.at
  from (select distinct on (e.payload->>'estudio_id', e.payload->>'clase_id')
               (e.payload->>'estudio_id')::bigint est, e.payload->>'clase_id' kid,
               (e.payload->>'ocupados')::int oc, e.recibido_at at
          from public.kumaly_eventos e
         where e.http_status = 200
           and e.payload ? 'clase_id'
           and jsonb_typeof(e.payload->'ocupados') = 'number'
         order by e.payload->>'estudio_id', e.payload->>'clase_id', e.id desc) u
 where c.estudio_id = u.est and c.kumaly_clase_id = u.kid;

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
  v_oc_guardado int;
  v_total_antes int;
  v_recalcular boolean;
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
    v_oc_guardado := null;
    v_recalcular := false;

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
      -- Clase que ya teníamos. 11/12: lo último que dijo Kumaly de su
      -- ocupación se conserva (la lista no trae ocupados).
      v_oc_guardado := v_clase.kumaly_ocupados;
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
        v_recalcular := true;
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
        v_total_antes := v_clase.lugares_total;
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
        -- Si cambió el total, clases_resync_cupo recalcula los libres sólo con
        -- las reservas de Aura y se pierde lo ocupado en Kumaly: se rehace.
        v_recalcular := v_recalcular or v_total_antes is distinct from v_clase.lugares_total;
        v_actualizadas := v_actualizadas + 1;
      end if;
    end if;

    -- Lugares libres con lo que dice Kumaly, si lo manda (misma cuenta que la
    -- ocupación: lo de Kumaly + lo nuestro que todavía no confirmó).
    -- Si no lo manda, se conserva lo último de la ocupación: sólo se rehace
    -- la cuenta cuando algo la pisó (cambió el total o la clase se movió).
    if v_clase.id is not null
       and (v_ocupados is not null or (v_recalcular and v_oc_guardado is not null)) then
      select count(*) into v_pendientes
        from public.reservas r
        join public.kumaly_envios e
          on e.reserva_id = r.id and e.evento = 'reserva' and e.estado = 'pendiente'
       where r.clase_id = v_clase.id and r.estado = 'confirmada';
      update public.clases
         set lugares_disponibles = greatest(0, coalesce(lugares_total, 0)
                                    - coalesce(v_ocupados, v_oc_guardado) - v_pendientes),
             kumaly_ocupados    = coalesce(v_ocupados, v_oc_guardado),
             kumaly_ocupados_at = case when v_ocupados is not null then now() else kumaly_ocupados_at end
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
  update public.clases
     set lugares_disponibles = v_libres,
         kumaly_ocupados = v_ocupados,
         kumaly_ocupados_at = now()
   where id = v_clase.id;

  return jsonb_build_object('http', 200, 'ok', true, 'clase_id', v_clase.id,
    'lugares_total', v_clase.lugares_total, 'ocupados', v_ocupados,
    'pendientes', v_pendientes, 'lugares_disponibles', v_libres);
end;
$function$;
