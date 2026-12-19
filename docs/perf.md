# Rendimiento y benchmarks reproducibles (`docs/perf.md`)

Este documento establece la metodología reproducible y los resultados verificados del motor **Rust + `wgpu` (Metal)** mediante dos binarios versionados en `crates/engine-gpu/examples/` y la suite de memoria/rendimiento en `crates/engine-gpu/tests/vram_and_perf.rs`:

- [`crates/engine-gpu/examples/perf_bench.rs`](../crates/engine-gpu/examples/perf_bench.rs): tubería central (*síntesis de papel*, arranque 2K en frío/caliente, ingesta de trazo + simulación 2K, 30 pasos de simulación + composición, pintura 4K alejada con *mipmaps* incrementales, secado instantáneo 4K 100 % húmedo, `.avpp` 4K guardar/abrir, exportaciones 4K PNG 8/16-bit Display P3, JPEG sRGB, OpenRaster `.ora` de 3 capas y *time-lapse* de 12 fotogramas `1920×1920`).
- [`crates/engine-gpu/examples/round2_bench.rs`](../crates/engine-gpu/examples/round2_bench.rs): interacciones y ergonomía (arranque 4K, calidez del papel 20× in-place, cambio de soporte en frío vs caché, redimensión headless 4K, ruta rápida CoW de medios secos 60 f + deshacer/rehacer verificado, **20** tarjetas Retina `420×96`, mesa de mezcla de porcelana `672×672` y línea base 2K `.avpp`/PNG).
- [`crates/engine-gpu/tests/vram_and_perf.rs`](../crates/engine-gpu/tests/vram_and_perf.rs): verificación determinista de VRAM dispersa 4K (`below_cache` / `above_cache`), paginación LRU/LZ4 de capas inactivas, techo de capas consciente de memoria, filtro GPU de huellas de *tiles* sucios e *indirect dispatch*, anillo asíncrono de deshacer al levantar el lápiz y consultas opcionales `TIMESTAMP_QUERY`.

Ambos binarios imprimen una tabla legible para humanos y un informe **JSON estructurado**, y aceptan `--json-out <RUTA>` y `--json-only` para seguimiento automatizado en CI (job no bloqueante `benchmarks` en [`.github/workflows/ci.yml`](../.github/workflows/ci.yml)).

---

## Comandos exactos de reproducción

```bash
# Benchmark principal (2K + 4K: trazo, simulación, composición, dry_instantly, .avpp y exportación)
RUSTUP_TOOLCHAIN=stable cargo run --release --locked -p engine-gpu --example perf_bench

# Benchmark interactivo Ronda 2 (calidez, caché de soporte, medios secos, 20 vistas previas, porcelana)
RUSTUP_TOOLCHAIN=stable cargo run --release --locked -p engine-gpu --example round2_bench

# Verificación de presupuesto VRAM 4K disperso y paginación LRU/LZ4 con impresión de telemetría
RUSTUP_TOOLCHAIN=stable cargo test --release --locked -p engine-gpu --test vram_and_perf -- --nocapture

# Guardar informes JSON para comparación entre commits
RUSTUP_TOOLCHAIN=stable cargo run --release --locked -p engine-gpu --example perf_bench -- --json-out dist/benchmarks/perf_bench.json
RUSTUP_TOOLCHAIN=stable cargo run --release --locked -p engine-gpu --example round2_bench -- --json-out dist/benchmarks/round2_bench.json
```

> Nota: fuera de entornos con *override* de toolchain, `cargo run --release --locked ...` selecciona automáticamente `1.100.1` desde [`rust-toolchain.toml`](../rust-toolchain.toml).

---

## Entorno de referencia (medición real)

