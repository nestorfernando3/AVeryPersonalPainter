# Estado del Swarm · AVeryPersonalPainter

> Bitácora viva del swarm autónomo de mejora continua de **AVeryPersonalPainter**.
> Tras una compactación o reinicio, retomar exactamente desde el último ciclo registrado aquí y desde [`BACKLOG.md`](./BACKLOG.md).

---

## Contexto del repositorio

- **Rama de integración local:** `feat/v1-studio-mvp` (rama activa con los 115 commits de código, auditorías y ADRs 0001–0009; `main` local/remoto está en `3ffbc8d`, previo al código).
- **Commit de línea base Ciclo 0:** `8e37784` (puerta **VERDE**).
- **Política:** trabajo 100 % local (cero `git push`, cero releases, cero red/telemetría), historial lineal/de fusiones sin reescrituras, puerta verde obligatoria tras cada integración.

---

## Roster activo

| Worker | Workspace | Territorio asignado | Asignación actual (Ciclo 1) |
|---|---|---|---|
| `gpu` | `share` (`swarm-gpu-4c8ff8bd`) | `crates/engine-gpu` | **`BL-007` (P0 · Nivel 1):** Corrupción en `undo`/`redo` de `merge_layer_down` y *time-lapse* (nuevo test `crates/engine-gpu/tests/merge_undo_integrity.rs`) |
| `motor` | `share` (`swarm-motor-b52f133e`) | `crates/engine-core`, `engine-stroke`, `engine-media` | **`BL-008` (P1 · Nivel 1/3):** Pérdida de `settled_conc`/`wet_conc` bajo fluido de enmascarar (`bake_dry.wgsl`/`watercolor.rs`; cruce acotado al test `crates/engine-gpu/tests/masking_fluid.rs`) |
| `ffi-macos` | `share` (`swarm-ffi-macos-f56cb324`) | `crates/engine-ffi`, `apps/macos` | **`BL-009` (P1 · Nivel 1):** Preservar snapshot `.avpp` de recuperación tras fallo y carga asíncrona en arranque (`DocumentController.swift`, nuevo test `RecoveryIntegrityTests.swift`) |
| `calidad` | `share` (`swarm-calidad-d9bd6d67`) | pruebas, `fuzz/`, benchmarks, CI, `scripts/` | **`BL-012` (P1 · Nivel 1):** Fuzzing determinista y cobertura `.avpp` v2 (`Mask`), presets A4 300 ppp, migración ZIP v1→v2 y `decode_tile_blob.rs` |
| `verificador` | `inherit` (solo lectura) | Revisión de ramas contra la puerta, ADRs, `GLOSSARY.md` y backlog | Esperando ramas terminadas de Ciclo 1 |
| `monitor` | `inherit` | Vigilancia de estancamientos (`swarm_monitor`) | Activo |

---

## Puerta de integración (`CONTRIBUTING.md §3` + CI)

Comandos exactos verificados en Ciclo 0 (entorno macOS CLT con `TestingMacros`):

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

- **Rama `main` vs `feat/v1-studio-mvp`:** la rama `main` apunta a `3ffbc8d` (solo ADRs iniciales, 115 commits detrás de `feat/v1-studio-mvp`). El swarm integra localmente sobre `feat/v1-studio-mvp` para preservar el historial y no tocar `main` sin instrucción explícita. Confirmar cuando desees hacer *fast-forward* / fusión de `feat/v1-studio-mvp` en `main` y `git push`.
- **Quick Look en Finder instalado:** `AUDITORIA-2026-12-11.md` §0.1 nota que `AvppThumbnail.appex` fue probado con Quick Look local, pero la prueba final en Finder con la app instalada/firmada queda para el usuario.

---

## Historial de ciclos

### Ciclo 0 · Línea base y Descubrimiento en 6 ángulos (CERRADO · 2026-12-12)

- **Línea base (`feat/v1-studio-mvp` @ `8e37784`):** **VERDE** (informe `verificador` #9):
  - `cargo fmt --check`: PASS (`0.56 s`)
  - `cargo clippy --locked --workspace --all-targets -- -D warnings`: PASS (`3.22 s`, 0 avisos)
  - `cbindgen` + `git diff --exit-code avpp_engine.h`: PASS (`0.19 s`, 0 deriva)
  - `python3 scripts/sync-localization.py --check`: PASS (`0.03 s`)
  - `cargo test --locked --workspace`: PASS (`165.69 s`, **211 passed, 0 failed, 0 ignored**)
  - `./scripts/verify-licenses.sh`: PASS (`1.10 s`, online)
  - `AVPP_RUST_PROFILE=release swift build --package-path apps/macos`: PASS (`22.09 s`)
  - `bash -n scripts/*.sh`: PASS (`0.01 s`)
  - `AVPP_RUST_PROFILE=release swift test ... -plugin-path .../testing`: PASS (`21.36 s`, **77 tests en 11 suites passed**)
- **Qué se integró:** inicialización de bitácora (`8e37784`) y consolidación de 24 ítems priorizados en [`BACKLOG.md`](./BACKLOG.md) tras descubrimiento paralelo en los 6 ángulos (`calidad` #7, `ffi-macos` #8, `gpu` #10, `motor` #11).
- **Qué se rechazó:** nada (ciclo de línea base y descubrimiento de solo lectura).
- **Métricas base registradas:** `211` tests Rust + `77` tests Swift = `288` pruebas en verde; `1` P0 + `14` P1 + `9` P2 abiertos en backlog.
- **SIGUIENTE CICLO:** Ciclo 1 centrado exclusivamente en **Nivel 1 (Integridad de datos)** — 4 autores en territorios disjuntos: `gpu` (`BL-007` P0), `motor` (`BL-008` P1), `ffi-macos` (`BL-009` P1) y `calidad` (`BL-012` P1).

### Ciclo 1 · Integridad de datos P0/P1 (EN CURSO · 2026-12-12)

- **Línea base:** VERDE en `feat/v1-studio-mvp` (`8e37784`, heredada del cierre inmediato de Ciclo 0; solo se actualizó `docs/agentes/`).
- **Cruces de territorio autorizados y anotados:**
  - `motor` (`BL-008`) añade pruebas de regresión en `crates/engine-gpu/tests/masking_fluid.rs` (disjunto de `gpu` que crea `crates/engine-gpu/tests/merge_undo_integrity.rs` y de `calidad` que edita `blob_properties_and_fuzz.rs`, `avpp_document_roundtrip.rs` y `fuzz/fuzz_targets/decode_tile_blob.rs`).
- **Estado de entregas:** asignaciones despachadas a los 4 autores; `verificador` revisará cada rama terminada antes de integrarla secuencialmente en `feat/v1-studio-mvp`.
