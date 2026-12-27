# DESIGN.md — AVeryPersonalPainter (AQUA • Atelier)

> Fuente única de verdad de los Design Tokens, geometría espacial, materiales **Liquid Glass** y criterios de verificación visual de **AVeryPersonalPainter**. Todos los valores de este documento están alineados con la implementación real en `AVeryPersonalPainterCore` y `AVeryPersonalPainter`.

---

## 1. Arquitectura de sistema y justificación

- **Posicionamiento del producto:** Estudio pictórico nativo para macOS (Apple Silicon · Metal · Display P3) enfocado exclusivamente en medios reales con simulación física (acuarela fluida Kubelka-Munk de 8 bandas, grafito seco, gouache, tinta y fluido de enmascarar). Su principio rector es la ***ligereza***: cromo silencioso, traslúcido y de baja fricción que desaparece al pintar (`opacity: 0.22` durante el trazo; `0 pt` de cromo en Modo Enfoque `⌃⌘F`) para que el pliego opaco de algodón Display P3 sea siempre el protagonista.
- **Usuarios objetivo y contextos:** Artistas visuales, acuarelistas e ilustradores trabajando en macOS 14–26+ con tableta gráfica, ratón, trackpad o Apple Pencil (Sidecar), en entornos de luz natural (*Claro piedra*) o estudio tenue (*Oscuro neutro*), con soporte completo para diestros/zurdos, VoiceOver, acceso total por teclado, *Reducir movimiento*, *Reducir transparencia* y *Aumentar contraste*.
- **Pila tecnológica:** Swift 6 (`SwiftUI` + `AppKit` `NSVisualEffectView`/`CAMetalLayer`) + motor físico/GPU en Rust + `wgpu` (Metal) vía FFI estática (`libavpp_engine.a`).
- **Sistema de diseño oficial elegido:** **Apple Human Interface Guidelines (HIG) + macOS Liquid Glass** (`#available(macOS 26.0, *)` con respaldo óptico nativo en macOS 14–15).
- **Por qué Apple HIG (y no M3, Fluent 2 ni IBM Carbon):**
  - **Deferencia al contenido y profundidad óptica:** Apple HIG separa explícitamente la capa flotante de control (Liquid Glass traslúcido) de la capa de contenido (pliego 100 % opaco Display P3), respetando el espacio en blanco, la concentricidad de radios y las físicas de resorte nativas de macOS.
  - **Material Design 3** optimiza flujos táctiles multi-dispositivo basados en contenedores tonales gruesos y pills móviles (`48–56 dp`), innecesariamente pesados sobre un lienzo de precisión de escritorio.
  - **Microsoft Fluent 2** está orientado a productividad de oficina y formularios B2B sobre cuadrículas de 4 px con sombras de carta estándar.
  - **IBM Carbon v11** prioriza tablas empresariales de alta densidad y geometría rectilínea (`0 px`), opuesta al carácter orgánico y sereno de un atelier de acuarela.
- **Adaptaciones específicas del dominio:** Paleta de colores en espacio amplio **Display P3** (verificada mediante conversión colorimétrica relativa a sRGB para WCAG 2.1 AA), atenuación automática del cromo al pintar (`isChromeDimmedForStroke`) y simetría total diestro/zurdo (`handedness.isRailOnRight`).

---

## 2. Design Tokens (Fuente única de verdad)

### 2.1 Tipografía (`LiquidGlassTokens.Typography`)

- **Familias:** Sistema nativo Apple **SF Pro** (`Font.system`), **SF Mono** (`.monospaced`, cifras tabulares en telemetría y códigos C.I.) y **SF Pro Rounded** (`.rounded`, chips y HUD compacto).
- **Regla de legibilidad:** Suelo estricto de **`10 pt`** para todo texto legible sobre cristal traslúcido (los alias heredados `micro`, `tiny` y `nano` se fijan en `10 pt`).