| Parámetro | Valor |
| --- | --- |
| **Fecha de medición** | `2026-12-11` |
| **Commit medido (Ola 2 integrada)** | `8a81936` sobre `0.2.0-beta.1` (perfil `[profile.release]`: `opt-level = 3`, `lto = "fat"`, `codegen-units = 1`) |
| **Línea base comparativa (Ola 1)** | `5c8ba18` / `721168a` (antes de cachés dispersas, anillo async de deshacer, agua `f32`, Curtis §4.3 y RB-GS SOR) |
| **Hardware** | **Apple M4 Pro, 24 GB** de memoria unificada (`12` CPUs lógicas, GPU Apple Silicon vía Metal) |
| **Sistema operativo** | macOS `27.3` (Build `26C5056a`, `aarch64`) |
| **Toolchain Rust** | `rustc 1.100.1` (`20ddd0171 2026-11-25`) |
| **Tamaños de lienzo medidos** | `2048×2048` (`Canvas2K`), `4096×4096` (`Canvas4K`), `1024×1024` (soporte), `672×672` (porcelana), `420×96` (vistas previas Retina) |

---

## Impacto de VRAM 4K y rutas interactivas · Comparativa Antes / Después (Ola 1 → Ola 2)

| Escenario / Métrica | Antes (Ola 1 · cachés densas) | Después (Ola 2 · `8a81936`) | Cambio | Fuente verificada |
| --- | ---: | ---: | ---: | --- |
| **Cachés de nivel 4K en lienzo vacío** (`below` + `above`) | `1,342.18 MiB` | **`0 B`** | **−100 %** | `vram_and_perf` |
| **Lienzo 4K vacío (1 capa / 3 capas)** VRAM total | `~1,562 MiB` | **`220.12 MiB` / `220.68 MiB`** | **−85.9 %** | `vram_and_perf` |
| **Lienzo 4K de 3 capas pintado localizado** (cachés dispersas) | `1,342.18 MiB` | **`11.70 MiB`** (`8.89 MiB` pre-capilaridad) | **−99.1 %** | `vram_and_perf` (`35` below + `48` above tiles; `260.81 MiB` total) |
| **`avpp_load_4k`** VRAM residente (2 capas 4K pintadas) | `1,621.98 MiB` (`1,589.98 MiB`) | **`969.81 MiB`** | **−40.2 %** (`−652 MiB`) | `perf_bench` |
| **`dry_instantly_4k_full_wet`** pico VRAM (4096 tiles húmedos) | `1,621.98 MiB` (`1,589.98 MiB`) | **`1,089.81 MiB`** | **−32.8 %** (`−532 MiB`) | `perf_bench` |
| **`stroke_ingest_and_sim_2k_60f`** (60 fotogramas interactivos) | `246.47 ms` (`229.55 ms`) | **`54.36 ms`** (`58.37 ms` en validación) | **4.5× más rápido** (`0.91 ms/f`) | `perf_bench` |
| **`paint_4k_zoomed_out_30f`** (30 fotogramas 4K a `0.35×`) | `77.04 ms` (`85.83 ms`) | **`28.15 ms`** (`28.42 ms` en validación) | **2.7× más rápido** (`0.94 ms/f`) | `perf_bench` |
| **`avpp_save_4k`** / **`avpp_load_4k`** (tiempo total) | `111.14 ms` / `151.56 ms` | **`79.22 ms` / `117.41 ms`** | **−28.7 % / −22.5 %** | `perf_bench` |
| **`export_4k_png8_display_p3`** / **`png16`** | `195.29 ms` / `159.66 ms` | **`128.40 ms` / `126.37 ms`** | **−34.3 % / −20.9 %** | `perf_bench` |

> **Transparencia sobre las ráfagas de simulación física completa (`sim_and_composite_2k_30steps` y `dry_instantly_4k_full_wet`):** las mejoras de fidelidad física de la Ola 2 —*slab* de agua en **`f32` real** (`FluidWaterF32`), **difusión capilar en papel seco (Curtis et al. §4.3)**, **solver de presión RB-GS SOR**, **subpasos CFL independientes de la frecuencia**, **Saunderson inverso** y **opacidad escalada en $(K, S)$**— incrementan el coste computacional de los pases de simulación pura en modo sincronizado (`88.70 → 286.36 ms` en 30 pasos 2K y `1,319.37 → 2,433.42 ms` en secado instantáneo 4K 100 % húmedo). A cambio, las rutas interactivas de pintura (`stroke_ingest_and_sim_2k_60f` y `paint_4k_zoomed_out_30f`) bajan por debajo de **`1.0 ms/fotograma`** gracias al anillo asíncrono de deshacer, el despacho de *dabs* por caja delimitadora y el filtro GPU de *tiles* sucios con *indirect dispatch*, mientras la VRAM en 4K se reduce en **40 %–99 %** según la densidad de pintura.

