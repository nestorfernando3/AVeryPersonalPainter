# Backlog del Swarm · AVeryPersonalPainter

Orden de prioridad vinculante (`CONTRIBUTING.md §4`):
1. Integridad de datos (`.avpp`, guardado, deshacer, documentos)
2. Seguridad de la frontera FFI
3. Fidelidad física (Kubelka-Munk, agua, grafito, soportes)
4. Rendimiento y memoria GPU (con benchmarks reproducibles de `docs/perf.md`)
5. Accesibilidad (VoiceOver, teclado, Reducir movimiento)
6. Funciones nuevas alineadas con el producto
7. Pulido visual Liquid Glass *(solo cuando niveles 1–5 no tengan P0/P1 abiertos)*

> **Estado al cierre solicitado por el usuario (2026-12-13, tras Ciclos 0–3):**
> - **13 ítems cerrados** (`1 P0`, `11 P1`, `1 P2`) — **todos los P0 y todos los P1 de Niveles 1, 2 y 3 están cerrados y verificados en verde**.
> - **12 ítems abiertos** (`0 P0`, `4 P1`, `8 P2`) listos para retomar en el **Ciclo 4** (empezando por Nivel 4 Rendimiento GPU y Nivel 5 Accesibilidad).

---

## Ítems abiertos (ordenados por Nivel 1→7 y Prioridad P0→P3)

### Nivel 1 · Robustez (`unwrap`/`expect`/`NaN` en código de producción)

#### BL-002a · Endurecer `clippy::unwrap_used`, eliminar pánicos y sanitizar `NaN`/división por cero en `engine-core`, `engine-stroke` y `engine-media`
- **Prioridad:** P2 · **Nivel:** 1 y 3 · **Territorio:** `motor` · **Estado:** Abierto
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 (P2) + Descubrimiento `motor` #6 (`tile_pool.rs:349-354, 538-543, 1313..2809`, `watercolor.rs:989, 1126, 1967, 3127-3169`, `pigment.rs:291-304, 583`, `support.rs:71, 108, 159`, `support_gpu.rs:333-341`, `mixing_tray.rs:531-533`, `smoothing.rs:410, 520, 611`). 16 `.unwrap()`/`.expect()` + 2 `assert!` en producción + propagación de `NaN` (`f32::NAN.clamp`) y `% 0` en `SupportMap::sample`.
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

### Nivel 3 · Fidelidad física (P2 abiertos)

#### BL-019 · Avanzar `step_index` en pasos coalescidos, hacer `evap_edge` independiente de `dt` con reflexión en paredes y corregir conservación en equilibrio `delta_settle == delta_rewet`
- **Prioridad:** P2 · **Nivel:** 3 · **Territorio:** `motor` (`crates/engine-media`; prueba en `physics_fidelity.rs`) · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `motor` #5 (`watercolor.rs:2034-2037, 3020-3021, 3125-3176`, `fluid_full.wgsl:519-529`, `pigment_transport.wgsl:498-518`, `pigment_transport_multi.wgsl:606-625`). `step_index` congelado rompe redondeo estocástico `f16` en pasos coalescidos; `evap_edge` escala con $L \propto 1/\sqrt{\Delta t}$ y no refleja `wall_*`; la rama `else` en equilibrio `delta_settle == delta_rewet` resta `delta_settle` sin transferirlo.
- **Criterio de aceptación comprobable:**
  1. Avanzar `step_index` en cada subpaso coalescido (uniforme dinámico), formular `evap_edge` independiente de `dt` con reflexión en `wall_*`, y corregir la rama `else` en ambos shaders de transporte.
  2. Pruebas GPU en `physics_fidelity.rs`: paridad radial de `evap_edge` 60 Hz vs 120 Hz (`< 10 %`), paridad `step_simulation_batch(30)` vs `30 × step_simulation(1)` en concentración baja, y conservación `wet + settled` en equilibrio `delta_settle == delta_rewet`.

---

### Nivel 4 · Rendimiento y memoria GPU (próxima prioridad inmediata · Ciclo 4)

