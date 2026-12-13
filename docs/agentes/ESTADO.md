# Estado del Swarm · AVeryPersonalPainter

> Bitácora viva del swarm autónomo de mejora continua de **AVeryPersonalPainter**.
> Tras una compactación o reinicio, retomar exactamente desde el último ciclo registrado aquí y desde [`BACKLOG.md`](./BACKLOG.md).

---

## Estado general

- **Estado del loop:** **FINALIZADO LIMPIAMENTE POR SOLICITUD DEL USUARIO** (2026-12-13 tras cerrar íntegramente los Ciclos 0, 1, 2 y 3 con la puerta 100 % verde).
- **Rama de integración local:** `feat/v1-studio-mvp` (`57+` commits por delante de `origin/feat/v1-studio-mvp`; `main` local/remoto intacto en `3ffbc8d`).
- **Último HEAD de código verificado con la puerta completa:** `12cb06a` (cierre de Ciclo 3 · **236 pruebas Rust + 96 pruebas Swift = 332 pruebas en verde**, 0 fallos, 0 avisos `clippy -D warnings`, 0 deriva en `avpp_engine.h`, 734 claves `es`/`en` sincronizadas, `verify-licenses.sh` online PASS).
- **Política:** trabajo 100 % local (sin `git push` ni releases sin confirmación explícita), historial preservado con merges `--no-ff`, cero ramas de workers sin integrar.

---

## Resumen acumulado (Ciclos 0–3)

| Métrica | Línea base Ciclo 0 (`8e37784`) | Cierre Ciclo 3 (`12cb06a`) | Variación |
|---|---|---|---|
| Pruebas Rust (`cargo test --locked --workspace`) | `211` (24 binarios) | **`236`** (27 binarios) | **`+25`** (0 fallos, 0 ignoradas) |
| Pruebas Swift (`swift test` CLT `-plugin-path`) | `77` (11 suites) | **`96`** (14 suites) | **`+19`** (0 fallos, 0 flakes) |
| **Total pruebas automatizadas** | `288` | **`332`** | **`+44`** |
| Claves localizadas `Localizable.xcstrings` (`es`/`en`) | `722` | **`734`** | `+12` (paridad 100 %) |
| Funciones C ABI `extern "C"` | `76` | **`77`** (`+engine_get_custom_pigment`) | 0 deriva `avpp_engine.h` |
| Hallazgos P0 abiertos | `1` | **`0`** | **−1 (100 % cerrados)** |
| Hallazgos P1 en Niveles 1, 2 y 3 abiertos | `11` | **`0`** | **−11 (100 % cerrados)** |
| Hallazgos P1 restantes (Niveles 4 y 5) | `4` | **`4`** (`BL-001a`, `BL-001b`, `BL-020`, `BL-022`) | Listos para Ciclo 4 |
| Ítems totales cerrados / abiertos | `0` / `24` (+`BL-025`) | **`13` cerrados / `12` abiertos** | 12/12 ramas integradas en verde |

---

## Línea base `perf_bench` medida en reposo al cierre del Ciclo 3 (`12cb06a`, Apple M4 Pro)

Medición limpia ejecutada en solitario (`cargo run --release --locked -p engine-gpu --example perf_bench`, registrada también en [`docs/perf.md`](../perf.md)) para servir de «antes» reproducible del Ciclo 4 (`BL-001a` y `BL-020`):

- `stroke_ingest_and_sim_2k_60f`: `227,91 ms` (`3,80 ms/f`, `483` tiles, `647,72 MiB` VRAM)
- `sim_and_composite_2k_30steps`: **`363,52 ms` (`12,12 ms/paso`**, `198` tiles, `679,72 MiB` VRAM — objetivo `< 8,3 ms/paso` en `BL-001a`)
- `paint_4k_zoomed_out_30f`: `34,23 ms` (`1,14 ms/f`, `423` tiles, `383,08 MiB` VRAM)
- `sim_4k_full_wet_120f`: **`3.621,39 ms` (`30,18 ms/f`**, `p50 47,83 ms`, `p95 67,91 ms`, `4096` tiles, `1.409,81 MiB` VRAM)
- `dry_instantly_4k_full_wet`: **`3.217,50 ms`** (`4096 → 0` tiles, `1.089,81 MiB` VRAM — objetivo `BL-020`)
- `avpp_save_4k` / `avpp_load_4k`: `122,21 ms` / **`331,10 ms`** (`20,31 MiB`, `969,81 MiB` VRAM — objetivo `BL-020`)
- `export_4k_png8_display_p3` / `png16` / `jpeg_srgb`: `114,17 ms` / `167,01 ms` / `123,19 ms`