---

## Resultados medidos · `perf_bench` (`HEAD 8a81936`, caché Metal caliente)

| Benchmark | Lienzo | Iters | Antes (Ola 1 · ms) | Después (`8a81936` · ms) | Media / iter (ms) | Salida / Memoria (`8a81936`) | Notas |
| --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `cpu_paper_synthesis_1024` | `1024×1024` | 3 | 52.48 | **55.60** | **18.53** | — | `ProceduralColdPressSupport::generate` (CPU paralelo) |
| `startup_2k_headless_cold` | `2048×2048` | 1 | 55.77 | **54.34** | **54.34** | `91.90 MiB` VRAM | Primer `WatercolorEngine::new_headless` en proceso (`1,443 ms` en compilación inicial sin caché Metal) |
| `startup_2k_headless_warm` | `2048×2048` | 1 | 36.98 | **41.87** | **41.87** | `91.90 MiB` VRAM | Caché Metal caliente en el mismo proceso |
| `stroke_ingest_and_sim_2k_60f` | `2048×2048` | 60 | 246.47 | **54.36** | **0.91** | `489` tiles · `473.11 MiB` VRAM | 4 bancos multibanco + anillo async de deshacer + filtro sucio GPU (`4.5×` más rápido) |
| `sim_and_composite_2k_30steps` | `2048×2048` | 30 | 88.70 | **286.36** | **9.55** | `113` tiles · `569.11 MiB` VRAM | `step_simulation_headless(30, 1/60)` + sync GPU (`f32` agua + Curtis §4.3 + RB-GS SOR) |
| `paint_4k_zoomed_out_30f` | `4096×4096` | 30 | 77.04 | **28.15** | **0.94** | `423` tiles · `383.08 MiB` VRAM | Zoom `0.35×` + *mipmaps* por rectángulo sucio + *indirect dispatch* (`2.7×` más rápido) |
| `dry_instantly_4k_full_wet` | `4096×4096` | 1 | 1,319.37 | **2,433.42** | **2,433.42** | `4096 → 0` tiles · `1,089.81 MiB` VRAM | 2 capas 4K 100 % húmedas + sync post-secado (**−532 MiB** VRAM vs `1,621.98 MiB`) |
| `avpp_save_4k` | `4096×4096` | 1 | 111.14 | **79.22** | **79.22** | `19.06 MiB` | 2 capas pintadas, ZIP *STORE* atómico (`sync_all` + dir) + LZ4 paralelo |
| `avpp_load_4k` | `4096×4096` | 1 | 151.56 | **117.41** | **117.41** | `19.06 MiB` · `969.81 MiB` VRAM | Carga transaccional + LZ4 acotado paralelo (**−652 MiB** VRAM vs `1,621.98 MiB`) |
| `export_4k_png8_display_p3` | `4096×4096` | 1 | 195.29 | **128.40** | **128.40** | `20.01 MiB` | PNG 8-bit Display P3 + ICC en *streaming* paralelo |
| `export_4k_png16_display_p3` | `4096×4096` | 1 | 159.66 | **126.37** | **126.37** | `76.08 MiB` | PNG 16-bit Display P3 + ICC en *streaming* paralelo |
| `export_4k_jpeg_srgb` | `4096×4096` | 1 | 112.80 | **118.79** | **118.79** | `2.26 MiB` | JPEG sRGB perceptual OKLCh (calidad 95) |

---

## Resultados medidos · `round2_bench` (`HEAD 8a81936`)

