# Backlog · AVeryPersonalPainter

Orden de prioridad vinculante (`CONTRIBUTING.md §4`):
1. Integridad de datos (`.avpp`, guardado, deshacer, documentos)
2. Seguridad de la frontera FFI
3. Fidelidad física (Kubelka-Munk, agua, grafito, soportes)
4. Rendimiento y memoria GPU (con benchmarks reproducibles de `docs/perf.md`)
5. Accesibilidad (VoiceOver, teclado, Reducir movimiento)
6. Funciones nuevas alineadas con el producto
7. Pulido visual Liquid Glass *(solo cuando niveles 1–5 no tengan P0/P1 abiertos)*

> **Estado actual (2026-12-19):**
> - **`25` ítems cerrados / `0` ítems abiertos** (`0` P0, `0` P1, `0` P2 pendientes).
> - Verificados con la puerta completa (`cargo fmt`, `clippy -D warnings` con `deny(clippy::unwrap_used)` en los 5 *crates*, `262` pruebas Rust + `130` pruebas Swift = `392` pruebas en verde, `832` claves `es`/`en`, `83` funciones FFI sin deriva en `avpp_engine.h`, `828.795` ejecuciones de `cargo-fuzz` en Kaggle con `0` fallos y benchmarks Release `perf_bench` + `round2_bench`).

---

## Ítems abiertos

*Ninguno.* Todos los hallazgos de descubrimiento (Ciclos 0–3, Olas 1–2 y Sprint Final `BL-002a`–`BL-025`) están cerrados y verificados.

---

## Ítems cerrados (`25` totales)

