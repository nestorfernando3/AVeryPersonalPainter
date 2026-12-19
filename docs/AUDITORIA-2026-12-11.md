# Auditoría · AVeryPersonalPainter

**Fecha:** 2026-12-11 · **Commit auditado:** `8698d63` (rama `feat/v1-studio-mvp`)
**Frentes:** Funcionalidad · Optimización · UI/UX

---

## 0. Resumen ejecutivo

La ronda anterior de diagnóstico (`docs/DIAGNOSTICO-MEJORAS.md`, sobre `3486fa7`) se ha cerrado casi por completo: carga `.avpp` transaccional, FFI sin enums por valor, `AvppStatus`, agua en `f32`, cachés dispersas, paginación LRU/LZ4, E/S en segundo plano, accesibilidad, localización es/en, *fuzzing* y *goldens*. El motor está sano: `clippy` limpio y unas 190 pruebas Rust en verde; la app Swift compila sin avisos de código.

El riesgo se ha desplazado. Ya no está en la integridad de datos sino en tres sitios:

1. **Rendimiento de la simulación tras la Ola 2.** La física nueva es 3,2 veces más cara por paso y el mecanismo de degradación a 30 Hz quedó anulado por los subpasos CFL. Algunas operaciones pesadas siguen bloqueando el hilo principal durante segundos.
2. **Densidad y legibilidad de la interfaz.** Cuatro zonas de cromo permanentes, tipografía base de 11,5 pt con textos de hasta 6,8 pt y 13 tamaños distintos por debajo de 12 pt, en contradicción con el principio de *ligereza*.
3. **Funciones de producto que un acuarelista echa en falta**: reserva de blancos (fluido de enmascarar), tamaños de pliego libres, exportación por capas y un primer arranque guiado.

