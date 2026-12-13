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
> **Estado al abrir Ciclo 3 (2026-12-12):** **16 ítems abiertos** (`0 P0`, `7 P1`, `9 P2`); **9 ítems cerrados** (`1 P0`, `7 P1`, `1 P2`).

---

## Ítems abiertos (ordenados por Nivel 1→7 y Prioridad P0→P3)

### Nivel 1 · Integridad de datos (`.avpp`, guardado, deshacer, documentos)

#### BL-011 · Fuga de `RenderMode::MoistureMap` hacia exportaciones PNG/JPEG/`.ora` y `preview.png` de `.avpp`
- **Prioridad:** P1 · **Nivel:** 1 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** En curso (Ciclo 3 → `gpu`)
- **Evidencia de origen:** Descubrimiento `gpu` #3 (`document_io.rs:44-50, 308-357`, `render.rs:137-154, 551-560`, `composite_dirty_tiles.wgsl:636-648`). Las exportaciones y `preview.png` heredan `self.render_mode`, grabando el tinte azul diagnóstico cuando *Mapa de humedad* está activo.
- **Criterio de aceptación comprobable:**
  1. Forzar temporalmente `RenderMode::StudioPaper` durante `export_image`, `export_openraster` y la captura de `preview.png` en `capture_archive_data` (y revisar también *time-lapse* si aplica), restaurando `self.render_mode` y recomponiendo al terminar si estaba en `MoistureMap`.
  2. Prueba de regresión headless en `crates/engine-gpu/tests/moisture_map_export_isolation.rs` (que falle antes y pase después) demostrando salida bit-idéntica en PNG, `.ora` (`mergedimage.png`) y `preview.png` con `MoistureMap` activo vs `StudioPaper`, preservando `MoistureMap` al finalizar.

#### BL-002a · Endurecer `clippy::unwrap_used`, eliminar pánicos y sanitizar `NaN`/división por cero en `engine-core`, `engine-stroke` y `engine-media`
- **Prioridad:** P2 · **Nivel:** 1 y 3 · **Territorio:** `motor` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `motor` #6 (`tile_pool.rs:349-354, 538-543, 1313..2809`, `watercolor.rs:989, 1126, 1967, 3127-3169`, `pigment.rs:291-304, 583`, `support.rs:71, 108, 159`, `support_gpu.rs:333-341`, `mixing_tray.rs:531-533`, `smoothing.rs:410, 520, 611`).
- **Criterio de aceptación comprobable:**
  1. Activar `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `engine-core`, `engine-stroke` y `engine-media`.
  2. Eliminar los 16 `.unwrap()`/`.expect()` y 2 `assert!` en rutas de producción; sanitizar `is_finite()` y `w == 0 || h == 0` en `SupportMap::sample`.
  3. Pruebas unitarias de regresión para entradas `NaN`/`Inf`/vacías y agotamiento de pool.

#### BL-002b · Endurecer `clippy::unwrap_used` y eliminar `.unwrap()`/`.expect()` e índices sin guardia en `engine-gpu`
- **Prioridad:** P2 · **Nivel:** 1 · **Territorio:** `gpu` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `gpu` #6 (`compositor.rs:2916`, `engine/render.rs:708`, `export.rs:289`, `gpu_context.rs:372, 405`).
- **Criterio de aceptación comprobable:**
  1. Eliminar los 3 `.unwrap()`/`.expect()` y proteger `caps.formats.first()` / `caps.present_modes.first()` con error estructurado.
  2. Activar `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `crates/engine-gpu` con cero avisos en `clippy -D warnings` y prueba de regresión.

---

### Nivel 2 · Seguridad de la frontera FFI y E/S macOS