| Token SwiftUI | Rol | Tamaño | Peso | Diseño | Uso en estudio |
| :--- | :--- | ---: | :--- | :--- | :--- |
| `aboutTitle` | Título Acerca de | `19 pt` | `.semibold` | Default | Ventana *Acerca de* |
| `sheetTitle` | Título de hoja | `16 pt` | `.semibold` | Default | Hojas modales (`DocumentSheets`) |
| `panelTitle` | Título de panel | `13.5 pt` | `.semibold` | Default | Cabecera de galería y paleta desplegada |
| `panelHeading` | Subtítulo de panel | `13 pt` | `.semibold` | Default | Bloques internos de inspectores |
| `controlTitle` | Marca / control clave | `12 pt` | `.semibold` | Default | Título editorial `AtelierTopBarView` (`tracking: -0.12`) |
| `body` / `bodyMedium` / `bodySemibold` | Cuerpo base | `12 pt` | `400 / 500 / 600` | Default | Textos de controles, popovers y filas |
| `label` / `labelMedium` / `labelSemibold` | Etiquetas UI | `11 pt` | `400 / 500 / 600` | Default | Barra editorial, deslizadores, opciones |
| `sectionHeader` | Cabecera de tarjeta | `10 pt` | `.semibold` | Default | Encabezados en mayúsculas (`FÍSICA DEL ESTUDIO`) |
| `caption` / `captionMedium` / `captionSemibold` | Pie / metadato (suelo) | `10 pt` | `400 / 500 / 600` | Default | Ayudas contextuales, notas de atajo |
| `monoBody` / `monoMetric` / `monoBadge` | Datos técnicos / C.I. | `11 pt` / `10 pt` | `400 / 600` | `.monospaced` | Códigos de pigmento (`PB29`), medidas, telemetría |
| `roundedHUD` / `roundedChip` | Insignias flotantes | `11 pt` / `10 pt` | `400 / 600` | `.rounded` | Píldora de rotación, indicador de tamaño en arrastre |
| `iconLarge` → `iconMicro` | Glifos SF Symbols | `15 / 14 / 13 / 12 / 11 / 9.5 pt` | `500–600` | Default | Iconografía auxiliar (los 11 útiles del muelle usan `27 pt`) |

---

### 2.2 Colores (`LiquidGlassColorTokens` — Display P3 + WCAG 2.1 AA)

Todos los colores del cromo se definen en `LiquidGlassColorTokens.Role` en espacio **Display P3** con adaptación automática a **Claro piedra** (`light`), **Oscuro neutro** (`dark`) y **Aumentar contraste** (`increased`). Todas las funciones de texto (`requiresTextContrast == true`) están verificadas en `AccessibilityContrastTests.swift` para cumplir **WCAG 2.1 AA (`>= 4.5:1`)** sobre superficie opaca, respaldo de cristal (`glassApproximationLight = P3(0.93)` / `glassApproximationDark = P3(0.20)`) y lavado de *Reducir transparencia*.

| Rol (`Role`) | Claro piedra (Display P3) | Oscuro neutro (Display P3) | Contraste aumentado | Uso |
| :--- | :--- | :--- | :--- | :--- |
| `.surface` | `rgb(0.965, 0.960, 0.950)` | `rgb(0.165, 0.160, 0.154)` | Igual | Superficie base / respaldo opaco |
| `.surfaceRaised` | `rgb(0.985, 0.980, 0.968)` | `rgb(0.240, 0.290, 0.350)` | Igual | Tarjetas elevadas y popovers |
| `.surfaceSunken` | `rgb(0.910, 0.900, 0.880)` | `rgb(0.130, 0.126, 0.120)` | Igual | Canales hundidos, controles segmentados |
| `.onSurface` | `rgb(0.11, 0.17, 0.24) @ 0.92` | `rgb(1.00, 1.00, 1.00) @ 0.92` | Opacidad `1.0` | Texto principal (`>= 4.5:1`) |
| `.onSurfaceMuted` | `rgb(0.22, 0.35, 0.48) @ 0.92` | `rgb(0.82, 0.89, 0.96) @ 0.92` | `0.16/0.26/0.37` · `0.90/0.94/0.98` | Metadatos y subtítulos (`>= 4.5:1`) |
| `.onSurfaceDisabled` | `rgb(0.14, 0.20, 0.28) @ 0.36` | `rgb(1.00, 1.00, 1.00) @ 0.34` | Opacidad `0.50` / `0.46` | Estados deshabilitados |
| `.accent` | `rgb(0.05, 0.41, 0.75)` | `rgb(0.50, 0.84, 1.00)` | `0.03, 0.29, 0.62` (claro) | Iconos activos y tintes de control |
| `.accentText` | `rgb(0.04, 0.39, 0.83)` | `rgb(0.44, 0.77, 1.00)` | `0.03/0.29/0.62` · `0.66/0.87/1.00` | Enlaces y etiquetas activas (`>= 4.5:1`) |
| `.stroke` | `rgb(0.22, 0.34, 0.46) @ 0.10` | `rgb(1.00, 1.00, 1.00) @ 0.12` | Opacidad `0.20` / `0.24` | Separadores y bordes suaves |
| `.wet` | `rgb(0.05, 0.39, 0.72)` | `rgb(0.36, 0.78, 1.00)` | `0.05, 0.31, 0.55` (claro) | Estado húmedo / agua activa |
| `.dry` | `rgb(0.42, 0.41, 0.40)` | `rgb(0.62, 0.63, 0.65)` | `0.31, 0.31, 0.29` (claro) | Estado seco / medios secos |
| `.success` | `rgb(0.08, 0.46, 0.26)` | `rgb(0.36, 0.86, 0.54)` | `0.07, 0.36, 0.20` (claro) | Salud / confirmación |
| `.warning` | `rgb(0.59, 0.36, 0.04)` | `rgb(0.98, 0.76, 0.34)` | `0.43, 0.26, 0.03` (claro) | Avisos / cambios sin guardar |
| `.destructive` | `rgb(0.77, 0.15, 0.15)` | `rgb(1.00, 0.48, 0.46)` | `0.58/0.12/0.12` · `1.00/0.62/0.60` | Acciones destructivas / error |
| `.highlight` / `.terracotta` / `.glaze` | `0.54/0.38/0.05` · `0.65/0.31/0.20` · `0.42/0.24/0.74` | `0.98/0.80/0.34` · `1.00/0.64/0.48` · `0.72/0.58/0.98` | Variantes altas en claro | Acentos de estudio, reserva y veladura |

