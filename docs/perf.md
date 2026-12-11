# Rendimiento y benchmarks reproducibles (`docs/perf.md`)

Este documento establece la metodología reproducible para medir el rendimiento del motor **Rust + `wgpu` (Metal)** mediante dos binarios versionados en `crates/engine-gpu/examples/`:

- [`crates/engine-gpu/examples/perf_bench.rs`](../crates/engine-gpu/examples/perf_bench.rs): tubería central (*síntesis de papel*, arranque 2K, ingesta de trazo + simulación 2K, 30 pasos de simulación + composición, pintura 4K alejada con *mipmaps* incrementales, secado instantáneo 4K 100 % húmedo, `.avpp` 4K guardar/abrir y exportaciones 4K PNG 8/16-bit Display P3 y JPEG sRGB).
- [`crates/engine-gpu/examples/round2_bench.rs`](../crates/engine-gpu/examples/round2_bench.rs): interacciones y ergonomía (arranque 4K, calidez del papel 20× in-place, cambio de soporte en frío vs caché, redimensión headless 4K, ruta rápida CoW de medios secos 60 f + deshacer/rehacer, 18 tarjetas Retina `420×96`, mesa de mezcla de porcelana `672×672` y línea base 2K `.avpp`/PNG).

Ambos ejemplos imprimen una tabla legible para humanos y un informe **JSON estructurado**, y aceptan `--json-out <RUTA>` y `--json-only` para seguimiento automatizado en CI (job no bloqueante `benchmarks` en [`.github/workflows/ci.yml`](../.github/workflows/ci.yml)).

---

## Comandos exactos de reproducción

```bash
# Benchmark principal (2K + 4K: trazo, simulación, composición, dry_instantly, .avpp y exportación)
cargo run --release --locked -p engine-gpu --example perf_bench

# Benchmark interactivo Ronda 2 (calidez, caché de soporte, medios secos, 18 vistas previas, porcelana)
cargo run --release --locked -p engine-gpu --example round2_bench

# Guardar informes JSON para comparación entre commits
cargo run --release --locked -p engine-gpu --example perf_bench -- --json-out dist/benchmarks/perf_bench.json
cargo run --release --locked -p engine-gpu --example round2_bench -- --json-out dist/benchmarks/round2_bench.json
```

---

## Entorno de referencia (medición real)

| Parámetro | Valor |
| --- | --- |
| **Fecha de medición** | `2026-12-11` |
| **Versión del paquete** | `0.2.0-beta.1` (perfil `[profile.release]`: `opt-level = 3`, `lto = "fat"`, `codegen-units = 1`) |
| **Hardware** | **Apple M4 Pro, 24 GB** de memoria unificada (`12` CPUs lógicas, GPU Apple Silicon vía Metal) |
| **Sistema operativo** | macOS `27.3` (Build `26C5056a`, `aarch64`) |
| **Toolchain Rust** | `rustc 1.100.1` (`20ddd0171 2026-11-25`) |
| **Tamaños de lienzo medidos** | `2048×2048` (`Canvas2K`), `4096×4096` (`Canvas4K`), `1024×1024` (soporte), `672×672` (porcelana), `420×96` (vistas previas Retina) |

---

## Resultados medidos · `perf_bench`

| Benchmark | Lienzo | Iteraciones | Total (ms) | Media / iter (ms) | Salida / Memoria | Notas |
| --- | --- | ---: | ---: | ---: | --- | --- |
| `cpu_paper_synthesis_1024` | `1024×1024` | 3 | 52.48 | **17.49** | — | `ProceduralColdPressSupport::generate` (CPU paralelo) |
| `startup_2k_headless_cold` | `2048×2048` | 1 | 55.77 | **55.77** | `91.52 MiB` VRAM | Primer `WatercolorEngine::new_headless` en proceso |
| `startup_2k_headless_warm` | `2048×2048` | 1 | 36.98 | **36.98** | `91.52 MiB` VRAM | Caché Metal caliente en el mismo proceso |
| `stroke_ingest_and_sim_2k_60f` | `2048×2048` | 60 | 246.47 | **4.11** | `343` tiles · `323.52 MiB` VRAM | 4 bancos multibanco + `tick_and_render(1/60s)` |
| `sim_and_composite_2k_30steps` | `2048×2048` | 30 | 88.70 | **2.96** | `271` tiles · `323.52 MiB` VRAM | `step_simulation_headless(30, 1/60)` + sync GPU |
| `paint_4k_zoomed_out_30f` | `4096×4096` | 30 | 77.04 | **2.57** | `272` tiles · `339.70 MiB` VRAM | Zoom `0.35×` + *mipmaps* por rectángulo sucio |
| `dry_instantly_4k_full_wet` | `4096×4096` | 1 | 1319.37 | **1319.37** | `4096 → 0` tiles · `1621.98 MiB` VRAM | 2 capas, pliego 4K 100 % húmedo + sync post-secado |
| `avpp_save_4k` | `4096×4096` | 1 | 111.14 | **111.14** | `18.80 MiB` | 2 capas pintadas, ZIP *STORE* atómico + LZ4 paralelo |
| `avpp_load_4k` | `4096×4096` | 1 | 151.56 | **151.56** | `18.80 MiB` · `1621.98 MiB` VRAM | Decodificación LZ4 paralela + subida *mapped* |
| `export_4k_png8_display_p3` | `4096×4096` | 1 | 195.29 | **195.29** | `19.98 MiB` | PNG 8-bit Display P3 + ICC en *streaming* paralelo |
| `export_4k_png16_display_p3` | `4096×4096` | 1 | 159.66 | **159.66** | `75.71 MiB` | PNG 16-bit Display P3 + ICC en *streaming* paralelo |
| `export_4k_jpeg_srgb` | `4096×4096` | 1 | 112.80 | **112.80** | `2.25 MiB` | JPEG sRGB perceptual OKLCh (calidad 95) |

