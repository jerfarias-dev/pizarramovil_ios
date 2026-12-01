# QA CHECKLIST — Apps Móviles Aula Virtual

> **Nota de vigencia (01/12/2026).** El modo Laravel/Reverb y sus tests E2E se retiraron del código.
> Las secciones E5/E6 y C4/C5 quedan como histórico. Usa el flujo Innovación y el `contract/` local.

> Tres niveles: **① automatizado CI** (corre siempre), **② smoke E2E automatizado** (simulador/emulador), **③ manual en dispositivo real** (antes de cada demo/entrega). Registrar resultado + fecha en la tabla final.

## ① Unit/integration automatizados (CI)
| # | Check | iOS | Android |
|---|---|---|---|
| U1 | Escalerola exacta 0.5→8s y fase offlineLocal | `swift test` ✅ | `testDebugUnitTest` ✅ |
| U2 | Expulsión terminal + reingreso | ✅ | ✅ |
| U3 | networkUnavailable pausa retries; available reanuda | ✅ | ✅ |
| U4 | Lápiz exclusivo bajo contención (2 tomas → 1 holder) | `ConcurrentPencilTests` ✅ | `ConcurrentPencilTest` ✅ |
| U5 | Reclaim de lápiz post-desconexión | ✅ | ✅ |
| U6 | Idempotencia re-flush (sin duplicados) | ✅ | ✅ |
| U7 | Cola: límites, purge por ack, **persistencia post-crash** | ✅ | ✅ (`survivesProcessRestart`) |
| U8 | RDP decima >80% sin destruir forma | ✅ | ✅ |
| U9 | Bench motor: 20k pts <250/400 ms | ✅ (76) | ✅ (~60) |
| U10 | Commit-only invalidation del layer cache | ✅ | ✅ |

## ②t Conformance F7-prep (WS real contra ref-server)
| # | Check | Cómo |
|---|---|---|
| C1 | ref-server 10/10 (snapshot, lápiz, acks, reclaim, resume-diff, end, reject-join) | `node contract/tools/ref-server/conformance.test.mjs` (desde esta app) |
| C2 | iOS `WebSocketChannel` E2E (2 clientes TCP) | `swift test` con `WS_REF=1` |
| C3 | Android `WebSocketChannel` OkHttp E2E | `gradlew :app:testDebugUnitTest -Pws.ref=1` |
| C4 | App iOS modo backend real: launch arg `--backend-ws ws://localhost:9001` | README iOS |
| C5 | App Android modo backend real: `am start --es backend_ws http://localhost:9001` | README Android |

## ② Smoke E2E automatizado
| # | Flujo | Script |
|---|---|---|
| E1 | Login alumno → home → unirse → sala, lápiz en poder del docente, sin botón finalizar | `pizarramovil_ios/UITests/FlowUITests.testA` + `qa/android_smoke.py` (alumno) |
| E2 | Maestro: cortar red → chip reconectando → dibujar caído → conectar → chip vivo | `testB_OfflineQueueReconnect` + `qa/android_smoke.py --teacher` |
| E3 | Finalizar clase → overlay "La clase ha finalizado" | `testC_EndSessionLocksEveryone` + smoke maestro |
| E4 | Capturas de evidencia por paso | `qa/evidence/*.png` (Android) / snapshots XCUITest (iOS) |

**Correr:** iOS `xcodebuild test … -only-testing:PizarraAppUITests` · Android `python3 qa/android_smoke.py [--teacher]` (AVD `pizarra`, API 35).

## ③ Manual en dispositivo real (20 min antes de cada demo)
| # | Acción | Alumno | Maestro |
|---|---|---|---|
| M1 | Dibujar 2 min con Apple Pencil / S Pen: fluidez y palm rejection (apoya la mano) | | |
| M2 | Botón 🤖×1–3: bots toman el lápiz → mis herramientas se bloquean → chip "Lápiz: Lucía Bot" | | |
| M3 | Con lápiz propio: soltar → otro lo toma → reclamar | | |
| M4 | Túnel 30 s dibujando: sin pérdida visible; al volver, mis trazos aparecen en orden | | |
| M5 | Flaky (cortes continuos): app usable, chip nunca miente | | |
| M6 | Matar la app en pleno corte y reabrirla: **cola sobrevive** y se sincroniza al reconectar | | |
| M7 | Maestro se desconecta 90 s: todos ven "⏸ Clase pausada"; al volver → reanuda | | |
| M8 | Rotación retrato↔paisaje en plena clase: no corta trazo ni re-conecta | | |
| M9 | Dark mode: legibilidad de cards/chips | | |
| M10 | Voz (VoiceOver/TalkBack): al menos login, unirse, lápiz y salir son operables | | |

