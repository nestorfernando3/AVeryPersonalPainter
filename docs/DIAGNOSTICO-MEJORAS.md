# Diagnóstico de mejora · AVeryPersonalPainter

> **Estado: superado.** Este diagnóstico describe el commit `3486fa7`. Sus hallazgos P0 y P1 se corrigieron entre `349a2c2` y `8698d63` (carga transaccional, FFI sin enums por valor, `AvppStatus`, agua `f32`, cachés dispersas, paginación LRU/LZ4, E/S en segundo plano, accesibilidad, localización, *fuzzing* y *goldens*). El estado vigente está en [`AUDITORIA-2026-12-11.md`](./AUDITORIA-2026-12-11.md). Se conserva como registro histórico.

**Fecha:** 2026-12-11 · **Versión auditada:** `0.2.0-beta.1` + cambios sin publicar (commit `3486fa7`)
**Alcance:** motor Rust/WGSL (`crates/`), shell macOS Swift 6 (`apps/macos/`), pruebas, CI/CD, distribución y producto.

---

## 1. Resumen ejecutivo

El proyecto tiene una base técnica ambiciosa y en buena parte sólida: modelo Kubelka-Munk de 8 bandas numéricamente estable, ADRs claros, guardado atómico, `catch_unwind` en toda la frontera FFI, `clippy` limpio y 116 pruebas Rust que pasan (incluidas pruebas GPU headless). El problema principal no es la falta de funciones, sino que **la velocidad de pulido visual ha ido por delante de la robustez**: en tres días hubo 93 commits, la mayoría de estética Liquid Glass, mientras persisten fallos que pueden **destruir el trabajo del usuario** o dejar el motor inutilizable.

Prioridad recomendada: **congelar el pulido visual durante una iteración y dedicarla a integridad de datos, seguridad de la frontera FFI y reproducibilidad.** Después, fidelidad física y memoria GPU; por último, producto.

### Los 10 cambios de mayor impacto

| # | Problema | Frente | Severidad |
|---|---|---|---|
| 1 | Un `.avpp` corrupto deja el motor sin capas y fallando en cada llamada; el documento abierto se pierde | Datos | P0 |
| 2 | Cambiar «Formato del pliego» borra la pintura y el historial sin confirmación ni deshacer | UX / Datos | P0 |
| 3 | Enums pasados por valor en el ABI C (`uint32_t` en Swift → `#[repr(u32)]` en Rust): un valor fuera de rango es UB | FFI | P0 |
| 4 | Precisión `f16` en el agua libre: la evaporación por paso cae bajo medio ULP; los charcos profundos no secan o secan a saltos | Física | P0 |
| 5 | Velocidad física dependiente de la tasa de simulación (30 Hz vs 60 Hz cambia el carácter de un lavado a mitad de trazo) | Física | P0 |
| 6 | 1,34 GiB de VRAM fijos en cachés de nivel densas a 4K, sin paginación ni límite de capas | Rendimiento | P0 |
| 7 | Guardado, autosave, exportación y fin de trazo bloquean el hilo principal con `device.poll(wait_indefinitely)` | Rendimiento / UX | P1 |
| 8 | Errores de archivo invisibles: la FFI devuelve `bool`, el motivo real solo va al log | FFI / UX | P1 |
| 9 | Sliders personalizados inaccesibles con VoiceOver y teclado; Tab/Espacio secuestrados a nivel de ventana | Accesibilidad | P0/P1 |
| 10 | Afirmaciones de rendimiento del CHANGELOG no reproducibles (los benchmarks nunca se versionaron) y release que publica builds ad-hoc sin aviso | Calidad / Release | P0 |

---

## 2. Evidencia recogida

| Comprobación | Resultado |
|---|---|
| `cargo clippy --workspace --all-targets` | Sin avisos (2,4 s, incremental) |
| `cargo test --workspace --release` | **116 pruebas, 0 fallos** (≈49 s) |
| `swift test --package-path apps/macos` | **No compila en esta máquina**: las Command Line Tools con SDK 27.2 no incluyen el plugin `TestingMacros` de Swift Testing. Es un problema del entorno, no del código, pero contradice el README («bastan las Command Line Tools»). |
| `unwrap()` / `expect()` / `panic!` en código no-test | 19 / 7 / 1 (cero en `engine-core` y `engine-stroke`) |
| Funciones `extern "C"` exportadas | 68 (65 `unsafe`), todas salvo dos bajo `ffi_guard` |
| Strings localizables en Swift | 0 (`String(localized:)`, catálogos o `.strings`) |
| Archivos de más de 2.500 líneas | `engine-gpu/src/lib.rs` (5.024), `StudioState.swift` (4.782), `engine-ffi/src/lib.rs` (3.401), `tile_pool.rs` (3.031), `watercolor.rs` (2.679) |

