-- Se corre con scripts/correr_prueba_sql.sh <migración> <este archivo>: todo se deshace.
-- Prueba de 20261211130000_kumaly_conservar_ocupados.sql. Estudio de prueba: Clic Pilates (1).
create temp table r (n serial, paso text, res jsonb) on commit drop;
update public.kumaly_estudios set activo = true where estudio_id = 1;
select public.admin_kumaly_recibir_clases(1, true);
insert into public.estudio_servicios_precio (estudio_id, servicio, creditos, activo) values (1, 'Pilates', 14, true);

-- 1. Lista: A y B, 5 lugares, sin ocupados.
insert into r(paso,res) select '01 lista', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","desde":"2026-12-11","clases":[
 {"clase_id":"A","inicio":"2026-12-20T08:00:00-03:00","fin":"2026-12-20T08:50:00-03:00","tipo":"Reformer","nombre":"DOM 8","capacidad":5,"lugares_aura":5},
 {"clase_id":"B","inicio":"2026-12-20T09:00:00-03:00","fin":"2026-12-20T09:50:00-03:00","tipo":null,"nombre":"DOM 9","capacidad":5,"lugares_aura":5}]}') - 'tipos_sin_configurar';
-- 2. Ocupación aparte: A 3, B 2.
insert into r(paso,res) select '02a ocup A', public.kumaly_recibir('{"estudio_id":"1","clase_id":"A","inicio":"2026-12-20T08:00:00-03:00","ocupados":3}');
insert into r(paso,res) select '02b ocup B', public.kumaly_recibir('{"estudio_id":"1","clase_id":"B","inicio":"2026-12-20T09:00:00-03:00","ocupados":2}');
-- 3. Reserva de Aura en B (queda confirmada; sin envío pendiente en la prueba).
insert into r(paso,res) select '03 reserva B', public.apply_reservation((select id from auth.users where email = 'test@aura.com'), (select id from public.clases where estudio_id=1 and kumaly_clase_id='B')::int, 'AURA-TESTKUMA-1-1-0002', 0);
insert into r(paso,res) select '03b antes', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'nombre',nombre,'tot',lugares_total,'libres',lugares_disponibles,'koc',kumaly_ocupados) order by kumaly_clase_id) from public.clases where estudio_id=1 and kumaly_clase_id is not null);
-- 4. Lista de medianoche igual: tiene que conservar (A 2 libres, B 2 libres).
insert into r(paso,res) select '04 lista igual', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","desde":"2026-12-11","clases":[
 {"clase_id":"A","inicio":"2026-12-20T08:00:00-03:00","fin":"2026-12-20T08:50:00-03:00","tipo":"Reformer","capacidad":5,"lugares_aura":5},
 {"clase_id":"B","inicio":"2026-12-20T09:00:00-03:00","fin":"2026-12-20T09:50:00-03:00","tipo":null,"nombre":"DOM 9","capacidad":5,"lugares_aura":5}]}') - 'tipos_sin_configurar';
insert into r(paso,res) select '04b', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'tot',lugares_total,'libres',lugares_disponibles) order by kumaly_clase_id) from public.clases where estudio_id=1 and kumaly_clase_id is not null);
-- 5. Capacidad de A pasa a 6 y B se mueve a las 10 (tiene la reserva de Aura).
--    Esperado: A 6-3 = 3 libres. B nueva: 5-2 = 3 libres; la vieja se suspende.
insert into r(paso,res) select '05 cambia cap y hora', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","desde":"2026-12-11","clases":[
 {"clase_id":"A","inicio":"2026-12-20T08:00:00-03:00","fin":"2026-12-20T08:50:00-03:00","tipo":"Reformer","capacidad":6,"lugares_aura":6},
 {"clase_id":"B","inicio":"2026-12-20T10:00:00-03:00","fin":"2026-12-20T10:50:00-03:00","tipo":null,"nombre":"DOM 9","capacidad":5,"lugares_aura":5}]}') - 'tipos_sin_configurar';
insert into r(paso,res) select '05b', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'fecha',fecha,'canc',cancelada,'tot',lugares_total,'libres',lugares_disponibles,'koc',kumaly_ocupados) order by id) from public.clases where estudio_id=1 and fecha >= '2026-12-20' and fecha < '2026-12-21');
-- 6. Si la lista SÍ trae ocupados, manda la lista: A ocupados 1 -> 5 libres.
insert into r(paso,res) select '06 lista con ocupados', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","desde":"2026-12-11","clases":[
 {"clase_id":"A","inicio":"2026-12-20T08:00:00-03:00","fin":"2026-12-20T08:50:00-03:00","tipo":"Reformer","capacidad":6,"lugares_aura":6,"ocupados":1},
 {"clase_id":"B","inicio":"2026-12-20T10:00:00-03:00","fin":"2026-12-20T10:50:00-03:00","tipo":null,"nombre":"DOM 9","capacidad":5,"lugares_aura":5}]}') - 'tipos_sin_configurar';
insert into r(paso,res) select '06b', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'libres',lugares_disponibles,'koc',kumaly_ocupados) order by kumaly_clase_id) from public.clases where estudio_id=1 and kumaly_clase_id is not null);
-- 7. Las clases reales de PHS no cambiaron con la migración (backfill).
insert into r(paso,res) select '07 PHS', (select jsonb_build_object('con_koc', count(kumaly_ocupados), 'mal', count(*) filter (where kumaly_ocupados is not null and lugares_disponibles <> greatest(0, lugares_total - kumaly_ocupados))) from public.clases where estudio_id=70 and kumaly_clase_id is not null and fecha > now() at time zone 'America/Argentina/Buenos_Aires');
select n, paso, res from r order by n;