## Registro de bugs cazados por QA (con anti-regresión)
| # | Fecha | Síntoma | Causa raíz | Fix | Evidencia | Anti-regresión |
|---|---|---|---|---|---|---|
| B1 | 25/11 | Android: crash al hacer login (app→launcher). iOS: home vacío, sin botón Unirse | Los fixtures `classes.json` usaban clave `"color"`; ambos loaders esperaban `"colorARGB"` (Android `getString` lanza JSONException no capturado; iOS decodable falla) | Renombre de clave en el fixture canónico + sync de las 4 copias (hash único) + `optString` con fallback defensivo en Android | `qa/evidence/02_home.png` (launcher) + logcat FATAL | Test de carga de fixtures en ambas plataformas (claves obligatorias) |
| B2 | 25/11 | `shot()` del smoke rompe con binario PNG | subprocess `text=True` en datos binarios | lectura binaria directa | traceback | script versionado en `qa/` |
| B3 | 25/11 | Smoke maestro alternaba a alumno | toggle institucional pulsado 2 veces (par) | un solo tap | log smoke | — |
| B4 | 25/11 | XCUITest no compilaba | `XCUIApplication.swipe` no existe | drag por coordenadas normalizadas | log build | — |
| B5 | 25/11 | iOS se quedaba en "loading" al login (probe de estado en UI) | SPM `.process("Resources")` aplana el bundle: `url(subdirectory:"fixtures")` devolvía nil | loader con fallback raíz+subdir; **test anti-regresión** `AuthFlowTests` (login completo <4s con deadline) + `FixtureContractTests` | probe "loading" en capture; repro en `swift test` | ✅ verde |
| B6 | 25/11 | alumno veía "Tomar lápiz" debiendo estar en poder del docente | VM/RoomEngine no sembraban `pencil` desde la sesión (lo poblaban solo al primer evento) | seed `session.pencil` en VM (iOS) y RoomEngine (Android) + smoke estricto sobre nodo "Pizarrón (solo vista)" | `03_sala.png` Android + testA iOS | ✅ verde |
| B7 | 25/11 | testB/C iOS "login no apareció" | sesión "recordar" persistía entre casos (mismo dispositivo) | `bootResume` con `--uitest` limpia sesión; Android usa `pm clear` por caso | suite 3/3 | ✅ verde |
| B8 | 25/11 | crash de testB iOS `NSUnknownKeyException` | `NSPredicate("label CONTAINS…")` evaluado sobre NSString | predicados Swift puros en el test | suite 3/3 | ✅ verde |
| B10 | 25/11 | E2E backend Android: login crash | targetSdk 35 bloquea HTTP cleartext a 10.0.2.2 (UnknownServiceException) | `network_security_config.xml` con allowlist SOLO de hosts de dev (localhost/10.0.2.2/LAN) | e2e 7/7 | producción=https sin permiso extra |
| B11 | 25/11 | E2E iOS se auto-skippeaba | env vars no propagan al runner de XCUITest | gate por reachability real del backend (`/api/health`) en el propio test | test pasó al estar el backend | — |
| B9 | 25/11 | "alumno no reconecta" intermitente | el shell del emulador murió por timeout del harness (SIGTERM), no la app | emulador `nohup` desacoplado; dump de uiautomator verificado vivo | dos corridas dobles verdes tras fix | — |

## Registro
| B12 | 25/11 | iOS test Laravel: chip nunca ● vivo | handshake de canales sólo avanzaba la máquina si estaba en reconnecting/syncing; primera conexión se quedaba idle | primer-conexión → connected directo en 4 canales (raw/reverb/laravel) | testB_LaravelReverbMode PASSED (8.6 s) |
| B13 | 25/11 | retry queue congelada en attempt 0 | `linkDied()` siempre emitía linkDown (ignorado si ya reconectando) → escalerola no avanzaba | linkDied: connected→linkDown, si no→retryResult(false) (avanza ladder) ×5 canales | iOS testB + Android resume OK |
| B14 | 25/11 | node dual 2 fallos tras re-seed | clientMsgIds fijos entre corridas → idempotencia REAL deduplicaba (¡el servidor hizo lo correcto!) | RUN-id único por corrida + seed limpia board_events | dual 10/10 tras fix |
| B15 | 25/11 | tests Laravel: segundo request usaba el usuario del primero | Sanctum RequestGuard memoiza usuario entre requests del mismo proceso de test | helper `as()` con `Auth::forgetGuards()` | PizarraBoardTest 8/8 |
| B16 | 25/11 | docs-block `*/` dentro de comentario PHP | string `*/` (comodín) cerraba el blockdoc → ParseError en todos los routes | texto reescrito sin `*/` | php -l limpio |

| Fecha | Build iOS | Build And | ① | ② | ③ | Notas |
|---|---|---|---|---|---|---|
| 25/11 | 8918f03+ | 5c7fef9+ | ✅ (iOS 22/22 · And 17/17) | ✅ **iOS XCUITests 3/3 · Android smoke maestro+alumno 100%** | ⏳ pendiente dispositivo físico | bugs B1–B9 cazados y fixeados en la sesión; evidencia en `pizarramovil_android/qa/evidence/` y `03_sala.png` del fix B6 |

## Política
- Ningún fase se marca ✅ sin ① en verde y ② ejecutado en al menos una plataforma; ③ es obligatorio antes de demo al grupo.
- Todo bug encontrado aquí entra como issue con repro paso a paso y test anti-regresión al corregirse.
| 25/11 | F7-prep | F7-prep | ✅ iOS 23/23 · And 8 suites 0-f | ✅ conformance WS real (C1–C3) | — | canales WebSocket reales en ambas apps + ref-server + orquestador; sesión ref-server es por proceso → reiniciar entre suites |
| 25/11 | F7-backend | F7-backend | ✅ iOS 27 (1 skip) · And 9/9 | ✅ **backend E2E iOS passed + Android 7/7 + conformance 10/10** | — | Android cleartext-dev-fix; lease configurable; health-gate E2E; smoke con __main__ guard |
| 25/11 | laravel F7 | laravel F7 | ✅ PHP 10/10 · iOS 27 · And 9/9 | ✅ dual-client 10/10 · iOS testB Laravel ✅ · Android e2e Laravel ✅ | — | **backend Laravel 13 + Reverb + MySQL del equipo móvil funcionando**; docs/README/dev-up entregados |
