# Arquitectura de AVeryPersonalPainter

**AVeryPersonalPainter** combina un motor portátil de física y colorimetría espectral en **Rust + `wgpu` (WGSL / Metal)** con una interfaz nativa de **macOS en Swift 6 (AppKit + SwiftUI)** enlazados estáticamente a través de un ABI C estrecho y validado ([ADR-0001](./adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)).

---

## 1. Flujo principal del fotograma

Desde el contacto del lápiz o trackpad hasta el píxel Display P3 (o sRGB) en pantalla, cada interacción recorre cuatro etapas bien acotadas: **trazo → simulación física → composición espectral dispersa → presentación**, con E/S de archivos desacoplada en segundo plano (`EngineFileIOActor`) y diagnósticos de error estructurados a través del ABI C.

```mermaid
flowchart LR
    subgraph macOS["Shell nativo macOS (Swift 6 · AppKit + SwiftUI)"]
        IN["Entrada 120–240 Hz\nNSEvent / Pencil / Trackpad\n(CanvasNSView)"]
        UI["Estado modular del estudio\nStudioState · DocumentController\nBrushSettingsStore · ChromeState\nReferenceImageModel · StudioL10n (es/en)"]
        IO["E/S asíncrona en segundo plano\nEngineFileIOActor + AutosaveManager\n(progreso visible + alertas de recuperación)"]
        DL["CADisplayLink bajo demanda\n120 Hz activo · 0 Hz en reposo"]
    end

    subgraph FFI["Frontera C ABI estática (engine-ffi · libavpp_engine.a)"]
        ABI["avpp_engine.h (cbindgen)\nEnteros u32/u8 TryFrom · AvppStatus\nengine_abi_version · engine_last_error_message\nCanario + poisoned + device-lost · catch_unwind"]
    end

    subgraph Rust["Motor portátil Rust + wgpu (Metal)"]
        ST["1. Trazo (CPU · engine-stroke)\nFiltro 1€ · Catmull-Rom por arco\nAzimut completo · FootprintDab (64 B)"]
        SIM["2. Simulación física (GPU · engine-media)\nMediumModule / LayerMedium · Tiles 64×64\nAgua f32 (FluidWaterF32) · RB-GS SOR 32×32\nSubpasos CFL · Paredes flujo 0 · Capilaridad Curtis §4.3\nTransporte 16 slots · Grafito RG16F"]
        COMP["3. Composición espectral (GPU · engine-gpu)\nKubelka-Munk 8 bandas + Saunderson inverso\nOpacidad K/S · Filtro hash 64-bit + indirect dispatch\nCachés dispersas below/above + aux RG16F\nLinear Display P3 + mipmaps sucios + ruido 256²"]
        PRES["4. Presentación, memoria y E/S (engine-gpu)\nViewport Display P3 / sRGB + dither TPDF\nPaginación LRU/LZ4 · Deshacer CoW anillo async\n.avpp transaccional · Export PNG/JPEG paralelo"]
    end

    IN --> ABI
    UI --> ABI
    IO --> ABI
    DL --> ABI
    ABI --> ST
    ST --> SIM
    SIM --> COMP
    COMP --> PRES
    PRES -. "CAMetalLayer drawable" .-> DL
```

---

## 2. Mapa de módulos del monorepo

### Crates Rust (`crates/`)

