-- Se corre con scripts/correr_prueba_sql.sh <migración> <este archivo>: aplica la
-- migración y la prueba dentro de una transacción que se deshace siempre.
create temp table r (n serial, paso text, res jsonb) on commit drop;
-- usuaria de prueba con la cuenta "recién creada"
update auth.users set created_at = now() - interval '1 day' where id = (select id from auth.users where email = 'test@aura.com');
select set_config('request.jwt.claims', json_build_object('sub', (select id from auth.users where email = 'test@aura.com'), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', (select id from auth.users where email = 'test@aura.com')::text, true);
insert into r(paso,res) select '1 debe preguntar (nueva)', to_jsonb(public.debo_preguntar_como_nos_conociste());
insert into r(paso,res) select '2 opcion invalida', public.guardar_como_nos_conociste('facebook', null);
insert into r(paso,res) select '3 guardar estudio', public.guardar_como_nos_conociste('estudio', '  Rock Studios  ');
insert into r(paso,res) select '4 fila', (select to_jsonb(x) from (select como_nos_conociste, como_nos_conociste_detalle, como_nos_conociste_at is not null as con_fecha from public.usuarios where id=(select id from auth.users where email = 'test@aura.com')) x);
insert into r(paso,res) select '5 segunda vez no pisa', public.guardar_como_nos_conociste('tiktok', null);
insert into r(paso,res) select '6 ya no pregunta', to_jsonb(public.debo_preguntar_como_nos_conociste());
-- cuenta vieja: Sofía
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.admin_users order by user_id limit 1), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', (select user_id from public.admin_users order by user_id limit 1)::text, true);
insert into r(paso,res) select '7 cuenta vieja', to_jsonb(public.debo_preguntar_como_nos_conociste());
-- admin de estudio nueva
update auth.users set created_at = now() - interval '1 day' where id = (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1);
select set_config('request.jwt.claims', json_build_object('sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', (select usuario_id from public.estudio_admins where estudio_id = 1 and rol = 'admin_estudio' order by usuario_id limit 1)::text, true);
insert into r(paso,res) select '8 admin de estudio', to_jsonb(public.debo_preguntar_como_nos_conociste());
select n, paso, res from r order by n;
