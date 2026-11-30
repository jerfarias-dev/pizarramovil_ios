# Aula Virtual — App iOS (Pizarra Colaborativa)

App nativa **Swift + SwiftUI** para alumno/maestro del pizarrón colaborativo en tiempo real
(Curso Laravel Avanzado UVEG). El modo predeterminado es MOCK. También hay transportes para el contrato v0.4
(WebSocket y Laravel/Reverb), y un adaptador experimental para el backend Innovación.

## Requisitos
- Xcode 15+ (probado con 16/27), Swift 5.9+, iOS 16 mínimo.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

## Ejecutar en local
```bash
brew install xcodegen
xcodegen generate                 # produce PizarraApp.xcodeproj desde project.yml
xcodebuild -project PizarraApp.xcodeproj -scheme PizarraApp \
  -destination 'generic/platform=iOS Simulator' build
swift test --package-path Packages/PizarraKit   # tests de dominio (offline/lápiz/cola)
```
En Xcode: abre `PizarraApp.xcodeproj`, selecciona un simulador y Run.

## Cuentas demo (mock)
- **Alumno:** `22003456@uveg.edu.mx` — cualquier pass ≥4 caracteres.
- **Maestro:** `cmendez@uveg.edu.mx` — idem. (Admin no puede: usa la plataforma web.)
- En la pantalla de login hay accesos rápidos a ambos.

## Qué funciona ya (F0–F1)
- Login + "recordar sesión" (persistido), salto a home por rol.
- Home alumno ("Mis clases" con % de progreso) y maestro (sesiones + iniciar/abrir pizarra).
- Entrar a **MAT-101** abre la sala landscape con la escena "Ecuación cuadrática" de los mockups.
- Sala: **lápiz de turno** (tomar/soltar, bloqueo "solo vista" si lo tiene otro), herramientas
  (lápiz, goma, forma, deshacer), **páginas 1/N**, zoom, participantes (chip + sheet), badge de conexión.
- **Retos clave de red ya vivos** (botones QA en la barra inferior de la sala):
  - **Cortar red** → escalerola de reintentos (0.5/1/2/4/8s) + UI "reconectando…", dibujar sigue
    funcionando vía **cola offline durable**, el servidor simulado libera tu lápiz a los ~27s y te
    **expulsa** al agotar la gracia (60s). Tus trazos quedan guardados.
  - **Restaurar** → reconexión + **RESUME** (diff/idempotencia) + **flush** de la cola + **reingreso**.
  - Prueba el caso "maestro expulsado → clase pausada" (pendiente de acuerdo grupal, ver docs/PLAN_FRONTEND_MOVIL.md D-Offline-2).

## Arquitectura (resumen)
```
presentation (SwiftUI + ViewModels MVVM)
      ↓  usa
domain    (Model, Repositories, Board, Pencil, Realtime, ConnectionStateMachine, UseCases)  ← puro
      ↑  implementa
data      (Mock: ServerCore + SimulatedRoomBus + JsonlOfflineQueue + Fixtures)
```
El **ink de alta frecuencia no pasa por el store global** (doble velocidad de estado).
Contrato de eventos y fixtures compartidos en `contract/` (mismo SHA que Android; ver CI `contract-sync-check`).

## Conexión al backend (preparada desde hoy)
El canal real `WebSocketChannel` ya existe y está testeado. Para correr contra el ref-server local o el backend del equipo:
```bash
node contract/tools/ref-server/ref-server.mjs 9001      # (o el host del backend real)
# Xcode → Edit Scheme → Arguments: --backend-ws ws://localhost:9001
bash qa_conformance.sh                                   # suite propia + self-conformance
```
Tres modos de backend (cero cambios de UI):
```bash
# 1) mock (default)
# 2) ws crudo contra el ref-server: --backend-ws ws://localhost:9001
# 3) Laravel 13 + Reverb (Pusher): --backend-reverb ws://host:6001/app/KEY --api http://host:8081 --key KEY
#    (con --api Y --backend-reverb = modo LARAVEL: ops por HTTP + recibir por Reverb)
```
Sin flag, la app funciona 100% con mocks (default del curso).

## Estado del roadmap
**F0** fundaciones ✅ · **F1** acceso+clases ✅ · **F2** canvas 3 capas ⭐✅ · **F3** lápiz+realtime mock ⭐✅ ·
**F4** llamada UI + perfiles DISCONNECT ✅ · **F5** pulido (parcial) · **F6** entregables ✅ · **F7** backend real ⬜.
Detalle: `docs/PLAN_FRONTEND_MOVIL.md` (repositorio raíz del proyecto).


## Integración experimental con backend Innovación (Fastify)

Activación explícita; no reemplaza Laravel/Reverb ni el modo MOCK.
Implementa login por `/api/auth/login`, restauración por `/api/auth/me`, logout,
cookie `aula_session` aislada por servidor y consulta de aulas por UUID.
El WebSocket `/api/classrooms/:id/ws` permite ver los trazos remotos y recuperar
el estado al reconectar. Convierte el mundo 1600×900 a 2048×1152.

**Solo lectura:** no publica trazos, ACKs ficticios, turnos ni operaciones offline.
Los controles de edición y llamada se ocultan. Faltan catálogo de materias,
turnos con vencimiento y confirmación/reconciliación de operaciones en el backend.
La lista de UUID se separa con comas y cada aula se valida con la sesión real;
no se muestran materias ni trazos de fixtures en este modo. Un error de cualquier
aula detiene la carga de la lista y muestra el mensaje del servidor.

Tras compilar e instalar, cerrar completamente la app y ejecutar:

```bash
xcrun simctl launch booted mx.uveg.aulavirtual.pizarra \
  --backend-innovacion --api http://127.0.0.1:4002 \
  --innovacion-classrooms UUID_REAL_DEL_AULA \
  --innovacion-origin http://localhost:3000
```

Para equipos físicos, sustituir la dirección por la IP LAN del Mac y el puerto
por el de su API. `Origin` debe coincidir con un valor de `CORS_ORIGIN`; se exige
en producción y no sustituye la cookie ni los permisos. El servidor debe usar
`AUTH_DEV_USER=` vacío para probar autenticación real. La cookie debe llamarse
`aula_session`; en producción usar HTTPS/WSS. Solo se persiste al marcar recordar.
Los accesos rápidos cambian a las cuentas del backend Innovación en este modo
 (su seed: `profesor.demo` o
`alumno.demo`, contraseña `Demo1234!`). No ejecutar su seed sobre datos compartidos.

Las pruebas de contrato cubren cookies, errores, roles, coordenadas y observación.
La prueba real se habilita con `INNOVACION_API=http://127.0.0.1:4002` e
`INNOVACION_CLASSROOM=UUID_REAL_DEL_AULA` antes del comando de tests habitual.
Usa una base exclusiva con el seed demo: abre dos sockets como profesor, publica
un trazo temporal, comprueba su recepción nativa y lo elimina. No usar esta prueba
contra una clase real.

Para preparar una sesión manual en un iPad, `InnovacionUITests/testPrepareManualClassroom`
acepta `INNOVACION_UI_API` e `INNOVACION_UI_CLASSROOM` en el entorno del runner
(`EnvironmentVariables` del `.xctestrun`). Inicia sesión como `profesor.demo`, abre
el aula y comprueba el indicador vivo. Usa el acceso rápido de profesor de Innovación, que rellena sus credenciales demo.
Al finalizar el test, se puede relanzar la app con los mismos argumentos y
`--qa-open-class UUID_REAL_DEL_AULA --qa-chrome-always` para dejarla en la sala
con la sesión recordada.