---

## Resultados medidos · `round2_bench`

| Benchmark | Lienzo | Iteraciones | Total (ms) | Media / iter (ms) | Salida / Memoria | Notas |
| --- | --- | ---: | ---: | ---: | --- | --- |
| `startup_4k_headless` | `4096×4096` | 1 | 51.87 | **51.87** | — | `WatercolorEngine::new_headless` (`Canvas4K`) |
| `paper_warmth_slider_20x_4k` | `4096×4096` | 20 | 10.74 | **0.54** | — | Actualización in-place del uniforme de calidez + render |
| `support_swap_cold_3x_4k` | `4096×4096` | 3 | 57.86 | **19.29** | — | Primera síntesis + subida GPU (*Rough*, *HotPress*, *WarmCream*) |
| `support_swap_cached_4x_4k` | `4096×4096` | 4 | 0.67 | **0.17** | — | Cambio de soporte en caché GPU `(SupportKind, seed)` |
| `resize_surface_4x_4k` | `4096×4096` | 4 | 0.01 | **0.003** | — | `resize_surface` headless (sin realojamiento de `CAMetalLayer`) |
| `dry_media_graphite_60f_2k` | `2048×2048` | 60 | 28.21 | **0.47** | `0.48 MiB` undo RAM | Ruta rápida CoW de canal único (`Graphite`) |
| `dry_media_undo_redo_2k` | `2048×2048` | 8 | 2.65 | **0.33** | `0.48 MiB` undo RAM | 4× `undo()` + 4× `redo()` + composición |
| `brush_previews_18_retina` | `420×96` | 18 | 89.23 | **4.96** | `2.77 MiB` | 18 útiles `ToolKind::ALL` en un solo codificador |
| `mixing_tray_mix_and_render_20f` | `672×672` | 20 | 30.06 | **1.50** | `1.72 MiB` | Trazo sobre porcelana precalculada + `render_mixing_tray_rgba8` |
| `avpp_save_2k` | `2048×2048` | 1 | 16.06 | **16.06** | `4.76 MiB` | Guardado `.avpp` 2K |
| `avpp_load_2k` | `2048×2048` | 1 | 13.01 | **13.01** | `4.76 MiB` | Carga `.avpp` 2K |
| `export_2k_png8_display_p3` | `2048×2048` | 1 | 26.00 | **26.00** | `5.98 MiB` | Exportación 2K PNG 8-bit Display P3 + ICC |

---

## Notas metodológicas e interpretación

1. **Comparación con cifras históricas de `CHANGELOG.md`:** las cifras publicadas originalmente en `CHANGELOG.md` provenían de arneses locales no versionados con escenas de prueba distintas (por ejemplo, una única capa parcialmente húmeda). Los números de este documento corresponden exactamente al código versionado de `perf_bench.rs` y `round2_bench.rs` y deben utilizarse como línea base reproducible a partir de ahora.
2. **VRAM en 4K (`1621.98 MiB`):** refleja tanto los *tiles* activos/secos de 2 capas en `4096×4096` como las cachés de nivel densas actuales (`below_cache_RT` y `above_cache_RT`, ~1,34 GiB en 4K). Reducir este suelo fijo mediante cachés dispersas y paginación LRU/LZ4 es una prioridad de Fase 2 ([`docs/DIAGNOSTICO-MEJORAS.md`](./DIAGNOSTICO-MEJORAS.md) §3.4).
3. **Diferencia entre envío y sincronización GPU:** `tick_and_render` en modo headless no espera un *drawable* de `CAMetalLayer`; operaciones como `step_simulation_headless`, `dry_instantly`, `save_avpp`, `load_avpp`, `export_image`, `render_brush_preview_rgba8` y `render_mixing_tray_rgba8` sí sincronizan por completo con la GPU e incluyen lectura y E/S a disco temporal.
4. **Seguimiento en CI:** el job `benchmarks` de GitHub Actions ejecuta ambos binarios en modo no bloqueante (`continue-on-error: true`) sobre `macos-15` y publica `perf_bench.json` y `round2_bench.json` como artefactos descargables durante 30 días.