| Crate | Responsabilidad principal | Módulos clave |
| --- | --- | --- |
| **`engine-core`** | Dominio puro sin GPU: matemática espectral **Kubelka-Munk de 2 constantes en 8 bandas** (`400–700 nm`), corrección directa e inversa de Saunderson, colorimetría Display P3 / sRGB / OKLCh, muestreo físico **NNLS**, catálogo de 14 pigmentos calibrados (procedencia en [`NOTICE`](../NOTICE)) + 2 personalizados, perfiles de los 20 útiles (incluidos *Fluido de Enmascarar* y *Goma de Enmascarar*), 7 formatos predefinidos + `Custom(w, h)` validado (`512..=8192` px, `×64 px`, `≤ 4096` *tiles*), 4 soportes procedurales de algodón (`1024×1024`) y perfil ICC Display P3. | `lib.rs`, `spectral.rs`, `pigment.rs`, `nnls.rs`, `support.rs`, `icc.rs`, `tests/spectral_properties.rs` |
| **`engine-stroke`** | Procesamiento de entrada en CPU: filtro adaptativo **1€** (posición, presión, altitud y ángulos circulares), suavizado circular, reconstrucción spline *Catmull-Rom* centrípeta remuestreada por longitud de arco y emisor de huellas deformables con orientación completa por azimut (`FootprintDab`, 64 bytes), con sanitización total de `NaN`/`dt`. | `lib.rs`, `one_euro.rs`, `smoothing.rs`, `emitter.rs` |
| **`engine-media`** | Contrato polimórfico **`MediumModule` + `LayerMedium`** ([ADR-0005](./adr/0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md)), memoria dispersa de *tiles* `64×64` en *slabs* de `Storage Buffers` (`f16` empaquetado + *slab* dedicado **`fluid_water_f32`** de `2×f32` + **`fluid_full` `RG16F`** + canal **`Mask` `R8`** de [ADR-0009](./adr/0009-masking-fluid-reserve-channel.md)), solver híbrido independiente de la tasa (subpasos CFL con `sim_step_uniform_buffer` dinámico por subpaso, RB-GS SOR, paredes reflectivas de flujo cero también en `evap_edge` independiente de `dt`, difusión capilar Curtis §4.3), grafito seco insoluble + borrador moldeable, soporte GPU con ruido macroscópico `256×256` horneado y mesa de mezcla cerámica GPU (`672×672`). | `lib.rs` (`MediumModule`, `LayerMedium`, `MediumKind`, `OpticalDescriptor`), `tile_pool.rs`, `watercolor.rs`, `support_gpu.rs`, `mixing_tray.rs`, `shaders/*.wgsl` |
| **`engine-gpu`** | Orquestador modular del motor (`WatercolorEngine`), contexto GPU con detección de *device lost* y consultas `TIMESTAMP_QUERY` por pase (`GpuPassTimings`), pila de capas no vacía (`LayerStack`) con simulación activa única ([ADR-0003](./adr/0003-independent-wet-layers-single-active-simulation.md)) y paginación LRU/LZ4 directa en carga, compositor espectral disperso de 3 niveles con reconstrucción selectiva `below`/`above`, filtro hash GPU e *indirect dispatch*, historial de deshacer *Copy-on-Write* LZ4 asíncrono y verificado, persistencia transaccional `.avpp` v2 ([ADR-0006](./adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)), *time-lapse* sin `fsync` por fotograma y exportación paralela PNG/JPEG + OpenRaster `.ora` $O(N)$ ([ADR-0008](./adr/0008-layered-openraster-export-in-context-layer-filters.md)). | `lib.rs`, `gpu_context.rs`, `stroke_undo.rs`, `layer_stack.rs`, `export.rs`, `compositor.rs`, `viewport.rs`, `document.rs`, `snapshot.rs`, `history.rs`, `engine/{mod,init,stroke_ingest,stroke_undo,layers,undo_apply,document_io,timelapse,tray,render,sampling}.rs`, `shaders/*.wgsl`, `examples/{perf_bench,round2_bench}.rs`, `tests/golden/` |
| **`engine-ffi`** | Biblioteca estática C (`libavpp_engine.a`, `83` funciones `extern "C"`) y definición modular del ABI expuesto hacia macOS (parámetros enteros `u32`/`u8` validados por `TryFrom`, cero *enums* por valor): `AvppStatus`, búfer de error UTF-8 por hilo, `engine_abi_version`, canario de *handle* + estado `poisoned`, diagnóstico `device_lost` / `last_gpu_error`, inicialización Metal y *headless* (incluidos constructores/validación `Custom(w, h)` y `has_mask` en `AvppLayerInfoC`), retención de `CAMetalLayer` en macOS, `#![deny(unsafe_op_in_unsafe_fn)]`, `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` y generación automática con `cbindgen`. | `lib.rs`, `types.rs`, `status.rs`, `convert.rs`, `guard.rs`, `api/{mod,lifecycle,viewport,stroke,brush,layers,document,tray,query}.rs`, `tests.rs`, `cbindgen.toml` |

### Shell nativo macOS (`apps/macos/`)

