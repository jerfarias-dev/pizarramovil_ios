# Bitácora de IA — Equipo Móvil (curso Laravel Avanzado UVEG)

Formato exigido por el proyecto (docs §9): registrar herramienta, contexto entregado, propuestas,
decisiones humanas y verificaciones. **La IA no sustituye la responsabilidad del desarrollador.**

| Fecha | Herramienta | Contexto dado | Propuesta relevante | Decisión humana | Verificación |
|---|---|---|---|---|---|
| 24–25/11 | OpenCode (agente Qwen) | Brief móvil, mockups `img_referencia/`, `docs/proyecto_final_aula_colaborativa.md`, repos GitLab | Plan v1→v3: arquitectura doble-velocidad, lápiz como token, offline/reconexión con escalerola+cola durable, contrato asyncapi v0.3 | Aceptado con cambios: co-anfitrión queda pendiente de grupo (D-Offline-2); contrato espejo con hash; F7 = conexión real | Cada propuesta pasó por compilación/tests: iOS 17/17 (`swift test`), Android 14/14 (`testDebugUnitTest`), `xcodebuild` y `assembleDebug` verdes |
| 25/11 | OpenCode | SDK iOS 27 | Migración de `coalescedTouches` de UIGestureRecognizer→UIEvent vía overrides `touches*` | Adoptado (la API pública cambió; se verificó contra el header del SDK) | BUILD SUCCEEDED sim + smoke en simulador |
| 25/11 | OpenCode | Benchmarks F2 | `SceneApplier` O(N) por punto detectado por el benchmark (1399 ms/20k) | Se rediseñó el servidor simulado con `openStrokes` O(1) | 76 ms (iOS) / <400 ms gate (Android), tests como regresión |

## Reglas del equipo con IA
1. Todo código generado se revisa línea por línea antes de commitear (historia de commits: 1 commit por fase con autor humano responsable).
2. Prohibido pegar secretos/credenciales en prompts o herramientas externas (docs §8).
3. Las decisiones de arquitectura se defienden en la revisión con tests/evidencia propia.
