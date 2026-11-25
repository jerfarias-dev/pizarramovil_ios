# Eventos del protocolo — hoja de referencia rápida (v0.3)

## Máquina de estados del LÁPIZ (servidor autoritativo)

```
FREE ──take──▶ HELD(owner, lease 60s, renovable por trazo emitido)
HELD ──release──▶ FREE
HELD ──lease sin renovar──▶ EXPIRED → FREE      (pencil.expired)
HELD + holder pasa a presence.reconnecting ──15s──▶ FREE  (pencil.reclaim; el tablero nunca queda bloqueado)
take sobre HELD ──▶ pencil.denied (cola opcional OFF en v0)
maestro ──pencil.grant(userId) / pencil.revoke──▶ transferencia inmediata
```

## Protocolo OFFLINE / RESUME (ver plan §5.5)

| t | Evento | Cliente | Servidor |
|---|--------|---------|----------|
| t0 | se pierde red | inicia escalerola 0.5/1/2/4/8/8/8s + jitter; UI `reconnecting`; **input habilitado → cola durable** | — |
| t+12s | ping timeout | — | marca `presence.reconnecting` (gris a los demás), **mantiene suscripción de entrega** |
| t+27s | reclaim lápiz | si era mío: UI "el lápiz se liberó" | `pencil.reclaim → FREE` |
| t+45s | escalerola agotada | UI `offline_local`, retry lento 15s | — |
| t+72s | gracia agotada | UI `expulsado` (reingreso posible) | expulsión de roster |
| reingreso < 15 min | `auth` + `session.resume{lastAckedSeq}` | overlay "sincronizando" ≤2s, luego flush idempotente de cola | responde **diff** (retención 5 min) o **snapshot**; ops de ex-holder rechazadas `SESSION_EXPIRED` hasta re-join |

**Reglas de oro:** el servidor SIEMPRE gana la escena; la cola se purga solo por `doc.ack{ackedSeq}`; `clientMsgId` garantiza idempotencia en re-flushs; trazo a medias = `stroke.points{interrupted:true}` + `stroke.end` al reconectar (se completa tal cual, sin duplicar).

## Catálogo de tipos por canal

| `doc` | `ephemeral` | `control` |  
|---|---|---|
| stroke.begin / stroke.points / stroke.end (+interrupted) | cursor.move | session.join / session.leave |
| shape.create / text.set / object.move / erase / board.clear | presence.update (mic/cam/hand) | session.resume / session.resumed | session.end · session.paused|resumed (auto por expulsión docente) |
| page.add / page.delete / page.goto | reaction.add | pencil.take/release/renew/grant/revoke |
| undo / redo | call.tile (fase LiveKit) | pencil.granted/denied/released/expired/reclaimed |
| snapshot / doc.ack / op.rejected | | session.grace / session.paused / session.resumed |
| | | heartbeat.ping / heartbeat.pong |

## Códigos de error cliente (AppError codes del dominio mobile)
`NET_OFFLINE` (sin ruta OS) · `LADDER_EXHAUSTED` · `SESSION_EXPIRED` (expulsado) · `REJOIN_WINDOW_CLOSED` · `NOT_PENCIL_HOLDER` (op rechazada) · `SCENE_STALE` (diff insuficiente → snapshot) · `QUEUE_FULL` (cola 200 ev/2MB → solo lectura)

## Negociación de capacidades
Handshake HTTP `POST /v1/auth/ws-token` devuelve `{wsUrl, tokenId, grace{...}, capabilities:["pages","interrupted","ack"]}`. Clientes con `v` mayor al soportado por el servidor: error de upgrade (UI "actualiza la app").