| Target SwiftPM | Responsabilidad principal | Módulos clave |
| --- | --- | --- |
| **`CAvppEngine`** | Target de librería del sistema que envuelve la cabecera C generada [`avpp_engine.h`](../apps/macos/Sources/CAvppEngine/include/avpp_engine.h) y `module.modulemap`. | `include/avpp_engine.h`, `module.modulemap` |
| **`AVeryPersonalPainterCore`** | Núcleo Swift 6 estricto con puente `@MainActor` y actor de E/S en segundo plano (`EngineFileIOActor`), estado modular del estudio con telemetría segregada, motor de degradado y mezclas de la paleta riñón (`KidneyPaletteModel`), tokens semánticos compartidos (`LiquidGlassColorTokens`), planificación adaptativa de fotogramas (`CanvasFrameSchedulingPolicy`), confirmación no destructiva de formato de pliego (incluidos `Custom(w, h)`), recuperación por documento, atajos unificados y catálogo de localización bilingüe `es`/`en`. | `StudioState.swift`, `KidneyPaletteModel.swift`, `LiquidGlassColorTokens.swift`, `CanvasFrameSchedulingPolicy.swift`, `DocumentController.swift`, `BrushSettingsStore.swift`, `ReferenceImageModel.swift`, `ChromeState.swift`, `StudioTypes.swift`, `EngineBridge.swift` (`EngineFileIOActor`, `EngineError`), `AutosaveManager.swift`, `ShortcutsCatalog.swift`, `Localization.swift` (`StudioL10n`), `RecentDocumentsStore.swift`, `DownSpikeMitigator.swift`, `Resources/Localizable.xcstrings` (`es`/`en`, `832` entradas) |
| **`AVeryPersonalPainter`** | Ejecutable nativo AppKit + SwiftUI: vista de lienzo `CanvasNSView` (`CAMetalLayer` Display P3 retenido + `CADisplayLink` bajo demanda + despacho local de teclas respetando `Tab`/`Space`), mesa de mezcla `MixingTrayCanvasView` compuesta en GPU, interfaz AQUA • Atelier (Liquid Glass en macOS 26+ con respaldo óptico en macOS 14–15 y modo opaco `ReduceTransparency`), controles accesibles para VoiceOver y teclado sin *hover*, y *Reducir movimiento* completo. | `AVeryPersonalPainterApp.swift`, `CanvasNSView.swift`, `MixingTrayCanvasView.swift`, `StudioView.swift`, `AtelierSlider.swift`, `Aqua*.swift`, `*PopoverView.swift`, `DocumentSheets.swift`, `ShortcutsGuideView.swift` |
| **`AVeryPersonalPainterTests`** | Suite Swift Testing (`130` pruebas en `18` suites) sobre lógica modular de `Core`, paleta riñón y degradado central, contraste WCAG AA (`AccessibilityContrastTests`), optimizaciones de energía/caché, verificación de ABI/errores FFI, localización `es`/`en`, atajos, tiendas de estado y pruebas integrales *headless* Swift ↔ Rust. | `StudioModelTests.swift`, `KidneyPaletteModelTests.swift`, `AccessibilityContrastTests.swift`, `PaletteColorFidelityTests.swift`, `OptimizationRegressionTests.swift`, `ModularStoresTests.swift`, `EngineBridgeErrorAndABITests.swift`, `EngineHeadlessRoundtripTests.swift`, `LocalizationCatalogTests.swift`, `ShortcutsCatalogTests.swift`, `RecentDocumentsStoreTests.swift`, `DownSpikeMitigatorTests.swift`, `StrokeSampleRingBufferTests.swift`, `ViewportCameraTests.swift` |

### Calidad, *fuzzing* y regresión visual

| Directorio | Propósito |
| --- | --- |
| [`fuzz/`](../fuzz/README.md) | *Workspace* aislado de `cargo-fuzz` / libFuzzer con 3 objetivos sobre entradas no confiables (`load_avpp`, `decode_tile_blob`, `decode_tray_blob`), validado en Kaggle (`828.795` ejecuciones, `0` fallos) y complementado por pruebas deterministas *offline* de propiedades y mutación en `crates/engine-gpu/tests/blob_properties_and_fuzz.rs` y `crates/engine-core/tests/spectral_properties.rs`. |
| `crates/engine-gpu/tests/golden/` | Imágenes de referencia Display P3 PNG (`wet_watercolor_wash_blend.png`, `graphite_underdrawing_watercolor_glaze.png`, `multilayer_multiply_screen_opacity.png`) verificadas píxel a píxel por `golden_visual_regression.rs` con métrica exacta **CIELAB ΔE (CIE76)** (`mean`, `p99`, `max`) y generación de mapas visuales de diferencias en `target/golden_diffs/`. |
| `crates/engine-gpu/tests/` | Suites GPU *headless* especializadas (`262` pruebas Rust totales en el *workspace*): `physics_fidelity.rs` (`10` invariantes físicos), `vram_and_perf.rs` (`8` pruebas de VRAM dispersa, paginación LRU/LZ4, caché selectiva `below`/`above`, filtro sucio y óptica), `openraster_export.rs` (`7` pruebas de `.ora` y redondeo P3), `timelapse_replay.rs`, `masking_fluid.rs`, `avpp_document_roundtrip.rs`, `v1_stress_4k_formats.rs` y `atelier_brushes_and_tray.rs`. |

