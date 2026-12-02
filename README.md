# Aula Virtual — App iOS (Pizarra Colaborativa)

App nativa **Swift + SwiftUI** para alumno/maestro del pizarrón colaborativo en tiempo real
(Curso Laravel Avanzado UVEG). El modo predeterminado es MOCK. También hay un transporte
WebSocket para el contrato v0.4 y un adaptador experimental para el backend Innovación.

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
WS_REF=1 swift test --package-path Packages/PizarraKit   # suite WS contra el oracle local
```
Tres modos de backend (cero cambios de UI):
```bash
# 1) mock (default)
# 2) Innovación (backend real): --backend-innovacion --api http://IP:4000
# 3) ws crudo contra el ref-server (solo QA): --backend-ws ws://localhost:9001
```
Sin flag, la app funciona 100% con mocks (default del curso). El modo Laravel/Reverb se retiró.

## Estado del roadmap
**F0** fundaciones ✅ · **F1** acceso+clases ✅ · **F2** canvas 3 capas ⭐✅ · **F3** lápiz+realtime mock ⭐✅ ·
**F4** llamada UI + perfiles DISCONNECT ✅ · **F5** pulido (parcial) · **F6** entregables ✅ · **F7** backend real ⬜.
Detalle: `docs/PLAN_FRONTEND_MOVIL.md` (repositorio raíz del proyecto).


## Integración experimental con backend Innovación (Fastify)

Backend verificado: `cdbf2f8` (2026-11-30), guía `docs/API-MOVIL.md` de ese repo.
Activación explícita con `--backend-innovacion --api http://IP:4000`. Es el único backend real:
el transporte Laravel/Reverb se eliminó del código y MOCK/ws crudo siguen disponibles para QA.

- Login `/api/auth/login` con `X-Client: mobile`; token Bearer en HTTP y WebSocket,
  nunca en la URL ni mediante cookies. Restauración `/api/auth/me`, logout y limpieza
  del token ante 401. No se envía Content-Type si no hay cuerpo JSON.
- Token recordado en almacenamiento seguro: Keychain en iOS; AES-GCM con clave de
  Android Keystore en Android. Sin recordar, queda únicamente en memoria.
- Catálogo `/api/classrooms`, filtrado por permisos del servidor. La home muestra
  sus aulas con sesión en vivo; no usa materias ni escenas de fixtures.
- WebSocket `/api/classrooms/:id/ws`: estado inicial, recepción de trazos y figuras,
  puntos, borrado, limpieza y recuperación del snapshot al reconectar.
  Convierte 1600×900 a las coordenadas nativas 2048×1152.

Edición disponible con `InnovacionChannel`: lápiz, línea, rectángulo, elipse,
borrado de trazos propios y deshacer; el canal también permite rehacer. Un solo
lienzo activo compartido, cinco colores y tres anchuras para dibujo móvil.
La web puede crear/cambiar/borrar páginas: la app sigue automáticamente la página
actual y muestra su título. Recibe texto, figuras rellenas y movimiento de objetos
web, además de todos los grosores válidos. Los controles de creación de texto y
páginas siguen en la web.
Previews por WebSocket; commit/remove/restore por `POST /api/classrooms/:id/whiteboard/op`
con ACK e idempotencia reales. Requiere la rama backend `feature/mobile-board-ops`.
Turnos: tomar, soltar y ceder/retirar desde participantes. Renovación cada 20 s
únicamente si se dibujó durante los últimos 30 s; el turno de 60 s vence si queda
inactivo. Al perder conexión se impide editar; al regresar se recupera el snapshot.
No hay edición nativa de texto/páginas ni audio/video real en este modo. El trabajo
de audio Laravel sigue guardado aparte.

Tras compilar e instalar, cerrar completamente la app y ejecutar:

```bash
xcrun simctl launch booted mx.uveg.aulavirtual.pizarra \
  --backend-innovacion --api http://127.0.0.1:4000
```

Para tablets físicas usar la IP LAN del Mac y el puerto 4000. La URL del argumento
es la raíz del servidor **sin** `/api`. Sin configurar UUID se descubren las aulas
reales automáticamente; `--innovacion-classrooms UUID[,UUID]` en iOS o
`--es innovacion_classrooms UUID[,UUID]` en Android quedan como selección opcional
para QA. Bearer no requiere Origin; si se configura uno, usar el autorizado.

Cuentas de su seed: `profesor.demo` y `alumno.demo`, contraseña `Demo1234!`.
Los accesos rápidos cambian a estas cuentas al activar Innovación. Las cuentas
solo ven sus aulas autorizadas; un alumno no ve automáticamente todas las del
profesor. `AUTH_DEV_USER` debe estar vacío para probar la autenticación real.
No ejecutar su seed sobre datos compartidos. HTTPS/WSS en producción.

Las pruebas del adaptador cubren Bearer HTTP/WS sin cookies, no recordar,
expiración 401, roles desconocidos, coordenadas y recepción/borrado.
La integración real se habilita con `INNOVACION_API=http://127.0.0.1:4000` e
`INNOVACION_CLASSROOM=UUID_QA` antes del comando de tests habitual. Abre dos
sockets como profesor, publica un trazo temporal, comprueba recepción nativa,
recuperación al reconectar y eliminación. La publicación pertenece al cliente de
prueba, no al canal de edición de la app. Usar una sala QA, no una clase en uso.

`InnovacionUITests/testPrepareManualClassroom` usa `INNOVACION_UI_API` e
`INNOVACION_UI_CLASSROOM` en el entorno del runner (`EnvironmentVariables` del
`.xctestrun`). `INNOVACION_UI_ROLE=student` selecciona alumno; el defecto es profesor.
El test usa el catálogo automático y verifica el indicador vivo. Para dejar la
sesión recordada abierta tras probar: mismos argumentos de la app más
`--qa-open-class UUID_QA --qa-chrome-always`.

### Prueba conjunta web, iPad y Samsung

Usar la misma raíz de API y UUID de aula en los tres clientes. Web usa cookie
httpOnly y móviles Bearer; el servidor mantiene usuarios, página y turno compartidos.
El cambio de página incluye snapshot; los eventos de otra página se descartan y
los ACK tardíos no restauran tinta de una página anterior. Los objetos canónicos
reemplazan su ID de forma incremental, conservando la vista previa local.

En desarrollo LAN, abrir la web y su API con el mismo host (puertos 3000/4000) para
la cookie SameSite. IP de la última prueba: `192.168.68.52`; cambia al cambiar de red.
El video/audio del navegador requiere además un contexto seguro y su servidor de
medios; esa parte no forma parte de la prueba de pizarra compartida.

## Repositorios para revisión del curso

- [Práctica PHP](https://github.com/jerfarias-dev/aula-colaborativa-php), de [iChema](https://github.com/iChema/aula-colaborativa-php).
- [Práctica Rust](https://github.com/jerfarias-dev/aula-colaborativa-rust), de [iChema](https://github.com/iChema/aula-colaborativa-rust).
- [App iOS](https://github.com/jerfarias-dev/pizarramovil_ios).
- [App Android](https://github.com/jerfarias-dev/pizarramovil_android).

Las prácticas PHP y Rust son proyectos independientes. Publicarlos juntos no implica que
implementen la API del adaptador móvil Innovación. Para evaluar las apps sin servidor,
utiliza el modo MOCK predeterminado y las instrucciones de este README.