#### BL-015 · Sincronización FFI de pigmentos personalizados (slots `14..15`), propagación de error en muestreo/secado con motor cedido y eliminar `CGColor(...)!`
- **Prioridad:** P1 · **Nivel:** 1 y 2 · **Territorio:** `ffi-macos` (cruce mínimo autorizado: getter read-only `custom_pigment_entry` en `crates/engine-gpu/src/lib.rs`) · **Estado:** En curso (Ciclo 3 → `ffi-macos`)
- **Evidencia de origen:** Descubrimiento `ffi-macos` #3 (`crates/engine-ffi/src/api/query.rs:12`, `StudioState.swift:1493-1510, 1576-1588, 1864-1898, 1948-1962`, `EngineBridge.swift:1584-1589`, `ReferenceImageModel.swift:359`).
- **Criterio de aceptación comprobable:**
  1. Exponer lectura FFI segura de los 2 slots personalizados (`14..15`, regenerando `avpp_engine.h` sin deriva) y sincronizar `customPigments` en carga `.avpp`, nuevo documento y recreación de motor GPU.
  2. Propagar `nil`/error en muestreo físico y `dryInstantly` cuando el motor está cedido en E/S sin mutar el estado ni emitir toasts falsos.
  3. Eliminar el force-unwrap `CGColor(...)!` en `ReferenceImageModel.swift`.
  4. Pruebas de regresión FFI Rust (en `crates/engine-ffi/src/api/query.rs`) y Swift Testing (`CustomPigmentAndLeaseTests.swift`) cubriendo los 4 casos.

#### BL-016 · Cobertura FFI completa para `engine_export_timelapse_frames` y `AvppTimelapseResultC`
- **Prioridad:** P1 · **Nivel:** 2 · **Territorio:** `calidad` (cruce de test autorizado a `crates/engine-ffi/src/tests.rs`) · **Estado:** En curso (Ciclo 3 → `calidad`)
- **Evidencia de origen:** Descubrimiento `calidad` #2 (`crates/engine-ffi/src/api/document.rs:233-284`, `types.rs:160-172`, `tests.rs:50-154, 711-972, 1087-1191`). Tras `BL-014` aún faltan handle nulo/corrupto/envenenado en las suites transversales (`c_abi_struct_sizes_alignments_and_offsets`, `null_pointer_safety_across_all_ffi_entry_points`, `poisoned_engine_rejects_subsequent_calls_and_destroys_cleanly`, `handle_canary_rejects_corrupt_and_misaligned_pointers`), `out_result = null`, `max_side = 0`, `starts_mid_history = 1` y trazo de máscara en *time-lapse*.
- **Criterio de aceptación comprobable:**
  1. Integrar `AvppTimelapseResultC` y `engine_export_timelapse_frames` en las 4 suites transversales ABI/seguridad de `crates/engine-ffi/src/tests.rs` y probar `out_result = null`, `max_side = 0`, `starts_mid_history = 1` y trazo de fluido de enmascarar.
  2. `cargo test --locked -p engine-ffi` 100 % en verde.

---

### Nivel 3 · Fidelidad física (Kubelka-Munk, agua, grafito, soportes)

#### BL-018 · Alinear corrección de Saunderson (interna vs externa) en `nnls_match_pigments` y exponer `saunderson_inverse` en `engine-core`
- **Prioridad:** P1 · **Nivel:** 3 · **Territorio:** `motor` (`crates/engine-core`; cruce mínimo autorizado en `crates/engine-gpu/src/engine/sampling.rs`) · **Estado:** En curso (Ciclo 3 → `motor`)
- **Evidencia de origen:** Descubrimiento `motor` #4 (`crates/engine-core/src/nnls.rs:248-249, 316-337, 417-440, 482-494, 604-624`, `crates/engine-gpu/src/engine/sampling.rs:306-311`). `sampling.rs` entrega reflectancia externa post-Saunderson (`k1 = 0.03`), pero `nnls_match_pigments` optimiza en reflectancia interna pre-Saunderson, induciendo `PW6` espurio y falsos respaldos sintéticos en pigmentos oscuros transparentes (`PB15:3`).
- **Criterio de aceptación comprobable:**
  1. Exponer `saunderson_inverse` en `crates/engine-core/src/spectral.rs` y alinear `nnls_match_pigments` + `sampling.rs` sobre el mismo espacio óptico (`saunderson_inverse(paper)` → KM → `saunderson_apply`).
  2. Prueba de regresión en `crates/engine-core/tests/spectral_properties.rs` (que falle antes y pase después) sobre `dry_refl` post-Saunderson de los 14 pigmentos de fábrica y mezclas binarias: `used_custom_fallback == false`, `perceptual_delta < 1.0` y peso `PW6 < 0.05` en pigmentos oscuros transparentes.

