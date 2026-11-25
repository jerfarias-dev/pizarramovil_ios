# ARCHITECTURE.md — Aula Virtual · App iOS (Pizarrón colaborativo)

**Equipo:** Móvil (iOS/Android nativo) · **Rol:** cliente front (el backend y la web React son de otros equipos)
**Docs relacionados:** `contract/asyncapi.yaml` + `contract/EVENTS.md` (contrato vivo), `docs/PLAN_FRONTEND_MOVIL.md` (plan del proyecto).

## 1. Componentes y flujo

```
SwiftUI Views ──▶ ViewModels (MVVM/UDF) ──▶ UseCases/Domain (puro) ──▶ RealtimeChannel (protocolo)
                                                                     ├── MockRealtimeChannel + ServerCore  (HOY)
                                                                     └── WebSocketChannel → backend real  (F7)
```

- **Clean Architecture** con targets SPM que *imponen* la frontera (Domain no ve SwiftUI/Data).
- **Doble velocidad de estado:** el `ink` (60–240 Hz) fluye por `SceneStore/RoomEngine` hacia un bucle de render y **nunca** por el `UiState` de pantallas. Redux/MVI global se descartó por esto.
- **Render 3 capas** (LayeredBoardView): escena commiteada rasterizada (ImageRenderer 1.5×) + capa de trazos activos (Canvas) + overlay (cursores). El costo por frame no crece con el tamaño de la pizarra (gate: 20k pts <250 ms; medido 76 ms).
- **Input Pencil** (StrokeSamplerUIView): UIResponder `touches*` + `coalescedTouches`/`predictedTouches` sobre `UIEvent` (el SDK 27 movió esas APIs de UIGestureRecognizer), pencil-priority = palm rejection.
- **El lápiz** es un token validado por operación (`NOT_PENCIL_HOLDER` → descarte de preview); lease 60 s renovable, reclaim a los 15 s de marcado `reconnecting`, gracia roster 60 s, reingreso 15 min, cola offline durable JSON-lines, RESUME diff/snapshot + idempotencia por `clientMsgId`.

## 2. Justificación de decisiones clave

| Decisión | Problema | Alternativas consideradas | Por qué gana |
|---|---|---|---|
| **Swift + SwiftUI nativo** (no Flutter/RN multiplataforma) | El reto del proyecto es el canvas: 150 ms de render interval con lápiz de 240 Hz, coalescing, predicción y palm rejection | Flutter (canvas de alta frecuencia depende del thread de UI propio; soporte stylus histórico débil), RN (bridge/JS overhead por frame) | Acceso directo a `UIEvent`/CoreGraphics/Metal-offscreen; sin runtime extra. Riesgo honesto: 2 codebases → mitigado por contrato + fixtures doradas idénticas y paridad por fase. **Documentado, no prometido a ciegas:** la elección se sustenta con los benchmarks de esta app (BENCH 76 ms @20k pts en escena de 500 trazos). |
| **WebSocket** (canal único, 3 canales lógicos) | Interoperabilidad con la web React (navegadores solo tienen WS estándar) y validación server-side por operación | gRPC (sin soporte navegador), MQTT (ok, dependerá del backend), WebRTC-DC (reservado para media) | Envolucro JSON v0.3 con migración binaria prevista; `doc` confiable/`ephemeral` descartable/`control`. |
| **Mundo virtual 2048×1152 + páginas** | Móvil y web tienen resoluciones/cámaras distintas; los trazos deben coincidir pixel a pixel | Enviar píxeles (roto), CRDT Yjs (complejidad sin necesidad aún) | Coordenadas siempre en world space; el cliente solo transforma. Consistencia: lista ordenada de ops + `seq` servidor. |
| **Cola offline durable + acks por lote** | El usuario pidió que un corte NO saque al alumno de golpe y que sus datos se conserven | Perder ops (no), reenvío sin dedupe (duplicados) | Escalerola 0.5–8 s ±20%, expulsión solo tras gracia; purga solo por `doc.ack`; `clientMsgId` idempotente (test `testIdempotentReflushAppliesOnce`). |

## 3. Requisitos implícitos (identificados, no estaban en la descripción)

1. **Reloj/lease del lápiz** (duración y renovación) — acordado con backend en `session.grace`.
2. **Retiro del lápiz por expulsión** con lápiz en mano — implementado (`expel()`).
3. **Anti-duplicado de ops offline** (idempotencia) — implementado + testeado.
4. **Límite de tiles animados en llamada** (memoria/batería con 60 participantes) — MockCallEngine limita 6; la web debe aplicar política igual.
5. **Ventana de retención de eventos para diffs** — `retentionMs`; si expira → snapshot.
6. **Paridad de suavizado visual** (misma curva Bézier de punto-medio + RDP ε=5.1) en iOS/Android/web — especificada en contract/ y verificada en tests de ambas.
7. **El admin NO puede entrar a la app móvil** (login lo rechaza; admin vive en web).

## 4. Persistencia y estados temporales

| Dato | Dónde | Vida |
|---|---|---|
| Sesión (auth) | UserDefaults (F7: Keychain) | hasta logout |
| Cola offline | Application Support `offline_queue.jsonl` | hasta ACK |
| Escena cacheada | RAM (layer raster) + snapshot del servidor al entrar | sesión |
| Grabación exportada | tmp `strokes_*.json` (formato contrato) | usuario decide |

## 5. Calidad

- Tests SwiftPM: escalerola exacta, reclaim, exclusividad del lápiz, idempotencia, cola, RDP, pipeline de stroke (`swift test`, gate CI).
- Benchmarks versionados en test (`EngineBenchTests`), exportables para el informe de reto 150 ms.
- Contrato: `contract-sync-check` por SHA-256 con el repo Android (misma fuente de verdad).

## 6. Pendientes / riesgo conocido
- Media real en llamada **solo** si el backend elige SFU con SDK nativo (recomendación: LiveKit) — hoy UI mockeada 100 %.
- Auto-ocultado de chrome al dibujar (inmersivo fino) — fase 6.
- El `render interval` exacto en pantalla (no solo CPU del motor) se instrumenta con os_signpost en el dispositivo del demo final.