---

## Puerta de integración verificada (`CONTRIBUTING.md §3` + CI)

1. `cargo fmt --check`
2. `cargo clippy --locked --workspace --all-targets -- -D warnings`
3. `cbindgen --config crates/engine-ffi/cbindgen.toml --crate engine-ffi --output apps/macos/Sources/CAvppEngine/include/avpp_engine.h && git diff --exit-code apps/macos/Sources/CAvppEngine/include/avpp_engine.h`
4. `python3 scripts/sync-localization.py --check`
5. `cargo test --locked --workspace`
6. `./scripts/verify-licenses.sh`
7. `cargo build --release --locked -p engine-ffi`
8. `AVPP_RUST_PROFILE=release swift build --package-path apps/macos`
9. `bash -n scripts/build-rust.sh scripts/package-macos.sh scripts/verify-licenses.sh`
10. `AVPP_RUST_PROFILE=release swift test --package-path apps/macos -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`

---

## NECESITA AL USUARIO

- **Rama `main` vs `feat/v1-studio-mvp` y `git push`:** la rama `main` apunta a `3ffbc8d` (solo ADRs iniciales) y `feat/v1-studio-mvp` está localmente por delante de `origin/feat/v1-studio-mvp`. Confirmar si deseas publicar a GitHub (`git push origin feat/v1-studio-mvp` y/o fusionar en `main`).
- **«Actualiza la web»:** no existe ninguna carpeta/archivo web ni URL `homepageUrl` dentro del repositorio de `AVeryPersonalPainter`; aclarar si se refiere a subir a GitHub (`git push`) o a actualizar un sitio externo.
- **Quick Look en Finder instalado:** `AUDITORIA-2026-12-11.md` §0.1 nota que la verificación final de `AvppThumbnail.appex` en Finder con la app instalada/firmada queda para el usuario.

---

## Historial de ciclos

### Ciclo 0 · Línea base y Descubrimiento en 6 ángulos (CERRADO · 2026-12-12)