### Árbol resumido de código fuente

```text
.
├── crates/
│   ├── engine-core/src/{lib,spectral,pigment,nnls,support,icc}.rs
│   ├── engine-stroke/src/{lib,one_euro,smoothing,emitter}.rs
│   ├── engine-media/src/{lib,tile_pool,watercolor,support_gpu,mixing_tray}.rs + shaders/*.wgsl
│   ├── engine-gpu/
│   │   ├── src/{lib,gpu_context,stroke_undo,layer_stack,export,compositor,viewport,document,snapshot,history}.rs
│   │   ├── src/engine/{mod,init,stroke_ingest,stroke_undo,layers,undo_apply,document_io,tray,render,sampling}.rs
│   │   ├── examples/{perf_bench,round2_bench}.rs
│   │   └── tests/{golden/,golden_visual_regression,physics_fidelity,vram_and_perf,blob_properties_and_fuzz,avpp_document_roundtrip,...}.rs
│   └── engine-ffi/src/{lib,types,status,convert,guard,tests}.rs + api/{mod,lifecycle,viewport,stroke,brush,layers,document,tray,query}.rs
├── apps/macos/
│   ├── Sources/CAvppEngine/include/avpp_engine.h
│   ├── Sources/AVeryPersonalPainterCore/{StudioState,DocumentController,BrushSettingsStore,ReferenceImageModel,ChromeState,StudioTypes,EngineBridge,AutosaveManager,ShortcutsCatalog,Localization,RecentDocumentsStore,DownSpikeMitigator}.swift
│   ├── Sources/AVeryPersonalPainterCore/Resources/Localizable.xcstrings (+ es.lproj / en.lproj)
│   ├── Sources/AVeryPersonalPainter/*.swift
│   └── Tests/AVeryPersonalPainterTests/*.swift
├── fuzz/{Cargo.toml,README.md,fuzz_targets/{load_avpp,decode_tile_blob,decode_tray_blob}.rs}
├── scripts/{build-rust.sh,package-macos.sh,verify-licenses.sh}
└── docs/{architecture.md,perf.md,adr/0001..0009-*.md}
```

---

## 3. Pipeline GPU en detalle

### 3.1 Memoria dispersa por *tiles* (`engine-media/src/tile_pool.rs`)
Cada lienzo se divide en una rejilla de *tiles* de `64×64` px (p. ej. `32×32 = 1024` *tiles* en 2K; `64×64 = 4096` *tiles* en 4K). Los canales se asignan bajo demanda por familia y se validan en tiempo de compilación contra todos los presets de lienzo (`const assert` + retorno `Result` en `DryRtMultiSlabPool`):
- **`FluidHalf`** (`32×32`, `RGBA16F` *ping-pong*, `8 KiB/tile`): velocidad `(u, v)`, presión y divergencia a mitad de resolución.
- **`FluidFull`** (`64×64`, `RGBA16F` *ping-pong*, `32 KiB/tile`) + **`FluidWaterF32`** (`64×64`, `2×f32` *ping-pong*, `32 KiB/tile`): estado húmedo (`wet_mask`, borde de evaporación) acompañado de agua libre y capilar `[free_w, cap_w]` en **precisión `f32` real**, eliminando el estancamiento de evaporación por medio ULP en `f16`.
- **`WetConcBank(0..4)`** y **`SettledConcBank(0..4)`** (`64×64`, `RGBA16F`, `32 KiB/tile`): bancos perezosos de 4 *slots* de pigmento (hasta 16 pigmentos simultáneos), con liberación y compactación automática de *slots* vacíos de halo tras el horneado seco.
- **`DryRt`** (`64×64`, `4×RGBA16F` multi-*slab*, `128 KiB/tile`): par óptico estratificado $(R(\lambda), T(\lambda))$ en 8 bandas para el pigmento fijado.
- **`Graphite`** (`64×64`, `RG16F`, `16 KiB/tile`): densidad y bruñido de grafito/carboncillo aislados de la acuarela.