Los hallazgos P0 de los apartados 3.1, 3.2 y 3.6 se verificaron leyendo el código directamente; el resto proviene de cuatro auditorías paralelas (motor, simulación, app macOS, calidad/release) con referencias a archivo y línea.

---

## 3. Diagnóstico por frentes

### 3.1 Integridad de datos y documento `.avpp`

**Qué está bien:** contenedor ZIP solo-STORE, límites por entrada (32 MiB JSON / 512 MiB blob), verificación de tamaños declarados vs reales, guardado atómico con archivo temporal hermano, `sync_all` y `rename`.

| Sev. | Hallazgo | Evidencia | Recomendación |
|---|---|---|---|
| P0 | **Carga no transaccional.** `load_avpp` llama primero a `reset_document_headers_without_layers` (que hace `layers.clear()` y `undo_history.clear()`) y después ejecuta pasos falibles con `?` (bandeja LZ4, tiles). Si fallan, `self.layers` queda vacío; `active_layer()` indexa `self.layers[...]` y entra en pánico en cada `tick_and_render`. Swift solo recibe `false` y no recrea el documento. | [lib.rs#L3723-L3789](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-gpu/src/lib.rs#L3723-L3789), [lib.rs#L1303-L1332](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-gpu/src/lib.rs#L1303-L1332), [EngineBridge.swift#L665-L674](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L665-L674) | Decodificar y validar todo fuera de línea, construir el nuevo `Vec<LayerState>` y la bandeja aparte, e intercambiar el estado solo si todo tuvo éxito. Introducir un tipo `LayerStack` que garantice «nunca vacío». Prueba de regresión con archivo truncado. |
| P0 | **Cambio de formato destructivo.** El `Picker` de `SupportPopoverView` enlaza `canvasPreset`; su `didSet` llama a `setCanvasPreset` → `reset_document_internal`, que borra capas e historial. Sin confirmación; `⌘Z` no lo recupera. | [SupportPopoverView.swift#L156](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/apps/macos/Sources/AVeryPersonalPainter/SupportPopoverView.swift#L156), [StudioState.swift#L2224-L2232](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/apps/macos/Sources/AVeryPersonalPainterCore/StudioState.swift#L2224-L2232), [lib.rs#L1291](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-gpu/src/lib.rs#L1291) | Sacar el formato del popover o pedir confirmación («Esto crea un pliego nuevo») y enrutar por `createNewDocument`. A medio plazo: remuestreo o recorte real. |
| P1 | **Asignación controlada por el atacante.** La bandeja usa `lz4_flex::decompress_size_prepended`, que confía en el prefijo de 4 bytes del archivo antes de validar (hasta ~4 GiB). Igual en `snapshot.rs:57`. | [mixing_tray.rs#L1029](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-media/src/mixing_tray.rs#L1029) | Leer el `u32`, aceptar solo `TRAY_BUFFER_BYTES` o `LEGACY_TRAY_BUFFER_BYTES` y usar `decompress_into`. |
| P1 | **Sin presupuesto global.** No hay límite de bytes totales, número de entradas ni `manifest.layers.len()`; cada capa reserva recursos GPU. `width/height` no se cruzan con el preset. `tile_idx` fuera de rango y pigmentos con slot ≠ 14/15 se descartan en silencio. | `document.rs`, `tile_pool.rs` ~L2478 | `MAX_LAYERS`, presupuesto total de bytes, validación cruzada y error explícito en lugar de `continue`. |
| P1 | **Versionado rígido.** `schema_version != AVPP_SCHEMA_VERSION` rechaza todo lo distinto, sin migración; al guardar se escribe el literal `1` en vez de la constante. | `document.rs` ~L970, `lib.rs` ~L3671 | Función `migrate(manifest) -> v_actual` y uso de la constante. |
| P1 | **Deshacer que falla en silencio.** `if let Ok(...) = payload.decompress()` aplica un paso de deshacer parcialmente corrupto sin avisar; existe `decompress_tile_delta_checked`, pero solo se usa en tests. | `lib.rs` ~L3562-L3584 | Usar la variante verificada y abortar el paso completo si falla. |
| P2 | Recuperación con un único `recovery.avpp` compartido; no se hace `fsync` del directorio padre tras el `rename`. | `AutosaveManager.swift` | Archivo de recuperación por documento y `fsync` del directorio. |

### 3.2 Motor Rust: arquitectura y frontera FFI

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | **UB por enums en el ABI.** La cabecera declara `typedef uint32_t AvppToolKind;` (y otros 14 enums), pero Rust recibe `#[repr(u32)]` por valor, p. ej. `engine_set_tool(engine, tool: AvppToolKind)` ([lib.rs#L1103](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-ffi/src/lib.rs#L1103)). Un entero inválido es UB antes de que actúe `ffi_guard`. `StrokeSampleC.phase` ya lo hace bien (`u8` + `from_u8`). | Recibir `u32` y convertir con `TryFrom`, devolviendo código de error. |
| P1 | **Pánico capturado, motor envenenado.** `ffi_guard` devuelve un valor por defecto tras el pánico, pero el estado puede quedar a medio mutar. No hay `on_uncaptured_error` ni callback de *device lost* (el manejador por defecto de wgpu hace pánico). 14 `device.poll` ignoran su resultado. | Flag `poisoned` que rechace mutaciones; manejador de errores que registre en lugar de abortar; estado «dispositivo perdido» consultable desde Swift para recrear el motor. |
| P1 | **Errores opacos.** Solo `bool`/`-1`/`u32::MAX` + `log::warn!`. Sin `engine_abi_version()`. | Enum `AvppStatus`, `engine_last_error_message(buf, len)` por hilo y constante de versión ABI verificada al arrancar. |
| P1 | **Contrato `MediumModule` (ADR-0005) decorativo.** `LayerState.medium` es el concreto `WatercolorMedium` (44 métodos públicos); el motor llama a métodos inherentes y nunca al `step_simulation` del trait; `OpticalDescriptor` no se usa. El grafito vive dentro de la acuarela vía `DAB_FLAG_DRY_MEDIA`. Añadir óleo/gouache real exigiría rediseño. | Ampliar el trait (`optical_descriptor`, `encode_composite`, paso por lotes, acceso a tiles) y almacenar `Box<dyn MediumModule>` o un enum pequeño por capa. |
| P2 | **Archivos-dios.** Un único `impl WatercolorEngine` de ~3.500 líneas con 78 métodos públicos; la FFI mezcla tipos, conversiones, 68 exportaciones y tests. | Partir en varios `impl` por responsabilidad: `engine/{init, stroke_ingest, stroke_undo, layers, undo_apply, document_io, tray, render, sampling}.rs`. Extraer `LayerStack`, `StrokeUndoRecorder` y `GpuContext`. FFI: `types.rs`, `convert.rs`, `guard.rs`, `api/*`. `document.rs`: separar exportación PNG/JPEG en `export.rs`. |
| P2 | **`panic!` latente.** `tile_pool.rs:666` «DryRtMultiSlabPool exhausted»: 4 slabs × 1024 = 4096 tiles, justo un lienzo 4K. Cualquier preset mayor revienta. | Devolver `Result` y añadir `const assert` que ligue presets y capacidad. |
| P2 | **Duplicación y números mágicos.** 14 copias del patrón `map_async`+`mpsc`+`poll`; `512.0` literal 21 veces (la bandeja ya es 672); slots 14/15 en duro; semilla `0x51A7_E90D` en 3 crates; comentarios obsoletos («512x512»). | Helper `read_buffer_blocking`, constantes compartidas y limpieza de comentarios. |
| P2 | Sin comentarios `SAFETY` en desreferencias de punteros; sin canario en el handle (doble `destroy` indetectable); Rust no retiene el `CAMetalLayer`. | `#![deny(unsafe_op_in_unsafe_fn)]`, canario mágico en `AvppEngine` y retención del layer en `EngineHandleBox`. |

**Cumple:** ADR-0003 (solo la capa activa simula; `merge_layer_down` seca antes de fusionar).

### 3.3 Simulación física y fidelidad pictórica

**Qué está bien:** KM estable (ramas límite, f64 en CPU, denominadores acotados en GPU), filas 8 bandas→XYZ que suman el blanco D65, matriz XYZ→P3 estándar, caras CFL ≤ 0,98, exportación con mapeo de gama y perfil ICC P3 v2.4.

**Errores de corrección**

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | **Evaporación bajo la resolución `f16`.** `free_w` llega a 2,4 y se guarda en `f16`; la evaporación por paso (`0.034 * evap_scale * dt` ≈ 0,00057 a 60 Hz) es menor que medio ULP en [1, 2) (ULP 0,00098) y en [2, 2,4) (ULP 0,00195). Con secado lento empeora. El asentamiento de pigmento (~0,001/paso) también roza el límite. | `free_w`/`cap_w` en `f32` (+32 KB/tile) o punto fijo `u16` escalado con redondeo estocástico. Test headless: charco a w=2,2 durante 600 pasos debe bajar. |
| P0 | **Física dependiente de la tasa.** La advección usa velocidad en px/paso sin `dt` ([fluid_half.wgsl#L234](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-media/src/shaders/fluid_half.wgsl#L234)), pero fuerzas, evaporación y asentamiento sí multiplican por `dt`. `target_sim_hz()` baja a 30 Hz en 4K con >65 % húmedo ([lib.rs#L1707-L1715](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-gpu/src/lib.rs#L1707-L1715)): el flujo por segundo se reduce a la mitad mientras el secado no cambia. | `dt` fijo de 1/60 (cámara lenta uniforme) o flujos en px/s × `dt` con subpasos bajo CFL. |
| P1 | **Pérdida de agua en bordes de tile** (mecanismo confirmado, magnitud no medida). Vecinos no asignados leen 0 y la inclinación deja salir agua hacia ellos; los tiles frontera se añaden tras un *readback* asíncrono cada ≥4 pasos y las banderas se borran por lote. | Caras no asignadas como pared de flujo cero, halo permanente de 1 tile o petición de tiles en GPU con *append buffer*. |
| P1 | **Redefinir un pigmento personalizado recolorea la pintura existente**, porque los slots 14/15 son globales; solo se invalida la capa activa y las demás quedan con caché obsoleta. | Hornear los slots 14/15 a `dry_RT` antes de reasignar, o tabla de slots por capa con conteo de referencias. |
| P2 | Grafito siempre bajo la acuarela de la misma capa; el levantamiento cae geométricamente con cada ciclo húmedo/seco (mínimo 42 % fijado por horneado); escritura de uniformes sobreescrita dentro del mismo *submit*. | Bandera de orden de trazo o segundo estrato de grafito; separar «asentado previo» de «asentado nuevo» y bajar el mínimo fijado (~0,1); uniforme propio para el pase de *dabs*. |

**Mejoras de fidelidad**

| Sev. | Mejora |
|---|---|
| P1 | **Difusión capilar en papel seco** (Curtis et al. 1997, §4.3). Hoy la máscara húmeda solo avanza desde `free_w`, así que un lavado en mesa plana nunca repta ni se deshilacha. Esto daría bordes húmedo-sobre-húmedo naturales y *blooms* sin los atajos `semi_wet_boost` / `v_backrun`. |
| P1 | **Calibrar K/S con datos medidos.** Los arrays de `pigment.rs` (L358-417) se etiquetan «calibrados» sin fuente. Ajustar contra espectros publicados (p. ej. base de datos RIT de Okumura 2005) o contra *drawdowns* propios con el NNLS que ya existe, y vigilar el metamerismo en absorbentes estrechos (ftalo, quinacridona) con bandas de 37,5 nm. Documentar la fuente en `NOTICE`. |
| P2 | Anisotropía de fibra del papel (textura de orientación + tensor de flujo). |
| P2 | Solver de presión más fuerte: 6 iteraciones Jacobi en malla colocada dejan divergencia residual. Gauss-Seidel rojo-negro o multigrid pequeño en la media malla. |
| P2 | Óptica: aplicar Saunderson inverso a la reflectancia del papel; escalar K y S por espesor en lugar de interpolar R y T linealmente para la opacidad de capa; etiquetar Multiply/Screen como modos artísticos. |
| P2 | Trazo: puntos predichos solo para visualización (reducir latencia percibida) y uso del azimut para pinceles planos/lengua de gato (hoy la inclinación solo estira la elipse). |

### 3.4 Rendimiento GPU y memoria

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | **VRAM fija.** Dos cachés de nivel densas 4096² × 5 *slices* × 8 B = 671 MiB cada una, **1,34 GiB** aunque el lienzo esté vacío ([compositor.rs#L148-L170](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/crates/engine-gpu/src/compositor.rs#L148-L170)); el *slice* auxiliar usa 2 canales. Una capa activa totalmente húmeda con 4 bancos ≈ 2,4 GB. La paginación LRU/LZ4 prometida en ADR-0004/0005 no existe y no hay límite de capas. En un Mac de 8 GB esto es inviable. | Cachés de nivel dispersas por tile, textura auxiliar RG8/RG16 aparte, paginación de capas inactivas, liberar canales asentados vacíos y límite de capas según memoria disponible. |
| P1 | **Esperas bloqueantes en rutas interactivas.** Cada levantamiento del lápiz llama a `device.poll(wait_indefinitely)` para el deshacer CoW; la bandeja de mezcla se renderiza por *readback* CPU bloqueante; también el cuentagotas, la exportación y el guardado. | Anillo de *staging buffers* y cierre del registro de deshacer 1-2 frames después; bandeja renderizada directamente a textura. |
| P1 | **Ruido de papel recalculado** (12 hashes + 2 lecturas) por celda en cada pase de simulación y dos veces por píxel en el compositor, aunque es de muy baja frecuencia (≤0,165 ciclos/mm). | Hornearlo en una textura de 256² o en una caché por tile. |
| P1 | **Recomposición de todo tile húmedo en cada paso** (`mark_active_tiles_dirty()` tras cada lote): 16,7 Mpx de KM de 16 slots por paso a 4K. | Que la GPU marque solo los tiles que cambiaron y usar *indirect dispatch*. |
| P1 | **Despachos de *dabs* en serie**: 3 despachos con barreras por *dab*, cada uno sobre el tile completo de 64×64; la pluma con espaciado ≤0,75 px genera cientos o miles por frame. | Despachar solo la caja del *dab*, agrupar *dabs* por tile y actualizar el depósito una vez por lote. |
| P2 | Superficie `Bgra8UnormSrgb` sin *dither* en el lienzo (bandas en lavados suaves); en pantallas no-P3 el shader sigue emitiendo valores P3 (sobresaturación); carga desigual a 120 Hz (0/1 pasos alternos); `timestamp_writes: None` impide medir en GPU. | `Rgba16Float` o *dither* TPDF; conversión según el espacio de la pantalla; repartir trabajo entre frames; *timestamp queries* en builds de perfilado. |

### 3.5 App macOS: arquitectura Swift

**Qué está bien:** Swift 6 estricto sin `@unchecked`/`nonisolated(unsafe)`; presión, inclinación y rotación del lápiz manejadas; coalescencia de ratón desactivada durante el trazo; `CADisplayLink` bajo demanda que se pausa a 0 Hz en reposo; APIs de macOS 26 tras `#available`.

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P1 | **Todo el motor en el hilo principal**: `EngineBridge` es `@MainActor`, `tickAndRender` corre en `.main` y guardar, cargar, exportar y el autosave de 60 s (un archivo 4K multicapa) bloquean la UI. Esperar `nextDrawable` también frena la entrega de eventos. | Corto plazo: escritura de archivos en un ejecutor de fondo con progreso. Largo plazo: hilo de render dedicado con cola de muestras sin bloqueos. |
| P1 | **`StudioModel` como objeto-dios**: ~143 propiedades y ~139 funciones (L2074-4782). Mezcla motor, persistencia, panel de referencia, popovers, autosave, recientes, toasts y telemetría. `Core` importa SwiftUI/AppKit y guarda `Color`/`NSImage`. `brushSize.didSet` re-codifica a JSON y escribe `UserDefaults` en cada tick del slider. | Partir en `DocumentController`, `BrushSettingsStore` (persistencia con *debounce*), `ReferenceImageModel` y `ChromeState`. Sacar los tipos de UI de `Core`. |
| P1 | **Ciclo de documento artesanal**: ventana única, `runModal()`, sin `noteNewRecentDocumentURL` (recientes del Dock vacíos), sin Versiones, Duplicar/Renombrar/Mover, ni varios documentos. | Adoptar `NSDocument` (o `DocumentGroup` + `ReferenceFileDocument`) con un motor por documento. Como mínimo, registrar recientes y usar paneles como hoja. |
| P2 | Ciclo de vida frágil: `passUnretained(metalLayer)` y `onCanvasNeedsRedraw = nil` en `tearDownSession`, que solo se recablea en `init`; si la vista se re-hospeda, el lienzo deja de redibujarse. | Retener el layer y recablear en `viewDidMoveToWindow`. |
| P2 | Sistema de diseño disperso: 217 `.font(.system(size:))` fijos, 300 literales `Color(.displayP3…)`, dos sistemas de iconos dibujados a mano en paralelo (`AquaDockIcon` de ~1.670 líneas y `ToolGlyph`). `LiquidGlassTokens` existe pero apenas se usa. | Tokens de color, tipografía y espaciado centralizados; un único sistema de iconos (idealmente SF Symbols personalizados o un catálogo de assets). |

### 3.6 Experiencia de uso e interacción

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | Cambio de formato destructivo (ver 3.1). | — |
| P1 | **Errores de archivo vagos**: «No se pudo guardar el documento» como toast efímero. | `NSAlert` en hoja con el motivo real (requiere 3.2) y acciones de recuperación («Guardar como…»). |
| P1 | **Bloqueos perceptibles** en autosave, guardado y exportación (ver 3.5). | Progreso visible y trabajo en segundo plano. |
| P2 | **Atajos poco descubribles y README desalineado**: las teclas de una letra (B, P, W, D, I, R, F, 0, 1–6, [ ]) no aparecen en los menús. El README dice que `Esc` cierra el panel de dinámica (no lo hace) y que `⌘0` restablece la rotación (en el código es `⌥⌘0`); omite `⌘=`, `⌘−`, `⇧⌘N`, `⌘J`, `⌘E`, `⌥⌘[ ]` y `⌥⌘I`. | Una única tabla de atajos como fuente de verdad que genere menús, la guía `⌘/` y la sección del README. |
| P2 | Sin *onboarding* más allá de la guía `⌘/`. | Primer arranque con un pliego de ejemplo y 3-4 sugerencias contextuales que se puedan descartar. |
| P2 | Sin miniatura en Quick Look ni icono de documento propio. | Extensión de Quick Look que lea `preview.png` del `.avpp` (ya existe dentro del contenedor). |

### 3.7 Accesibilidad y localización

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | **`AtelierSlider` / `AtelierRampSlider` sin accesibilidad**: solo `DragGesture`; sin `accessibilityValue`, sin `accessibilityAdjustableAction` y sin foco. Controlan dinámica de pincel, secado, zona muerta y calidez del papel. Los editores de curva de presión tampoco son accesibles. | `.accessibilityElement()`, etiqueta, valor y acción ajustable (paso ≈ 1/20 del rango), `.focusable()` y flechas con `onKeyPress`. |
| P1 | **Tab y Espacio secuestrados** por un monitor de teclas local de toda la ventana ([CanvasNSView.swift#L365-L381](file:///Users/nestor/Documents/PAINTING%20SOFTWARE/apps/macos/Sources/AVeryPersonalPainter/CanvasNSView.swift#L365-L381)): con Acceso total por teclado, Tab nunca mueve el foco y Espacio nunca pulsa un botón. | Manejar esas teclas en `keyDown` solo cuando el lienzo es el primer respondedor; mover el modo enfoque a otra combinación (p. ej. `⌃⌘F`). |
| P1 | **Reducir movimiento parcial**: las animaciones disparadas desde el modelo (`withAnimation(.snappy…)`) y el resorte del menú radial lo ignoran. El README promete «soporte completo de accesibilidad». | Condicionar esas animaciones y moderar la afirmación del README hasta que VoiceOver funcione. |
| P1 | **Cero localización**: sin catálogo de strings ni `defaultLocalization`; lógica que compara texto en español (`trimmed == "Tono personal"`); números con `String(format: "%.2f")` que muestran «.» en vez de «,». | String Catalog con `defaultLocalization: "es"`, `LocalizedStringResource` en `Core`, `.formatted(.number…)` y banderas en lugar de comparar textos. |
| P2 | Galería de útiles sin modificadores de accesibilidad; filas de capa sin rasgo de botón ni acción de renombrar; lienzo y bandeja invisibles para VoiceOver. Paleta sin ayudas para daltonismo (los pigmentos se distinguen solo por color en la UI). | Etiquetas en tarjetas, acción de renombrar, descripción del lienzo, código del pigmento visible como alternativa al color. |

### 3.8 Pruebas

**Qué hay:** 116 pruebas Rust (unitarias + 16 de integración GPU headless: ida y vuelta `.avpp`, corrupción, exportación, deshacer, estrés 4K) y 42 pruebas Swift Testing sobre lógica de `Core`.

| Sev. | Hueco | Recomendación |
|---|---|---|
| P1 | Sin *fuzzing* ni pruebas de propiedades del parser no confiable (ningún crate tiene `[dev-dependencies]`). | `cargo-fuzz` para `load_avpp`, `decode_tile_channel_blob` y `decode_mixing_tray_blob`; `proptest` para codificadores de blobs y para la matemática KM/NNLS. |
| P1 | Pruebas GPU con aserciones heurísticas (rangos de luma/alfa); los PNG generados nunca se comparan con referencias. | Imágenes *golden* en `tests/golden/` con tolerancia ΔE, *diffs* como artefactos de CI. Ojo: `.gitignore` ignora `*.png`, así que hay que añadir `!crates/**/tests/golden/**`. |
| P1 | No hay pruebas de los fallos reales encontrados (carga corrupta que deja el motor vacío, evaporación `f16`, pérdida de agua en bordes, cambio de preset). | Una prueba de regresión por cada P0/P1 de este documento, escrita antes de corregir. |
| P2 | `tile_pool.rs`, `watercolor.rs` y `compositor.rs` sin pruebas unitarias; la UI vive en un target ejecutable no testeable; sin pruebas de autosave/recuperación vía motor ni de rutas de error FFI. | Mover las vistas a un target de librería; pruebas *snapshot* (claro, oscuro, alto contraste, transparencia reducida); test de motor headless para guardar, cargar y deshacer desde Swift. |
| P2 | Sin seguimiento de regresiones de rendimiento. | Ver 3.9: benchmarks versionados y job no bloqueante que publique JSON. |

### 3.9 CI/CD, distribución y cadena de suministro

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P0 | **Benchmarks no versionados.** `perf_bench` y `round2_bench` se compilaron desde `crates/engine-gpu/examples/`, que no existe en el repo ni en el historial. El CHANGELOG cita cifras exactas (p. ej. «3.582 → 55,7 ms») imposibles de reproducir. | Versionar los ejemplos, añadir `docs/perf.md` (comando, hardware, tamaño) y un job no bloqueante que suba resultados. |
| P0 | **Release con builds sin notarizar.** Solo se notariza y grapa el DMG; el `.app.zip` sale de una app copiada antes de notarizar. Sin secretos, el release publica builds ad-hoc sin avisar (el `dist/` local es `adhoc` y `spctl` lo rechaza). | Orden: firmar app → notarizar → `stapler staple` → crear DMG → firmar/notarizar/grapar DMG → re-zipear la app grapada. En tags, fallar o forzar `draft: true` si no hay notarización. Clave API de App Store Connect en lugar de `--password`. |
| P1 | `cargo deny` solo revisa licencias; sin `[advisories]`; `[bans]`/`[sources]` configurados pero nunca ejecutados (188 paquetes en `Cargo.lock`). | `cargo deny check` completo con `yanked = "deny"`. |
| P1 | Toolchain sin fijar: sin `rust-toolchain.toml` ni `rust-version`; CI usa `stable` + `clippy -D warnings` (cada versión nueva de Rust puede romper CI sin cambios de código); sin `--locked`; `cbindgen` sin versión. | Fijar toolchain y herramientas, y usar `--locked`. |
| P1 | Sin control de deriva de la cabecera generada `avpp_engine.h`. | `git diff --exit-code` sobre la cabecera tras regenerarla en CI. |
| P1 | Un solo job en `macos-15`: el código de macOS 26 tras `#if compiler(>=6.2)` nunca se compila en CI y tampoco se prueba el mínimo macOS 14. | Matriz `macos-14` / `macos-15` / Xcode 26, al menos para `swift build`. |
| P1 | Actions referenciadas por tag y no por SHA; release con `contents: write` y caché compartida; `ci.yml` sin bloque `permissions`. | Fijar por SHA, `permissions: contents: read` en CI, sin `rust-cache` en el job de firma. |
| P1 | `Package.swift` elige la librería Rust *debug* o *release* según la fecha de modificación: un `cargo build` suelto puede enlazar un motor *debug* sin avisar. `unsafeFlags` impide usar el producto como dependencia. | *Release* por defecto o error si falta `AVPP_RUST_PROFILE`; a largo plazo, `.xcframework` como `binaryTarget`. |
| P2 | `CFBundleShortVersionString = 0.2.0-beta.1` (Apple espera tres enteros); `CFBundleVersion` fijo en `2`; sin tags git aunque el CHANGELOG lista una versión; `codesign --deep` (desaconsejado); sin archivo de *entitlements*. | Preflight que compare tag, Cargo y plist; «beta» solo en el tag; entitlements explícitos. |
| P2 | Sin actualizaciones (Sparkle) ni informes de fallos. La app no hace ninguna llamada de red, cosa buena para la privacidad pero no documentada. | Declarar «sin telemetría ni red» en el README y decidir entre Sparkle (EdDSA) o un aviso de versión vía GitHub Releases. Informes de fallos opt-in con MetricKit. |

### 3.10 Documentación y proceso

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P1 | El README afirma cosas que el código no cumple: «soporte completo de accesibilidad», atajos incorrectos, «bastan las Command Line Tools» (hacen falta CLT con SDK de macOS 26 y, en esta máquina, los tests de Swift Testing ni compilan). | Revisar el README contra el código; marcar lo que es objetivo y no realidad. |
| P1 | Las ADR-0004/0005 describen paginación LRU/LZ4 y un contrato de medio enchufable que no existen. | O implementarlos o añadir una sección «Estado» a cada ADR con lo pendiente. |
| P2 | Todo en español, sin `CONTRIBUTING`, `SECURITY.md` (necesario ahora que se parsean archivos no confiables) ni visión de arquitectura más allá del árbol del README. | `SECURITY.md` con contacto, `CONTRIBUTING` breve, `docs/architecture.md` con el flujo trazo → simulación → composición → presentación, y un resumen en inglés si se busca comunidad. |
| P2 | **Ritmo de commits orientado a la estética**: decenas de commits «polish» de Liquid Glass seguidos, con mensajes que repiten el mismo arreglo (traffic lights del About en 3 commits). | Ciclo por iteración: primero robustez, luego pulido; criterios de «terminado» que incluyan prueba de regresión y accesibilidad. |

---

## 4. Producto: brechas frente a la competencia

Referencias: **Rebelle 8** (suite multimedia, máscaras, selecciones, time-lapse, exportación hasta 32K con NanoPixel), **Expresii** (CFD en GPU, pincel 3D con deformación por inclinación y rotación, raster-vectorial con zoom «infinito»), **Procreate** e **ArtRage** (flujo de trabajo y comodidad). Esta sección es de criterio de producto y no de auditoría de código.

| Prioridad | Brecha | Por qué importa |
|---|---|---|
| Alta | **Cinta de enmascarar / fluido de enmascarar** y selecciones básicas | Es una técnica central de la acuarela real; sin ella no se pueden reservar blancos con precisión. |
| Alta | **Formatos personalizados y mayor resolución de exportación** (hoy 5 presets, máximo 4096²) | Ilustradores e impresión necesitan tamaños arbitrarios y 300 ppp en A3/A4. Requiere resolver antes la memoria GPU (3.4). |
| Alta | **Grabación de proceso (time-lapse)** | El deshacer CoW por tiles ya captura la historia; reproducirla es relativamente barato y muy valorado para compartir. |
| Media | **Pincel con modelo de cerdas / deformación 3D** (Rebelle Bristle, Expresii Yibi) | Es el mayor salto de expresividad después de la física del agua; hoy la inclinación solo estira el *dab*. |
| Media | **Exportación por capas** (PSD/TIFF multicapa u OpenRaster) | Integrarse con Photoshop, Affinity o Krita para el acabado. |
| Media | **Secador / soplador dirigido** y gotas por gravedad con inclinación interactiva | Ya hay gravedad 360°; un soplador sería una interacción física diferencial y barata. |
| Media | **Medios reales separados** (gouache con cuerpo, tinta permanente) sobre un `MediumModule` real | Hoy gouache y tinta son variantes de acuarela; desbloquear 3.2 permite medios con comportamiento propio. |
| Baja | **iPad** (Apple Pencil nativo) | El motor portable y la ADR-0001 lo preparan, pero exige memoria GPU acotada y un shell UIKit. |
| Baja | Biblioteca de papeles y pigmentos ampliable por el usuario (importar escaneos de papel, pigmentos medidos) | Diferenciación para el nicho de acuarelistas exigentes. |

---

## 5. Hoja de ruta propuesta

```mermaid
flowchart LR
    F0["Fase 0 · Estabilizar<br/>1-2 semanas"] --> F1["Fase 1 · Motor sano<br/>2-4 semanas"]
    F1 --> F2["Fase 2 · Fidelidad y escala<br/>4-6 semanas"]
    F2 --> F3["Fase 3 · Producto<br/>continuo"]
```

**Fase 0 · Estabilizar (antes de cualquier release público)**
1. Carga `.avpp` transaccional + `LayerStack` no vacío + prueba con archivo truncado.
2. Confirmación o rediseño del cambio de formato del pliego.
3. Enums FFI como `u32` validados; flag `poisoned`; manejador de errores wgpu y *device lost*.
4. Prefijo LZ4 validado en bandeja y *snapshots*; presupuesto total del archivo; `MAX_LAYERS`.
5. Versionar benchmarks; arreglar el orden de notarización; fallar el release si no hay firma.
6. `cargo deny check` completo, toolchain fijado, `--locked`, control de deriva de la cabecera.
7. Corregir el README (accesibilidad, atajos, requisitos de toolchain).

**Fase 1 · Motor y app sanos**
1. `AvppStatus` + `engine_last_error_message` + alertas con causa en Swift.
2. Guardado, autosave y exportación fuera del hilo principal; deshacer de fin de trazo sin `poll` bloqueante.
3. Accesibilidad de sliders y curvas; Tab/Espacio solo en el lienzo; Reducir movimiento completo.
4. Partir `engine-gpu/src/lib.rs`, la FFI y `StudioModel` por responsabilidad.
5. *Fuzzing* del parser, imágenes *golden* y matriz de CI macOS 14/15/26.
6. String Catalog y formateo numérico localizado.

**Fase 2 · Fidelidad y escala**
1. `free_w` en `f32` o punto fijo con redondeo estocástico; `dt` fijo o flujos en unidades por segundo.
2. Paredes de flujo cero o halo en bordes de tile.
3. Cachés de nivel dispersas, paginación de capas inactivas y límite de capas por memoria.
4. Ruido de papel horneado, recomposición solo de tiles cambiados y *dabs* por caja delimitadora.
5. Difusión capilar en papel seco y calibración K/S con datos medidos y documentados.
6. `MediumModule` real (prerrequisito de gouache y tinta con comportamiento propio).

**Fase 3 · Producto**
Fluido de enmascarar, formatos personalizados y exportación de alta resolución, time-lapse, exportación por capas, pincel de cerdas, `NSDocument` con varios documentos y, más adelante, iPad.

---

## 6. Lo que conviene conservar

- La separación motor portable Rust/WGSL ↔ shell nativo con ABI C estrecho (ADR-0001) es la decisión correcta para el objetivo multiplataforma.
- El enfoque espectral de 8 bandas con KM estable y NNLS para el muestreo seco es un diferenciador real frente a la mezcla RGB/RYB de la competencia.
- El guardado atómico, `catch_unwind` en toda la frontera y la validación de tamaños por entrada ya son mejores que la media.
- El *display link* bajo demanda (0 Hz en reposo) y el arranque paralelo del motor son buenas prácticas de eficiencia energética en macOS.
- Glosario y ADRs: mantenerlos vivos y alineados con el código.