- **Medios físicos no tematizables (`MediaPreview`):** El papel de algodón (`P3(0.962, 0.954, 0.934)`), los 14 pigmentos Kubelka-Munk calibrados, el grafito (`2H`/`2B`/`6B`), el carboncillo y el látex de enmascarar (`P3(0.93, 0.80, 0.36)`) mantienen fidelidad cromática absoluta e independiente del tema claro/oscuro.

---

### 2.3 Espaciado y márgenes seguros (`StudioView`)

- **Unidad base:** Retícula nativa Apple de **`4 pt`** (ajustes finos) y **`8 pt`** (estructura).
- **Escala operativa del estudio:** `2 pt` (separador mínimo del muelle), `3.5–4 pt` (filas internas de cápsula superior), `6–7 pt` (padding vertical de cápsulas y barra de bancos), `10–12 pt` (separación entre elementos de cristal coalescentes en `LiquidGlassContainer`), `14–18 pt` (márgenes inferiores y respiro de barra lateral), `20–24 pt` (padding horizontal de cápsulas y paneles flotantes).
- **Márgenes seguros del lienzo (`computedSafeInsets`):**
  - **Modo Estudio normal (diestro):** `top: 76 pt`, `left: 84 pt` (muelle), `right: 286 pt` (barra lateral), `bottom: 86 pt` (con cinta inferior) o `20 pt` (sin cinta).
  - **Modo Estudio normal (zurdo):** Simetría exacta: `left: 286 pt`, `right: 84 pt`.
  - **Modo Enfoque (`⌃⌘F`):** `.zero` en los cuatro bordes (100 % lienzo).

---

### 2.4 Cuadrícula y arquitectura de 4 zonas

AVeryPersonalPainter utiliza una composición espacial nativa macOS de **4 zonas flotantes** alrededor de un pliego central opaco:

| Zona | Vista | Dimensiones | Posición |
| :--- | :--- | :--- | :--- |
| **Fondo arquitectónico** | `StudioGlassBackdropView` + `CanvasRepresentable` | `100% × 100%` (`.ignoresSafeArea()`) | Detrás de la ventana (`NSVisualEffectView .hudWindow`) + lienzo Metal opaco |
| **1. Cápsula superior** | `AtelierTopBarView` | 2 líneas (`padding: 22h × 7v`) + píldora de rotación | Centrada sobre `[safeLeft, safeRight]`, `top: 10 pt` |
| **2. Muelle de útiles** | `AquaToolDockView` | `width: 60 pt`, `height: clamp(512, H - 78, 822)` | Margen izquierdo (diestro) o derecho (zurdo) |
| **3. Cinta inferior orgánica** | `AquaBottomRibbonView` | `height: 60 pt`, `padding: 22h` (3 clústeres, `spacing: 14`) | Centrada bajo el lienzo, `bottom: 14 pt` |
| **4. Barra lateral + Riñón** | `AquaRightSidebarView` + `AquaKidneyPaletteView` | Barra `274 pt` + Riñón en voladizo `310×264 pt` (regular) / `294×244 pt` (compacto) / `226×238 pt` (plegado) | Borde derecho (diestro) o izquierdo (zurdo), altura completa |

