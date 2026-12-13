# Estado del Swarm · AVeryPersonalPainter

> Bitácora viva del swarm autónomo de mejora continua de **AVeryPersonalPainter**.
> Tras una compactación o reinicio, retomar exactamente desde el último ciclo registrado aquí y desde [`BACKLOG.md`](./BACKLOG.md).

---

## Contexto del repositorio

- **Rama de integración local:** `feat/v1-studio-mvp` (rama activa con todo el código, auditorías y ADRs 0001–0009; `main` local/remoto está en `3ffbc8d`, previo al código).
- **Último HEAD verde verificado:** `eb5756c` (cierre de Ciclo 1 · 220 tests Rust + 82 tests Swift en verde).
- **Política:** trabajo 100 % local (cero `git push`, cero releases, cero red/telemetría), historial lineal/de fusiones sin reescrituras, puerta verde obligatoria tras cada integración.

---

## Roster activo

| Worker | Workspace | Territorio asignado | Asignación actual (Ciclo 2) |
|---|---|---|---|
| `gpu` | `share` (`swarm-gpu-4c8ff8bd`) | `crates/engine-gpu` | **`BL-010` (P1 · Nivel 1):** Reversión limpia en `StrokePhase::Cancel`, respaldo CoW húmedo sin corte silencioso en `> 64` tiles y propagación de error en `bake_sparse_level_stack` |
| `ffi-macos` | `share` (`swarm-ffi-macos-f56cb324`) | `crates/engine-ffi`, `apps/macos` | **`BL-014` (P1 · Nivel 1/2):** Escritura atómica `.mov`, espera `async` sin semáforo/`sleep`, progreso/cancelación FFI (`AvppProgressCallback`), `out_result.is_aligned()` y `AvppPreviewReader.fittedSize` + tests |
| `motor` | `share` (`swarm-motor-b52f133e`) | `crates/engine-core`, `engine-stroke`, `engine-media` | **`BL-017` (P1 · Nivel 3):** Respetar calibración física del relieve de `HotPressCotton` y `WarmCreamCotton` en `support_gpu.rs` sin re-estirado a `[0.08, 0.92]` |
| `calidad` | `share` (`swarm-calidad-d9bd6d67`) | pruebas, `fuzz/`, benchmarks, CI, `scripts/` | **`BL-013` (P1 · Nivel 1) + `BL-025` (P2):** Puerta completa en `release.yml`/`ci.yml`, `--locked` en `build-rust.sh`, validación de `AvppThumbnail.appex`, y eliminar flake `Task.sleep(120ms)` en `StudioModelTests.swift:1335` |
| `verificador` | `inherit` (solo lectura) | Revisión de ramas contra la puerta, ADRs, `GLOSSARY.md` y backlog | Esperando entregas `[ready-for-review]` de Ciclo 2 |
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

- **Rama `main` vs `feat/v1-studio-mvp`:** la rama `main` apunta a `3ffbc8d` (solo ADRs iniciales, 115+ commits detrás de `feat/v1-studio-mvp`). El swarm integra localmente sobre `feat/v1-studio-mvp` para preservar el historial y no tocar `main` sin instrucción explícita. Confirmar cuando desees hacer *fast-forward* / fusión de `feat/v1-studio-mvp` en `main` y `git push`.
- **Quick Look en Finder instalado:** `AUDITORIA-2026-12-11.md` §0.1 nota que `AvppThumbnail.appex` fue probado con Quick Look local, pero la prueba final en Finder con la app instalada/firmada queda para el usuario.

---

## Historial de ciclos

### Ciclo 0 · Línea base y Descubrimiento en 6 ángulos (CERRADO · 2026-12-12)

