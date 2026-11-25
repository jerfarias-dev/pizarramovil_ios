# REVERB MAPPING — backend objetivo: **Laravel 13 + Reverb** (equivalencia Node de referencia)

> Destinatarios: equipo backend. Los clientes iOS y Android YA implementan este mapeo
> (clase `ReverbPusherChannel` en ambos repos, testeada; hoy apunta al Node de referencia,
> mañana a Laravel 13 con cambiar la URL). Si Reverb emite exactamente
> esto, las apps funcionan sin tocar una línea de UI. Fuente de verdad semántica:
> `asyncapi.yaml` v0.4 — este documento SOLO traduce ese contrato a canales Reverb.

## 1. Transporte
- WebSocket: **Laravel Reverb** (Laravel 13), protocolo Pusher v7 (`ws://host:6001/app/{KEY}?protocol=7`).
- HTTP: superficie idéntica a `HTTP_API.md` (rutas `/api/*` en `routes/api.php` + Sanctum).
- Suscripción: 3 canales **private** por sesión; auth por `POST /broadcasting/auth`
  (Sanctum bearer) devolviendo `{auth}` — estándar de Laravel, nada custom.

| Canal | Nombre | Propósito |
|---|---|---|
| board | `private-board.{sessionId}` | ops de escena (confiable, secuenciado) |
| ctl | `private-ctl.{sessionId}` | lápiz, resume, session |
| eph | `private-eph.{sessionId}` | cursores/presencia/reacciones (descartables) |

## 2. Mensajes cliente→servidor (client events, habilitar en `channels.php`)
Un solo shape, contenido idéntico al `d` del asyncapi:
- `client-op`   (board): `{"type":"stroke.begin|stroke.points|stroke.end|text.set|erase|page.*|undo", "d":{…}, "clientMsgId":"uuid"}`
- `client-ctl`  (ctl):   `{"type":"pencil.take|pencil.release|pencil.renew|pencil.grant|pencil.revoke|session.resume|session.end", "d":{…}}`
- `client-presence` (eph): `{"type":"presence.update|cursor.move|reaction.add", "d":{…}}`

## 3. Mensajes servidor→clientes (broadcast; NOMBRES DE EVENTO EXACTOS)
| Event | Canal | Payload | Regla |
|---|---|---|---|
| `snapshot` | board | `{sceneBaseSeq, current, pages:[{index, objects:[…]}]}` | al suscribirse y en `session.resume` sin retención |
| `op` | board | `{type, d, seq, authorId}` | **validar lápiz ANTES**: si `holderId ≠ autor` → no persistir, emitir `op-rejected` al autor |
| `board-ack` | board | `{ackedSeq, ackedClientMsgIds:[…]}` | cada lote (≤5 ops o en `stroke.end`); el cliente purga su cola offline con esto |
| `op-rejected` | board | `{code:"NOT_PENCIL_HOLDER|SESSION_EXPIRED|…", targetClientMsgId}` | solo al autor |
| `pencil-state` | ctl | `{pencil:{holderId, leaseExpiresAt, leaseEpoch}, note?}` | estado actual al entrar |
| `pencil.granted/denied/released/expired` | ctl | `{pencil, note?}` | máquina de estados del lápiz (lease 60 s renovable, **reclaim 15 s** tras detectar corte, `session.end` libera) |
| `session-status` | ctl | `{status:"live|paused|ended"}` | `paused` auto al caer el docente > gracia; `ended` con `client-ctl session.end` (solo docente); después de `ended`: rechazar joins con snapshot y emitir `session-status ended` |
| `session-resumed` | ctl | `{baseSeq}` | respuesta a `session.resume{lastAckedSeq}`: emitir antes **diff** (`op` con seq>lastAckedSeq) o snapshot si no hay retención |
| `presence`, `cursor`, `reconnecting` | eph | como `d` del asyncapi | best-effort, sin acks |

## 4. Validaciones obligatorias (server-side; la autenticación del canal NO basta)
1. Cada `client-op` que altera escena: autor == holder del lápiz vigente (lease no expirado).
2. `clientMsgId` **idempotente**: un re-flush de cola offline no debe duplicar (acá lo probamos: `testIdempotentReflushAppliesOnce` / C-suite).
3. `seq` monotónico por sesión (los clientes lo usan para diff y orden).
4. Presencia: solo miembros de la sala pueden suscribirse a `private-*.{sessionId}`.

## 5. Parámetros de gracia (los que nuestros clientes ya usan — mismo `classes.json`)
`pingTimeout 12s · reclaim 15s · rosterGrace 60s · rejoinWindow 15min · retention(diff) 5min · lease 60s`
Sugerencia: dejarlos en config de Laravel para negociar sin redeploy móvil.

## 6. Cómo verificar su implementación sin nuestros clientes
`bash qa_conformance.sh` en este repo ejecuta nuestra suite E2E contra **su** servidor si
levantan compatibilidad Pusher (Reverb vale): los mismos 10 checks del ref-server
(snapshot/lápiz/acks/reclaim/resume/end/reject-join). O apunten sus pruebas de Pest a
`contract/tools/ref-server/ref-server.mjs` como oracle de comportamiento.

## 7. HTTP pendientes (para auth real; no bloquea la demo)
- `POST /api/login` → `{token, user}` (Sanctum) — reemplaza a MockAuth en los clientes (1 archivo por plataforma).
- El bearer de `broadcasting/auth` = ese token. Hoy los clientes pasan `userId` como token placeholder.