#### BL-001a · Eliminar ancho de banda redundante en shaders de `engine-media` (~284 KiB/tile/paso en `fluid_half.wgsl`, atajo `has_mask`, guardia temprana multibanco y lectura única de `paper_macro_tex`)
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `motor` (`crates/engine-media`) · **Estado:** Abierto *(candidato #1 Ciclo 4)*
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 + línea base `perf_bench` en `12cb06a` (`sim_and_composite_2k_30steps`: **`363,52 ms` = `12,12 ms/paso`** > `8,3 ms` a 120 Hz; `sim_4k_full_wet_120f`: `30,18 ms/f`, `p50 47,83 ms`, `p95 67,91 ms`) + Descubrimiento `motor` #2 (`fluid_half.wgsl:299-724`, `fluid_full.wgsl:332-359`, `pigment_transport*.wgsl:375-450`, `watercolor.rs:2026-2037`).
- **Criterio de aceptación comprobable:**
  1. Codificar estado `wet/wall` desde `advect_force`/`divergence` para suprimir ~284 KiB/tile/paso de relecturas de `fluid_full`/`fluid_water_f32` en `rbgs_3x` y `project`; añadir bit `has_mask` en `SimUniforms` (+ caché workgroup cuando haya máscara); anteponer guardia `any_work` en `pigment_transport_multi.wgsl`; eliminar la doble lectura de `paper_macro_tex`.
  2. Reducción medida antes/después en `perf_bench` frente a `12cb06a` (`sim_and_composite_2k_30steps` hacia `< 8,3 ms/paso` y mejora en `sim_4k_full_wet_120f`/`dry_instantly_4k_full_wet`) con cero regresiones en `physics_fidelity`, `masking_fluid` y `golden_visual_regression`.

#### BL-020 · Acelerar `dry_instantly_4k_full_wet` (`3.217,5 ms`) y eliminar doble pico VRAM en `avpp_load_4k` (`331,1 ms`)
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `gpu` (`crates/engine-gpu`) · **Estado:** Abierto *(candidato #2 Ciclo 4)*
- **Evidencia de origen:** Descubrimiento `gpu` #5 (`stroke_ingest.rs:310-419`, `stroke_undo.rs:57-127`, `layers.rs:502, 522, 744-793`, `document_io.rs:199-239, 303`) + línea base `perf_bench` en `12cb06a` (`dry_instantly_4k_full_wet = 3.217,50 ms`, `avpp_load_4k = 331,10 ms`). Capturas CoW síncronas copian a heap y comprimen LZ4 en 1 hilo leyendo los 13 canales (incluidos `Graphite`/`Mask` inmutables) dos veces; `apply_archive_data` sube todas las capas 4K a VRAM antes de expulsarlas de nuevo a LZ4 CPU.
- **Criterio de aceptación comprobable:**
  1. Migrar capturas CoW síncronas a compresión LZ4 paralela in-place (omitiendo `Graphite`/`Mask` en `dry_instantly`/`wet_entire_support`).
  2. En `apply_archive_data`, validar en CPU y dejar directamente en `PagedLayerArchive` las capas inactivas que excedan `inactive_layer_vram_budget_bytes`.
  3. Reducción medida antes/después en `perf_bench` frente a `12cb06a` + prueba en `vram_and_perf.rs` de carga `.avpp` multicapa sin doble pico VRAM.

#### BL-001b · Ampliar `GpuTimestampProfiler`/`GpuPassTimings` a `filter_dirty_tiles` y simulación + emitir desglose GPU real en `perf_bench` y `docs/perf.md`
- **Prioridad:** P1 · **Nivel:** 4 · **Territorio:** `gpu` (coordinado con `motor` tras `BL-001a`) · **Estado:** Abierto *(candidato Ciclo 5)*
- **Evidencia de origen:** `AUDITORIA-2026-12-11.md` §3.2 + `docs/perf.md` L108 + Descubrimiento `gpu` #4 (`gpu_context.rs:11-22, 134-273`, `compositor.rs:2493`, `examples/perf_bench.rs:333-350, 449-481`, `engine/render.rs:438-468`).
- **Criterio de aceptación comprobable:**
  1. Ampliar `GpuTimestampProfiler`/`GpuPassTimings` para medir `filter_dirty_tiles` y pases de simulación, exponer desglose GPU real en `perf_bench --json-only` y publicarlo en `docs/perf.md`.
  2. Reducir drenajes síncronos redundantes en `step_simulation_headless`.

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
  2. Prueba automatizada en `AVeryPersonalPainterTests` verificando que actualizaciones de telemetría durante un trazo no invalidan el cromo global.

---

### Nivel 5 · Accesibilidad (VoiceOver, teclado, Reducir movimiento)

#### BL-022 · Corregir brechas P1 de accesibilidad (VoiceOver, teclado sin hover, `WelcomeTipsView`, `ReduceMotion` y `ReduceTransparency`)
- **Prioridad:** P1 · **Nivel:** 5 · **Territorio:** `ffi-macos` (`apps/macos`) · **Estado:** Abierto *(candidato #3 Ciclo 4)*
- **Evidencia de origen:** Descubrimiento `ffi-macos` #4 (`LiquidGlassStyle.swift:798-808, 1760-1782, 2166`, `ReferenceImageWindowView.swift:355-428`, `AquaRightSidebarView.swift:370`, `AquaKidneyPaletteView.swift:1393-1597`, `StudioView.swift:231`, `ChromeState.swift:347-353`, `DocumentSheets.swift:514-593, 747-796`, `PhysicalPaletteView.swift:522-546`).
- **Criterio de aceptación comprobable:**
  1. Localizar `AquaGlassToggle` (`es`/`en`, `sync-localization.py --check` verde), añadir `.accessibilityLabel`/`.isSelected` en `ReferenceImageWindowView`, `DocumentSheets` y `PhysicalPaletteView`, hacer alcanzables por teclado/VoiceOver los controles ocultos bajo hover en `AquaRightSidebarView`/`AquaKidneyPaletteView`.
  2. Incluir `isWelcomeVisible` en `ChromeState.hasOpenTransientPopover` para bloquear atajos de lienzo detrás de la bienvenida; respetar `accessibilityReduceMotion` en `WelcomeTipsView` y `accessibilityReduceTransparency` en `LiquidGlassStyle`.
  3. Pruebas automatizadas en `AVeryPersonalPainterTests`.

#### BL-023 · Pruebas de integración Swift↔Rust (enmascarado, undo de propiedades de capa, presets A4 300 ppp) y test WCAG AA de tokens semánticos
- **Prioridad:** P2 · **Nivel:** 5 · **Territorio:** `calidad` · **Estado:** Abierto *(candidato #4 Ciclo 4)*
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
  1. Añadir categoría `Reserva` al menú `Útiles` (`es`/`en`), exponer `has_mask` en `AvppLayerInfoC` + `avpp_engine.h` e insignia accesible en `LayersPopoverView`, y mostrar perfil de color y resolución reales por formato en `ExportImageSheet` (`.ora`, `.mov`, sRGB vs Display P3).
  2. Pruebas FFI y Swift Testing en verde.

#### BL-006 · Sincronizar documentación técnica (`README.md`, `architecture.md`, `AUDITORIA-2026-12-11.md`, ADRs `0005`/`0006`, `perf.md`) y `round2_bench.rs`
- **Prioridad:** P2 · **Nivel:** 6 · **Territorio:** `calidad` · **Estado:** Abierto
- **Evidencia de origen:** Descubrimiento `calidad` #6 (`README.md:18-36, 99, 181-186`, `docs/architecture.md:53-141`, `docs/adr/0005:41, 47`, `docs/adr/0006:7-21`, `crates/engine-gpu/examples/round2_bench.rs:6, 281-400`, `docs/perf.md:6, 19, 96`).
- **Criterio de aceptación comprobable:**
  1. Alinear los 6 documentos y `round2_bench.rs` con el estado verificado del código (`20` útiles, `7` presets, `77` FFI tras `engine_get_custom_pigment`, `734` claves `.xcstrings`, ADRs `0001–0009`) respetando `GLOSSARY.md`.
  2. Puerta 100 % verde.

---

## Ítems cerrados (13 totales · Ciclos 1–3)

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
| **BL-011** | P1 / N1 | `gpu` | `b0b859b` (`7020e5b`) | Ciclo 3 | Aislamiento RAII (`StudioPaperGuard`) de `RenderMode::MoistureMap` fuera de PNG/JPEG, `.ora`, `preview.png` de `.avpp` y *time-lapse*, con restauración automática incluso en `Err` (`+3` tests Rust GPU). |
| **BL-016** | P1 / N2 | `calidad` | `acb156b` (`c646473`) | Ciclo 3 | Cobertura FFI transversal completa de `engine_export_timelapse_frames` y `AvppTimelapseResultC` + `set_undo_budget_bytes` para verificar `starts_mid_history == 1` y aislamiento de máscara (`+2` tests Rust FFI). |
| **BL-018** | P1 / N3 | `motor` | `f67ba7f` (`9d133f4`) | Ciclo 3 | `engine_core::saunderson_inverse` público y alineación óptica externa de `nnls_match_pigments`, `recipe_preview_p3`, `sampling.rs` y `compositor.rs` (`ΔE = 0,0000–0,0003`, `PW6 = 0,000` en los 14 pigmentos, `+2` tests Rust). |
| **BL-015** | P1 / N1+2 | `ffi-macos` | `12cb06a` (`07b730e`) | Ciclo 3 | Getter FFI `engine_get_custom_pigment` / `AvppCustomPigmentMetaC` (slots `14..15`), sincronización en carga/nuevo/recreación GPU, propagación real de errores en muestreo y `dryInstantly` bajo préstamo E/S, y eliminación de `CGColor(...)!` (`+1` test Rust FFI, `+4` tests Swift, `734` claves `es`/`en`). |
