# Backlog del Swarm · AVeryPersonalPainter

Orden de prioridad vinculante (`CONTRIBUTING.md §4`):
1. Integridad de datos (`.avpp`, guardado, deshacer, documentos)
2. Seguridad de la frontera FFI
3. Fidelidad física (Kubelka-Munk, agua, grafito, soportes)
4. Rendimiento y memoria GPU (con benchmarks reproducibles de `docs/perf.md`)
5. Accesibilidad (VoiceOver, teclado, Reducir movimiento)
6. Funciones nuevas alineadas con el producto
7. Pulido visual Liquid Glass *(solo cuando niveles 1–5 no tengan P0/P1 abiertos)*

> **Regla de descubrimiento:** si quedan menos de 8 ítems abiertos, ejecutar descubrimiento en los 6 ángulos (Robustez, Física, Rendimiento, Accesibilidad y UX, Producto, Cobertura) antes de asignar el siguiente ciclo.
> **Estado tras Descubrimiento Ciclo 0 (2026-12-12):** **24 ítems abiertos** (`1 P0`, `14 P1`, `9 P2`), verificados con `archivo:línea` en los 6 ángulos.

---

## Ítems abiertos (ordenados por Nivel 1→7 y Prioridad P0→P3)

### Nivel 1 · Integridad de datos (`.avpp`, guardado, deshacer, documentos)

#### BL-007 · Corrupción silenciosa de capas al deshacer/rehacer `merge_layer_down` y en *time-lapse*
- **Prioridad:** P0 · **Nivel:** 1 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** En curso (Ciclo 1 → `gpu`)
- **Evidencia de origen:** Descubrimiento `gpu` #1 (`crates/engine-gpu/src/engine/layers.rs:743-801`, `stroke_undo.rs:90-127`, `undo_apply.rs:156-232`, `timelapse.rs:94`). `capture_all_layer_tiles_compressed` omite canales vacíos; al deshacer `merge_layer_down`, `reconcile_by_key` reutiliza la capa destino in-place sin liberar tiles/canales añadidos desde la capa superior (ni `DryRt` creado desde `SettledBank` puro), duplicando pintura/grafito al reaparecer la capa superior; en `redo()` omite claves `empty()` para canales liberados. `export_timelapse_frames` reproduce con `replay.undo()` y corrompe fotogramas pre-fusión.
- **Criterio de aceptación comprobable:**
  1. Insertar entradas `CompressedTilePayload::empty()` simétricas para `(after \ before)` en `before_tiles` y `(before \ after)` en `after_tiles` sobre la capa destino (o limpiar el conjunto diferencial en `merge_layer_down`).
  2. Prueba de regresión GPU headless en `crates/engine-gpu/tests/merge_undo_integrity.rs` (que falle antes y pase después): 2 capas con trazos disjuntos + `SettledBank` sin `DryRt` en la inferior → `pre_merge == post_undo` y `post_merge == post_redo` bit-exactos en render, `probe_active_layer_pixel` y conteo de tiles, y `export_timelapse_frames` sin pintura fantasma en fotogramas pre-fusión.

#### BL-008 · Pérdida silenciosa de pigmento asentado (`settled_conc`) y húmedo (`wet_conc`) bajo fluido de enmascarar
- **Prioridad:** P1 · **Nivel:** 1 y 3 · **Territorio:** `motor` (`crates/engine-media`; cruce de test a `crates/engine-gpu/tests/masking_fluid.rs`) · **Estado:** En curso (Ciclo 1 → `motor`)
- **Evidencia de origen:** Descubrimiento `motor` #1 (`crates/engine-media/src/shaders/bake_dry.wgsl:252-273`, `watercolor.rs:2057-2070`, `tile_pool.rs:1644-1659`; ADR-0009 y ADR-0004). (a) `settled_gate = select(1.0, 0.0, sealed)` omite hornear `s0..s3` incluso con `DRYING_CONSOLIDATE_ALL`, y `watercolor.rs:2066` ejecuta `clear_settled_slots`, destruyendo ~71 % de `PB29` bajo reserva al fusionar capas o reasignar pigmento personalizado; (b) con reserva sobre lavado húmedo, `bake_dry.wgsl:270-273` resta `fix0..3` de `w+s` sin haberlos escrito en `dry_RT` (hasta 96 % perdido en `PB15:3`).
- **Criterio de aceptación comprobable:**
  1. Consolidar `s0..s3` en `dry_RT` cuando `consolidate_all == true` incluso en píxeles sellados (o preservar sus `settled_slots`); en secado normal con `sealed && w > 0`, no restar `fix` que no se haya escrito en `dry_RT`.
  2. Pruebas de regresión GPU headless en `crates/engine-gpu/tests/masking_fluid.rs` (que fallen antes y pasen después): (a) lavado seco de `PB29` + reserva + `consolidate_settled_into_dry_rt` + retirada conserva las 8 bandas de `dry_RT` (`< 2e-3` frente al control sin reserva); (b) reserva sobre lavado húmedo + `dry_instantly` conserva la masa óptica total.

