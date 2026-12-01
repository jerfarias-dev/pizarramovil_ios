# One-pager de integración — Backend

> **Documento histórico (01/12/2026).** El backend real es `backend-innovacion` y el transporte
> Laravel/Reverb (`ReverbPusherChannel`, `LaravelHttpReverbChannel`, `HttpRepositories`) se **eliminó
> del código móvil**. Las referencias a Laravel/Reverb de este archivo solo describen el contrato v0.4.

**De:** equipo Móvil (iOS nativo + Android nativo) · **Fecha:** 25/11/2026 · **Estable:** contrato v0.4

## Qué ya está hecho (por nosotros)
- `contract/asyncapi.yaml` + `EVENTS.md`: la semántica del pizarrón (lápiz token, ops con `seq`,
  acks por lote, resume/diff, gracia y reclaim del lápiz, session end/paused).
- `contract/REVERB_MAPPING.md`: **la traducción exacta a Laravel 11/12/13 + Reverb** (3 canales
  private, 3 client events, 11 server events, validaciones). Si su backend emite/consume eso,
  **nuestras apps funcionan sin cambios**: ambos clientes incluyen `ReverbPusherChannel`
  (protocolo Pusher implementado a mano, sin SDKs, con `POST /broadcasting/auth` estándar).
- `contract/tools/ref-server/ref-server.mjs`: referencia ejecutable en Node (~250 líneas) con la
  MISMA semántica — útil como oracle para escribir sus eventos/broadcasts y sus tests de Pest.
- Suite de conformance histórica (C1–C5). `qa_conformance.sh` se retiró junto con `backend-laravel`;
  hoy se usa el `contract/tools/ref-server` incluido en esta app.

## Qué activar del lado de ustedes
1. `composer require laravel/reverb` + `php artisan reverb:install` (app key, puerto 8080 ws).
2. `routes/channels.php`: `Broadcast::channel('private-board.{sid}', fn($u,$sid)=> $u->esMiembro($sid))`
   (+ ctl/eph) y **habilitar client events** en esos callbacks (`['allow_client_events' => true]`).
3. Eventos broadcast con los nombres de REVERB_MAPPING §3 (exactos, en minúsculas con guiones).
4. Reglas §4 server-side: lápiz validado por op; idempotencia por `clientMsgId`; `seq` monotónico.
5. `POST /api/login` (Sanctum) → token → bearer para `broadcasting/auth` (móvil lo conecta en 1 archivo).

## Cómo activarlo en móvil cuando exista
- iOS: launch args `--backend-reverb ws://HOST:8080/app/KEY --api https://HOST --key KEY`
- Android: `adb shell am start -n …/.ui.MainActivity --es backend_reverb ws://HOST:8080/app/KEY --es backend_api https://HOST`
- Sin flags = modo mock (demo del curso sin backend). El token hoy es placeholder=userId;
  al existir /api/login cambiamos `MockAuthRepository` por `HttpAuthRepository` ( interfaces listas).

## Riesgos que vimos y pre-mitigamos
- Client events de Pusher tienen rate limit (~20/s por socket por canal): nuestro RDP ε=5.1
  + batching de 8 pts ≈ 3–5 events/s por usuario. Con 60 concurrentes: su listener debe
  broadcastear `op` sin Eloquent por punto (mantener escena en memoria/Redis, persistir al
  cerrar trazo/sesión). El ref-server hace exactamente ese patrón (openStrokes O(1)).
- `session-resumed{baseSeq}` debe llegar DESPUÉS del diff de `op`s perdidos (nuestro cliente
  purga cola al recibir acks; un ack tardío es inofensivo).
