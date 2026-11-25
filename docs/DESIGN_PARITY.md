# DESIGN PARITY — "Iguales en esencia, nativas en forma"

Regla del equipo móvil: iOS y Android comparten **token de color, escala tipográfica, radios,
jerarquía de pantalla y estados**; difieren **solo en la idiomatía del sistema** (controles y
micro-interacciones que el usuario de cada plataforma espera).

## 1. Tokens compartidos (única fuente)

| Token | Light | Dark | Uso |
|---|---|---|---|
| brandPrimary | #6D28D9 | #6D28D9 | CTA, selección, lápiz activo |
| brandPrimarySoft | #7C3AED | #7C3AED | gradientes |
| brandNavy | #0F172A | #0F172A | barra superior de sala (fija en ambos temas) |
| primaryContainer/Secondary bg | #F5F7FB | #0B0F17 | fondo app |
| surface | #FFFFFF | #151B26 | tarjetas, hojas |
| onSurface | #111827 | #EDF1F7 | texto principal |
| muted | #6B7280 | #9AA4B2 | texto secundario |
| outline | #E5E7EB | #2A3342 | bordes de card |
| live | #10B981 | #10B981 | píldora EN VIVO / lápiz libre |
| danger | #EF4444 | #EF4444 | salir / mic-off |
| warn | #F59E0B | #F59E0B | pausa / lag / reconectando |

Radios: card **16** · control **12** · pill/fab **999**. Escala tipográfica: display 26–28 bold, title 22, body 16, caption 13, timer mono 15 semibold redondeada (iOS `.rounded` / Android `FontFamily.Monospace` en cronómetro).

## 2. Mapeo de idiomatía (misma función,控件 nativo distinto)

| Función | iOS (idiom) | Android (idiom) |
|---|---|---|
| Acción primaria de lápiz | botón **pill** centrado en la barra inferior | **FloatingActionButton** sobre el lienzo (esquina inf. izq. del dock) |
| Filtros/herramientas | sidebar con `.regularMaterial` | sidebar Surface `tonalElevation 3` |
| Lista de participantes | `.sheet` detent medium | `ModalBottomSheet` |
| Iconografía | SF Symbols (pencil.tip, mic.fill…) | Material Symbols core (Icons.Default.Mic…) — mismo glifo semántico, no mismo archivo |
| Diálogos | alert con botones de texto | AlertDialog M3 |
| Terciarios/bordes | `.bordered` | OutlinedButton |
| Ripple/press | sin ripple (native) | ripple M3 visible |
| Toggle recordarme | Switch tint violeta | Switch M3 primaries brandPrimary |
| Cronómetro | monospacedDigit | `.monospace` style |

## 3. Reglas de paridad
1. La **paleta y tipografía no se duplican por plataforma**: cualquier cambio entra primero aquí y luego a `Tokens.swift` + `Theme.kt` con los mismos hex.
2. Estados de red/lápiz/sesión usan **el mismo copy** en ambas apps ("🔄 reconectando…", "Ya no tienes el lápiz", "Clase pausada — esperando al docente").
3. El top bar de sala es **navy fijo en ambos temas** (como el mockup); las tarjetas usan `surface`.
4. iOS habilita dark con colores dinámicos del sistema; Android con `darkColorScheme` mapeado a la misma tabla (§1) — **sin** Material You dinámico por device (la marca manda; se re-evalúa tras F7).
5. Screenshots de paridad se comparan en cada fase (misma escena MAT-101, mismos datos).

## 4. Diferencias aceptadas (documentadas, no bugs)
- Posición del FAB/pill de lápiz y gesto de apertura de hojas (plegar vs deslizar): propias del sistema.
- Tipografía: SF Pro (iOS) vs Roboto (Android) con la misma escala.
- Animaciones de página: SwiftUI `withAnimation` vs Compose `animate*AsState` con easing equivalente (Material2 standard ≈ curva SwiftUI easeInOut).