#### BL-009 · Destrucción irreversible del `.avpp` de recuperación automática ante fallos transitorios y carga síncrona en arranque
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** En curso (Ciclo 1 → `ffi-macos`)
- **Evidencia de origen:** Descubrimiento `ffi-macos` #1 (`apps/macos/Sources/AVeryPersonalPainterCore/DocumentController.swift:288-302, 611-616, 937-956`, `DocumentSheets.swift:355-358`). `handleRecoveryResult(.failure)` borra incondicionalmente el snapshot de recuperación antes de mostrar la alerta de reintento/descarte; `handleEngineAttached` abre URLs pendientes con `loadDocument(from:)` síncrono en `@MainActor`.
- **Criterio de aceptación comprobable:**
  1. Preservar íntegro el snapshot `.avpp` de recuperación ante cualquier `.failure` hasta restauración exitosa o confirmación explícita de descarte (con reintento funcional sobre el mismo archivo).
  2. Abrir documentos pendientes de arranque de forma asíncrona respetando ADR-0007 (sin bucle síncrono en `@MainActor`).
  3. Prueba de regresión Swift Testing en `apps/macos/Tests/AVeryPersonalPainterTests/RecoveryIntegrityTests.swift` (que falle antes y pase después) verificando persistencia tras fallo y reintento exitoso.

#### BL-010 · Pérdida de estado en deshacer de trazos húmedos (`active_count > 64`), `StrokePhase::Cancel` y error silenciado en caché paginada
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `gpu` #2 (`stroke_ingest.rs:245-253`, `render.rs:102, 228-239`). `StrokePhase::Cancel` tras varios frames descarta `before_tiles` sin revertir dabs ya escritos ni vaciar `pending_dabs`; `render.rs:228-239` omite respaldar `active_tiles()` si `active_count > 64`; `render.rs:102` descarta `Result` de `restore_layer_tile_lz4` con `let _ =`.
- **Criterio de aceptación comprobable:**
  1. En `StrokePhase::Cancel`, vaciar `pending_dabs` y revertir los `before_tiles` capturados sin dejar paso fantasma ni trazo huérfano.
  2. Capturar coherentemente todos los tiles activos mutados durante un trazo húmedo sin corte silencioso en `64`.
  3. Registrar errores de `restore_layer_tile_lz4` mediante `record_gpu_error`.
  4. Pruebas de regresión GPU headless para `Cancel` multi-fotograma y trazo sobre `> 64` tiles húmedos + `undo()`.

#### BL-011 · Fuga de `RenderMode::MoistureMap` hacia exportaciones PNG/JPEG/`.ora` y `preview.png` de `.avpp`
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `gpu` #3 (`document_io.rs:44-50, 308-357`, `render.rs:137-154, 551-560`, `composite_dirty_tiles.wgsl:636-648`). Las exportaciones y `preview.png` heredan `self.render_mode`, grabando el tinte azul diagnóstico cuando *Mapa de humedad* está activo.
- **Criterio de aceptación comprobable:**
  1. Forzar temporalmente `RenderMode::StudioPaper` durante `export_image`, `export_openraster` y la captura de `preview.png` en `capture_archive_data`, restaurando `self.render_mode` y recomponiendo al terminar si estaba en `MoistureMap`.
  2. Prueba de regresión headless demostrando salida bit-idéntica en PNG, `.ora` (`mergedimage.png`) y `preview.png` con `MoistureMap` activo vs `StudioPaper`, preservando `MoistureMap` al finalizar.