| Benchmark | Lienzo | Iters | Antes (Ola 1 · ms) | Después (`8a81936` · ms) | Media / iter (ms) | Salida / Memoria (`8a81936`) | Notas |
| --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `startup_4k_headless` | `4096×4096` | 1 | 51.87 | **58.49** | **58.49** | — | `WatercolorEngine::new_headless` (`Canvas4K`, cachés dispersas `0 B`) |
| `paper_warmth_slider_20x_4k` | `4096×4096` | 20 | 10.74 | **13.63** | **0.68** | — | Actualización in-place del uniforme de calidez + render |
| `support_swap_cold_3x_4k` | `4096×4096` | 3 | 57.86 | **80.33** | **26.78** | — | Primera síntesis + subida GPU + horneado único de ruido `256×256` |
| `support_swap_cached_4x_4k` | `4096×4096` | 4 | 0.67 | **0.81** | **0.20** | — | Cambio de soporte en caché GPU `(SupportKind, seed)` |
| `resize_surface_4x_4k` | `4096×4096` | 4 | 0.01 | **0.012** | **0.003** | — | `resize_surface` headless (sin realojamiento de `CAMetalLayer`) |
| `dry_media_graphite_60f_2k` | `2048×2048` | 60 | 28.21 | **24.16** | **0.40** | `0.66 MiB` undo RAM | Ruta rápida CoW de canal único (`Graphite`, **−14.4 %**) |
| `dry_media_undo_redo_2k` | `2048×2048` | 8 | 2.65 | **10.56** | **1.32** | `0.48 MiB` undo RAM | 4× `undo()` + 4× `redo()` transaccionales verificados (`decompress_tile_delta_checked`) |
| `brush_previews_18_retina` | `420×96` | 18 | 89.23 | **113.92** | **6.33** | `2.77 MiB` | 18 útiles `ToolKind::ALL` en un solo codificador con física `f32` completa |
| `mixing_tray_mix_and_render_20f` | `672×672` | 20 | 30.06 | **31.72** | **1.59** | `1.72 MiB` | Trazo sobre porcelana precalculada + `render_mixing_tray_rgba8` |
| `avpp_save_2k` | `2048×2048` | 1 | 16.06 | **19.17** | **19.17** | `4.65 MiB` | Guardado `.avpp` 2K atómico |
| `avpp_load_2k` | `2048×2048` | 1 | 13.01 | **12.94** | **12.94** | `4.65 MiB` | Carga `.avpp` 2K transaccional |
| `export_2k_png8_display_p3` | `2048×2048` | 1 | 26.00 | **30.97** | **30.97** | `5.94 MiB` | Exportación 2K PNG 8-bit Display P3 + ICC |

---

## Notas metodológicas e interpretación

1. **Comparación con cifras históricas de `CHANGELOG.md`:** las cifras de las Rondas 1 y 2 históricas en `CHANGELOG.md` provenían de arneses locales previos al versionado de `perf_bench.rs` y `round2_bench.rs`. Todas las comparativas de este documento se ejecutan con los binarios versionados y deterministas del repositorio sobre el mismo Apple M4 Pro.
2. **Arquitectura VRAM dispersa en 4K:** la migración de `below_cache_RT` y `above_cache_RT` a atlas dispersos por *tile* más búfer auxiliar compacto `RG16F` y paginación LRU/LZ4 de capas inactivas (`512 MiB` de presupuesto suave para capas inactivas, techo total consciente de memoria de `3 GiB`) elimina el suelo fijo de `1,34 GiB` y hace viable el trabajo 4K multicapa incluso en equipos Apple Silicon de 8 GB de memoria unificada.
3. **Diferencia entre envío y sincronización GPU:** `tick_and_render` en modo headless no espera un *drawable* de `CAMetalLayer`; operaciones como `step_simulation_headless`, `dry_instantly`, `save_avpp`, `load_avpp`, `export_image`, `render_brush_preview_rgba8` y `render_mixing_tray_rgba8` sí sincronizan por completo con la GPU e incluyen lectura y E/S a disco temporal. Además, `GpuPassTimings` ofrece perfilado GPU nativo por pase cuando el dispositivo habilita `wgpu::Features::TIMESTAMP_QUERY`.
4. **Seguimiento en CI:** el job `benchmarks` de GitHub Actions ejecuta ambos binarios en modo no bloqueante (`continue-on-error: true`) sobre `macos-15` y publica `perf_bench.json` y `round2_bench.json` como artefactos descargables durante 30 días.

