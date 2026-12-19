# Estado · AVeryPersonalPainter

> Bitácora técnica de estado y verificación continua de **AVeryPersonalPainter**.
> Reconciliado tras las Olas 1–2 (`ad6be0a`–`fc55a8a`), Paleta Riñón de Cristal (`2a28429`, `e7dd483`), el sprint completo de endurecimiento, fidelidad y producto (`69e2925`), la ronda de optimización y pulido (`62aa4b9`, `c6abbf1`) y la campaña de *fuzzing* en Kaggle.

---

## Estado general

- **Rama de trabajo:** `feat/backlog-hardening-and-perf` (lista para puerta CI en GitHub Actions `macos-15` `arm64` antes de integrar en `main`).
- **Último HEAD de código verificado antes de este cierre documental:** `c6abbf1`
- **Ítems de backlog:** **`25` cerrados / `0` abiertos** (`0` P0, `0` P1, `0` P2 pendientes).
- **Campaña `cargo-fuzz` en Kaggle (CPU/Linux):** **`828.795` ejecuciones** totales sin *crashes*, pánicos, OOMs ni UB:
  - `load_avpp`: `450.094` ejecuciones (`0` fallos)
  - `decode_tile_blob`: `213.315` ejecuciones (`0` fallos)
  - `decode_tray_blob`: `165.386` ejecuciones (`0` fallos)
- **Compilación y estabilidad multiplataforma:** puerta `clippy::unwrap_used` denegada en código de producción (`#![cfg_attr(not(test), deny(clippy::unwrap_used))]`) activa en los 5 *crates* Rust, compatibilidad Linux para compilación del *workspace* `fuzz/` (`gpu_context.rs`), compatibilidad Swift 6.2 en menús y corrección del codificador PNG paralelo (`miniz_oxide` `FlushCompress::Sync` en límites de banda).

---

## Resumen acumulado de métricas (Ciclo 0 → Ciclo 3 → Estado actual)

| Métrica | Línea base Ciclo 0 (`8e37784`) | Cierre Ciclo 3 (`12cb06a`) | Estado actual (`c6abbf1`) | Variación desde Ciclo 3 |
|---|---|---|---|---|
| Pruebas Rust (`cargo test --locked --workspace`) | `211` (`24` binarios) | `236` (`27` binarios) | **`262`** (`22` binarios activos, `0` fallos) | **`+26`** |
| Pruebas Swift (`swift test` · Swift Testing) | `77` (`11` suites) | `96` (`14` suites) | **`130`** (`18` suites, `0` fallos) | **`+34`** |
| **Total pruebas automatizadas** | `288` | `332` | **`392`** | **`+60`** |
| Claves localizadas `Localizable.xcstrings` (`es`/`en`) | `722` | `734` | **`832`** | **`+98`** (paridad 100 %) |
| Funciones C ABI `extern "C"` | `76` | `77` | **`83`** (`+engine_preview_recipes_p3`, `+5` API `Custom(w,h)`) | `0` deriva en `avpp_engine.h` |
| Útiles pictóricos (`ToolKind::ALL`) | `18` | `20` | **`20`** (10 acuarela, 3 gouache/tinta, 5 secos, 2 reserva) | Categoría `Reserva` en menú |
| Formatos de pliego (`CanvasSizePreset`) | `5` | `7` | **`7` + `Custom(w, h)`** (`512..=8192`, `×64 px`, `≤ 4096` *tiles*) | Formato libre end-to-end |
| ADRs en `docs/adr/` | `6` | `9` | **`9`** (`0001..0009`) | Sincronizados |
| Campaña `cargo-fuzz` (`load_avpp` / `tile` / `tray`) | — | — | **`828.795` ejecuciones (`0` fallos)** | Validado en Kaggle |
| Ítems cerrados / abiertos (`BACKLOG.md`) | `0` / `24` (+`BL-025`) | `13` / `12` | **`25` cerrados / `0` abiertos** | **100 % completado** |

---

## Comparativa `perf_bench` (Apple M4 Pro · Perfil `--release`, en reposo)

Medición de referencia en Apple M4 Pro (24 GB, macOS `aarch64`) comparando el cierre del Ciclo 3 (`12cb06a`) con la integración actual (`c6abbf1`, tras Olas 1–2, `BL-021` y ronda de optimización; detalles completos y `round2_bench` en [`docs/perf.md`](../perf.md)):