- **Línea base (`feat/v1-studio-mvp` @ `8e37784`):** **VERDE** (`verificador` #9: `211` tests Rust + `77` tests Swift = `288`, `clippy`/`fmt`/`cbindgen`/`sync-localization`/`verify-licenses`/`bash -n` en verde).
- **Qué se integró:** bitácora inicial (`8e37784`) y 24 ítems priorizados (`27e5682`) tras descubrimiento paralelo en los 6 ángulos (`calidad` #7, `ffi-macos` #8, `gpu` #10, `motor` #11).
- **Qué se rechazó:** nada.
- **Métricas base:** `211` tests Rust + `77` tests Swift = `288` pruebas; `1` P0 + `14` P1 + `9` P2 abiertos.
- **SIGUIENTE CICLO:** Ciclo 1 (Nivel 1 · Integridad de datos).

### Ciclo 1 · Integridad de datos P0/P1 (CERRADO · 2026-12-12)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`8e37784` / `27e5682`).
- **Qué se integró (4/4 aprobados por `verificador` y re-validados con la puerta completa uno a uno en `feat/v1-studio-mvp`):**
  1. **`BL-009` (P1 · Nivel 1 · `ffi-macos`, merge `a8f4039`):** preservación del `.avpp` de recuperación ante fallos transitorios + apertura asíncrona en arranque (`ADR-0007`), con 5 pruebas TDD en `RecoveryIntegrityTests.swift`.
  2. **`BL-012` (P1 · Nivel 1 · `calidad`, merge `478cbb8`):** cobertura de los 13 canales (incluido `Mask`), presets A4 300 ppp, 9 casos adversarios `tiles_mask.lz4` y migración real en disco de `.avpp` v1→v2.
  3. **`BL-008` (P1 · Nivel 1+3 · `motor`, merge `344e620`):** preservación de `settled_conc` y `wet_conc` bajo fluido de enmascarar durante consolidación (`DRYING_CONSOLIDATE_ALL`) y secado normal (`bake_dry.wgsl`, `watercolor.rs`, +2 tests GPU en `masking_fluid.rs`).
  4. **`BL-007` (P0 · Nivel 1 · `gpu`, merge `eb5756c`):** deltas CoW simétricos (`diff_layer_tile_maps`) en `merge_layer_down` (`undo`/`redo` bit-exactos y *time-lapse* sin pintura fantasma, +5 tests Rust).
- **Qué se rechazó y por qué:** ninguna rama rechazada; durante la integración de `BL-012` bajo alta contención de CPU se detectó un fallo intermitente preexistente en `StudioModelTests.swift:1335` (`Task.sleep(120ms)` fijo sobre debounce de 45 ms), confirmado de forma independiente por `verificador` (#28) y registrado como `BL-025` para erradicarlo en Ciclo 2.
- **Métricas que cambiaron:**
  - Pruebas Rust: `211 → 220` (`+9`, 0 fallos, 0 ignoradas).
  - Pruebas Swift: `77 → 82` (`+5`, 12 suites, 0 fallos).
  - Total automatizado: `288 → 302` (`+14` pruebas de regresión/fuzzing).
  - Hallazgos P0 abiertos: `1 → 0`; P1 abiertos: `14 → 11` (total backlog abierto: `21`).
  - Aprendizaje operativo: ejecutar las pruebas completas en los worktrees de los autores de forma focalizada y dejar la suite completa Metal secuencial para `verificador` y la puerta post-fusión evita contención 3× en GPU y acelera cada ciclo.
- **SIGUIENTE CICLO:** Ciclo 2 — cerrar los P1 restantes de **Nivel 1** (`BL-010`, `BL-013` + `BL-025`), avanzar en **Nivel 2 FFI/E/S** (`BL-014`) e iniciar **Nivel 3 Fidelidad física** (`BL-017`).

### Ciclo 2 · Integridad de trazo/CI, frontera FFI *time-lapse* y fidelidad de soportes (EN CURSO · 2026-12-12)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`eb5756c`, verificada en cierre inmediato de Ciclo 1 + actualización documental).
- **Cruces de territorio autorizados y anotados:** ninguno; los 4 territorios son 100 % disjuntos (`gpu`: `crates/engine-gpu`; `ffi-macos`: `crates/engine-ffi/src/api/document.rs` + `apps/macos` excepto `StudioModelTests.swift`; `motor`: `crates/engine-media/src/support_gpu.rs`; `calidad`: `.github/workflows/`, `scripts/build-rust.sh` y `StudioModelTests.swift`).
- **Estado de entregas:** asignaciones despachadas a los 4 autores (sincronizando primero cada worktree vía `git merge --ff-only feat/v1-studio-mvp`).