---

## Coste interactivo de un pliego 4K totalmente húmedo (`sim_4k_full_wet_120f`)

Añadido el 2026-12-11 tras corregir la degradación a 30 Hz (`plan_sim_steps`). Mide 120 fotogramas reales a cadencia de pantalla de 60 Hz, cada uno sincronizado con la GPU, sobre un 4K con todos los *tiles* húmedos (cadencia de simulación degradada a 30 Hz).

| Variante | Media / fotograma | p50 | p95 |
| --- | ---: | ---: | ---: |
| Antes (2 subpasos CFL por paso a 30 Hz) | 64,8 / 91,4 ms | 60,0 / 86,1 ms | 189,7 / 226,6 ms |
| Después (1 subpaso por paso, sin deuda) | 52,1 / 18,2 ms | 77,0 / 34,8 ms | 120,7 / 37,4 ms |

> **Advertencia de medición:** las dos parejas A/B se tomaron con la máquina cargada (*load average* entre 8 y 13), y la segunda pasada de «después» coincidió con una ventana más tranquila (`sim_and_composite_2k_30steps` volvió a `9,38 ms`, su valor de referencia). La dirección es consistente en ambas parejas, sobre todo en p95, pero las cifras absolutas deben repetirse en un equipo en reposo.

---

## Línea base limpia post-Ciclos 1–3 y canal de reserva (`12cb06a`, 2026-12-13)

Medición en reposo sobre el mismo Apple M4 Pro (24 GB, macOS `aarch64`, `rustc 1.100.1`, `cargo run --release --locked -p engine-gpu --example perf_bench`) tras integrar el fluido de enmascarar ([ADR-0009](./adr/0009-masking-fluid-reserve-channel.md)), la exportación `.ora` ([ADR-0008](./adr/0008-layered-openraster-export-in-context-layer-filters.md)), la calibración real del relieve de los 4 soportes (`BL-017`) y las correcciones de integridad/FFI/física de los Ciclos 1–3 (`docs/agentes/ESTADO.md`):

| Benchmark | Lienzo | Iters | Total (ms) | Media / iter (ms) | Salida / Memoria | Notas |
| --- | --- | ---: | ---: | ---: | --- | --- |
| `cpu_paper_synthesis_1024` | `1024×1024` | 3 | 58.81 | **19.60** | — | `ProceduralColdPressSupport::generate` (CPU paralelo) |
| `startup_2k_headless_cold` | `2048×2048` | 1 | 1,480.06 | **1,480.06** | `91.90 MiB` VRAM | Primer arranque (compilación inicial Metal) |
| `startup_2k_headless_warm` | `2048×2048` | 1 | 71.43 | **71.43** | `91.90 MiB` VRAM | Caché Metal caliente |
| `stroke_ingest_and_sim_2k_60f` | `2048×2048` | 60 | 227.91 | **3.80** | `483` tiles · `647.72 MiB` VRAM | 4 bancos + *tracking* `wet_pigment_tiles` + canal de máscara en shaders |
| `sim_and_composite_2k_30steps` | `2048×2048` | 30 | 363.52 | **12.12** | `198` tiles · `679.72 MiB` VRAM | Objetivo prioritario `BL-001a` / `BL-001b` (`< 8,3 ms`/paso) |
| `paint_4k_zoomed_out_30f` | `4096×4096` | 30 | 34.23 | **1.14** | `423` tiles · `383.08 MiB` VRAM | Zoom `0.35×` + *mipmaps* incrementales |
| `sim_4k_full_wet_120f` | `4096×4096` | 120 | 3,621.39 | **30.18** | `4096` tiles · `1,409.81 MiB` VRAM | 60 Hz pantalla / 30 Hz sim · **`p50 47.83 ms`, `p95 67.91 ms`** (sync) |
| `dry_instantly_4k_full_wet` | `4096×4096` | 1 | 3,217.50 | **3,217.50** | `4096 → 0` tiles · `1,089.81 MiB` VRAM | Objetivo prioritario `BL-020` (capturas CoW paralelas in-place) |
| `avpp_save_4k` | `4096×4096` | 1 | 122.21 | **122.21** | `20.31 MiB` | `.avpp` v2 atómico + LZ4 paralelo |
| `avpp_load_4k` | `4096×4096` | 1 | 331.10 | **331.10** | `20.31 MiB` · `969.81 MiB` VRAM | Objetivo prioritario `BL-020` (evitar doble pico VRAM en capas inactivas) |
| `export_4k_png8_display_p3` | `4096×4096` | 1 | 114.17 | **114.17** | `19.24 MiB` | PNG 8-bit Display P3 + ICC paralelo |
| `export_4k_png16_display_p3` | `4096×4096` | 1 | 167.01 | **167.01** | `73.93 MiB` | PNG 16-bit Display P3 + ICC paralelo |
| `export_4k_jpeg_srgb` | `4096×4096` | 1 | 123.19 | **123.19** | `2.13 MiB` | JPEG sRGB perceptual OKLCh (calidad 95) |