| Métrica `perf_bench` | Ciclo 3 (`12cb06a`) | Actual (`c6abbf1`) | Mejora |
|---|---|---|---|
| `stroke_ingest_and_sim_2k_60f` | `227,91 ms` (`3,80 ms/f`) · `647,72 MiB` | **`51,37 ms` (`0,86 ms/f`) · `378,26 MiB`** | **4,4× más rápido · −41,6 % VRAM** |
| `sim_and_composite_2k_30steps` | `363,52 ms` (`12,12 ms/paso`) · `679,72 MiB` | **`140,56 ms` (`4,69 ms/paso`) · `378,26 MiB`** | **2,6× más rápido** (`< 8,3 ms` @ 120 Hz) |
| `paint_4k_zoomed_out_30f` | `34,23 ms` (`1,14 ms/f`) · `383,08 MiB` | **`24,15 ms` (`0,81 ms/f`) · `322,81 MiB`** | **−29,4 % tiempo · −15,7 % VRAM** |
| `sim_4k_full_wet_120f` (sync) | `3.621,39 ms` (`p50 47,83 / p95 67,91 ms`) · `1.409,81 MiB` | **`1.260,43 ms` (`p50 20,58 / p95 21,86 ms`) · `829,74 MiB`** | **2,9× más rápido · −41,1 % VRAM** |
| `dry_instantly_4k_full_wet` | `3.217,50 ms` · `1.089,81 MiB` | **`958,75 ms` · `381,74 MiB`** | **3,4× más rápido · −65,0 % VRAM** |
| `avpp_save_4k` / `avpp_load_4k` | `122,21 ms` / `331,10 ms` · `969,81 MiB` | **`30,46 ms` / `42,05 ms` · `329,74 MiB`** | **4,0× / 7,9× más rápido · −66,0 % VRAM** |
| `export_4k_png8_display_p3` / `png16` / `jpeg_srgb` | `114,17` / `167,01` / `123,19 ms` | **`64,52` / `123,76` / `112,07 ms`** | **−43,5 % / −25,9 % / −9,0 %** |
| `export_4k_openraster_3layers` *(nuevo `BL-021`)* | — | **`674,75 ms`** (`158,65 MiB`, 3 capas 4K) | Exportación `.ora` $O(N)$ + reúso `96 MiB` |
| `export_timelapse_frames_12f` *(nuevo `BL-021`)* | — | **`295,77 ms`** (**`24,65 ms/f`**, 12 × `1920²`) | Sin `fsync` por fotograma |

Desglose real `GpuPassTimings` (`TIMESTAMP_QUERY`, promedio de 6 muestras):
- `sim_and_composite_2k_30steps`: **`2,006 ms`** GPU totales (`fluid_half 0,290`, `fluid_full 0,393`, `pigment 0,741`, `filter_dirty 0,092`, `composite 0,490`).
- `sim_4k_full_wet_120f`: **`19,656 ms`** GPU totales (`fluid_half 5,428`, `fluid_full 8,413`, `pigment 0,858`, `filter_dirty 0,760`, `composite 4,197`).

---

## Puerta de integración verificada (`CONTRIBUTING.md §3` + CI)

1. `cargo fmt --all -- --check`
2. `cargo clippy --locked --workspace --all-targets -- -D warnings` (con `deny(clippy::unwrap_used)` en los 5 *crates* en código no de prueba)
3. `cbindgen --config crates/engine-ffi/cbindgen.toml --crate engine-ffi --output apps/macos/Sources/CAvppEngine/include/avpp_engine.h && git diff --exit-code apps/macos/Sources/CAvppEngine/include/avpp_engine.h`
4. `python3 scripts/sync-localization.py --check` (`832` claves `es`/`en`)
5. `cargo test --locked --workspace` (`262` pruebas)
6. `cargo check --manifest-path fuzz/Cargo.toml`
7. `./scripts/verify-licenses.sh`
8. `cargo build --release --locked -p engine-ffi`
9. `AVPP_RUST_PROFILE=release swift build --package-path apps/macos -c release`
10. `AVPP_RUST_PROFILE=release swift test --package-path apps/macos` (`130` pruebas en `18` suites)
11. Benchmarks Release: `perf_bench` + `round2_bench`
12. GitHub Actions (`macos-15` `arm64`, `.github/workflows/ci.yml`) en verde antes de integrar en `main` y actualizar `/Applications/AVeryPersonalPainter.app`.

---

## Historial de ciclos

### Ciclo 0 · Línea base y Descubrimiento en 6 ángulos (CERRADO · 2026-12-12)
- Línea base (`8e37784`): `211` Rust + `77` Swift = `288`. Sembrados `24` ítems priorizados (`+BL-025`).

### Ciclo 1 · Integridad de datos P0/P1 (CERRADO · 2026-12-12)
- Integrados (`4/4`): `BL-009` (`a8f4039`), `BL-012` (`478cbb8`), `BL-008` (`344e620`), `BL-007` (`eb5756c`). `211 → 220` Rust, `77 → 82` Swift.

