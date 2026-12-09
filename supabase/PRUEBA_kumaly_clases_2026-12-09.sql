-- Se corre con scripts/correr_prueba_sql.sh <migración> <este archivo>: aplica la
-- migración y la prueba dentro de una transacción que se deshace siempre.
-- Prueba de 20261209170000_kumaly_clases.sql contra producción, TODO dentro
-- de una transacción que se deshace al final. Estudio de prueba: Clic Pilates (1).
create temp table r (n serial, paso text, res jsonb) on commit drop;

-- Preparación
update public.kumaly_estudios set activo = true where estudio_id = 1;
insert into r(paso,res) select '00 admin prender', public.admin_kumaly_recibir_clases(1, true);
insert into public.estudio_servicios_precio (estudio_id, servicio, creditos, activo) values (1, 'Pilates', 14, true);

-- 1. Patrón semanal
insert into r(paso,res) select '01 semanal', public.kumaly_recibir('{"evento":"horarios","estudio_id":"1","horarios":[{"horario_id":"h1","dia":"lunes","inicio":"08:00","fin":"08:50","nombre":"LUNES 8HS","capacidad":5,"lugares_aura":5}]}');

-- 2. Lista inválida: no se aplica nada
insert into r(paso,res) select '02 invalida', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","clases":[{"clase_id":"A","inicio":"2026-12-15T08:00:00-03:00","fin":"2026-12-15T08:50:00-03:00","tipo":"Reformer","capacidad":5,"lugares_aura":5},{"inicio":"2026-12-15T09:00:00-03:00","duracion_min":50,"tipo":"Mat","lugares_aura":5}]}');
insert into r(paso,res) select '02b clases tras invalida', to_jsonb((select count(*) from public.clases where estudio_id=1 and kumaly_clase_id is not null));

-- 3. Lista válida: A Reformer, B Mat (con ocupados), C Reformer, P pasada
insert into r(paso,res) select '03 alta', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","hasta":"2026-12-20","clases":[
 {"clase_id":"A","inicio":"2026-12-15T08:00:00-03:00","fin":"2026-12-15T08:50:00-03:00","tipo":"Reformer","nombre":"LUNES 8HS","capacidad":5,"lugares_aura":5},
 {"clase_id":"B","inicio":"2026-12-15T09:00:00-03:00","duracion_min":50,"tipo":"Mat","nombre":"LUNES 9HS","capacidad":6,"lugares_aura":null,"ocupados":2},
 {"clase_id":"C","inicio":"2026-12-16T19:00:00-03:00","fin":"2026-12-16T19:50:00-03:00","tipo":" reformer ","nombre":"MIERCOLES 19HS","capacidad":5,"lugares_aura":5},
 {"clase_id":"P","inicio":"2026-12-01T08:00:00-03:00","fin":"2026-12-01T08:50:00-03:00","tipo":"Reformer","capacidad":5,"lugares_aura":5}]}');
insert into r(paso,res) select '03b clases', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'nombre',nombre,'fecha',fecha,'dur',duracion_min,'tot',lugares_total,'libres',lugares_disponibles,'cr',creditos,'cats',categorias,'img',imagen_url) order by kumaly_clase_id) from public.clases where estudio_id=1 and kumaly_clase_id is not null);
insert into r(paso,res) select '03c tipos', (select jsonb_agg(jsonb_build_object('norm',tipo_norm,'tipo',tipo)) from public.estudio_tipos_clase where estudio_id=1);

-- 4. Reenvío idéntico: nada nuevo
insert into r(paso,res) select '04 reenvio', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","hasta":"2026-12-20","clases":[
 {"clase_id":"A","inicio":"2026-12-15T08:00:00-03:00","fin":"2026-12-15T08:50:00-03:00","tipo":"Reformer","capacidad":5,"lugares_aura":5},
 {"clase_id":"B","inicio":"2026-12-15T09:00:00-03:00","duracion_min":50,"tipo":"Mat","capacidad":6,"lugares_aura":null,"ocupados":2},
 {"clase_id":"C","inicio":"2026-12-16T19:00:00-03:00","fin":"2026-12-16T19:50:00-03:00","tipo":"Reformer","capacidad":5,"lugares_aura":5}]}');
insert into r(paso,res) select '04b cantidad', to_jsonb((select count(*) from public.clases where estudio_id=1 and kumaly_clase_id is not null));

-- 5. El estudio configura Reformer (como Sofía, superadmin)
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.admin_users order by user_id limit 1), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', (select user_id from public.admin_users order by user_id limit 1)::text, true);
insert into r(paso,res) select '05a preview', public.estudio_guardar_tipo_clase(1, 'reformer', 'https://example.com/reformer.jpg', array['Pilates'], true);
insert into r(paso,res) select '05b guardar', public.estudio_guardar_tipo_clase(1, 'reformer', 'https://example.com/reformer.jpg', array['Pilates'], false);
insert into r(paso,res) select '05c clases', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'cr',creditos,'cats',categorias,'img',imagen_url) order by kumaly_clase_id) from public.clases where estudio_id=1 and kumaly_clase_id is not null);
do $$ begin
  perform public.estudio_guardar_tipo_clase(1, 'reformer', null, array['Pilates','Yoga'], false);
  insert into r(paso,res) values ('05d dos categorias + servicio', '"NO FALLO"');