#### BL-019 · Avanzar `step_index` en pasos coalescidos, hacer `evap_edge` independiente de `dt` con reflexión en paredes y corregir conservación en equilibrio `delta_settle == delta_rewet`
- **Prioridad:** P2 · **Nivel:** 3 · **Territorio:** `motor` (`crates/engine-media`; prueba en `physics_fidelity.rs`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `motor` #5 (`watercolor.rs:2034-2037, 3020-3021, 3125-3176`, `fluid_full.wgsl:519-529`, `pigment_transport.wgsl:498-518`, `pigment_transport_multi.wgsl:606-625`).
- **Criterio de aceptación comprobable:**
  1. Avanzar `step_index` en cada subpaso coalescido, formular `evap_edge` independiente de `dt` con reflexión en `wall_*`, y corregir la rama `else` en ambos shaders de transporte.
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
- **Evidencia de origen:** Descubrimiento `gpu` #5 (`stroke_ingest.rs:310-419`, `stroke_undo.rs:57-127`, `layers.rs:502, 522, 744-793`, `document_io.rs:199-239, 303`).
- **Criterio de aceptación comprobable:**
  1. Migrar capturas CoW síncronas a compresión LZ4 paralela in-place (omitiendo `Graphite`/`Mask` en `dry_instantly`/`wet_entire_support`).
  2. En `apply_archive_data`, validar en CPU y dejar directamente en `PagedLayerArchive` las capas inactivas que excedan `inactive_layer_vram_budget_bytes`.
  3. Reducción medida antes/después en `perf_bench` (`dry_instantly_4k_full_wet` y `avpp_load_4k`) + prueba en `vram_and_perf.rs`.

#### BL-021 · Optimizar exportación `.ora` de $O(N^2)$ a $O(N)$, reconstrucción selectiva de `below`/`above` y quitar `fsync` por fotograma en *time-lapse*
- **Prioridad:** P2 · **Nivel:** 4 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `gpu` #6 (`document_io.rs:375-451`, `compositor.rs:1754-1966, 2744`, `export.rs:622, 740, 1263-1474`, `layers.rs:612-696`, `timelapse.rs:68-99`).
- **Criterio de aceptación comprobable:**
  1. Acumulación incremental `.ora` en $O(N)$ con staging reutilizado + LUT `oetf_u16` + `choose_ora_composite_op` paralelo + derivación en *streaming* (ΔE₀₀ ≤ 0,5 en `openraster_export`).
  2. Reconstrucción selectiva `below`/`above` al editar una capa inactiva y escritura sin `fsync` por fotograma en `export_timelapse_frames`.
  3. Medición antes/después de exportación `.ora` multicapa y *time-lapse*.

#### BL-005 · Aislar telemetría volátil a 30 Hz durante `isActivelyPainting` y diferir lecturas GPU de miniaturas fuera del trazo
- **Prioridad:** P2 · **Nivel:** 4 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `ffi-macos` #5 (`CanvasNSView.swift:602-615`, `StudioState.swift:913-919, 1934-1942`).
- **Criterio de aceptación comprobable:**
  1. Segregar la telemetría volátil en un observable aislado consumido solo por las micro-vistas que lo muestran y diferir las vistas previas de útiles fuera de trazos activos.
  2. Prueba automatizada en `AVeryPersonalPainterTests`.

---

### Nivel 5 · Accesibilidad (VoiceOver, teclado, Reducir movimiento)

#### BL-022 · Corregir brechas de accesibilidad (VoiceOver, teclado sin hover, `WelcomeTipsView`, `ReduceMotion` y `ReduceTransparency`)
- **Prioridad:** P1 · **Nivel:** 5 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #4 (`LiquidGlassStyle.swift:798-808, 1760-1782, 2166`, `ReferenceImageWindowView.swift:355-428`, `AquaRightSidebarView.swift:370`, `AquaKidneyPaletteView.swift:1393-1597`, `StudioView.swift:231`, `ChromeState.swift:347-353`, `DocumentSheets.swift:514-593, 747-796`, `PhysicalPaletteView.swift:522-546`).
- **Criterio de aceptación comprobable:**
  1. Localizar `AquaGlassToggle` (`es`/`en`, `sync-localization.py --check` verde), añadir `.accessibilityLabel`/`.isSelected` en `ReferenceImageWindowView`, `DocumentSheets` y `PhysicalPaletteView`, hacer alcanzables por teclado/VoiceOver los controles ocultos bajo hover en `AquaRightSidebarView`/`AquaKidneyPaletteView`.
  2. Incluir `isWelcomeVisible` en `ChromeState.hasOpenTransientPopover`; respetar `accessibilityReduceMotion` en `WelcomeTipsView` y `accessibilityReduceTransparency` en `LiquidGlassStyle`.
  3. Pruebas automatizadas en `AVeryPersonalPainterTests`.

#### BL-023 · Pruebas de integración Swift↔Rust (enmascarado, undo de propiedades de capa, presets A4 300 ppp) y test WCAG AA de tokens semánticos
- **Prioridad:** P2 · **Nivel:** 5 · **Territorio:** `calidad` · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #5 (`EngineHeadlessRoundtripTests.swift`, `StudioModelTests.swift:1165`, `LiquidGlassStyle.swift:89-145`, `Package.swift:96-100`).
- **Criterio de aceptación comprobable:**
  1. Añadir pruebas en `EngineHeadlessRoundtripTests.swift` para fluido/goma de enmascarar + `.avpp` v2, undo/redo de las 5 propiedades de capa y presets `A4*300`.
  2. Actualizar `StudioModelTests.swift:1165` a los 20 útiles y añadir prueba automatizada WCAG AA para tokens de color semántico.

---

### Nivel 6 · Funciones nuevas alineadas con el producto y trazabilidad documental

#### BL-004 · Formatos de pliego personalizados (`Custom(w, h)` acotados por VRAM y múltiplos de tile `64 px`)
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** cruce `motor` + `gpu` + `ffi-macos` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §0.1 y §2.2 (P2).
- **Criterio de aceptación comprobable:**
  1. Soportar dimensiones libres alineadas a múltiplos de `TILE_SIZE` (`64 px`), acotadas por presupuesto VRAM y capacidad `DryRtMultiSlabPool`, serializables en `.avpp` v2 con validación cruzada.
  2. Exponer validación en `engine-ffi` y controles accesibles (`es`/`en`, confirmación no destructiva) en macOS, con pruebas Rust y Swift.

#### BL-024 · Ergonomía completa de la Reserva / Fluido de Enmascarar (ADR-0009) y veracidad de la hoja de exportación
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** `ffi-macos` · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `ffi-macos` #6 (`AVeryPersonalPainterApp.swift:821-862`, `crates/engine-ffi/src/types.rs:303-315`, `LayersPopoverView.swift:282-299`, `DocumentSheets.swift:740, 805-812`).
- **Criterio de aceptación comprobable:**
  1. Añadir categoría `Reserva` al menú `Útiles` (`es`/`en`), exponer `has_mask` en `AvppLayerInfoC` + `avpp_engine.h` e insignia accesible en `LayersPopoverView`, y mostrar perfil de color y resolución reales por formato en `ExportImageSheet`.
  2. Pruebas FFI y Swift Testing en verde.

#### BL-006 · Sincronizar documentación técnica (`README.md`, `architecture.md`, `AUDITORIA-2026-12-11.md`, ADRs `0005`/`0006`, `perf.md`) y `round2_bench.rs`
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** `calidad` · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #6.
- **Criterio de aceptación comprobable:**
  1. Alinear los 6 documentos y `round2_bench.rs` con el estado verificado del código (`20` útiles, `7` presets, `76` FFI, `732` claves `.xcstrings`, ADRs `0001–0009`) respetando `GLOSSARY.md`.
  2. Puerta 100 % verde.

---

## Ítems cerrados

| ID | Prio / Nivel | Territorio | Commit integración (`feat/v1-studio-mvp`) | Ciclo | Resumen |
|---|---|---|---|---|---|
| **BL-009** | P1 / N1 | `ffi-macos` | `a8f4039` (`8c1abec`) | Ciclo 1 | Snapshot `.avpp` de recuperación preservado en `.failure` con reintento real y apertura asíncrona en arranque (`+5` tests Swift). |
| **BL-012** | P1 / N1 | `calidad` | `478cbb8` (`e754ffa`) | Ciclo 1 | Fuzzing determinista ampliado a los 13 canales (`Mask`), presets A4 300 ppp, 9 casos adversarios `tiles_mask.lz4` y migración ZIP v1→v2 en disco (`+2` tests Rust). |
| **BL-008** | P1 / N1+3 | `motor` | `344e620` (`518df38`) | Ciclo 1 | Preservación de `settled_conc` y `wet_conc` bajo fluido de enmascarar durante consolidación y secado (`+2` tests Rust GPU). |
| **BL-007** | P0 / N1 | `gpu` | `eb5756c` (`7e023d5`) | Ciclo 1 | Deltas CoW simétricos con centinelas `empty()` en `merge_layer_down` (`undo`/`redo` y *time-lapse* bit-exactos, `+5` tests Rust). |
| **BL-013** | P1 / N1 | `calidad` | `4729865` (`7484d96`) | Ciclo 2 | Puerta completa en `release.yml`/`ci.yml`, `--locked` y escritura atómica sin deriva en `build-rust.sh`, y verificación de `AvppThumbnail.appex`. |
| **BL-025** | P2 / N1 | `calidad` | `4729865` (`9d91c7c`) | Ciclo 2 | Eliminación del *sleep* fijo de *debounce* en `StudioModelTests.swift` sustituido por sondeo acotado `waitUntil`. |
| **BL-017** | P1 / N3 | `motor` | `e8958d6` (`3672626`) | Ciclo 2 | Calibración física de relieve en GPU preservada para los 4 soportes (`HotPress 0,304 < WarmCream 0,560 < ColdPress 0,718 < Rough 0,870`) y *goldens* regenerados (`+2` tests Rust). |
| **BL-014** | P1 / N1+2 | `ffi-macos` | `72e8164` (`bad896a`) | Ciclo 2 | Exportación *time-lapse* atómica y cooperativa `async`, progreso/cancelación FFI con botón Cancelar + `Esc`, alineación `out_result` y `AvppPreviewReader` endurecido (`+1` test Rust, `+10` tests Swift, `732` claves `es`/`en`). |
| **BL-010** | P1 / N1 | `gpu` | `3a5eec3` (`3380d8a`) | Ciclo 2 | Reversión limpia en `StrokePhase::Cancel`, seguimiento `wet_pigment_tiles` para deshacer lavados `> 64` *tiles* preservando `6,91 MiB < 40 MiB` en 4K, y registro de error en caché paginada (`+5` tests Rust). |
