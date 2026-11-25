# HTTP API — superficie que CUALQUIER backend debe exponer (Node de referencia ⇄ Laravel 13)

> El frontend móvil habla SOLO este HTTP + el WS de `asyncapi.yaml` v0.4.
> **Estado:** implementado por el equipo móvil en `backend-laravel/` (Laravel 13 + Reverb + MySQL,
> tests 10/10) y en `backend/` (Node, oráculo). Listo para que Laravel lo reemplace sin cambios de app:
> Hoy lo sirve `backend/server.mjs` (Node del equipo móvil). El objetivo final es
> **Laravel 13 + Reverb**: debe replicar estas rutas (api.php + Sanctum) y el mapeo
> `REVERB_MAPPING.md`. Cambiar de backend = cambiar la URL base en el launch flag. Sin más.

## Base: `{API}` (hoy http://host:8080 · mañana https://laravel-host/api)

| Método | Ruta | Auth | Request | Response |
|---|---|---|---|---|
| POST | `/api/login` | — | `{email\|user, password}` | 200 `{token, user}` · 401 `{error}` · 403 admin |
| GET | `/api/me` | Bearer | — | user |
| GET | `/api/users` | Bearer | — | user[] |
| GET | `/api/classes` | Bearer | — | class[] (maestro: solo suyas) |
| GET | `/api/sessions/{classId}` | Bearer | — | session `{id,classId,startedAt,code,status,pencil,participants[],countConnected,countLimit,grace}` · 404 |
| GET | `/api/sessions/{sid}/scene` | Bearer | — | scene `{sceneBaseSeq,current,pages:[{index,objects[]}]}` |
| POST | `/broadcasting/auth` | Bearer | `{channel_name, socket_id}` | `{auth}` (solo modo Reverb/Pusher) |
| GET | `/api/health` | — | — | `{ok, service, contract:"0.4"}` |

**WS**: `{WS}/v1/ws/sessions/{sid}?u={userId}&token={token}` (modo crudo Node)
o 3 canales `private-board/ctl/eph.{sid}` (modo Reverb, ver `REVERB_MAPPING.md`).

## Contratos de forma (los DTOs exactos que ya consumen iOS/Android)
- `user`: `{id,name,role:"student|teacher|admin",matricula|null,email,avatar,colorARGB,group?}`
- `class`: `{id,title,teacherId,semester,progressByStudent:{uid:0..1},isLive,nextAt|null}`
- `grace`: `{pingTimeoutMs,reclaimPencilMs,rosterGraceMs,rejoinWindowMs,retentionMs,ladderMs[],jitter}`
- objeto escena: `{type:"stroke",id,authorId,tool,color,width,points:[[x,y],…]}` |
  `{type:"text",id,authorId,content,x,y,color,size}`

## Reglas de paridad Laravel 13
1. Mismas rutas/JSON de arriba (recursos Eloquent con esos atributos; colecciones sin wrapper).
2. Tokens Sanctum (los clientes envían `Authorization: Bearer` en todo).
3. WS por **Reverb** siguiendo `REVERB_MAPPING.md` (nombres de evento exactos).
4. La suite de conformance (`qa_conformance.sh` + `conformance.test.mjs` apuntando al host) es LA puerta: 10/10 = compatible, sin tocar el frontend.

## Migración Node → Laravel 13 (checklist para el día que exista)
- [ ] Backend expone las 8 rutas de la tabla con shapes idénticos (Pest: snapshot tests de JSON).
- [ ] Reverb corriendo con channels.php según mapeo (client events habilitados).
- [ ] Los clientes SOLO cambian flags: `--api https://…` (+ modo reverb `--backend-reverb` en iOS;
      `--es api_url/backend_reverb` en Android). Cero cambios de código de UI/dominio.
- [ ] `ALLOW_ANON=0`: token obligatorio en WS (ya lo validan ambos clientes: envían `&token=`).
- [ ] Conformance 10/10 + smoke E2E de cada plataforma contra el host Laravel.