| ID | Prio / Nivel | Territorio | Referencia / Commit | Fase | Resumen |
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
| **BL-001a** | P1 / N4 | `motor` | `ad6be0a`, `5c501ef` | Olas 1–2 | `SIM_FLAG_HAS_MASK` + `sh_seal`, formato compacto `RG16F` en `fluid_full`, mapeo directo a mitad de resolución, guardia temprana `wg_any_work` en transporte multibanco y lectura única de `paper_macro_tex` (`sim_and_composite_2k_30steps` `12,12 → 4,69 ms/paso`). |
| **BL-001b** | P1 / N4 | `gpu` | `5c501ef` | Olas 1–2 | `GpuPassTimings` (`TIMESTAMP_QUERY` por pase: `fluid_half`, `fluid_full`, `pigment`, `filter_dirty`, `composite`, `mipmap`, `viewport`) en `gpu_context.rs`, `perf_bench --json-only` y `vram_and_perf.rs`. |
| **BL-020** | P1 / N4 | `gpu` | `e73f74a` | Olas 1–2 | Capturas CoW paralelas de cero copias omitiendo `Graphite`/`Mask` en `dry_instantly()` (`3.217,5 → 958,8 ms`) y validación LZ4 paralela en `apply_archive_data()` dejando capas inactivas directamente en `PagedLayerArchive` (`avpp_load_4k` `331,1 → 42,1 ms`, `−640 MiB` VRAM). |
| **BL-005** | P2 / N4 | `ffi-macos` | `a1ae9a9`, `62aa4b9` | Olas 1–2 + Pulido | Aislamiento de telemetría en `StudioState` (`latestTelemetry` sin observación global, `TelemetryHUDView` como lector exclusivo, umbral `< 0,01`), diferenciación de miniaturas fuera de trazo y aislamiento de hojas SwiftUI (`+OptimizationRegressionTests` y `StudioModelTests`). |
| **BL-021** | P2 / N4 | `gpu` | `e73f74a`, `69e2925`, `62aa4b9`, `c6abbf1` | Ola 2 + Sprint Final | Exportación `.ora` en $O(N)$ con `below_cache` incremental, LUT `oetf_u16`, `choose_ora_composite_op` paralelo, reúso de búfer de `96 MiB` y corrección `FlushCompress::Sync` en PNG paralelo; reconstrucción selectiva `below`/`above` y *time-lapse* sin `fsync` por fotograma (`perf_bench` secciones 9–10, `openraster_export.rs` ΔE₀₀ ≤ 0,5, `vram_and_perf.rs`). |
| **BL-002a** | P2 / N1+3 | `motor` | `69e2925` | Sprint Final | `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `engine-core`, `engine-stroke` y `engine-media`; eliminación de pánicos/`.unwrap()`/`assert!` en producción (`tile_pool.rs`, `watercolor.rs`, `pigment.rs`, `support.rs`); sanitización `NaN`/división por cero y `SupportMap::sample` seguro en mapas vacíos o truncados. |
| **BL-002b** | P2 / N1 | `gpu` + `ffi` | `69e2925` | Sprint Final | `#![cfg_attr(not(test), deny(clippy::unwrap_used))]` en `engine-gpu` y `engine-ffi`; eliminación de `.unwrap()`/`.expect()` e índices sin guardia en `render.rs`, `tray.rs`, `snapshot.rs`, `stroke_undo.rs` y `gpu_context.rs` (+ compuerta Linux). |
| **BL-019** | P2 / N3 | `motor` | `69e2925` | Sprint Final | `sim_step_uniform_buffer` con offset dinámico por subpaso (`step_index` avanza continuamente en pasos coalescidos), `evap_edge` independiente de `dt` con reflexión Neumann en `wall_*` y conservación exacta en equilibrio `delta_settle == delta_rewet` (`+3` pruebas en `physics_fidelity.rs`). |
| **BL-004** | P2 / N6 | cruce total | `69e2925`, `62aa4b9` | Sprint Final | Formatos de pliego personalizados `CanvasSizePreset::Custom { width, height }` (`512..=8192` px, múltiplos de `64 px`, `≤ 4096` *tiles*), validación/ajuste en `engine-core`, `.avpp` v2, 5 funciones C ABI aditivas (`avpp_engine.h`), cadencia adaptativa `30 Hz` y UI accesible en `NewDocumentSheet` / `SupportPopoverView`. |
| **BL-024** | P2 / N6 | cruce + `ffi-macos` | `69e2925` | Sprint Final | Categoría `Reserva` en el menú `Útiles` (`es`/`en`), campo `has_mask` end-to-end (`LayerInfo` → `PagedLayerArchive` → `AvppLayerInfoC` → `LayerItem` → insignia accesible en `LayersPopoverView`) y dimensiones/perfil de color reales por formato en `ExportImageSheet`. |
| **BL-022** | P1 / N5 | `ffi-macos` | `69e2925` | Sprint Final | Localización de `AquaGlassToggle` (`es`/`en`), etiquetas y rasgos `.isSelected` en `ReferenceImageWindowView`, `DocumentSheets` y `PhysicalPaletteView`, foco de teclado sin *hover* en `AquaRightSidebarView` y `AquaKidneyPaletteView`, bloqueo de atajos con `isWelcomeVisible`, `ReduceMotion` en `WelcomeTipsView` y `ReduceTransparency` opaco en `LiquidGlassStyle`. |
| **BL-023** | P2 / N5 | `calidad` | `69e2925` | Sprint Final | Tokens compartidos en `LiquidGlassColorTokens.swift` + `AccessibilityContrastTests.swift` (WCAG AA en Claro/Oscuro/Alto Contraste); pruebas Swift↔Rust en `EngineHeadlessRoundtripTests.swift` (reserva + `.avpp` v2 + `hasMask`, undo de 5 propiedades de capa, `A4*300` y `Custom(w,h)`) y `StudioModelTests.swift` actualizado (`20` útiles, `832` claves). |
| **BL-006** | P2 / N6 | `calidad` | *este cierre* | Cierre | Sincronización íntegra de `round2_bench.rs`, `ESTADO.md`, `BACKLOG.md`, `CHANGELOG.md`, `README.md`, `docs/architecture.md`, `docs/perf.md`, `docs/AUDITORIA-2026-12-11.md` y ADRs `0005`/`0006` con métricas y conteos verificados. |