---

### 2.5 Radios de esquina y concentricidad (`style: .continuous`)

Todas las formas redondeadas emplean curvas continuas de Apple (`RoundedRectangle(..., style: .continuous)` y `Capsule(style: .continuous)`):

| Nivel / Componente | Radio | Regla de concentricidad |
| :--- | :--- | :--- |
| Cápsulas, píldoras, barra superior, cinta y pistas | `Capsule(style: .continuous)` | Pleno (`height / 2`) |
| Panel unido a barra lateral (`PhysicalPaletteView`, `BrushGalleryView`) | `24 pt` (solo borde interior) | `0 pt` en bordes pegados al límite de ventana |
| Panel flotante de cristal (`liquidGlassPanel`) | `22 pt` | — |
| Popover recortado (`BrushDynamicsPopoverView`) | `20 pt` | — |
| Tarjeta interior (`liquidGlassCard`, p. ej. *Física del estudio*) | `13 pt` | `innerRadius = max(0, outerRadius - padding)` |
| Pocillo / cuenca hundida (`liquidGlassWell`) | `12 pt` | — |
| Control segmentado (`LiquidGlassSegmentedControl`) | `10 pt` (interno) / `10 + padding` (externo) | Concéntrico explícito (`outerShape = cornerRadius + padding`) |
| Divisores verticales (`LiquidGlassDivider`) | `0.75 pt` grosor × `28 pt` alto | — |

---

### 2.6 Elevación, sombras, materiales y movimiento

- **Niveles ópticos de material (`LiquidGlassTone`):**
  - `.regular`: Cristal refractivo adaptativo con tinte obsidiana ahumado en modo oscuro (`P3(0.068, 0.072, 0.082) @ 0.46`) para mantener legibilidad incluso sobre papel blanco brillante.
  - `.clear`: Lente cristalina de alta claridad para gotas deslizadoras (`AtelierSlider`) y lentes viajeros de controles segmentados.
  - **Respaldo macOS 14–15 y *Reducir transparencia*:** `.regularMaterial` / `.ultraThinMaterial` + `fallbackSurfaceWash` (opacidad `0.96` sólida cuando *Reducir transparencia* está activo).
- **Biselado Fresnel:** Borde exterior brillante `1.45 pt` (`1.75 pt` en *Aumentar contraste*) + brillo especular interior `1.05 pt` (`innerBevelCatchlight`) + reflejo superior (`upperGlassCatchlight`).
- **Sombras calibradas (`LiquidGlassTokens.shadowColor`):** Negro `0.14` (claro) / `0.38` (oscuro) + sombra de contacto constante (`radius: 3.0 pt, y: 1.5 pt`, opacidad `0.08` claro / `0.26` oscuro):
  - Cápsulas compactas / botones flotantes: `shadowRadius: 12–14 pt`, `y: 4–5 pt`
  - Cápsula superior / paneles medios: `shadowRadius: 16–20 pt`, `y: 7 pt`
  - Popovers y paneles flotantes grandes: `shadowRadius: 24 pt`
  - Paneles laterales desplegados (`PhysicalPaletteView`, `BrushGalleryView`): `shadowRadius: 28 pt`
- **Física de movimiento (`LiquidGlassMotion`):**
  - `pressSpring`: `response: 0.18, dampingFraction: 0.80`
  - `sliderSwell`: `response: 0.22, dampingFraction: 0.74`
  - `lensSpring`: `response: 0.26, dampingFraction: 0.86`
  - `morphSpring`: `response: 0.30, dampingFraction: 0.88`
  - `hoverEase`: `easeOut(0.14s)` · `strokeDim`: `easeOut(0.16s)`
  - Con `accessibilityReduceMotion == true`, todas las transiciones cambian a `.opacity` o `nil` sin desplazamiento espacial.

---