- **Línea base (`8e37784`):** VERDE (`211` Rust + `77` Swift = `288`). Sembrados 24 ítems priorizados (`27e5682`) tras descubrimiento paralelo (`calidad` #7, `ffi-macos` #8, `gpu` #10, `motor` #11).
- **SIGUIENTE CICLO:** Ciclo 1 (Nivel 1 · Integridad de datos).

### Ciclo 1 · Integridad de datos P0/P1 (CERRADO · 2026-12-12)

- **Integrados (4/4 verde):** `BL-009` (`a8f4039`), `BL-012` (`478cbb8`), `BL-008` (`344e620`), `BL-007` P0 (`eb5756c`).
- **Métricas:** `211 → 220` Rust, `77 → 82` Swift (`288 → 302`); `1 → 0` P0. Detectado flake de `StudioModelTests:1335` (`BL-025`).
- **SIGUIENTE CICLO:** Ciclo 2 (`BL-010`, `BL-014`, `BL-017`, `BL-013` + `BL-025`).

### Ciclo 2 · Integridad de trazo/CI, frontera FFI *time-lapse* y fidelidad de soportes (CERRADO · 2026-12-12)

- **Integrados (4/4 ramas, 5 ítems verde):** `BL-013` + `BL-025` (`4729865`), `BL-017` (`e8958d6`), `BL-014` (`72e8164`), `BL-010` (`3a5eec3`).
- **Métricas:** `220 → 228` Rust, `82 → 92` Swift (`302 → 320`); `722 → 732` claves `.xcstrings`; `0` flakes.
- **SIGUIENTE CICLO:** Ciclo 3 (cierre de los últimos 4 P1 de Niveles 1, 2 y 3).

### Ciclo 3 · Aislamiento de exportaciones, FFI completo y Saunderson NNLS (CERRADO · 2026-12-13)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`3a5eec3` / `ddd4bd5`).
- **Qué se integró (4/4 ramas aprobadas por `verificador` y re-validadas con la puerta completa una a una en `feat/v1-studio-mvp`):**
  1. **`BL-011` (P1 · Nivel 1 · `gpu`, merge `b0b859b`):** guarda RAII `StudioPaperGuard` en `render.rs`/`document_io.rs`/`timelapse.rs` aislando `RenderMode::MoistureMap` de PNG/JPEG, `.ora`, `preview.png` de `.avpp` y *time-lapse*, con restauración automática incluso en `Err` (`+3` tests GPU en `moisture_map_export_isolation.rs`).
  2. **`BL-016` (P1 · Nivel 2 · `calidad`, merge `acb156b`):** cobertura FFI transversal completa de `engine_export_timelapse_frames` y `AvppTimelapseResultC` en las 4 suites de seguridad ABI de `crates/engine-ffi/src/tests.rs` + `WatercolorEngine::set_undo_budget_bytes` (cruce autorizado #51 en `undo_apply.rs`) para probar `starts_mid_history == 1` y aislamiento de máscara ADR-0009 (`+2` tests Rust FFI).
  3. **`BL-018` (P1 · Nivel 3 · `motor`, merge `f67ba7f`):** `engine_core::saunderson_inverse` público y reutilizado como fuente única de verdad en `nnls.rs`, `sampling.rs` y `compositor.rs` (cruce autorizado #55 eliminando duplicados); los 14 pigmentos de fábrica + 4 mezclas binarias pasaron de 20 fallos / ΔE hasta `4,69` / 7 fallbacks falsos a `ΔE = 0,0000–0,0003` con `PW6 = 0,000` (`+2` tests Rust).
  4. **`BL-015` (P1 · Nivel 1+2 · `ffi-macos`, merge `12cb06a`):** getter FFI `engine_get_custom_pigment` / `AvppCustomPigmentMetaC` (slots `14..15`, getter read-only en `engine-gpu/src/lib.rs`, `avpp_engine.h` sin deriva), sincronización en carga `.avpp`/nuevo documento/recreación GPU, propagación real de errores en muestreo físico y `dryInstantly` bajo préstamo E/S, y eliminación del último `CGColor(...)!` en `ReferenceImageModel.swift` (`+1` test Rust FFI, `+4` tests Swift, `734` claves `es`/`en`).
- **Qué se rechazó y por qué:** ninguna rama rechazada; dos consultas de cruce mínimo de territorio (`calidad` #50 para `set_undo_budget_bytes` y `motor` #53 para retirar helpers `saunderson_inverse_*` duplicados en `compositor.rs`) aprobadas sin colisiones (#51 y #55).
- **Métricas que cambiaron:**
  - Pruebas Rust: `228 → 236` (`+8`, 27 binarios, 0 fallos, 0 ignoradas).
  - Pruebas Swift: `92 → 96` (`+4`, 14 suites, 0 fallos).
  - Total automatizado: `320 → 332` (`+12` en Ciclo 3; `+44` desde Ciclo 0).
  - Claves `Localizable.xcstrings`: `732 → 734`.
  - Pendientes P0/P1 en Niveles 1, 2 y 3: **`0`**.
  - Línea base limpia `perf_bench` capturada en `12cb06a` (`sim_and_composite_2k_30steps = 12,12 ms/paso`, `dry_instantly_4k_full_wet = 3.217,5 ms`).
- **SIGUIENTE CICLO (en pausa — detenido por el usuario):** cuando se retome el swarm, iniciar el **Ciclo 4** directamente sobre **Nivel 4 Rendimiento GPU** (`BL-001a` → `motor`, `BL-020` → `gpu`) y **Nivel 5 Accesibilidad/Cobertura** (`BL-022` → `ffi-macos`, `BL-023` → `calidad`), seguidos en Ciclo 5 por `BL-001b` (`TIMESTAMP_QUERY` por pase), `BL-002a`/`BL-002b` (`clippy::unwrap_used` + sanitización `NaN`) y `BL-019` (`step_index`/`evap_edge`).
