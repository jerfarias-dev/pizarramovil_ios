# Aula Virtual — App iOS (Pizarra Colaborativa)

App nativa **Swift + SwiftUI** para alumno/maestro del pizarrón colaborativo en tiempo real
(Curso Laravel Avanzado UVEG). Capa de datos 100 % **mock** (sin backend); la conexión real
(F7) solo reemplaza `RealtimeChannel` sin tocar dominio ni UI.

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