> **Lectura histórica (`12cb06a`, 2026-12-13):** estos tres frentes (`BL-001a`, `BL-001b`, `BL-020`) junto con `BL-021`, `BL-019` y la ronda de pulido ya fueron ejecutados y superados; consulta las mediciones actuales verificadas justo debajo.

---

## Medición actual verificada · Olas 1–2, `BL-019`, `BL-021` y ronda de pulido (`c6abbf1`, 2026-12-19)

Medición limpia en reposo sobre **Apple M4 Pro** (24 GB, macOS `aarch64`, perfil `--release`) con `cargo run --release --locked -p engine-gpu --example perf_bench` y `round2_bench`:

### Comparativa `perf_bench`: Ciclo 3 (`12cb06a`) → Estado actual (`c6abbf1`)

| Benchmark | Lienzo | Iters | Antes (`12cb06a` · ms) | Actual (`c6abbf1` · ms) | Media / iter (ms) | Salida / Memoria (`c6abbf1`) | Variación |
| --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `cpu_paper_synthesis_1024` | `1024×1024` | 3 | 58,81 | **50,58** | **16,86** | — | −14,0 % |
| `startup_2k_headless_cold` | `2048×2048` | 1 | 1.480,06 | **656,21** | **656,21** | `47,12 MiB` VRAM | −55,7 % · −48,7 % VRAM |
| `startup_2k_headless_warm` | `2048×2048` | 1 | 71,43 | **43,88** | **43,88** | `47,12 MiB` VRAM | −38,6 % · −48,7 % VRAM |
| `stroke_ingest_and_sim_2k_60f` | `2048×2048` | 60 | 227,91 | **51,37** | **0,86** | `335` tiles · `378,26 MiB` VRAM | **4,4× más rápido** |
| `sim_and_composite_2k_30steps` | `2048×2048` | 30 | 363,52 | **140,56** | **4,69** | `219` tiles · `378,26 MiB` VRAM | **2,6× más rápido** (`< 8,3 ms`) |
| `paint_4k_zoomed_out_30f` | `4096×4096` | 30 | 34,23 | **24,15** | **0,81** | `256` tiles · `322,81 MiB` VRAM | **−29,4 %** |
| `sim_4k_full_wet_120f` | `4096×4096` | 120 | 3.621,39 | **1.260,43** | **10,50** | `4096` tiles · `829,74 MiB` VRAM | **2,9× más rápido** (`p50 20,58 / p95 21,86 ms`) |
| `dry_instantly_4k_full_wet` | `4096×4096` | 1 | 3.217,50 | **958,75** | **958,75** | `4096 → 0` tiles · `381,74 MiB` VRAM | **3,4× más rápido** · −65,0 % VRAM |
| `avpp_save_4k` | `4096×4096` | 1 | 122,21 | **30,46** | **30,46** | `19,06 MiB` | **4,0× más rápido** |
| `avpp_load_4k` | `4096×4096` | 1 | 331,10 | **42,05** | **42,05** | `19,06 MiB` · `329,74 MiB` VRAM | **7,9× más rápido** · −66,0 % VRAM |
| `export_4k_png8_display_p3` | `4096×4096` | 1 | 114,17 | **64,52** | **64,52** | `19,27 MiB` | **−43,5 %** |
| `export_4k_png16_display_p3` | `4096×4096` | 1 | 167,01 | **123,76** | **123,76** | `73,93 MiB` | **−25,9 %** |
| `export_4k_jpeg_srgb` | `4096×4096` | 1 | 123,19 | **112,07** | **112,07** | `2,14 MiB` | **−9,0 %** |
| `export_4k_openraster_3layers` *(BL-021)* | `4096×4096` | 1 | — | **674,75** | **674,75** | `158,65 MiB` | 3 capas 4K en $O(N)$ (`0` px recortados) |
| `export_timelapse_frames_12f` *(BL-021)* | `4096×4096` | 12 | — | **295,77** | **24,65** | `65,46 MiB` (12 PNG `1920²`) | Sin `fsync` por fotograma |

