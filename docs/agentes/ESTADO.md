# Estado del Swarm · AVeryPersonalPainter

> Bitácora viva del swarm autónomo de mejora continua de **AVeryPersonalPainter**.
> Tras una compactación o reinicio, retomar exactamente desde el último ciclo registrado aquí y desde [`BACKLOG.md`](./BACKLOG.md).

---

## Contexto del repositorio

- **Rama de integración local:** `feat/v1-studio-mvp` (rama activa con los 115 commits de código, auditorías y ADRs 0001–0009; `main` local/remoto está en `3ffbc8d`, previo al código).
- **Commit base al iniciar Ciclo 0:** `16c439b` (`fix: update tool count to 20 after adding the masking tools`).
- **Política:** trabajo 100 % local (cero `git push`, cero releases, cero red/telemetría), historial lineal/de fusiones sin reescrituras, puerta verde obligatoria tras cada integración.

---

## Roster activo

| Worker | Workspace | Territorio asignado | Estado |
|---|---|---|---|
| `motor` | `share` | `crates/engine-core`, `crates/engine-stroke`, `crates/engine-media` | Iniciando Descubrimiento (Física + Robustez núcleo) |
| `gpu` | `share` | `crates/engine-gpu` (Rust + WGSL) | Iniciando Descubrimiento (Rendimiento + Robustez GPU/E/S) |
| `ffi-macos` | `share` | `crates/engine-ffi`, `apps/macos` | Iniciando Descubrimiento (Accesibilidad/UX + FFI + Producto) |
| `calidad` | `share` | pruebas, `fuzz/`, benchmarks, CI, `scripts/` | Iniciando Descubrimiento (Cobertura + Fuzzing/CI/Docs) |
| `verificador` | `inherit` (solo lectura) | Revisión contra la puerta (`CONTRIBUTING.md §3`), ADRs y backlog | Ejecutando línea base Ciclo 0 en `feat/v1-studio-mvp` |
| `monitor` | `inherit` | Vigilancia de estancamientos (`swarm_monitor`) | Activo |

---

## Puerta de integración (`CONTRIBUTING.md §3` + CI)

Comandos exactos que deben pasar en verde en cada rama y tras cada integración en `feat/v1-studio-mvp`:

1. `cargo fmt --check`
2. `cargo clippy --locked --workspace --all-targets -- -D warnings`
3. `cbindgen --config crates/engine-ffi/cbindgen.toml --crate engine-ffi --output apps/macos/Sources/CAvppEngine/include/avpp_engine.h && git diff --exit-code apps/macos/Sources/CAvppEngine/include/avpp_engine.h`
4. `python3 scripts/sync-localization.py --check`
5. `cargo test --locked --workspace`
6. `./scripts/verify-licenses.sh` (o `--offline` si aplica)
7. `cargo build --release --locked -p engine-ffi` (cuando haya cambios Rust antes de compilar/probar Swift)
8. `AVPP_RUST_PROFILE=release swift build --package-path apps/macos`
9. `bash -n scripts/build-rust.sh scripts/package-macos.sh scripts/verify-licenses.sh`
10. `AVPP_RUST_PROFILE=release swift test --package-path apps/macos` (con `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` si CLT independientes lo requieren)

---

## NECESITA AL USUARIO

- **Rama `main` vs `feat/v1-studio-mvp`:** la rama `main` apunta a `3ffbc8d` (solo ADRs iniciales, 115 commits detrás de `feat/v1-studio-mvp`). El swarm integra localmente sobre `feat/v1-studio-mvp` para preservar el historial y no tocar `main` sin instrucción explícita. Confirmar cuando desees hacer *fast-forward* / fusión de `feat/v1-studio-mvp` en `main` y `git push`.
- **Quick Look en Finder instalado:** `AUDITORIA-2026-12-11.md` §0.1 nota que `AvppThumbnail.appex` fue probado con Quick Look local, pero la prueba final en Finder con la app instalada/firmada queda para el usuario.

---

## Historial de ciclos

### Ciclo 0 · Arranque, línea base y descubrimiento inicial (en curso · 2026-12-12)

- **Fuentes de verdad leídas:** `README.md`, `GLOSSARY.md`, `CONTRIBUTING.md`, `CHANGELOG.md`, `NOTICE`, `docs/architecture.md`, `docs/perf.md`, `docs/AUDITORIA-2026-12-11.md`, `docs/DIAGNOSTICO-MEJORAS.md`, `docs/adr/0001..0009`, `.github/workflows/ci.yml`, `scripts/verify-licenses.sh`, `scripts/sync-localization.py`, `fuzz/README.md`.
- **Bitácora inicializada:** `docs/agentes/ESTADO.md` y `docs/agentes/BACKLOG.md` (6 ítems sembrados desde la auditoría; por ser < 8 ítems abiertos, se lanza descubrimiento paralelo en los 6 ángulos).
- **Línea base en `feat/v1-studio-mvp`:** pendiente de informe de `verificador`.
- **SIGUIENTE PASO:** recibir el resultado de la línea base de `verificador` y los informes de descubrimiento de `motor`, `gpu`, `ffi-macos` y `calidad`; poblar `BACKLOG.md` (≥ 8 ítems priorizados) y arrancar el Ciclo 1 (o corregir la línea base primero si estuviera roja).