exception when others then
  insert into r(paso,res) values ('05d dos categorias + servicio', to_jsonb(sqlerrm));
end $$;
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.sub', '', true);

-- 6. Reserva en A (test@aura.com, sin créditos) y nuevo envío SIN A y SIN C,
--    con B movida de horario. A tiene anotada -> suspensión; C -> se borra.
insert into r(paso,res) select '06a reserva', public.apply_reservation((select id from auth.users where email = 'test@aura.com'), (select id from public.clases where estudio_id=1 and kumaly_clase_id='A')::int, 'AURA-TESTKUMA-1-1-0001', 0);
insert into r(paso,res) select '06b lista sin A ni C', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","hasta":"2026-12-20","clases":[
 {"clase_id":"B","inicio":"2026-12-15T10:00:00-03:00","duracion_min":50,"tipo":"Mat","capacidad":6,"lugares_aura":6}]}');
insert into r(paso,res) select '06c estado', (select jsonb_agg(jsonb_build_object('k',kumaly_clase_id,'id',id,'fecha',fecha,'canc',cancelada) order by id) from public.clases where estudio_id=1 and fecha > '2026-12-10');
insert into r(paso,res) select '06d reserva A', (select to_jsonb(estado) from public.reservas where codigo_qr='AURA-TESTKUMA-1-1-0001');

-- 7. Ocupación: por clase_id, después de clases_hasta (503), dentro sin clase (404)
insert into r(paso,res) select '07a ocup por id', public.kumaly_recibir('{"estudio_id":"1","clase_id":"B","inicio":"2026-12-15T10:00:00-03:00","ocupados":4}');
insert into r(paso,res) select '07b ocup futura no generada', public.kumaly_recibir('{"estudio_id":"1","inicio":"2026-12-28T08:00:00-03:00","ocupados":1}');
insert into r(paso,res) select '07c ocup no cedida', public.kumaly_recibir('{"estudio_id":"1","inicio":"2026-12-17T08:00:00-03:00","ocupados":1}');

-- 8. El panel no puede cargar clases a mano ni tocar el horario de una de Kumaly
do $$ begin
  perform set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.admin_users order by user_id limit 1), 'role', 'authenticated')::text, true); perform set_config('request.jwt.claim.sub', (select user_id from public.admin_users order by user_id limit 1)::text, true);
  set local role authenticated;
  insert into public.clases (estudio_id, nombre, fecha, duracion_min, lugares_total, lugares_disponibles, creditos)
  values (1, 'a mano', '2026-12-18 08:00', 50, 5, 5, 10);
  reset role;
  insert into r(paso,res) values ('08a insert a mano', '"NO FALLO"');
exception when others then
  reset role;
  insert into r(paso,res) values ('08a insert a mano', to_jsonb(sqlerrm));
end $$;
do $$ begin
  perform set_config('request.jwt.claims', json_build_object('sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1), 'role', 'authenticated')::text, true); perform set_config('request.jwt.claim.sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1)::text, true);
  set local role authenticated;
  update public.clases set fecha = fecha + interval '1 hour' where estudio_id = 1 and kumaly_clase_id = 'B';
  reset role;
  insert into r(paso,res) values ('08b mover clase kumaly', '"NO FALLO (o RLS la oculta)"');
exception when others then
  reset role;
  insert into r(paso,res) values ('08b mover clase kumaly', to_jsonb(sqlerrm));
end $$;

do $$ declare n int; begin
  perform set_config('request.jwt.claims', json_build_object('sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1), 'role', 'authenticated')::text, true); perform set_config('request.jwt.claim.sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1)::text, true);
  set local role authenticated;
  update public.clases set descripcion = 'probando' where estudio_id = 1 and kumaly_clase_id = 'B';
  get diagnostics n = row_count;
  reset role;
  insert into r(paso,res) values ('08c editar descripcion kumaly', to_jsonb(n));
exception when others then
  reset role;
  insert into r(paso,res) values ('08c editar descripcion kumaly', to_jsonb(sqlerrm));
end $$;
-- 9. Lista vacía: no queda nada cedido
insert into r(paso,res) select '09 vacia', public.kumaly_recibir('{"evento":"clases","estudio_id":"1","clases":[]}');
insert into r(paso,res) select '09b futuras vigentes', to_jsonb((select count(*) from public.clases where estudio_id=1 and fecha > '2026-12-10' and not coalesce(cancelada,false)));

-- 10. Estudio sin el modo prendido
insert into r(paso,res) select '10 PHS sin modo', public.kumaly_recibir('{"evento":"clases","estudio_id":"70","clases":[]}');

select n, paso, res from r order by n;
