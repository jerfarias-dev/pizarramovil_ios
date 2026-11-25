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

## Estado del roadmap
**F0** fundaciones ✅ · **F1** acceso+clases ✅ (mock) · **F2** canvas motor ⬜ ·
**F3** lápiz+realtime mock ⬜ (base ya funcional) · **F4** llamada UI + hardening ⬜ ·
**F5** pulido ⬜ · **F6** entregables curso ⬜ · **F7** backend real ⬜.
Detalle: `docs/PLAN_FRONTEND_MOVIL.md` (repositorio raíz del proyecto).