### 3.2 Cachés espectrales dispersas y paginación LRU/LZ4 (`engine-gpu/src/compositor.rs`, `engine/layers.rs`)
- **Cachés de nivel dispersas (`below_cache` / `above_cache`):** en lugar de texturas densas de lienzo completo (`1,34 GiB` fijos en 4K), cada nivel utiliza un atlas disperso de `4×Rgba16Float` por *tile* pintado más un **búfer auxiliar compacto `Rg16Float`** (`16 KiB/tile`, `wet_optical` + `burnish`) indexado por una tabla `u32` (`UNALLOCATED_SLOT` para *tiles* vacíos → **`0 B`** en lienzos 4K vacíos).
- **Paginación automática LRU/LZ4 y límite de capas consciente de memoria:** las capas inactivas cuyos *tiles* superan el presupuesto suave de VRAM (`DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES = 512 MiB`) se comprimen con LZ4 hacia RAM CPU y liberan sus *slabs* GPU; el compositor hornea sus *tiles* en *streaming* sobre las cachés dispersas sin repaginar la capa completa, y la creación de nuevas capas respeta tanto el límite estructural (`MAX_LAYERS = 32`) como el techo de presupuesto total (`DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES = 3 GiB`).

### 3.3 Shaders WGSL por pase
1. **Deposición de trazo (`brush_dab.wgsl`, `graphite_dab.wgsl`):** despacha únicamente la caja delimitadora alineada a `2×2` de cada `FootprintDab` mediante un anillo de *staging* ordenado en el flujo de comandos, orientando pinceles planos/lengua de gato por azimut completo y transfiriendo agua/pigmento con el depósito vivo (o grafito/borrador en `Graphite`).
2. **Hidrodinámica a media resolución (`fluid_half.wgsl`):** gravedad 360°, difusión viscosa, divergencia y proyección de presión mediante **Gauss-Seidel Rojo-Negro con sobre-relajación (RB-GS SOR)** sobre *tiles* `32×32` bajo subpasos automáticos acotados por CFL (`MAX_SIM_SUBSTEP_DT = 1/60 s`).
3. **Agua, paredes reflectivas y capilaridad (`fluid_full.wgsl`):** advección conservativa en caras escalada por `dt`, **paredes reflectivas de flujo cero** en caras hacia *tiles* no asignados (conservación de masa sin fugas), **difusión capilar en papel seco según Curtis et al. (1997) §4.3** con anisotropía de fibra, absorción y evaporación en `f32` real.
4. **Transporte de pigmentos y horneado (`pigment_transport_multi.wgsl` / `pigment_transport.wgsl`, `bake_dry.wgsl`):** advecta hasta 4 bancos (16 *slots*) en un único despacho cuando el adaptador expone `≥ 17` buffers de almacenamiento, aplicando granulación, asentamiento, rehumedecimiento selectivo por tinción y horneado a `dry_RT` con separación entre pigmento nuevo y previo (piso de fijación `~0.10` para levantamiento multiciclo) y textura `256×256` de ruido macroscópico prehorneado.
5. **Filtro sucio GPU y composición espectral (`compositor.rs`, `bake_level_cache.wgsl`, `composite_dirty_tiles.wgsl`):** calcula una huella de 64 bits por *tile* candidato (incluyendo bordes de 1 px para normales de menisco) y compacta los *tiles* modificados para un **`dispatch_workgroups_indirect`** del compositor Kubelka-Munk de 8 bandas (`km_vec4_rt`), aplicando **Saunderson inverso** al soporte, **opacidad escalada en $(K, S)$**, luz rasante sobre el relieve del papel y generación incremental de *mipmaps* sobre la textura lineal Display P3 (`Rgba16Float`).
6. **Presentación (`viewport.wgsl`):** transforma el pliego en $O(1)$ (paneo, zoom, rotación, volteo espejo), aplica la sombra física del pliego, convierte según el espacio del monitor (**Display P3** o **sRGB**) y aplica ***dithering* TPDF** en superficies de 8 bits antes de emitir al `CAMetalLayer`.
7. **Mesa de mezcla (`mixing_tray.wgsl`):** mezcla sustractiva sobre porcelana `672×672` con geometría, normales y SDF de pocillos precalculados en GPU y fusión de lecturas por bandera sucia.

---

## 4. Integridad de datos, frontera FFI, E/S asíncrona y privacidad