#### BL-012 · Fuzzing determinista y cobertura `.avpp` v2 (`Mask`), presets A4 300 ppp, migración ZIP v1→v2 y `decode_tile_blob.rs`
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `calidad` (`crates/engine-gpu/tests/`, `fuzz/`) · **Estado:** En curso (Ciclo 1 → `calidad`)
- **Evidencia de origen:** Descubrimiento `calidad` #1 (`blob_properties_and_fuzz.rs:280-307, 580, 695-701, 975, 1050, 1067`, `avpp_document_roundtrip.rs:1552-1564`, `fuzz/fuzz_targets/decode_tile_blob.rs:86-97`). Omite `SnapshotChannel::Mask`, `WetBank(3)`, presets `CanvasA4*300`, payloads adversarios `tiles_mask.lz4` (`4095`/`4097`/`8192` B), migración ZIP `.avpp` v1 real en disco y `WetBank(1..=3)`/`SettledBank(1..=3)` en `decode_tile_blob.rs`.
- **Criterio de aceptación comprobable:**
  1. Añadir `Mask` y `WetBank(3)` a `ALL_CHANNELS`/`ALL_CHANNELS_FULL` y los presets `A4*300` en `blob_properties_and_fuzz.rs`, con casos adversarios sobre `layers/1/tiles_mask.lz4` (incluidos tamaños `4095`/`4097`/`8192` B y carga transaccional).
  2. Añadir prueba de carga ZIP `.avpp` v1 real en disco migrado a v2 en `avpp_document_roundtrip.rs`.
  3. Completar `CHANNEL_SLUGS` en `fuzz/fuzz_targets/decode_tile_blob.rs` con todos los bancos húmedos/asentados.
  4. Todo en verde con `cargo test --locked -p engine-gpu --test blob_properties_and_fuzz --test avpp_document_roundtrip`.