### Ciclo 2 · Integridad de trazo/CI, frontera FFI *time-lapse* y fidelidad de soportes (CERRADO · 2026-12-12)
- Integrados (`5/5`): `BL-013` + `BL-025` (`4729865`), `BL-017` (`e8958d6`), `BL-014` (`72e8164`), `BL-010` (`3a5eec3`). `220 → 228` Rust, `82 → 92` Swift.

### Ciclo 3 · Aislamiento de exportaciones, FFI completo y Saunderson NNLS (CERRADO · 2026-12-13)
- Integrados (`4/4`): `BL-011` (`b0b859b`), `BL-016` (`acb156b`), `BL-018` (`f67ba7f`), `BL-015` (`12cb06a`). `228 → 236` Rust, `92 → 96` Swift.

### Olas 1–2 + Paleta Riñón de Cristal (CERRADO · 2026-12-17)
- **Rendimiento GPU/energía/SwiftUI (`a1ae9a9`, `73bce5b`, `e73f74a`, `ad6be0a`, `0fd85b2`, `5c501ef`, `fc55a8a`):** `BL-001a`, `BL-001b`, `BL-020`, `BL-005` y base de `BL-021` (`RG16F` en `fluid_full`, atajo `SIM_FLAG_HAS_MASK` + `sh_seal`, `wg_any_work`, lectura única de `paper_macro_tex`, `TIMESTAMP_QUERY`, compresión paralela sin copia en `dry_instantly` / carga directa a `PagedLayerArchive`, aislamiento de telemetría SwiftUI, exportación `.ora` en $O(N)$ y *time-lapse* sin `fsync`).
- **Paleta Riñón de Cristal y fidelidad cromática (`2a28429`, `e7dd483`):** voladizo de vidrio soplado, degradado central WYSIWYG en Display P3, 4 bancos × 9 pocillos, `engine_preview_recipes_p3`, `810` claves `es`/`en` y `120` pruebas Swift (`17` suites).

### Sprint Final de Endurecimiento, Fidelidad, Producto, Fuzzing y Pulido (CERRADO · 2026-12-19)
- **Implementación completa (`69e2925`):** cierre de `BL-002a/b` (`deny(clippy::unwrap_used)` en los 5 *crates*, eliminación de pánicos, `SupportMap::sample` seguro, sanitización `NaN`/`dt`), `BL-019` (`sim_step_uniform_buffer` dinámico por subpaso, `evap_edge` independiente de `dt` con reflexión en paredes, conservación `delta_settle == delta_rewet` + `physics_fidelity.rs`), `BL-021` (secciones 9 y 10 de `perf_bench.rs`, redondeo P3→`.ora` ΔE₀₀ ≤ 0,5 en `openraster_export.rs` y reconstrucción selectiva `below`/`above` en `vram_and_perf.rs`), `BL-004` (`CanvasSizePreset::Custom { width, height }` `512..=8192` × `64 px` ≤ `4096` *tiles* con 5 funciones FFI aditivas y UI en macOS), `BL-024` (categoría `Reserva`, `has_mask` en `AvppLayerInfoC`/UI, `ExportImageSheet` veraz), `BL-022` (accesibilidad P1: `AquaGlassToggle` localizado, `ReduceTransparency`, `ReduceMotion` en bienvenida, foco de teclado sin *hover*, bloqueo de atajos tras bienvenida), `BL-023` (`LiquidGlassColorTokens` compartidos + `AccessibilityContrastTests` WCAG AA + pruebas Swift↔Rust) y compuerta Linux para `gpu_context.rs`.
- **Ronda de optimización y pulido (`62aa4b9`, `c6abbf1`):** reutilización de búfer de `96 MiB` en exportación `.ora`, cadencia adaptativa `30 Hz` en pliegos `Custom` con > 65 % de *tiles* húmedos, `StepPlan` en pila, aislamiento de hojas SwiftUI, corrección de límites `FlushCompress::Sync` en `miniz_oxide` para PNG paralelo y compatibilidad Swift 6.2 en menús.
- **Fuzzing en Kaggle:** `828.795` ejecuciones sin fallos en `load_avpp`, `decode_tile_blob` y `decode_tray_blob`.
- **Reconciliación documental (`BL-006`):** `ESTADO.md`, `BACKLOG.md`, `CHANGELOG.md`, `README.md`, `docs/architecture.md`, `docs/perf.md`, `docs/AUDITORIA-2026-12-11.md`, ADRs `0005`/`0006` y `round2_bench.rs` alineados al 100 %.