- **Carga transaccional `.avpp` y `LayerStack` no vacío (`layer_stack.rs`, `document.rs`, `engine/document_io.rs`):** todo archivo `.avpp` (ZIP *STORE* atómico con archivo temporal hermano, `sync_all` de archivo y directorio padre y `rename`) se decodifica, migra (`migrate_manifest`) y valida íntegramente fuera de línea bajo `ArchiveBudgets` (`MAX_LAYERS = 32`, `MAX_ARCHIVE_ENTRIES = 512`, `2 GiB` descomprimidos totales, validación cruzada de preset/dimensiones/índices y LZ4 estrictamente acotado sin `decompress_size_prepended`). Solo si toda la carga tiene éxito se intercambia el estado vivo; un archivo truncado o corrupto nunca vacía ni corrompe la obra abierta.
- **Deshacer *Copy-on-Write* LZ4 asíncrono y verificado (`stroke_undo.rs`, `engine/stroke_undo.rs`, `engine/undo_apply.rs`, `history.rs`):** la captura *before-tile* se codifica en el mismo `CommandEncoder` del trazo (con ruta rápida exclusiva `Graphite` para medios secos), y el cierre al levantar el lápiz usa un **anillo de *staging* no bloqueante** sin `device.poll(wait_indefinitely)` interactivo. Al deshacer/rehacer se usa `decompress_tile_delta_checked` de forma transaccional: cualquier delta corrupto aborta el paso sin dejar mutaciones parciales.
- **Exportación paralela en *streaming* (`export.rs`):** lee la textura `Rgba16Float` lineal Display P3 mediante tablas LUT `f16`, comprime bandas PNG en paralelo (`flate2` + combinación exacta `adler32_combine`) incrustando perfil ICC Display P3 o aplicando mapeo perceptual OKLCh a sRGB (PNG 8/16-bit y JPEG).
- **Frontera C ABI endurecida (`crates/engine-ffi/src/`):** cero *enums* por valor en el ABI (solo enteros `u32`/`u8` convertidos con `TryFrom`), `engine_abi_version()` verificado al arranque por `EngineBridge`, código estructurado `AvppStatus` + `engine_last_error_message` UTF-8 por hilo, canario mágico en el *handle* borrado de forma volátil al destruir, bandera `poisoned` tras pánicos, manejadores `on_uncaptured_error` y `set_device_lost_callback` expuestos mediante `engine_is_device_lost` / `engine_last_gpu_error`, y retención explícita de `CAMetalLayer` hasta después de soltar el motor.
- **E/S fuera del hilo principal y recuperación de errores (`EngineBridge.swift`, `DocumentController.swift`, `AutosaveManager.swift`):** guardar, abrir, exportar y autoguardar (aislado por documento + detección de `recovery.avpp` heredado) corren en `EngineFileIOActor` con indicador de progreso en la interfaz y hojas `NSAlert` con la causa real del motor y acciones de recuperación (*Reintentar*, *Guardar como…*, *Recrear motor gráfico*).
- **Privacidad por diseño:** ninguna capa del monorepo incluye clientes HTTP, analítica ni telemetría; toda la computación y el almacenamiento son estrictamente locales.

---

## 5. Alcance pendiente · Hoja de ruta de Fase 3 (Producto)

Con los frentes de integridad, FFI, accesibilidad, localización, pruebas/fuzzing/goldens, física `f32`/capilaridad, memoria GPU dispersa, modularización, `MediumModule`, fluido de enmascarar ([ADR-0009](./adr/0009-masking-fluid-reserve-channel.md)), formatos `Custom(w, h)`, exportación `.ora` ([ADR-0008](./adr/0008-layered-openraster-export-in-context-layer-filters.md)), *time-lapse* `.mov` y Quick Look (`AvppThumbnail.appex`) completados, el trabajo futuro pertenece a la expansión de producto de **Fase 3**:
- **Medios físicos dedicados sobre `MediumModule`:** solver independiente de óleo/impasto 3D (`OilImpastoMedium` con altura de pasta `R16F` y normales de cerdas) y comportamiento físico propio para gouache con cuerpo y tinta permanente.
- **Arquitectura multidocumento macOS (`NSDocument`):** múltiples ventanas simultáneas con un motor por documento y Versiones de macOS ([ADR-0007](./adr/0007-single-window-single-document-v1.md)).
- **Extensiones avanzadas de estudio:** selecciones/cinta de enmascarar, exportación PSD/TIFF multicapa, escaneos fotométricos `CC0-1.0` de papel e importación de papeles/pigmentos del usuario, y futuro shell **iPad (UIKit)**.