#### BL-013 · Completar puerta en `release.yml`, añadir `--locked` en `build-rust.sh` y validar `AvppThumbnail.appex` en CI
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `calidad` (`.github/workflows/`, `scripts/`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #3 (`.github/workflows/release.yml:147-158, 182-194`, `ci.yml:64-89`, `scripts/build-rust.sh:40`, `scripts/package-macos.sh:161, 258`). `release.yml` omite `sync-localization.py --check`, `swift test` y `bash -n`; `build-rust.sh` no usa `--locked`; ningún workflow valida `Contents/PlugIns/AvppThumbnail.appex`.
- **Criterio de aceptación comprobable:**
  1. Añadir `sync-localization.py --check`, `swift test` y `bash -n` a `release.yml` (y `bash -n` a `ci.yml`).
  2. Añadir `--locked` en `scripts/build-rust.sh` y verificación de presencia/plist/versión/`codesign` de `AvppThumbnail.appex` en `ci.yml` y `release.yml`.
  3. Validación con `bash -n` y revisión de YAML.

#### BL-002a · Endurecer `clippy::unwrap_used`, eliminar pánicos y sanitizar `NaN`/división por cero en `engine-core`, `engine-stroke` y `engine-media`
- **Prioridad:** P2 · **Nivel:** 1 y 3 · **Territorio:** `motor` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `motor` #6 (`tile_pool.rs:349-354, 538-543, 1313..2809`, `watercolor.rs:989, 1126, 1967, 3127-3169`, `pigment.rs:291-304, 583`, `support.rs:71, 108, 159`, `support_gpu.rs:333-341`, `mixing_tray.rs:531-533`, `smoothing.rs:410, 520, 611`). 16 `.unwrap()`/`.expect()` + 2 `assert!` en producción + propagación de `NaN` y `% 0` en `SupportMap::sample`.
- **Criterio de aceptación comprobable:**
  1. Activar `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `engine-core`, `engine-stroke` y `engine-media`.
  2. Eliminar los 16 `.unwrap()`/`.expect()` y 2 `assert!` en rutas de producción; sanitizar `is_finite()` y `w == 0 || h == 0` en `SupportMap::sample`.
  3. Pruebas unitarias de regresión para entradas `NaN`/`Inf`/vacías y agotamiento de pool pasando `clippy -D warnings` y `cargo test`.

#### BL-002b · Endurecer `clippy::unwrap_used` y eliminar `.unwrap()`/`.expect()` e índices sin guardia en `engine-gpu`
- **Prioridad:** P2 · **Nivel:** 1 · **Territorio:** `gpu` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `gpu` #6 (`compositor.rs:2916`, `engine/render.rs:708`, `export.rs:289`, `gpu_context.rs:372, 405`).
- **Criterio de aceptación comprobable:**
  1. Eliminar los 3 `.unwrap()`/`.expect()` y proteger `caps.formats.first()` / `caps.present_modes.first()` con error estructurado.
  2. Activar `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `crates/engine-gpu` con cero avisos en `clippy -D warnings` y prueba de regresión.

---

### Nivel 2 · Seguridad de la frontera FFI y E/S macOS

#### BL-014 · Endurecer exportación de time-lapse (escritura atómica `.mov`, espera `async`, cancelación/progreso FFI, alineación FFI) y `AvppPreviewReader.fittedSize`
- **Prioridad:** P1 · **Nivel:** 1 y 2 · **Territorio:** `ffi-macos` (`crates/engine-ffi`, `apps/macos`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #2 + `calidad` #4 (`TimelapseMovieWriter.swift:56, 116-136`, `EngineBridge.swift:256, 371-390`, `DocumentController.swift:179`, `StudioView.swift:166-171`, `crates/engine-ffi/src/api/document.rs:233-272`, `AvppPreviewReader.swift:89-95`). Borrado no atómico previo del `.mov`; `DispatchSemaphore.wait()`/`Thread.sleep` dentro de `EngineFileIOActor` con riesgo de bucle infinito en `.cancelled`/`.unknown`; `AvppProgressCallback` desconectado (sin progreso ni Cancelar); falta `out_result.is_aligned()` en FFI; `fittedSize` redondea a `0` en relaciones extremas y hace upscaling.
- **Criterio de aceptación comprobable:**
  1. Escribir `.mov` en archivo temporal hermano y reemplazar atómicamente solo tras `finishWriting`; sustituir semáforo/`Thread.sleep` por espera `async` manejando todos los estados terminales de `AVAssetWriter`; conectar `AvppProgressCallback` a progreso y cancelación reales.
  2. Validar `out_result.is_aligned()` en `crates/engine-ffi/src/api/document.rs`; garantizar `max(1, ...)` sin upscaling en `AvppPreviewReader.fittedSize`.
  3. Tests Rust (puntero desalineado/cancelación) y Swift (`TimelapseMovieWriterTests.swift` + corpus adversarial y bordes de `fittedSize` en `AvppPreviewReaderTests.swift`).

#### BL-015 · Sincronización FFI de pigmentos personalizados (slots `14..15`), propagación de error en muestreo/secado con motor cedido y eliminar `CGColor(...)!`
- **Prioridad:** P1 · **Nivel:** 1 y 2 · **Territorio:** `ffi-macos` (cruce menor si requiere getter en `engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #3 (`crates/engine-ffi/src/api/query.rs:12`, `StudioState.swift:1493-1510, 1576-1588, 1864-1898, 1948-1962`, `EngineBridge.swift:1584-1589`, `ReferenceImageModel.swift:359`). `customPigments` nunca se lee desde Rust al abrir `.avpp`, ni se limpia en `createNewDocument`, ni se reaplica tras `recreateGraphicsEngine()`; con motor cedido en E/S, muestreo sobrescribe receta con valor por defecto y `dryInstantly` resetea `paperHumidity = 0` sin secar; `ReferenceImageModel.swift:359` usa `CGColor(...)!`.
- **Criterio de aceptación comprobable:**
  1. Exponer lectura FFI segura de los 2 slots personalizados (`14..15`, regenerando `avpp_engine.h` sin deriva) y sincronizar `customPigments` en carga `.avpp`, nuevo documento y recreación de motor GPU.
  2. Propagar `nil`/error en muestreo físico y `dryInstantly` cuando el motor está cedido en E/S sin mutar el estado ni emitir toasts falsos.
  3. Eliminar el force-unwrap `CGColor(...)!` en `ReferenceImageModel.swift`.
  4. Pruebas de regresión FFI Rust y Swift Testing cubriendo los 4 casos.

#### BL-016 · Cobertura FFI completa para `engine_export_timelapse_frames` y `AvppTimelapseResultC`
- **Prioridad:** P1 · **Nivel:** 2 · **Territorio:** `calidad` (cruce de test a `crates/engine-ffi/src/tests.rs`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #2 (`crates/engine-ffi/src/api/document.rs:233-284`, `types.rs:160-172`, `tests.rs:50-154, 711-972, 1087-1191`). Única de las 76 funciones `extern "C"` sin una sola prueba FFI.
- **Criterio de aceptación comprobable:**
  1. Añadir layout ABI (`size_of`/`align_of`/`offset_of!`) de `AvppTimelapseResultC` y cobertura en `crates/engine-ffi/src/tests.rs` para handle nulo/corrupto/envenenado, `dir_utf8` nulo/vacío, `out_result = null`, `max_side = 0`, callback de progreso/cancelación (`return false` → `AvppStatus::IoError`) y `starts_mid_history = 1`.
  2. `cargo test --locked -p engine-ffi` 100 % en verde.

---

### Nivel 3 · Fidelidad física (Kubelka-Munk, agua, grafito, soportes)

#### BL-017 · Respetar la calibración física del relieve de `HotPressCotton` y `WarmCreamCotton` en GPU
- **Prioridad:** P1 · **Nivel:** 3 · **Territorio:** `motor` (`crates/engine-media`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `motor` #3 (`crates/engine-core/src/support.rs:360-364, 398-401`, `crates/engine-media/src/support_gpu.rs:60, 350-384`, `common.wgsl:270-271, 293-294, 367-368`). `compute_height_calibration` re-estira `HotPressCotton` (`[0.30, 0.70]`) con `gain ≈ 2.21` a `[0.08, 0.92]`, igualando su amplitud física a `ColdPressCotton`.
- **Criterio de aceptación comprobable:**
  1. Respetar la calibración emitida por `SupportMap` (`height_gain = 1.0`, `height_bias = 0.5` en soportes procedurales calibrados) sin re-estirar el rango en GPU.
  2. Prueba unitaria de regresión en `crates/engine-media/src/support_gpu.rs` verificando `span_gpu(HotPress) <= 0.45 < 0.65 * span_gpu(ColdPress) < span_gpu(Rough)` y verificar `golden_visual_regression` / `physics_fidelity` en verde.

#### BL-018 · Alinear corrección de Saunderson (interna vs externa) en `nnls_match_pigments` y exponer `saunderson_inverse` en `engine-core`
- **Prioridad:** P1 · **Nivel:** 3 · **Territorio:** `motor` (cruce menor en `crates/engine-gpu/src/engine/sampling.rs`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `motor` #4 (`crates/engine-core/src/nnls.rs:248-249, 316-337, 417-440, 482-494, 604-624`, `crates/engine-gpu/src/engine/sampling.rs:306-311`). `sampling.rs` entrega reflectancia externa post-Saunderson (`k1 = 0.03`), pero `nnls_match_pigments` optimiza en reflectancia interna pre-Saunderson, induciendo `PW6` espurio y falsos respaldos sintéticos en pigmentos oscuros transparentes (`PB15:3`).
- **Criterio de aceptación comprobable:**
  1. Exponer `saunderson_inverse` en `crates/engine-core/src/spectral.rs` y alinear `nnls_match_pigments` + `sampling.rs` sobre el mismo espacio óptico (`saunderson_inverse(paper)` → KM → `saunderson_apply`).
  2. Prueba de regresión en `crates/engine-core/tests/spectral_properties.rs` sobre `dry_refl` post-Saunderson de los 14 pigmentos de fábrica y mezclas binarias: `used_custom_fallback == false`, `perceptual_delta < 1.0` y peso `PW6 < 0.05` en pigmentos oscuros transparentes.

#### BL-019 · Avanzar `step_index` en pasos coalescidos, hacer `evap_edge` independiente de `dt` con reflexión en paredes y corregir conservación en equilibrio `delta_settle == delta_rewet`
- **Prioridad:** P2 · **Nivel:** 3 · **Territorio:** `motor` (`crates/engine-media`; prueba en `physics_fidelity.rs`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `motor` #5 (`watercolor.rs:2034-2037, 3020-3021, 3125-3176`, `fluid_full.wgsl:519-529`, `pigment_transport.wgsl:498-518`, `pigment_transport_multi.wgsl:606-625`).
- **Criterio de aceptación comprobable:**
  1. Avanzar `step_index` en cada subpaso coalescido (uniforme dinámico o equivalente), formular `evap_edge` independiente de `dt` con reflexión en `wall_*`, y corregir la rama `else` en ambos shaders de transporte.
  2. Pruebas GPU en `physics_fidelity.rs`: paridad radial de `evap_edge` 60 Hz vs 120 Hz (`< 10 %`), paridad `step_simulation_batch(30)` vs `30 × step_simulation(1)` en concentración baja, y conservación `wet + settled` en equilibrio `delta_settle == delta_rewet`.

---

### Nivel 4 · Rendimiento y memoria GPU

#### BL-001a · Eliminar ancho de banda redundante en shaders de `engine-media` (~284 KiB/tile/paso en `fluid_half.wgsl`, atajo `has_mask`, guardia temprana multibanco y lectura única de `paper_macro_tex`)
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `motor` (`crates/engine-media`) · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (`sim_and_composite_2k_30steps`: `9,55 ms/paso` > `8,3 ms`) + Descubrimiento `motor` #2 (`fluid_half.wgsl:299-724`, `fluid_full.wgsl:332-359`, `pigment_transport*.wgsl:375-450`, `watercolor.rs:2026-2037`).
- **Criterio de aceptación comprobable:**
  1. Codificar estado `wet/wall` desde `advect_force`/`divergence` para suprimir relecturas de `fluid_full`/`fluid_water_f32` en `rbgs_3x` y `project`; añadir bit `has_mask` en `SimUniforms` (+ caché workgroup si hay máscara); anteponer guardia `any_work` en `pigment_transport_multi.wgsl`; eliminar la doble lectura de `paper_macro_tex`.
  2. Reducción medida antes/después en `perf_bench` (`sim_and_composite_2k_30steps` hacia `< 8,3 ms/paso` y `dry_instantly_4k_full_wet`) con cero regresiones en `physics_fidelity`, `masking_fluid` y `golden_visual_regression`.

#### BL-001b · Ampliar `GpuTimestampProfiler`/`GpuPassTimings` a `filter_dirty_tiles` y simulación + emitir desglose en `perf_bench` y actualizar `docs/perf.md`
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `gpu` (cruce coordinado con `motor` si añade pases de simulación) · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 + `docs/perf.md` L108, L122 + Descubrimiento `gpu` #4 (`gpu_context.rs:11-22, 134-273`, `compositor.rs:2493`, `examples/perf_bench.rs:333-350, 449-481`, `engine/render.rs:438-468`).
- **Criterio de aceptación comprobable:**
  1. Ampliar `GpuTimestampProfiler`/`GpuPassTimings` para medir `filter_dirty_tiles` y pases de simulación, exponerlo en `perf_bench --json-only` y registrar medición limpia en reposo (`perf_bench`, `round2_bench`, `sim_4k_full_wet_120f` y desglose por pase) en `docs/perf.md`.
  2. Optimizar los drenajes redundantes en `step_simulation_headless` si distorsionan la medición o el flujo batch.

#### BL-020 · Acelerar `dry_instantly_4k_full_wet` (2,43 s) y eliminar doble pico VRAM en `avpp_load_4k`
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `gpu` #5 (`stroke_ingest.rs:310-419`, `stroke_undo.rs:57-127`, `layers.rs:502, 522, 744-793`, `document_io.rs:199-239, 303`). Capturas CoW síncronas copian a heap y comprimen LZ4 en 1 hilo (leyendo los 13 canales incluidos `Graphite`/`Mask` inmutables dos veces en `dry_instantly`); `apply_archive_data` sube todas las capas 4K a VRAM antes de expulsarlas de nuevo a LZ4 CPU.
- **Criterio de aceptación comprobable:**
  1. Migrar capturas CoW síncronas a compresión LZ4 paralela in-place (omitiendo `Graphite`/`Mask` en `dry_instantly`/`wet_entire_support`).
  2. En `apply_archive_data`, validar en CPU y dejar directamente en `PagedLayerArchive` las capas inactivas que excedan `inactive_layer_vram_budget_bytes`.
  3. Reducción medida antes/después en `perf_bench` (`dry_instantly_4k_full_wet` y `avpp_load_4k`) + prueba en `vram_and_perf.rs` verificando carga `.avpp` multicapa sin doble pico VRAM.

#### BL-021 · Optimizar exportación `.ora` de $O(N^2)$ a $O(N)$, reconstrucción selectiva de `below`/`above` y quitar `fsync` por fotograma en *time-lapse*
- **Prioridad:** P2 · **Nivel:** 4 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `gpu` #6 (`document_io.rs:375-451`, `compositor.rs:1754-1966, 2744`, `export.rs:622, 740, 1263-1474`, `layers.rs:612-696`, `timelapse.rs:68-99`).
- **Criterio de aceptación comprobable:**
  1. Acumulación incremental `.ora` en $O(N)$ con staging reutilizado + LUT `oetf_u16` + `choose_ora_composite_op` paralelo + derivación en *streaming* (manteniendo ΔE₀₀ ≤ 0,5 en `openraster_export`).
  2. Reconstrucción selectiva `below`/`above` al editar una capa inactiva y escritura sin `fsync` por fotograma en `export_timelapse_frames` (reutilizando textura/staging).
  3. Medición antes/después de exportación `.ora` multicapa y *time-lapse*.

#### BL-005 · Aislar telemetría volátil a 30 Hz durante `isActivelyPainting` y diferir lecturas GPU de miniaturas fuera del trazo
- **Prioridad:** P2 · **Nivel:** 4 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `ffi-macos` #5 (`CanvasNSView.swift:602-615`, `StudioState.swift:913-919, 1934-1942`). Mutar `StudioModel.telemetry` a 30 Hz invalida el cromo Liquid Glass durante `isActivelyPainting`, y `scheduleBrushPreviewBatch` ejecuta `renderBrushPreviewRGBA8` síncrono en `@MainActor`.
- **Criterio de aceptación comprobable:**
  1. Segregar la telemetría volátil en un observable aislado consumido solo por las micro-vistas que lo muestran y diferir las vistas previas de útiles fuera de trazos activos.
  2. Prueba automatizada en `AVeryPersonalPainterTests` verificando que actualizaciones de telemetría durante un trazo no disparan invalidaciones globales ni generan lecturas de miniatura durante `isActivelyPainting`.

---

### Nivel 5 · Accesibilidad (VoiceOver, teclado, Reducir movimiento)

#### BL-022 · Corregir brechas de accesibilidad (VoiceOver, teclado sin hover, `WelcomeTipsView`, `ReduceMotion` y `ReduceTransparency`)
- **Prioridad:** P1 · **Nivel:** 5 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #4 (`LiquidGlassStyle.swift:798-808, 1760-1782, 2166`, `ReferenceImageWindowView.swift:355-428`, `AquaRightSidebarView.swift:370`, `AquaKidneyPaletteView.swift:1393-1597`, `StudioView.swift:231`, `ChromeState.swift:347-353`, `DocumentSheets.swift:514-593, 747-796`, `PhysicalPaletteView.swift:522-546`).
- **Criterio de aceptación comprobable:**
  1. Localizar `AquaGlassToggle` (`es`/`en`, `sync-localization.py --check` verde), añadir `.accessibilityLabel`/`.isSelected` en `ReferenceImageWindowView`, `DocumentSheets` y `PhysicalPaletteView`, hacer alcanzables por teclado/VoiceOver los controles ocultos bajo hover en `AquaRightSidebarView`/`AquaKidneyPaletteView`.
  2. Incluir `isWelcomeVisible` en `ChromeState.hasOpenTransientPopover` para bloquear atajos de lienzo detrás de la bienvenida; respetar `accessibilityReduceMotion` en `WelcomeTipsView` y `accessibilityReduceTransparency` en `LiquidGlassStyle`.
  3. Pruebas automatizadas en `AVeryPersonalPainterTests` cubriendo `ChromeState.hasOpenTransientPopover` y paridad de localización.

#### BL-023 · Pruebas de integración Swift↔Rust (enmascarado, undo de propiedades de capa, presets A4 300 ppp) y test WCAG AA de tokens semánticos
- **Prioridad:** P2 · **Nivel:** 5 · **Territorio:** `calidad` (cruce menor si expone tabla pura de tokens en `Core`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #5 (`EngineHeadlessRoundtripTests.swift`, `StudioModelTests.swift:1165`, `LiquidGlassStyle.swift:89-145`, `Package.swift:96-100`).
- **Criterio de aceptación comprobable:**
  1. Añadir pruebas en `EngineHeadlessRoundtripTests.swift` para fluido/goma de enmascarar + `.avpp` v2, undo/redo de las 5 propiedades de capa y presets `A4*300`.
  2. Actualizar `StudioModelTests.swift:1165` a los 20 útiles y añadir prueba automatizada de ratios de contraste WCAG AA sobre los tokens de color semántico.

---

### Nivel 6 · Funciones nuevas alineadas con el producto y trazabilidad documental

#### BL-004 · Formatos de pliego personalizados (`Custom(w, h)` acotados por VRAM y múltiplos de tile `64 px`)
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** cruce `motor` + `gpu` + `ffi-macos` (asignar a un solo autor o dividir en motor/FFI y UI macOS) · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §0.1 y §2.2 (P2).
- **Criterio de aceptación comprobable:**
  1. Soportar dimensiones libres alineadas a múltiplos de `TILE_SIZE` (`64 px`), acotadas por presupuesto VRAM y capacidad `DryRtMultiSlabPool`, serializables en `.avpp` v2 con validación cruzada.
  2. Exponer validación en `engine-ffi` (enteros + `AvppStatus`) y controles accesibles (`es`/`en`, confirmación no destructiva) en macOS, con pruebas Rust y Swift.

#### BL-024 · Ergonomía completa de la Reserva / Fluido de Enmascarar (ADR-0009) y veracidad de la hoja de exportación
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** `ffi-macos` (cruce menor a `engine-gpu` si se añade acción de retirar toda la reserva) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #6 (`AVeryPersonalPainterApp.swift:821-862`, `crates/engine-ffi/src/types.rs:303-315`, `LayersPopoverView.swift:282-299`, `DocumentSheets.swift:740, 805-812`).
- **Criterio de aceptación comprobable:**
  1. Añadir categoría `Reserva` al menú `Útiles` (`es`/`en`), exponer `has_mask` en `AvppLayerInfoC` + `avpp_engine.h` e insignia accesible en `LayersPopoverView`, y mostrar perfil de color y resolución reales por formato en `ExportImageSheet` (`.ora`, `.mov`, sRGB vs Display P3).
  2. Pruebas FFI y Swift Testing en verde.

#### BL-006 · Sincronizar documentación técnica (`README.md`, `architecture.md`, `AUDITORIA-2026-12-11.md`, ADRs `0005`/`0006`, `perf.md`) y `round2_bench.rs`
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** `calidad` · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #6 (`README.md:18-36, 99, 181-186`, `docs/architecture.md:53-141`, `docs/AUDITORIA-2026-12-11.md:44-90`, `docs/adr/0005:41, 47`, `docs/adr/0006:7-21`, `crates/engine-gpu/examples/round2_bench.rs:6, 281-400`, `docs/perf.md:6, 19, 96`).
- **Criterio de aceptación comprobable:**
  1. Alinear los 6 documentos y `round2_bench.rs` con el estado verificado del código (`20` útiles, `7` presets, `76` FFI, `722` claves `.xcstrings`, ADRs `0001–0009`, `MediumKind::Masking`, `.avpp` v2, `.ora`, time-lapse, `AvppThumbnail.appex`) respetando `GLOSSARY.md`.
  2. Puerta 100 % verde (`clippy -D warnings`, pruebas y checks).

---

## Ítems cerrados

*(Ninguno aún — se registrarán a partir de Ciclo 1.)*
