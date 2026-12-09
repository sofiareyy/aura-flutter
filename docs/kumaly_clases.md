# Kumaly → Aura: la lista de clases

Mismo webhook y misma clave que la ocupación y la asistencia:
`POST https://hvgqpzvornlnxmsbqnwg.supabase.co/functions/v1/kumaly-webhook`,
`Authorization: Bearer <clave>`.

## El mensaje

Cada vez que cambia algo, la **lista completa** de las clases que el estudio
le da a Aura, **con fecha y hora**. Lo que deja de aparecer, ya no está en Aura.

```json
{
  "evento": "clases",
  "estudio_id": "70",
  "desde": "2026-12-10",
  "hasta": "2026-12-24",
  "clases": [
    {
      "clase_id": "6a71c2e5f0a1b2c3d4e5f601",
      "inicio": "2026-12-14T08:00:00-03:00",
      "fin": "2026-12-14T08:50:00-03:00",
      "tipo": "Reformer",
      "nombre": "LUNES 8HS",
      "capacidad": 5,
      "lugares_aura": 5,
      "ocupados": 2
    }
  ]
}
```

| Campo | Obligatorio | Qué es |
|---|---|---|
| `clase_id` | sí | Id de **esa clase** (no del horario semanal). Fijo: si la clase cambia de hora, mismo id. |
| `inicio` | sí | ISO 8601 con el huso (`-03:00`). |
| `fin` o `duracion_min` | uno de los dos | |
| `tipo` | sí (si falta, se usa `nombre`) | Reformer, Mat… Aura le pone foto, categoría y precio por tipo. |
| `nombre` | no | Se ignora si viene `tipo`. |
| `lugares_aura` | sí (si es `null`, se usa `capacidad`) | Lugares para Aura. En PHS, la capacidad entera (compartida). |
| `ocupados` | no | Si viene, ajusta los lugares libres igual que la ocupación. |
| `sala` | no | |
| `cancelada` | no | `true` = suspendida: Aura devuelve los créditos y avisa. |
| `desde` / `hasta` | no | Si vienen, sólo se sacan las clases de ese rango que no estén en la lista. |

También se acepta `"evento": "horarios"` con la lista en `"horarios"`, siempre
que cada elemento traiga `inicio` con fecha. El patrón semanal (`"dia":
"lunes"`) se rechaza con **422**: queremos sólo clases que existan de su lado.

## Qué hace Aura

- **Clase nueva:** la crea con la foto y la categoría de su tipo. Sin foto,
  muestra la portada del estudio.
- **Clase que ya está:** actualiza hora, duración, lugares y tipo. Si cambia
  la hora y hay alumnas anotadas, la suspende (devuelve y avisa) y crea la
  nueva.
- **Clase que deja de venir:** si tiene alumnas anotadas, se suspende con
  devolución y aviso. Si no, se borra.
- **Clases que ya empezaron:** no se tocan.

## Respuestas

| Código | Cuándo | ¿Reintentar? |
|---|---|---|
| 200 | Aplicado. Trae cuántas se crearon, cambiaron y sacaron. | No |
| 400 | Lista mal armada (dice cuáles). **No se aplica nada.** | No: corregir y mandar de nuevo |
| 403 | El estudio no está conectado para recibir clases. | No |
| 409 | El estudio no tiene precio cargado en Aura. | No: avisar a Aura |
| 422 | Patrón semanal en vez de clases con fecha. | No |
| 5xx | Error nuestro. | Sí |

## Ocupación de una clase que todavía no tenemos

- Si la clase cae **después** de lo último que nos mandaron en la lista:
  **503**, reintentar **cada 15 minutos, como máximo 24 horas**.
- Si cae **dentro** de lo que ya nos mandaron y no la tenemos, no está cedida:
  **404**, no reintentar.

En la ocupación se puede mandar también `clase_id`: si viene, Aura busca la
clase por ese id antes que por la hora.