> **Reconciliación final (2026-12-19 · cierre `BL-006`):** Todos los hallazgos pendientes de esta auditoría y de los Ciclos 0–3 han sido cerrados y verificados en verde (`0` ítems abiertos en [`docs/agentes/BACKLOG.md`](./agentes/BACKLOG.md)): `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en los 5 *crates* (`BL-002a/b`), rendimiento GPU/VRAM `perf_bench` + `GpuPassTimings` (`BL-001a/b`, `BL-020`, `BL-021`, `BL-005`), fidelidad física (`BL-019`), formatos personalizados `Custom(w, h)` (`BL-004`), ergonomía completa de Reserva y hoja de exportación veraz (`BL-024`), accesibilidad P1 (`BL-022`), pruebas WCAG AA + Swift↔Rust (`BL-023`, `130` pruebas Swift / `262` pruebas Rust / `832` claves `es`/`en`) y campaña `cargo-fuzz` en Kaggle (`828.795` ejecuciones, `0` fallos).
>
> **Estado histórico (2026-12-13, post-Ciclos 0–3 del swarm):** ver la tabla de cierre del §0.1. El sistema de color semántico y la unificación de paletas están integrados (`d78b963`). Además, el swarm de mejora continua cerró 13 hallazgos adicionales (1 P0, 11 P1, 1 P2) en los niveles 1, 2 y 3 (integridad de datos, frontera FFI y fidelidad física), quedando registrados todos los cierres y los 12 hallazgos abiertos restantes (rendimiento GPU, accesibilidad, robustez `unwrap` y producto) en [`docs/agentes/ESTADO.md`](./agentes/ESTADO.md) y [`docs/agentes/BACKLOG.md`](./agentes/BACKLOG.md).

### 0.1 Tabla de cierre

| Hallazgo | Estado | Qué se hizo |
|---|---|---|
| Degradación a 30 Hz anulada (P0) | Corregido | `plan_sim_steps`: un subpaso CFL por paso y sin deuda acumulada en fotogramas lentos. Benchmark nuevo `sim_4k_full_wet_120f`. |
| Secado y fusión en el hilo principal (P0) | Corregido | `dryInstantlyAsync` / `mergeLayerDownAsync` en el préstamo exclusivo del motor, con píldora de progreso. |
| Congelación y pérdida de muestras durante E/S (P1) | Corregido | Los trazos nuevos se rechazan durante el préstamo; las muestras de un trazo en curso pasan a un desbordamiento sin pérdida y se vacían en orden al terminar; velo sobre el lienzo tras 350 ms. |
| Dos catálogos de localización (P1) | Corregido | `scripts/sync-localization.py` genera los `.strings` desde `.xcstrings`; CI falla si divergen. |
| Propiedades de capa sin deshacer (P2) | Corregido | Opacidad, visibilidad, bloqueo, modo y nombre entran en el historial; un arrastre de opacidad se agrupa en un solo paso. |
| Tamaños de pliego cerrados (P2) | Corregido en parte | Nuevos A4 vertical y horizontal a ≈302 ppp (`2496×3520`). El formato libre sigue pendiente. |
| Autoguardado aplazado 60 s (P2) | Corregido | Reintento cada 3 s mientras se pinta, hasta un minuto. |
| `unwrap`/`expect` (P2) | Revisado | En código de biblioteca son 23 sitios únicos, no 172 (el recuento inicial incluía módulos de prueba). Se eliminaron los que podían fallar en ejecución (hilos de inicialización y bloqueos envenenados); el resto son invariantes tras reservar memoria. |
| Lecturas bloqueantes de la bandeja (P1) | Rebajado a P3 | Medido: 1,6 ms por mezcla y render, cacheado y limitado a 60 Hz. No compensa reescribirlo. |
| Cromo permanente (P1) | Rebajado | Las cuatro zonas ya se atenúan al 22–26 % y dejan de recibir clics mientras se pinta. Las dos paletas son ya una sola, con estado plegado (riñón) y desplegado (estuche y mesa de mezcla). |
| Tipografía pequeña (P1) | Corregido | Cuerpo a 12 pt y suelo de 10 pt en toda la escala; solo los códigos C.I. dentro de pastillas quedan en 9 pt. |
| Objetivos de clic pequeños (P2) | Corregido | Los 7 botones de icono reales (18–22 pt) tienen ahora un área de 24 × 24 pt; los otros 19 marcos pequeños eran decorativos. |
| Ayuda contextual escasa (P2) | Sin cambios necesarios | El recuento de `.help()` no veía los tooltips pasados como parámetro `help:`; casi todos los controles ya tienen nombre y atajo. |
| Sin primer arranque guiado (P2) | Corregido | Tarjeta de bienvenida con cuatro gestos, descartable con `Esc` y reabrible desde Ayuda. |
| Ventana única sin decisión explícita (P2) | Corregido | [ADR-0007](./adr/0007-single-window-single-document-v1.md). |
| `DIAGNOSTICO-MEJORAS.md` desactualizado (P2) | Corregido | Marcado como superado. |
| Regresión de simulación sin documentar (P2) | Corregido | Sección «Regresiones conocidas» en el CHANGELOG. |
| `CFBundleShortVersionString` (P2) | Corregido | `0.2.0`. |
| Fluido de enmascarar (P1) | Corregido | Útiles «Fluido de Enmascarar» y «Goma de Enmascarar» con canal de reserva por capa, paredes de flujo cero, película solo en el *viewport*, `.avpp` v2 y deshacer: [ADR-0009](./adr/0009-masking-fluid-reserve-channel.md). |
| Exportación por capas y *time-lapse* (P2) | Corregido | OpenRaster (`.ora`) con cada capa calculada en contexto; al recomponerla la diferencia media es ΔE2000 ≤ 0,02 ([ADR-0008](./adr/0008-layered-openraster-export-in-context-layer-filters.md)). *Time-lapse* `.mov` reproducido desde el historial sin tocar el documento abierto. |
| Color semántico (186 literales reales) (P1) | Corregido | Tokens semánticos con variantes de tema y contraste WCAG AA integrados en `d78b963` (`6468cfa`). |
| Miniatura Quick Look (P2) | Corregido | `AvppThumbnail.appex`, compilado y firmado por `package-macos.sh --release`. Probado con Quick Look en este equipo, aún no en Finder con la app instalada. |

### Los 10 hallazgos de mayor impacto

| # | Hallazgo | Frente | Sev. |
|---|---|---|---|
| 1 | La degradación a 30 Hz en 4K ya no ahorra trabajo: los subpasos CFL la convierten en 2 pasos de 1/60 s | Optimización | P0 · **corregido** |
| 2 | `dryInstantly` (`D`/`⌘D`) y `mergeLayerDown` se ejecutan síncronos en el hilo principal: hasta ~2,4 s de bloqueo en 4K húmedo | Optimización / UX | P0 · **corregido** |
| 3 | Coste por paso de simulación 2K: 2,96 ms antes, 9,55 ms ahora (+223 %), por encima del presupuesto de un fotograma a 120 Hz | Optimización | P1 |
| 4 | Durante guardado/autoguardado el lienzo se congela y el anillo de 1.024 muestras descarta las más antiguas si se llena | Funcionalidad / UX | P1 |
| 5 | Cromo permanente en cuatro zonas (≈334 pt horizontales), contrario a la ligereza prometida | UI/UX | P1 |
| 6 | Escala tipográfica fragmentada y pequeña (base 11,5 pt, mínimo 6,8 pt) sobre cristal translúcido | UI/UX | P1 |
| 7 | Sin fluido de enmascarar ni selecciones: no se pueden reservar blancos | Funcionalidad | P1 |
| 8 | Dos fuentes de localización en paralelo (`Localizable.xcstrings` y `*.lproj/Localizable.strings`) | Funcionalidad / mantenimiento | P1 |
| 9 | Sin primer arranque guiado ni ayuda contextual; 49 `.help()` para una UI con decenas de controles personalizados | UI/UX | P2 |
| 10 | `DIAGNOSTICO-MEJORAS.md` sin versionar y desactualizado: describe como vigentes fallos ya corregidos | Documentación | P2 |

---

## 1. Evidencia recogida

| Comprobación | Resultado |
|---|---|
| `cargo clippy --workspace --all-targets --release` | Sin avisos |
| `cargo test --workspace --release` | ≈190 pruebas, **0 fallos** (incluidas GPU headless, *goldens* ΔE, VRAM y FFI) |
| `swift build` (`AVPP_RUST_PROFILE=release`) | Compila en 15 s; solo dos avisos de rutas de búsqueda de las Command Line Tools |
| `TODO` / `FIXME` / `todo!` en código de producción | 0 |
| `panic!` en código de producción | 0 |
| `.unwrap()` / `.expect()` fuera de pruebas | 172 (conviene auditar cuáles pueden fallar en tiempo de ejecución) |
| `device.poll(wait_indefinitely)` en código de producción | 19 (`gpu_context` 4, `tile_pool` 4, `mixing_tray` 4, `watercolor` 3, `stroke_undo` 3, `render` 1) |
| Literales `Color(.displayP3…)` en Swift | 288 |
| Tamaños tipográficos ≤ 10 pt | 20 usos, mínimo 6,8 pt |
| `.help()` (tooltips) | 49 |
| Modificadores de accesibilidad | 93 · `reduceMotion` respetado en 152 puntos |

---

## 2. Funcionalidad (Features)

### 2.1 Qué está completo y bien resuelto

- **Ciclo de documento**: nuevo, abrir, guardar, guardar como, recientes del Dock (`noteNewRecentDocumentURL`), recuperación por documento, confirmación del cambio de formato y alertas con causa real.
- **Deshacer**: cubre trazos, añadir, duplicar, borrar, mover y fusionar capas, limpiar lienzo y secado instantáneo, con verificación transaccional.
- **Medios y útiles**: 18 útiles, 14 pigmentos + 2 personalizados aislados por *tile*, 4 soportes, bandeja de mezcla, muestreo húmedo y NNLS en seco.
- **Exportación**: PNG 8/16 bits P3, PNG sRGB perceptual y JPEG en ambos espacios, con perfil ICC.
- **Superficie FFI** coherente: 75 funciones `extern "C"`, versión de ABI verificada al arrancar, estado `poisoned` y diagnóstico de pérdida de dispositivo.

### 2.2 Hallazgos

| Sev. | Hallazgo | Evidencia | Recomendación |
|---|---|---|---|
| P1 | **Congelación y posible pérdida de muestras durante E/S.** Mientras el actor de E/S tiene el *handle*, `tickAndRender` devuelve `true` sin renderizar ni simular, y `drainStrokeSamples` no vacía el anillo. El anillo tiene 1.024 posiciones y, lleno, sobrescribe las más antiguas. El autoguardado se omite si se está pintando, pero un trazo **iniciado** durante un guardado manual largo (32 capas 4K) se congela en pantalla y puede perder su arranque. | [EngineBridge.swift:1715-1718](../apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L1715), [EngineBridge.swift:466-490](../apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L466), [EngineBridge.swift:1162-1168](../apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L1162) | Bloquear el inicio de trazo mientras haya E/S (con cursor de espera) o capturar una instantánea CPU de los *tiles* y devolver el *handle* antes de comprimir y escribir. Como mínimo, un anillo de desbordamiento sin pérdida durante el *lease*. |
| P1 | **Sin reserva de blancos.** No existe fluido de enmascarar, cinta ni selección. Es la técnica central de la acuarela realista. | Búsqueda sin resultados en `crates/*/src` y `apps/macos/Sources` | Implementar como medio propio sobre `MediumModule` (`MediumKind::Mask`): bloquea `free_w` y depósito, se retira con un útil «goma de enmascarar». |
| P1 | **Dos catálogos de localización en paralelo.** Conviven `Localizable.xcstrings` y `es.lproj`/`en.lproj/Localizable.strings` en el mismo *bundle*. Una cadena añadida en uno y no en otro dará resultados distintos según la tabla que gane. | `apps/macos/Sources/AVeryPersonalPainterCore/Resources/` | Mantener solo `.xcstrings` como fuente y generar los `.strings` en el *build* si SwiftPM con Command Line Tools los necesita; añadir prueba de paridad. |
| P2 | **Tamaños de pliego cerrados.** Cinco formatos; el A4 vertical (`2048×2880`) da ≈248 ppp, por debajo de los 300 ppp de impresión. | `CanvasSizePreset` en `engine-core/src/lib.rs:704` | Formato libre acotado por presupuesto de VRAM, y A4/A3 a 300 ppp ahora que las cachés son dispersas. |
| P2 | **Propiedades de capa sin deshacer.** Opacidad, visibilidad, modo de fusión, bloqueo y nombre no entran en el historial. | `engine/layers.rs:585-650` (sin `undo_history.push`) | Entrada `UndoDelta::LayerProps` ligera (sin *tiles*). |
| P2 | **Sin exportación por capas** (PSD/TIFF/OpenRaster) ni *time-lapse*, pese a que el deshacer CoW ya guarda la historia. | `AvppExportFormat` (5 variantes planas) | OpenRaster primero (ZIP + PNG, reutiliza el exportador); *time-lapse* como reproducción del historial. |
| P2 | **Ventana única.** No hay `NSDocument` ni varios documentos abiertos. | `AVeryPersonalPainterApp.swift:438` | Aceptable para v1; documentarlo como decisión (ADR) en lugar de dejarlo implícito. |
| P2 | **Sin miniatura en Quick Look** aunque el `.avpp` ya lleva `preview.png`. | `Info.plist` declara el UTI, no hay extensión | Extensión Quick Look Thumbnail mínima. |

---

## 3. Optimización

### 3.1 Qué está bien

Las cifras de `docs/perf.md` son reproducibles con binarios versionados. Cachés de nivel 4K vacías en `0 B` (antes 1,34 GiB); trazo 2K 4,5 veces más rápido; pintura 4K alejada 2,7 veces; guardado, carga y exportación entre 21 % y 34 % más rápidos; `CADisplayLink` a 0 Hz en reposo; deshacer de fin de trazo sin `poll` bloqueante.

### 3.2 Hallazgos

**Correcciones aplicadas a los dos P0**

- **Degradación a 30 Hz.** Nueva función `plan_sim_steps` en [render.rs](../crates/engine-gpu/src/engine/render.rs): cada paso avanza como máximo `MAX_SIM_SUBSTEP_DT` (1/60 s) de tiempo físico, así que cuesta exactamente un subpaso CFL. Bajo carga el lavado evoluciona a cámara lenta (mitad de velocidad a 30 Hz) en lugar de costar lo mismo que a 60 Hz. Si el intervalo de fotograma supera 1,5 periodos, se codifica un solo paso y se descarta la deuda acumulada, lo que corta la espiral. Pruebas: `degraded_cadence_costs_one_cfl_substep_per_step` y `slow_frames_never_accumulate_simulation_debt`.
- **Secado y fusión fuera del hilo principal.** `EngineBridge.dryInstantlyAsync()` y `mergeLayerDownAsync(at:)` usan el mismo préstamo exclusivo del *handle* que el guardado; `DocumentController.performExclusiveEngineOperation` muestra la píldora de progreso («Secando la capa…», «Fusionando capas…») e impide que se solapen con una operación de archivo. `StudioModel.dryInstantly()` sigue siendo síncrono si hay 48 *tiles* húmedos o menos (≈30 ms); por encima pasa a segundo plano. La fusión siempre va en segundo plano. Prueba headless: «Instant drying and merge-down of a fully wet sheet run off the main actor and release the handle».
- **Verificación:** `cargo fmt --check`, `clippy -D warnings` sin avisos, 195 pruebas Rust y 72 pruebas Swift en verde. No se ha probado en la app con lápiz real ni se ha vuelto a ejecutar `perf_bench`.

| Sev. | Hallazgo | Evidencia | Recomendación |
|---|---|---|---|
| P0 | **La degradación a 30 Hz quedó anulada.** `target_sim_hz()` baja a 30 Hz en 4K con más del 65 % de *tiles* húmedos para ahorrar GPU, pero `step_simulation_batch` recibe `step_dt = 1/30` y `compute_cfl_substeps` lo parte en 2 subpasos de 1/60 s. El trabajo por segundo es el mismo que a 60 Hz. El acumulador admite hasta 3 pasos por fotograma, así que un fotograma lento puede encadenar 6 subpasos y alimentar una espiral de caída. | [render.rs:175-183](../crates/engine-gpu/src/engine/render.rs#L175), [render.rs:258-268](../crates/engine-gpu/src/engine/render.rs#L258), [watercolor.rs:51-65](../crates/engine-media/src/watercolor.rs#L51) | Decidir qué se sacrifica bajo carga: o se ralentiza el tiempo físico (paso de 1/60 s a 30 Hz reales, la pintura «va más lenta» pero estable), o se reduce resolución de la simulación. Limitar el acumulador a 1 paso cuando el fotograma anterior superó el presupuesto. Añadir un benchmark `sim_4k_full_wet_120f` que mida ms/fotograma reales. |
| P0 | **Bloqueos largos en el hilo principal.** `dryInstantly()` llama a `engine_dry_instantly` de forma síncrona en `@MainActor`; `perf.md` mide 2.433 ms en 4K totalmente húmedo. `mergeLayerDown` seca antes de fusionar y sufre lo mismo. Con `D` o `⌘D` el usuario ve el cursor giratorio. | [EngineBridge.swift:1188-1191](../apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L1188), [EngineBridge.swift:1302-1304](../apps/macos/Sources/AVeryPersonalPainterCore/EngineBridge.swift#L1302) | Reutilizar `performSerializedBackgroundIO` para estas operaciones (con indicador de progreso) o repartir el secado en varios fotogramas como «secador» animado, que además es una interacción física coherente con el producto. |
| P1 | **Regresión de coste por paso de simulación.** `sim_and_composite_2k_30steps`: 88,7 ms antes, 286,4 ms ahora (9,55 ms/paso). A 120 Hz el presupuesto es 8,3 ms. `dry_instantly_4k_full_wet` pasó de 1.319 a 2.433 ms. `perf.md` lo explica como coste de fidelidad, pero no hay perfilado por pase. | `docs/perf.md`, tabla `perf_bench` | Activar *timestamp queries* por pase (agua `f32`, Curtis §4.3, RB-GS SOR, transporte) y publicar el desglose. Candidatos: menos iteraciones SOR con *warm start*, capilaridad cada 2 pasos, saltar Curtis en *tiles* sin frente húmedo. |
| P1 | **19 esperas `wait_indefinitely` en producción.** La bandeja de mezcla (4) y `tile_pool` (4) siguen leyendo de GPU de forma bloqueante en rutas interactivas. | ver tabla §1 | Priorizar la bandeja: renderizarla a textura compartida con el `CALayer` en lugar de *readback* RGBA8. |
| P2 | **172 `unwrap`/`expect` fuera de pruebas.** No es un fallo por sí mismo, pero en un motor que se presenta como «nunca se envenena» conviene revisarlos. | `grep` en `crates/` | Pasar `clippy::unwrap_used` como `warn` en `engine-gpu` y `engine-media` y justificar los que queden. |
| P2 | **Autoguardado aplazado 60 s si se está pintando.** Si el usuario pinta justo al vencer el temporizador, la ventana de pérdida se duplica a 120 s. | [DocumentController.swift:555-590](../apps/macos/Sources/AVeryPersonalPainterCore/DocumentController.swift#L555) | Reintentar al levantar el lápiz (o a los 5 s) en lugar de esperar al siguiente ciclo. |
| P2 | **Efectos de cristal costosos en GPU.** 36 materiales/desenfoques y 52 sombras SwiftUI sobre un `CAMetalLayer` a 120 Hz. No hay medición de su coste. | `apps/macos/Sources` | Medir con Instruments (Metal System Trace) durante un trazo; congelar o rasterizar el cromo mientras `isActivelyPainting`. |

---

## 4. UI/UX

### 4.1 Qué está bien

Simetría diestro/zurdo, modo enfoque, `Tab` libre para el acceso por teclado, atajos con fuente única (`ShortcutsCatalog`), *Reducir movimiento* respetado de forma amplia, códigos C.I. como alternativa no cromática, temas claro/oscuro neutros, confirmación del cambio de formato y alertas con acciones de recuperación. El HUD de telemetría se atenúa al pintar.

### 4.2 Hallazgos

| Sev. | Hallazgo | Evidencia | Recomendación |
|---|---|---|---|
| P1 | **Cromo permanente contra la ligereza.** Cuatro zonas siempre visibles: barra superior de dos líneas, muelle de 60 pt con 11 iconos, cinta inferior de 60 pt y barra lateral de 274 pt con paleta, cuatro deslizadores y tarjeta de física. En un portátil de 1.440 pt de ancho el cromo ocupa ≈23 % del ancho. La paleta existe dos veces (riñón en la barra lateral y Godete con `P`). | `StudioView.swift:8-12`, `:302-375` | Jerarquía en tres niveles: **siempre** (útil, color, tamaño, agua), **a demanda** (física del estudio, capas, soporte) y **experto** (dinámica, curvas). Fusionar las dos paletas en una superficie con estados plegado/desplegado. Ocultar la barra lateral automáticamente al pintar, no solo en modo enfoque. |
| P1 | **Tipografía pequeña y fragmentada.** La escala `LiquidGlassTokens.Typography` tiene base 11,5 pt (el cuerpo de macOS es 13 pt) y 13 tamaños entre 8,5 y 12 pt; además hay usos sueltos de 6,8, 7,2, 7,5 y 8,3 pt. Sobre cristal translúcido encima de un papel claro, la legibilidad cae. | [LiquidGlassStyle.swift:42-75](../apps/macos/Sources/AVeryPersonalPainter/LiquidGlassStyle.swift#L42), `AquaKidneyPaletteView.swift:1253`, `GravityLevelView.swift:86`, `PhysicalPaletteView.swift:381` | Reducir a 5-6 estilos con estilos de texto semánticos (`.body`, `.callout`, `.caption`, `.caption2`), suelo de 10 pt, y comprobar contraste WCAG AA en ambos temas con *Reducir transparencia* desactivado. |
| P1 | **Color sin sistema.** 288 literales `Color(.displayP3…)` repartidos por las vistas; cualquier ajuste de tema o contraste exige tocar decenas de archivos. | `grep` en `apps/macos/Sources` | Tokens semánticos (`surface`, `onSurface`, `accent`, `stroke`…) en un catálogo de colores con variantes claro/oscuro/alto contraste. |
| P2 | **Sin primer arranque guiado.** No hay pantalla de bienvenida ni sugerencias contextuales; las funciones físicas (inclinación, prehumedecer, vaso de agua, muestreo) son poco descubribles. | Búsqueda de `onboard`/`welcome`/`firstLaunch` sin resultados | Pliego de ejemplo y 3-4 sugerencias descartables (pintar, enjuagar con `W`, inclinar el pliego, muestrear con `I`). |
| P2 | **Ayuda contextual escasa.** 49 `.help()` para una interfaz con iconos de cristal dibujados a mano (no SF Symbols) cuyo significado no es evidente. | `grep .help(` | Tooltip con nombre y atajo en cada control del muelle, la cinta y la barra lateral, generado desde `ShortcutsCatalog`. |
| P2 | **Objetivos de clic pequeños.** 26 elementos con marco inferior a 20×20 pt. | `grep .frame(width:…height:…)` | Mínimo 24×24 pt de área pulsable (`contentShape`) aunque el dibujo sea menor. |
| P2 | **Lienzo congelado sin aviso durante E/S** (ver §2.2). El indicador de progreso existe, pero el lienzo no comunica que está bloqueado. | `EngineBridge.swift:1715` | Velo sutil sobre el lienzo y cursor de espera mientras dure el *lease*. |

---

## 5. Documentación y proceso

| Sev. | Hallazgo | Recomendación |
|---|---|---|
| P2 | `docs/DIAGNOSTICO-MEJORAS.md` está sin versionar y describe como vigentes fallos ya corregidos (enums por valor, `f16`, cachés densas, ausencia de localización). Quien lo lea sacará conclusiones falsas. | Añadir al inicio «Estado: superado por `AUDITORIA-2026-12-11.md`» con una tabla de cierre por hallazgo, o retirarlo. |
| P2 | `perf.md` reconoce la regresión de simulación, pero el CHANGELOG solo destaca las mejoras. | Sección «Regresiones conocidas» en el CHANGELOG con las dos cifras que empeoraron. |
| P2 | `CFBundleShortVersionString = 0.2.0-beta.1` sigue sin el formato de tres enteros que espera Apple. | `0.2.0` en el plist y «beta» solo en la etiqueta git. |

---

## 6. Hoja de ruta propuesta

**Iteración 1 · Fluidez (1-2 semanas)**
1. ~~Corregir la degradación a 30 Hz y acotar el acumulador (§3.2, P0).~~ Hecho.
2. ~~Sacar `dryInstantly` y `mergeLayerDown` del hilo principal (§3.2, P0).~~ Hecho.
3. Perfilado por pase con *timestamp queries* y benchmark 4K húmedo a 120 fotogramas.
4. Bloqueo explícito del trazo durante E/S y velo sobre el lienzo (§2.2).
5. Unificar la localización en `.xcstrings`.

**Iteración 2 · Ligereza visual (2-3 semanas)**
1. Jerarquía de tres niveles y fusión de las dos paletas.
2. Escala tipográfica de 5-6 estilos con suelo de 10 pt y verificación de contraste.
3. Tokens de color semánticos.
4. Tooltips desde `ShortcutsCatalog` y áreas pulsables de 24 pt.
5. Primer arranque guiado.

**Iteración 3 · Producto**
Fluido de enmascarar, formatos libres a 300 ppp, deshacer de propiedades de capa, exportación OpenRaster, *time-lapse* y miniatura Quick Look.

---

## 7. Lo que conviene conservar

- El rigor con que se cerró la ronda anterior: cada P0 tiene ahora prueba de regresión, y las cifras de rendimiento son reproducibles.
- La arquitectura Rust/WGSL + Swift con ABI C estrecho, versionado y validado.
- La política de privacidad «100 % local, sin red».
- La transparencia de `perf.md` al documentar también lo que empeoró: es la base para decidir el equilibrio entre fidelidad física y fluidez.