### Desglose real de pases GPU (`GpuPassTimings` vía `TIMESTAMP_QUERY`, promedio de 6 muestras)

| Escenario | `fluid_half` | `fluid_full` | `pigment` | `filter_dirty` | `composite` | `total_gpu_ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `sim_and_composite_2k_30steps` (`2048×2048`, `219` tiles) | `0,290 ms` | `0,393 ms` | `0,741 ms` | `0,092 ms` | `0,490 ms` | **`2,006 ms`** |
| `sim_4k_full_wet_120f` (`4096×4096`, `4096` tiles, `30 Hz`) | `5,428 ms` | `8,413 ms` | `0,858 ms` | `0,760 ms` | `4,197 ms` | **`19,656 ms`** |

### Medición `round2_bench` (`c6abbf1`, 2026-12-19)

| Benchmark | Lienzo | Iters | Total (ms) | Media / iter (ms) | Salida / Memoria | Notas |
| --- | --- | ---: | ---: | ---: | --- | --- |
| `startup_4k_headless` | `4096×4096` | 1 | **64,02** | **64,02** | — | `WatercolorEngine::new_headless` (`Canvas4K`) |
| `paper_warmth_slider_20x_4k` | `4096×4096` | 20 | **12,32** | **0,62** | — | Actualización in-place + render |
| `support_swap_cold_3x_4k` | `4096×4096` | 3 | **72,62** | **24,21** | — | Primera síntesis + subida GPU |
| `support_swap_cached_4x_4k` | `4096×4096` | 4 | **0,63** | **0,16** | — | Cambio de soporte en caché GPU |
| `resize_surface_4x_4k` | `4096×4096` | 4 | **0,000** | **0,000** | — | `resize_surface` headless |
| `dry_media_graphite_60f_2k` | `2048×2048` | 60 | **21,54** | **0,36** | `0,66 MiB` undo RAM | Ruta rápida CoW `Graphite` |
| `dry_media_undo_redo_2k` | `2048×2048` | 8 | **8,32** | **1,04** | `0,49 MiB` undo RAM | 4× `undo()` + 4× `redo()` |
| `brush_previews_20_retina` | `420×96` | 20 | **114,89** | **5,74** | `3,08 MiB` | Todos los **20** útiles `ToolKind::ALL` |
| `mixing_tray_mix_and_render_20f` | `672×672` | 20 | **14,81** | **0,74** | `1,72 MiB` | Porcelana `672×672` (`2,1×` más rápido) |
| `avpp_save_2k` | `2048×2048` | 1 | **17,50** | **17,50** | `4,48 MiB` | Guardado `.avpp` 2K atómico |
| `avpp_load_2k` | `2048×2048` | 1 | **11,79** | **11,79** | `4,48 MiB` | Carga `.avpp` 2K paralela |
| `export_2k_png8_display_p3` | `2048×2048` | 1 | **26,18** | **26,18** | `5,75 MiB` | PNG 8-bit Display P3 + ICC |
