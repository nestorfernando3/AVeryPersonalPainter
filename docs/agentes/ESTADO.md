# Estado del Swarm · AVeryPersonalPainter

> Bitácora viva del swarm autónomo de mejora continua de **AVeryPersonalPainter**.
> Tras una compactación o reinicio, retomar exactamente desde el último ciclo registrado aquí y desde [`BACKLOG.md`](./BACKLOG.md).

---

## Contexto del repositorio

- **Rama de integración local:** `feat/v1-studio-mvp` (rama activa con todo el código, auditorías y ADRs 0001–0009; `main` local/remoto está en `3ffbc8d`, previo al código).
- **Último HEAD verde verificado:** `3a5eec3` (cierre de Ciclo 2 · 228 tests Rust + 92 tests Swift en verde).
- **Política:** trabajo 100 % local (cero `git push`, cero releases, cero red/telemetría), historial lineal/de fusiones sin reescrituras, puerta verde obligatoria tras cada integración.

---

## Roster activo

| Worker | Workspace | Territorio asignado | Asignación actual (Ciclo 3) |
|---|---|---|---|
| `gpu` | `share` (`swarm-gpu-4c8ff8bd`) | `crates/engine-gpu` | **`BL-011` (P1 · Nivel 1):** Aislar `RenderMode::MoistureMap` fuera de exportaciones PNG/JPEG/`.ora`, *time-lapse* y `preview.png` de `.avpp` |
| `ffi-macos` | `share` (`swarm-ffi-macos-f56cb324`) | `crates/engine-ffi`, `apps/macos` | **`BL-015` (P1 · Nivel 1/2):** Exponer lectura FFI de slots personalizados `14..15`, sincronizar `customPigments`, propagar error en muestreo/secado con motor cedido y eliminar `CGColor(...)!` (cruce mínimo: getter read-only en `crates/engine-gpu/src/lib.rs`) |
| `calidad` | `share` (`swarm-calidad-d9bd6d67`) | pruebas, `fuzz/`, benchmarks, CI, `scripts/` | **`BL-016` (P1 · Nivel 2):** Cobertura FFI transversal completa de `engine_export_timelapse_frames` y `AvppTimelapseResultC` en `crates/engine-ffi/src/tests.rs` |
| `motor` | `share` (`swarm-motor-b52f133e`) | `crates/engine-core`, `engine-stroke`, `engine-media` | **`BL-018` (P1 · Nivel 3):** Exponer `saunderson_inverse` en `engine-core/src/spectral.rs` y alinear `nnls_match_pigments` + `crates/engine-gpu/src/engine/sampling.rs` sobre espacio óptico externo consistente |
| `verificador` | `inherit` (solo lectura) | Revisión de ramas contra la puerta, ADRs, `GLOSSARY.md` y backlog | Esperando entregas `[ready-for-review]` de Ciclo 3 |
| `monitor` | `inherit` | Vigilancia de estancamientos (`swarm_monitor`) | Activo |

---

## Puerta de integración (`CONTRIBUTING.md §3` + CI)

1. `cargo fmt --check`
2. `cargo clippy --locked --workspace --all-targets -- -D warnings`
3. `cbindgen --config crates/engine-ffi/cbindgen.toml --crate engine-ffi --output apps/macos/Sources/CAvppEngine/include/avpp_engine.h && git diff --exit-code apps/macos/Sources/CAvppEngine/include/avpp_engine.h`
4. `python3 scripts/sync-localization.py --check`
5. `cargo test --locked --workspace`
6. `./scripts/verify-licenses.sh`
7. `cargo build --release --locked -p engine-ffi` (obligatorio tras cambios en Rust antes de Swift)
8. `AVPP_RUST_PROFILE=release swift build --package-path apps/macos`
9. `bash -n scripts/build-rust.sh scripts/package-macos.sh scripts/verify-licenses.sh`
10. `AVPP_RUST_PROFILE=release swift test --package-path apps/macos -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`

---

## NECESITA AL USUARIO

- **Rama `main` vs `feat/v1-studio-mvp`:** la rama `main` apunta a `3ffbc8d` (solo ADRs iniciales). El swarm integra localmente sobre `feat/v1-studio-mvp` para preservar el historial y no tocar `main` sin instrucción explícita. Confirmar cuando desees hacer *fast-forward* / fusión de `feat/v1-studio-mvp` en `main` y `git push`.
- **Quick Look en Finder instalado:** `AUDITORIA-2026-12-11.md` §0.1 nota que `AvppThumbnail.appex` fue probado con Quick Look local, pero la prueba final en Finder con la app instalada/firmada queda para el usuario.

---

## Historial de ciclos

### Ciclo 0 · Línea base y Descubrimiento en 6 ángulos (CERRADO · 2026-12-12)

- **Línea base (`8e37784`):** VERDE (`211` Rust + `77` Swift = `288`). Sembrados 24 ítems priorizados (`27e5682`).
- **SIGUIENTE CICLO:** Ciclo 1 (Nivel 1 · Integridad de datos).

### Ciclo 1 · Integridad de datos P0/P1 (CERRADO · 2026-12-12)

