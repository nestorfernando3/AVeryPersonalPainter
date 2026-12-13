# Registro de cambios (Changelog)

Todos los cambios relevantes de **AVeryPersonalPainter** se documentan en este archivo siguiendo el formato [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) y [Versionado Semántico](https://semver.org/lang/es/).

---

## [Unreleased]

### Integridad de trazo, *time-lapse*, soportes y CI (Ciclo 2 · swarm de mejora continua)
- **Reversión en `StrokePhase::Cancel`, respaldo CoW húmedo `> 64` *tiles* y errores de caché paginada (`BL-010`):** cancelar un trazo multi-fotograma revierte los *tiles* GPU ya tocados y descarta `pending_dabs` sin ensuciar el historial; `wet_pigment_tiles` garantiza deshacer íntegro de lavados pigmentados extensos (`> 64` *tiles*) preservando `< 40 MiB` en 4K pre-humedecido (`6,91 MiB` medidos); `bake_sparse_level_stack` registra los fallos de descompresión vía `record_gpu_error`.
- **Exportación *time-lapse* atómica/asíncrona, cancelación FFI y Quick Look (`BL-014`):** `TimelapseMovieWriter` escribe a archivo temporal hermano y promueve con `replaceItemAt` sin `DispatchSemaphore` ni `Thread.sleep`; `AvppProgressCallback` conecta progreso determinado y botón «Cancelar» (`Esc`/VoiceOver) en el estudio; `engine_export_timelapse_frames` valida alineación de `out_result`; `AvppPreviewReader` resiste EOCD falsos en comentarios ZIP y evita *upscaling* o dimensiones `0` en `fittedSize`.
- **Relieve calibrado de los 4 soportes en GPU (`BL-017`):** `SupportGpuResources::compute_height_calibration` respeta la calibración física de `HotPressCotton` (`0,304`), `WarmCreamCotton` (`0,560`), `ColdPressCotton` (`0,718`) y `RoughCotton` (`0,870`) en lugar de estirar todos los papeles a `~0,84`, manteniendo normalización acotada para mapas externos no calibrados; imágenes *golden* actualizadas (`ΔE = 0,0000`).
- **Puerta CI/Release y estabilidad de pruebas (`BL-013`, `BL-025`):** `release.yml` añade `sync-localization.py --check`, `bash -n` y `swift test`; `ci.yml` y `release.yml` verifican `AvppThumbnail.appex` (`plist`, versión, `codesign` y *sandbox*); `scripts/build-rust.sh` usa `--locked` y escritura sin deriva de `avpp_engine.h`; `StudioModelTests` sustituye el *sleep* fijo de *debounce* por sondeo acotado.

### Integridad de datos (Ciclo 1 · swarm de mejora continua)
- **Deshacer/rehacer `merge_layer_down` y *time-lapse* sin corrupción silenciosa (`BL-007`):** emisión de centinelas `CompressedTilePayload::empty()` simétricos en los deltas CoW de la capa destino (`diff_layer_tile_maps`) y limpieza de `custom_slots_dirty_mask` al vaciar Bank 3, eliminando pintura/grafito fantasma tras deshacer fusiones y en fotogramas pre-fusión de *time-lapse*.
- **Conservación de pigmento bajo fluido de enmascarar (`BL-008`):** `bake_dry.wgsl` y `watercolor.rs` consolidan correctamente `settled_conc` bajo `DRYING_CONSOLIDATE_ALL` y preservan `w + s` íntegro sobre píxeles sellados en secado normal (`ADR-0009`).
- **Recuperación automática resiliente y arranque asíncrono (`BL-009`):** `DocumentController` conserva en disco el snapshot `.avpp` de recuperación ante fallos transitorios (ofreciendo reintento real hasta éxito o descarte explícito) y abre documentos pendientes de arranque de forma asíncrona sin bloquear `@MainActor` (`ADR-0007`).
- **Cobertura adversarial `.avpp` v2 (`BL-012`):** ampliadas las pruebas de propiedades/mutación y `decode_tile_blob` a los 13 canales (incluido `Mask`), presets `A4 300 ppp` y migración real en disco de archivos ZIP `.avpp` v1→v2.

### Regresiones conocidas
- **Coste de la simulación física completa (Ola 2):** `sim_and_composite_2k_30steps` pasó de `88,7 ms` a `286,4 ms` (`9,55 ms`/paso) y `dry_instantly_4k_full_wet` de `1.319 ms` a `2.433 ms`, por el agua `f32`, la difusión capilar Curtis §4.3 y el solver RB-GS SOR. Ver [`docs/perf.md`](./docs/perf.md) y el benchmark `sim_4k_full_wet_120f`.

### Paleta única y color semántico
- **Una sola paleta:** el riñón de la barra lateral y el antiguo Godete son ahora los dos estados de la misma pieza. Al desplegarla (`P`, centro del riñón o menú Paleta), los pigmentos pasan al estuche y el riñón muestra la mezcla activa, el vaso de agua y el botón de fijar. Ningún pigmento aparece dos veces.
- **Menos papel tapado:** el panel queda unido a la barra lateral y es más bajo; las mezclas guardadas pasan a dos filas bajo el estuche.
- **Paleta fijada tras la galería:** `P` la recupera en lugar de cerrarla sin que se vea.
- **Color semántico:** los colores de la interfaz salen de tokens con variantes para *Claro piedra*, *Oscuro neutro* y *Aumentar contraste*; los colores de estado alcanzan WCAG AA sobre claro.

### Fluido de enmascarar (reserva de blancos)
- **Dos útiles nuevos en la categoría «Reserva»:** «Fluido de Enmascarar» pinta una reserva de látex y «Goma de Enmascarar» la retira dejando ver el papel o lo pintado debajo. El borrador del lápiz sobre un útil de reserva actúa como goma.
- **Reserva física:** sobre la zona enmascarada no se deposita agua ni pigmento, y el agua libre, la capilar y el pigmento la tratan como una pared de flujo cero. El horneado a seco no toca lo que hay debajo.
- **Película amarillenta translúcida** en el lienzo del estudio; nunca aparece en exportaciones, miniaturas ni previsualizaciones.
- **Formato `.avpp` v2** con el canal `tiles_mask.lz4` y migración automática desde v1, más deshacer/rehacer por *tile*. Ver [ADR-0009](./docs/adr/0009-masking-fluid-reserve-channel.md).

### Salidas: OpenRaster por capas, time-lapse y miniaturas de Quick Look
- **Exportación OpenRaster por capas (`.ora`):** `mimetype`, `stack.xml`, `mergedimage.png`, miniatura y un PNG de 16 bits por capa más el papel. Cada capa se deriva en contexto, sobre el fondo de las capas visibles inferiores, como filtro `svg:multiply`, `svg:screen` o `src-over` elegido por medición; al recomponerla con las reglas W3C reproduce el compuesto Kubelka-Munk con un ΔE2000 medio de 0,02 o menos en las pruebas. Los PNG llevan un perfil ICC sRGB incrustado (`iCCP`) para que Krita no los lea como lineales. Ver [ADR-0008](./docs/adr/0008-layered-openraster-export-in-context-layer-filters.md). FFI: `AvppExportFormat_OpenRasterLayers = 5`.
- **Time-lapse del proceso (`.mov`):** reproduce el historial de deshacer en un motor sin ventana, desde una copia del documento en memoria, y codifica un fotograma por paso a H.264 (8 fps, 2 s de pausa final) con AVFoundation. La obra abierta, su historial y su selección no cambian. FFI: `engine_export_timelapse_frames` con progreso y cancelación.
- **Miniaturas de Quick Look para `.avpp`:** extensión `AvppThumbnail.appex` (`QLThumbnailProvider`) que lee el `preview.png` del archivo sin descomprimir el lienzo. `scripts/package-macos.sh` la compila con `swiftc -application-extension`, la incrusta en `Contents/PlugIns` y la firma con *sandbox*.

### Auditoría 2026-12-11 · segunda ronda
- **E/S sin pérdida de trazos:** durante guardar, abrir, exportar, secar o fusionar se rechazan los trazos nuevos, las muestras de un trazo en curso se conservan sin límite y el lienzo muestra un velo si la operación dura más de 350 ms.
- **Deshacer de propiedades de capa:** opacidad, visibilidad, bloqueo, modo de fusión y nombre; un arrastre continuo de opacidad cuenta como un solo paso.
- **Formatos A4 a 300 ppp:** `A4 Vertical · 300 ppp` (`2496×3520`) y `A4 Horizontal · 300 ppp` (`3520×2496`).
- **Localización con fuente única:** `scripts/sync-localization.py` genera los `.strings` desde `Localizable.xcstrings` y CI comprueba que no diverjan.
- **Legibilidad y accesibilidad:** escala tipográfica con cuerpo de 12 pt y suelo de 10 pt; áreas de clic mínimas de 24 × 24 pt en botones de icono.
- **Bienvenida en el primer arranque** con cuatro gestos del estudio, reabrible desde Ayuda.
- **Autoguardado** que reintenta cada 3 s si coincide con un trazo, en lugar de esperar otro minuto.
- **Robustez:** los hilos de inicialización y los bloqueos envenenados ya no provocan pánicos; devuelven error o recuperan el estado.
- **Benchmark `sim_4k_full_wet_120f`** y [ADR-0007](./docs/adr/0007-single-window-single-document-v1.md) (ventana única).

### Rendimiento bajo carga (auditoría 2026-12-11)
- **Degradación de simulación con coste acotado:** con la cadencia reducida a `30 Hz` (4K con más del 65 % de *tiles* húmedos) cada paso avanza `1/60 s` de tiempo físico y cuesta un único subpaso CFL; antes los subpasos anulaban el ahorro. Bajo carga el lavado evoluciona a cámara lenta. Los fotogramas lentos (más de 1,5 periodos) codifican un solo paso y descartan la deuda acumulada.
- **Secado instantáneo y fusión hacia abajo fuera del hilo principal:** se ejecutan en el préstamo exclusivo del motor con indicador de progreso; el secado de 48 *tiles* húmedos o menos sigue siendo síncrono.

### Seguridad e integridad de datos (Fase 0 y Fase 1)
- **Carga `.avpp` 100 % transaccional y pila de capas no vacía (`LayerStack<T>`):** `load_avpp` decodifica, migra (`migrate_manifest`) y valida todo el archivo fuera de línea antes de intercambiar el estado vivo; un documento corrupto o truncado nunca vacía ni destruye la obra abierta.
- **LZ4 estrictamente acotado y presupuestos globales (`ArchiveBudgets`):** eliminado todo uso de `decompress_size_prepended` en código de producción (`mixing_tray.rs`, `snapshot.rs`, `document.rs`), con límites estrictos (`MAX_LAYERS = 32`, `MAX_ARCHIVE_ENTRIES = 512`, `2 GiB` totales descomprimidos), validación cruzada de preset/dimensiones/`tile_idx`/slots personalizados, `AVPP_SCHEMA_VERSION` consistente al guardar y `sync_all` del directorio padre tras el `rename` atómico.
- **Deshacer/rehacer transaccional verificado:** aplicación mediante `decompress_tile_delta_checked` que aborta el paso completo ante deltas corruptos en lugar de dejar mutaciones parciales.
- **Manejadores de error y pérdida de dispositivo `wgpu`:** callbacks explícitos `on_uncaptured_error` y `set_device_lost_callback`, comprobación de retornos de `device.poll`, retorno `Result` + `const assert` de capacidad en `DryRtMultiSlabPool` y diagnósticos consultables vía `engine_is_device_lost` / `engine_last_gpu_error`.
- **Confirmación no destructiva del formato de pliego:** cambiar el formato del lienzo en el popover de soporte exige confirmación explícita (con opción de guardar primero cuando el documento tiene cambios) antes de crear un nuevo pliego.

### Frontera C ABI y seguridad FFI (`engine-ffi`)
- **Cero *enums* por valor en el ABI:** todas las funciones `extern "C"` reciben parámetros enumerados como enteros `u32`/`u8` validados exhaustivamente con `TryFrom`, eliminando cualquier comportamiento indefinido ante valores fuera de rango.
- **Errores estructurados y verificación de ABI:** añadidos `AvppStatus`, búfer de error UTF-8 por hilo (`engine_last_status`, `engine_last_error_message`), verificación de versión de ABI (`engine_abi_version`) al arrancar en `EngineBridge`, estado `poisoned` (`engine_is_poisoned`) tras pánicos capturados, canario mágico borrado de forma volátil al destruir *handles* y retención explícita de `CAMetalLayer` en macOS (`RetainedMetalLayer`) hasta después de destruir `WatercolorEngine`.
- **Modularización y disciplina `unsafe`:** activado `#![deny(unsafe_op_in_unsafe_fn)]` con comentarios `SAFETY` en todos los bloques `unsafe` y descomposición de `crates/engine-ffi/src/` en `types.rs`, `status.rs`, `convert.rs`, `guard.rs` y `api/{lifecycle,viewport,stroke,brush,layers,document,tray,query}.rs`.

### Fidelidad física, óptica y contrato `MediumModule` (Fase 2)
- **Agua libre y capilar en `f32` real (`FluidWaterF32`):** *slab* dedicado `2×f32` (`32 KiB/tile`) que elimina el estancamiento de evaporación por medio ULP en `f16` sobre charcos profundos incluso con secado lento (`0.25×`).
- **Solver independiente de la frecuencia con subpasos CFL (`MAX_SIM_SUBSTEP_DT = 1/60 s`):** advección escalada por `dt` y subdivisión automática para converger entre `30`, `40`, `60` y `120 Hz`.
- **Paredes reflectivas de flujo cero y difusión capilar Curtis §4.3:** conservación exacta de masa en bordes hacia *tiles* no asignados mientras se expanden vecinos bajo demanda, más reptado capilar orgánico en papel seco sobre mesa plana modulado por relieve y anisotropía de fibra.
- **Solver de presión RB-GS SOR, levantamiento multiciclo y azimut completo:** Gauss-Seidel Rojo-Negro con sobre-relajación en media malla `32×32`, separación entre pigmento recién asentado y previo en `bake_dry` (piso `~0.10` que preserva el levantamiento en pigmentos de baja tinción como `PB29` sin perder la fijación de `PB15:3`) + compactación automática de *slots* `settled_conc` vacíos, y orientación completa por azimut del lápiz en `Flat` y `Filbert`.
- **Calibración espectral $(K, S)$ y óptica de composición:** ajuste de perfiles espectrales (`PR254`, `PB15:3` y los 14 pigmentos de catálogo) con procedencia documentada en [`NOTICE`](./NOTICE), **Saunderson inverso** sobre la reflectancia del soporte, **opacidad de capa escalada físicamente en $(K, S)$**, soporte de superficies **Display P3 / sRGB** con ***dithering* TPDF** en 8 bits y horneado automático a `dry_RT` al redefinir pigmentos personalizados (`+`, *slots* `14`/`15`) en todas las capas.
- **Contrato polimórfico `MediumModule` + `LayerMedium` y motor modular (`engine-gpu` / `engine-media`):** ampliación real de `MediumModule` (`MediumKind`, `OpticalDescriptor`, simulación por lotes, acceso a *tiles* y contabilidad VRAM) integrado en `LayerState.medium`, y descomposición de `crates/engine-gpu/src/` en `gpu_context.rs`, `stroke_undo.rs`, `layer_stack.rs`, `export.rs` y `engine/{init,stroke_ingest,stroke_undo,layers,undo_apply,document_io,tray,render,sampling}.rs`.

### Memoria GPU 4K y rendimiento (Fase 2 · ver [`docs/perf.md`](./docs/perf.md))
- **Cachés de nivel dispersas y búfer auxiliar compacto `RG16F`:** `below_cache` y `above_cache` migran de texturas densas (`1,342 MiB` fijos en 4K) a atlas dispersos por *tile* → **`0 B`** en lienzos 4K vacíos (`220.68 MiB` totales en 4K vacío de 3 capas; `11.70 MiB` de cachés en un 4K de 3 capas pintado localizado; `avpp_load_4k` pasa de `1,622 MiB` a **`969.81 MiB`** VRAM, **−40.2 %**).
- **Paginación automática LRU/LZ4 y límite de capas consciente de memoria:** expulsión sin pérdidas de capas inactivas hacia RAM CPU (`512 MiB` de presupuesto suave por defecto) con horneado en *streaming* hacia las cachés dispersas y techo de memoria (`3 GiB` / `MAX_LAYERS = 32`).
- **Deshacer de fin de trazo no bloqueante, despacho de *dabs* por caja delimitadora y filtro sucio GPU:** anillo de *staging* asíncrono para CoW undo, *dabs* acotados a cajas `2×2`, ruido macroscópico de papel prehorneado `256×256`, filtro GPU de huellas de 64 bits con `dispatch_workgroups_indirect`, fusión de lecturas de la bandeja cerámica y soporte opcional de `TIMESTAMP_QUERY` (`stroke_ingest_and_sim_2k_60f`: `246.47 → 54.36 ms`, **4.5× más rápido**; `paint_4k_zoomed_out_30f`: `77.04 → 28.15 ms`, **2.7× más rápido**).

### App macOS: UX, accesibilidad, localización y arquitectura Swift 6
- **Accesibilidad completa (VoiceOver, teclado y *Reducir movimiento*):** soporte VoiceOver + teclado en `AtelierSlider`, `AtelierRampSlider`, editores de curvas de presión (`P1`/`P2`), `GravityLevelView`, `BrushGalleryView`, `LayersPopoverView` (incluyendo acción de renombrar), `CanvasNSView` y `MixingTrayNSView`; códigos **C.I.** visibles en la paleta; eliminación del monitor global de teclas (`Tab` nunca interceptado, `Espacio` restringido al lienzo enfocado, Modo enfoque movido a `⌃⌘F`, `Esc` cierra Dinámica del útil y paneles flotantes); cobertura total de `accessibilityReduceMotion`.
- **Localización bilingüe `es` / `en` (`Localizable.xcstrings`):** catálogo con `692` entradas en paridad `es`/`en` (`defaultLocalization: "es"`), helper compartido `StudioL10n`, formateo numérico sensible a la configuración regional y eliminación de comparaciones lógicas contra literales en español (`hasUserAssignedName`).
- **E/S en segundo plano y alertas reales de recuperación:** `EngineFileIOActor` desacopla guardar, abrir, exportar y autoguardar fuera de `@MainActor` con indicador de progreso en la interfaz y hojas `NSAlert` con la causa real del motor FFI y botones de recuperación (*Reintentar*, *Guardar como…*, *Recrear motor gráfico*).
- **Arquitectura modular y ciclo de vida endurecido:** descomposición de `StudioState.swift` (−61.5 %) en `DocumentController`, `BrushSettingsStore` (persistencia con *debounce* y volcado al cerrar), `ReferenceImageModel`, `ChromeState`, `StudioTypes` y `ShortcutsCatalog` como fuente única de verdad; `AutosaveManager` aislado por documento (+ detección heredada `recovery.avpp`), registro de documentos recientes en `NSDocumentController` y recableado de `CanvasNSView` en `viewDidMoveToWindow`.

### Pruebas, *fuzzing* y regresión visual
- **Regresión visual *golden* basada en CIELAB ΔE:** 3 escenas Display P3 en `crates/engine-gpu/tests/golden/` verificadas por `golden_visual_regression.rs` (`mean/p99/max ΔE = 0.0000`) con generación de comparativas visuales en `target/golden_diffs/`.
- **Pruebas de propiedades, *fuzzing* y física/VRAM:** *workspace* aislado [`fuzz/`](./fuzz/README.md) (`cargo-fuzz` para `load_avpp`, `decode_tile_blob`, `decode_tray_blob`), pruebas deterministas de propiedades espectrales (`spectral_properties.rs`) y de blobs (`blob_properties_and_fuzz.rs`), `physics_fidelity.rs` (7 invariantes), `vram_and_perf.rs` (7 pruebas de VRAM/rendimiento), pruebas unitarias *bit-exact* de `adler32_combine` y del codificador PNG paralelo multihilo, y pruebas integrales *headless* Swift ↔ Rust (`EngineHeadlessRoundtripTests.swift`).

### CI/CD, cadena de suministro, distribución y documentación
- **Benchmarks reproducibles versionados:** `perf_bench` y `round2_bench` en `crates/engine-gpu/examples/` con salida JSON, job no bloqueante en CI y metodología completa en [`docs/perf.md`](./docs/perf.md).
- **Firma, notarización y cadena de suministro endurecidas:** *entitlements* mínimos de Hardened Runtime, firma de adentro hacia afuera y orden corregido de notarización/grapado (`app` → notarizar → grapar → DMG → firmar/notarizar/grapar → `.app.zip`), lanzamientos por etiqueta en modo *fail-closed* sin credenciales, toolchain fijado en `rust-toolchain.toml` (`1.100.1`), `cargo deny --locked check` completo (advisories/bans/licenses/sources), control de deriva de `avpp_engine.h` con `cbindgen`, GitHub Actions fijadas por SHA de commit y matriz `macos-14`/`macos-15` + compilación `macos-26`.
- **Documentación actualizada:** nuevos [`docs/architecture.md`](./docs/architecture.md), [`docs/perf.md`](./docs/perf.md), [`CONTRIBUTING.md`](./CONTRIBUTING.md) y [`SECURITY.md`](./SECURITY.md); `README.md` y secciones *Estado actual* de [ADR-0004](./docs/adr/0004-eight-band-kubelka-munk-slots-and-stratified-dry-layers.md) y [ADR-0005](./docs/adr/0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md) sincronizados con el código real.

### Rendimiento (Optimización integral · Rondas 1 y 2)

#### Shaders WGSL y simulación fluida en Metal (`engine-media` / `engine-gpu`)
- **Solver de presión Jacobi fusionado 3× en memoria compartida (`fluid_half.wgsl`):** el núcleo `fluid_half_jacobi_3x` (`@workgroup_size(16, 16, 1)` con halo `22×22` de `7.7 KiB`) redujo inicialmente la proyección de presión de 6 a 2 despachos (posteriormente evolucionado en Fase 2 hacia RB-GS SOR).
- **Transporte de pigmentos multibanco fusionado (`pigment_transport_multi.wgsl`):** shader que procesa hasta los 4 bancos activos (16 *slots* de pigmento) en **un único despacho de cómputo** cuando el adaptador soporta `≥ 17` buffers de almacenamiento (Apple Silicon Metal), compartiendo `sh_ff`, `sh_h`, `sh_vel`, flujos `FaceHydro` y cálculo de asentamiento/rehumedecimiento entre bancos.
- **Coalescencia de simulación en un solo `ComputePass` (`watercolor.rs`):** las ráfagas de varios subpasos y los pasos de `dry_instantly()` se agrupan en **1 único `MTLComputeCommandEncoder`** (reduciendo cambios de pase en secado instantáneo).
- **Cachés de halo `10×10` y salida temprana de bloques secos:** añadidos en `fluid_half.wgsl`, `fluid_full.wgsl` y `pigment_transport.wgsl` mediante banderas `atomicOr` por *workgroup*, recortando lecturas globales redundantes y evitando cómputo sobre bloques secos.
- **Kubelka-Munk vectorizado y compositor acelerado (`common.wgsl`, `composite_dirty_tiles.wgsl`, `bake_level_cache.wgsl`):** `km_vec4_rt` sin ramas, evaluación única de `low_freq_sheet_variation` por píxel en el estencil de luz rasante, bisección cartesiana OKLab sin trigonometría y caché compartida de menisco húmedo (`sh_fw`).
- **Geometría de porcelana precalculada (`mixing_tray.wgsl`, `mixing_tray.rs`):** la forma, normales, glaseado, `well_id` y base Display P3 de la mesa de mezcla `672×672` se precalculan una sola vez en GPU con rechazo de caja delimitadora y ruta rápida de 1 lectura para píxeles limpios.

#### Orquestación `wgpu`, arranque, deshacer CoW y vistas previas (`engine-gpu` / `engine-media`)
- **Deslizador de calidez del papel instantáneo y caché GPU de soportes (`support_gpu.rs`):** actualización in-place del uniforme mediante `RwLock<SupportDescriptor>` y caché `(SupportKind, u64)` de texturas GPU.
- **Cachés de `BindGroup` y pirámide de *mipmaps* incremental (`watercolor.rs`, `compositor.rs`):** `MediumBindGroupCache` para buffers *ping-pong*, caché de 8 ranuras en el compositor y regeneración de *mipmaps* restringida al rectángulo sucio (`flush_dirty_tiles_to_gpu_with_bounds`).
- **Arranque paralelo del motor (`engine/init.rs`):** la síntesis procedural del algodón `1024×1024` corre en paralelo con la inicialización de `wgpu`/Metal y la compilación concurrente de pipelines (`WatercolorPipelines`, `SpectralCompositor`+`ViewportRenderer`, `CeramicMixingTray`).
- **Deshacer CoW LZ4 + ruta rápida de medios secos (`stroke_undo.rs`):** captura *before-tile* codificada en el mismo `CommandEncoder`, captura exclusiva del canal `Graphite` (`16 KiB`/tile) para medios secos y comparación previa en bruto antes de LZ4 para omitir compresión en canales intactos.
- **Vistas previas de los 18 útiles en un solo codificador (`tile_pool.rs`, `compositor.rs`):** limpieza en sitio sin liberar buffers (`clear_preserving_pools`), caché de `BindGroup` en `StandalonePreviewScratch`, fusión en un solo envío y conversión directa `f16 → Display P3 RGBA8` por tabla LUT.

#### Exportación 4K, formato `.avpp` y CPU (`engine-core` / `engine-gpu`)
- **Exportación PNG paralela en *streaming* directo desde `f16` (`export.rs`, `compositor.rs`):** codificador PNG RFC-1950/1951/2083 multihilo (`flate2` con `FlushCompress::Sync`/`Finish`, combinación exacta `adler32_combine` y CRC-32 por banda en paralelo) que lee directamente la textura `Rgba16Float` mapeada mediante tablas LUT `f16` (ver tiempos reproducibles en [`docs/perf.md`](./docs/perf.md)).
- **Guardado y carga `.avpp` de cero copias intermedias (`tile_pool.rs`, `document.rs`):** compresión LZ4 paralela directa desde el staging mapeado (`capture_layer_tile_lz4`), descompresión paralela hacia un único buffer `mapped_at_creation` con prereserva de piscinas (`restore_layer_tile_lz4`) y validación rápida de `preview.png` al abrir (`load_avpp_for_engine`).
- **Síntesis de algodón y matemática espectral en CPU (`support.rs`, `spectral.rs`):** envoltura sin ramas y paralelización determinista de la generación de papel `1024×1024`, matriz espectral Display P3 en `const fn` y bisección OKLab cartesiana sin trigonometría.

#### Shell nativo macOS Swift 6 / AppKit / CoreAnimation y empaquetado
- **`CADisplayLink` bajo demanda (`CanvasNSView.swift`, `EngineBridge.swift`, `StudioState.swift`):** presentación a 120 Hz ProMotion durante trazos, gestos o simulación húmeda activa y pausa automática a **0 Hz** en reposo seco.
- **Mesa de mezcla de porcelana 100 % compuesta en GPU (`MixingTrayCanvasView.swift`):** migrada a `layerContentsRedrawPolicy = .never` con `CALayer.contents` filtrado por hardware y subcapas `CAShapeLayer` cacheadas centradas en `(0, 0)`.
- **Cursores de lienzo sin asignaciones y paleta Display P3 rasterizada (`CanvasNSView.swift`, `AquaKidneyPaletteView.swift`, `EngineBridge.swift`):** rutas de cursor centradas en `(0, 0)` con clave visual cacheada, lectura directa sin doble copia en `renderMixingTrayImage()` y `.drawingGroup(colorMode: .extendedLinear)` en la paleta riñón.
- **Binario y paquete de lanzamiento optimizados (`Cargo.toml`, `scripts/package-macos.sh`):** poda de *backends* `wgpu` por plataforma (solo Metal en macOS), `lto = "fat"`, `strip = "debuginfo"`, `-Xlinker -dead_strip`, `strip -x` y compresión DMG `zlib-level=9`.

---

## [0.2.0-beta.1] — Studio MVP (AQUA • Atelier)

### Añadido
- **Interfaz nativa AQUA • Atelier en Liquid Glass** (macOS 26+ con respaldo óptico en macOS 14–15): entorno traslúcido esmerilado con pliego de algodón Display P3 100 % opaco, composición simétrica de 4 zonas (*Diestro* / *Zurdo*), paleta riñón transparente, 4 deslizadores de gota con detentes hápticos, menú radial *Brújula de cristal* de 8 sectores y panel flotante *Imagen de referencia* (`⇧⌘R`) con estudios de valor y muestreador físico.
- **Motor físico Kubelka-Munk de 8 bandas y 16 *slots*:** 14 pigmentos calibrados en 3 estuches curados + 2 *slots* personalizados (`+`), 18 útiles pictóricos en la Galería (`B`) con vistas previas GPU Retina reales (10 acuarelas, 3 gouache/tinta, 5 grafito/secos), 4 soportes de algodón, gravedad 360°, pausa/secado instantáneo y muestreo físico NNLS.
- **Mesa de mezcla de porcelana (`672×672`)** con 4 modos (*Mezclar*, *Agua*, *Esponja*, *Muestrear*), 8 pocillos de mezclas guardadas, vaso de agua (`W`) y arrastre de pastillas con ajuste SDF a cada pocillo.
- **Capas húmedas independientes** con simulación activa única (ADR-0003), modos de fusión óptica, deshacer *Copy-on-Write* LZ4 por *tiles* (ADR-0006), formato nativo atómico `.avpp` y exportación en 5 formatos (PNG 8/16-bit Display P3, PNG 8-bit sRGB perceptual, JPEG Display P3/sRGB).
- **Empaquetado macOS y CI:** firma *ad-hoc* / Developer ID, instalador `.dmg`, verificación estricta de licencias permisivas (`cargo deny`, ADR-0002) y flujos de GitHub Actions.
