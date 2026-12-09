#!/bin/bash
# Uso: correr_prueba.sh <migracion.sql> <prueba.sql>  (todo se deshace)
S=${TMPDIR:-/tmp}
T=$(cat ~/.supabase_token)
python3 - "$1" "$2" "$S" <<'PY'
import sys
m=open(sys.argv[1]).read(); t=open(sys.argv[2]).read(); S=sys.argv[3]
t=t.replace("do $$ begin insert into r(paso,res) select '05a","do $$ begin insert into r(paso,res) select '05a")
for k in ("05a preview","05b guardar"):
    pass
import re
t=re.sub(r"insert into r\(paso,res\) select '(05[ab][^']*)', (public\.estudio_guardar_tipo_clase\([^;]*\));",
         r"do $X$ begin insert into r(paso,res) select '\1', \2; exception when others then insert into r(paso,res) values ('\1 ERROR', to_jsonb(sqlerrm)); end $X$;", t)
t=t.replace("select n, paso, res from r order by n;","do $$ begin raise exception 'RESULTADOS%', (select jsonb_agg(jsonb_build_object('p',paso,'r',res) order by n) from r)::text; end $$;")
open(S+'/run.sql','w').write("begin;\n"+m+"\n"+t+"\nrollback;\n")
PY
curl -s -m 180 -X POST https://api.supabase.com/v1/projects/hvgqpzvornlnxmsbqnwg/database/query -H "Authorization: Bearer $T" -H "Content-Type: application/json" -d "$(python3 -c 'import json,sys;print(json.dumps({"query":open(sys.argv[1]).read()}))' $S/run.sql)" > $S/out.json
python3 - "$S" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]+'/out.json'))
msg=d.get('message','') if isinstance(d,dict) else str(d)
i=msg.find('RESULTADOS')
if i<0: print(msg[:3000]); raise SystemExit
js=msg[i+10:]; js=js[:js.rfind(']')+1]
for x in json.loads(js): print(x['p'],'=>',json.dumps(x['r'],ensure_ascii=False))
PY