### 2.7 Tamaños de componentes y áreas de impacto

| Componente | Dimensión visual | Área interactiva mínima | Notas de accesibilidad |
| :--- | :--- | :--- | :--- |
| Icono del muelle (`AquaToolDockView`) | `27 pt` (glifos 3D) | Celda en riel de `60 pt` | Etiqueta + ayuda VoiceOver |
| Esferas de tamaño `S / M / L` (`AquaBottomRibbonView`) | `12 pt` / `18 pt` / `26 pt` | `26 / 32 / 40 × 44 pt` (clúster `118×44 pt`) | Toque + arrastre horizontal 1:1 con detentes hápticos |
| Controles compactos de inspector | Variable (`11–14 pt` icono) | `24×24 pt` mínimo absoluto en macOS | Nunca interceptar `Tab`; foco visible |
| Pocillos del riñón (`AquaKidneyPaletteView`) | `29.5 pt` regular / `27.0 pt` compacto / `26.0 pt` plegado | `35.5 / 32.5 / 31.5 pt` cuenco | Códigos **C.I.** visibles para daltonismo |
| Mesa de mezcla de porcelana | `672×672 px` lógicos GPU | Panel desplegado con scroll adaptativo | 4 modos + muestreo `⌥+Clic` |

---

### 2.8 Puntos de ruptura de ventana (Adaptación macOS)

En macOS la adaptabilidad es continua por tamaño de ventana (`StudioView` + `AquaKidneyPaletteLayout`):

| Umbral de ventana | Condición | Comportamiento adaptativo obligatorio |
| :--- | :--- | :--- |
| **Tamaño mínimo de ventana** | `1020 × 680 pt` (`.frame(minWidth: 1020, minHeight: 680)`) | Garantiza legibilidad simultánea del pliego + 4 zonas de cromo sin colapso ni recorte |
| **Altura compacta (`< 780 pt`)** | `maxAvailableHeight < 780` | El riñón se compacta (`294×244 pt`, `topPadding: 12 pt`, pocillos `27 pt`); se reduce la reserva superior de la barra lateral |
| **Altura media (`< 800 pt`)** | `maxAvailableHeight < 800` | `bottomBasePadding` baja de `18 pt` a `14 pt`; se desactiva expansión elástica extra (`expandFlexibleAir: false`) y se activa scroll vertical suave |
| **Altura regular (`>= 800 pt`)** | `maxAvailableHeight >= 800` | Riñón pleno en voladizo (`310×264 pt`, pocillos `29.5 pt`), `topPadding: 16 pt`, `bottomBasePadding: 18 pt` |
| **Overflow de popovers / paneles** | `secondaryMaxHeight = max(fullWindowHeight - 164, 320)` | `AdaptiveVerticalScrollContainer` abraza la altura natural y solo habilita scroll + máscara de borde cuando el contenido supera `maxHeight` |
| **Paleta o galería desplegada** | `isPaletteUnfolded || isBrushGalleryOpen` | El riñón se repliega al ancho interno (`226×238 pt`, `isBreakout: false`) para unirse limpiamente al panel lateral |

---

## 3. Flujo obligatorio antes y después de modificar la interfaz

1. **Antes de editar cualquier vista SwiftUI:** Leer este `DESIGN.md`, `LiquidGlassColorTokens.swift` y `LiquidGlassStyle.swift`. Prohibido introducir colores RGB literales sueltos o tamaños de fuente `< 10 pt`.
2. **Verificación de contraste y ABI / pruebas Swift 6:**
   ```bash
   AVPP_RUST_PROFILE=release swift test --package-path apps/macos \
     -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
   ```
   Confirmar que `AccessibilityContrastTests` (WCAG AA Display P3 en Light/Dark × Standard/Increased Contrast) y `StudioModelTests` pasan con `0` fallos.
3. **Verificación visual de regresión del motor y empaquetado real:**
   ```bash
   cargo test --release --locked -p engine-gpu --test golden_visual_regression
   ```
   Y validar visualmente en ventana macOS tanto en tamaño mínimo (`1020×680 pt`) como en escritorio amplio (`>= 1440×900 pt`), en modo **Claro piedra**, **Oscuro neutro**, **Zurdo**, **Reducir transparencia** y **Aumentar contraste** — corrigiendo cualquier desalineación, recorte o contraste insuficiente antes de dar el cambio por terminado.