- **Integrados (4/4 verde):** `BL-009` (`a8f4039`), `BL-012` (`478cbb8`), `BL-008` (`344e620`), `BL-007` P0 (`eb5756c`).
- **Métricas:** `211 → 220` Rust, `77 → 82` Swift (`288 → 302` total); `1 → 0` P0. Detectado flake de `StudioModelTests:1335` (`BL-025`).
- **SIGUIENTE CICLO:** Ciclo 2 (`BL-010`, `BL-014`, `BL-017`, `BL-013` + `BL-025`).

### Ciclo 2 · Integridad de trazo/CI, frontera FFI *time-lapse* y fidelidad de soportes (CERRADO · 2026-12-12)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`eb5756c` / `26fc570`).
- **Qué se integró (4/4 ramas, 5 ítems aprobados por `verificador` y re-validados con la puerta completa uno a uno en `feat/v1-studio-mvp`):**
  1. **`BL-013` + `BL-025` (P1+P2 · Nivel 1 · `calidad`, merge `4729865`):** puerta unificada en `ci.yml`/`release.yml`, validación `AvppThumbnail.appex`, `--locked` + escritura atómica sin deriva en `build-rust.sh`, y eliminación del *sleep* fijo de *debounce* en `StudioModelTests.swift`.
  2. **`BL-017` (P1 · Nivel 3 · `motor`, merge `e8958d6`):** calibración física de relieve en GPU preservada para los 4 soportes (`HotPress 0,304 < WarmCream 0,560 < ColdPress 0,718 < Rough 0,870`), normalización acotada para mapas externos y 3 PNG *golden* regenerados e inspeccionados visualmente (`ΔE = 0,0000`, cruce autorizado #34).
  3. **`BL-014` (P1 · Nivel 1+2 · `ffi-macos`, merge `72e8164`):** exportación *time-lapse* atómica (`.tmp.mov` + `replaceItemAt`) y cooperativa `async` (sin `DispatchSemaphore`/`Thread.sleep`), progreso/cancelación FFI (`AvppProgressCallback`, botón «Cancelar» + `Esc` accesible, +10 claves `es`/`en` → `732`), validación `out_result.is_aligned()` y `AvppPreviewReader` endurecido (`+1` test Rust, `+10` tests Swift).
  4. **`BL-010` (P1 · Nivel 1 · `gpu`, merge `3a5eec3`):** reversión limpia en `StrokePhase::Cancel`, seguimiento `wet_pigment_tiles` para deshacer lavados `> 64` *tiles* manteniendo `6,91 MiB < 40 MiB` en 4K pre-humedecido (Opción A #40), y registro de errores de `restore_layer_tile_lz4` vía `record_gpu_error` (`+5` tests Rust).
- **Qué se rechazó y por qué:** ninguna rama rechazada; dos bloqueos de diseño elevados a tiempo por `motor` (#33: regeneración de *goldens* tras corregir relieve físico) y `gpu` (#39: conflicto `< 40 MiB` en 4K pre-humedecido), resueltos con decisiones explícitas (#34 y #40) sin relajar ningún umbral de prueba.
- **Métricas que cambiaron:**
  - Pruebas Rust: `220 → 228` (`+8`, 26 binarios, 0 fallos, 0 ignoradas).
  - Pruebas Swift: `82 → 92` (`+10`, 13 suites, 0 fallos, 0 flakes).
  - Total automatizado: `302 → 320` (`+18` pruebas nuevas).
  - Claves `Localizable.xcstrings` (`es`/`en` sincronizadas): `722 → 732`.
  - Pendientes P1 abiertos: `11 → 7` (total backlog abierto: `16`; cerrados acumulados: `9`).
- **SIGUIENTE CICLO:** Ciclo 3 — cerrar los **últimos 4 P1** de los niveles 1, 2 y 3 (`BL-011` Nivel 1, `BL-015` Nivel 1/2, `BL-016` Nivel 2, `BL-018` Nivel 3) antes de entrar de lleno en Nivel 4 Rendimiento (`BL-001a`, `BL-001b`, `BL-020`) y Nivel 5 Accesibilidad (`BL-022`) en Ciclo 4.

### Ciclo 3 · Cierre de los últimos P1 de Niveles 1, 2 y 3 (EN CURSO · 2026-12-12)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`3a5eec3`, verificada al cierre de Ciclo 2 + actualización documental).
- **Cruces de territorio autorizados y anotados (todos disjuntos):**
  - `ffi-macos` (`BL-015`): getter read-only `custom_pigment_entry` en `crates/engine-gpu/src/lib.rs` (~5 líneas); tests Rust de `BL-015` dentro de `crates/engine-ffi/src/api/query.rs` (NO toca `crates/engine-ffi/src/tests.rs`).
  - `calidad` (`BL-016`): cobertura transversal de `engine_export_timelapse_frames` y `AvppTimelapseResultC` exclusivamente en `crates/engine-ffi/src/tests.rs`.
  - `motor` (`BL-018`): alineación Saunderson/NNLS en `crates/engine-core/src/{spectral.rs,nnls.rs}`, `crates/engine-core/tests/spectral_properties.rs` y cruce acotado exclusivamente a `crates/engine-gpu/src/engine/sampling.rs`.
  - `gpu` (`BL-011`): aislamiento de `RenderMode::MoistureMap` exclusivamente en `crates/engine-gpu/src/engine/{document_io.rs,render.rs}` y `crates/engine-gpu/tests/moisture_map_export_isolation.rs`.
- **Estado de entregas:** asignaciones despachadas a los 4 autores tras `git merge --ff-only feat/v1-studio-mvp`.
