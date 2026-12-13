# Backlog del Swarm · AVeryPersonalPainter

Orden de prioridad vinculante (`CONTRIBUTING.md §4`):
1. Integridad de datos (`.avpp`, guardado, deshacer, documentos)
2. Seguridad de la frontera FFI
3. Fidelidad física (Kubelka-Munk, agua, grafito, soportes)
4. Rendimiento y memoria GPU (con benchmarks reproducibles de `docs/perf.md`)
5. Accesibilidad (VoiceOver, teclado, Reducir movimiento)
6. Funciones nuevas alineadas con el producto
7. Pulido visual Liquid Glass *(solo cuando niveles 1–5 no tengan P0/P1 abiertos)*

> **Regla de descubrimiento:** si quedan menos de 8 ítems abiertos, ejecutar descubrimiento en los 6 ángulos (Robustez, Física, Rendimiento, Accesibilidad y UX, Producto, Cobertura) antes de asignar el siguiente ciclo.

---

## Ítems abiertos (sembrados en Ciclo 0 · pendientes de ampliación tras Descubrimiento)

### BL-001 · Perfilado GPU por pase (`TIMESTAMP_QUERY`) y reducción del coste de simulación 2K/4K
- **Prioridad:** P1
- **Nivel:** 4 (Rendimiento y memoria GPU)
- **Territorio:** `gpu` (cruce posible a `motor` en `crates/engine-media/src/watercolor.rs` y shaders WGSL — asignar a un único autor o dividir en sub-ítems secuenciales)
- **Estado:** Abierto
- **Evidencia de origen:** `docs/AUDITORIA-2026-12-11.md` §0 (hallazgo #3), §3.2 (P1); `docs/perf.md` (`sim_and_composite_2k_30steps`: `286,36 ms` = `9,55 ms`/paso > presupuesto `8,3 ms` a 120 Hz; `dry_instantly_4k_full_wet`: `2.433,42 ms`); `CHANGELOG.md` «Regresiones conocidas».
- **Criterio de aceptación comprobable:**
  1. Exponer y ejecutar perfilado por pase GPU con `TIMESTAMP_QUERY` en `perf_bench` (desglose real de `fluid_half` / RB-GS SOR, `fluid_full` / agua `f32` / Curtis §4.3, transporte de pigmentos, `bake_dry`, compositor) y registrarlo en `docs/perf.md`.
  2. Implementar optimizaciones guiadas por el perfilado que reduzcan `sim_and_composite_2k_30steps` (objetivo `< 8,3 ms`/paso, idealmente `≤ 6–7 ms`/paso) y/o `dry_instantly_4k_full_wet` con cifras medidas antes/después en `perf_bench`.
  3. Cero regresiones en `physics_fidelity`, `masking_fluid` y `golden_visual_regression` (CIELAB ΔE dentro de umbrales).

### BL-002 · Endurecer `clippy::unwrap_used` y eliminar/justificar `.unwrap()` / `.expect()` en código de producción
- **Prioridad:** P2
- **Nivel:** 1 / 2 (Integridad de datos / Seguridad FFI y robustez del motor)
- **Territorio:** `motor` / `gpu` / `ffi-macos` (dividir por crate si aplica)
- **Estado:** Abierto
- **Evidencia de origen:** `docs/AUDITORIA-2026-12-11.md` §0.1 y §3.2 (P2: 23 sitios únicos en código de biblioteca; recomienda activar `clippy::unwrap_used` y justificar o eliminar los restantes).
- **Criterio de aceptación comprobable:**
  1. Activar `#![deny(clippy::unwrap_used)]` (o `warn` + `-D warnings` en no-test) en los crates de biblioteca (`engine-core`, `engine-stroke`, `engine-media`, `engine-gpu`, `engine-ffi`).
  2. Reemplazar los `.unwrap()` en rutas alcanzables por manejo explícito de errores (`Result`/saturación) o invariantes documentados; mantener cero avisos en `cargo clippy --locked --workspace --all-targets -- -D warnings`.
  3. Prueba de regresión por cada caso de borde donde antes podía ocurrir pánico.

### BL-003 · Repetir medición limpia de `sim_4k_full_wet_120f` en reposo y auditar lecturas GPU bloqueantes (`wait_indefinitely`)
- **Prioridad:** P2
- **Nivel:** 4 (Rendimiento y memoria GPU)
- **Territorio:** `calidad` / `gpu`
- **Estado:** Abierto
- **Evidencia de origen:** `docs/perf.md` L122 («las cifras absolutas deben repetirse en un equipo en reposo»); `docs/AUDITORIA-2026-12-11.md` §1 y §3.2 (19 llamadas `device.poll(wait_indefinitely)` en `gpu_context`, `tile_pool`, `mixing_tray`, `watercolor`, `stroke_undo`, `render`).
- **Criterio de aceptación comprobable:**
  1. Clasificar los 19 usos de `device.poll(wait_indefinitely)` en interactivos vs offline/E/S y eliminar cualquier espera bloqueante restante en rutas interactivas (o demostrar con pruebas que solo ocurren fuera de fotograma).
  2. Actualizar `docs/perf.md` con una línea base limpia de `perf_bench`, `round2_bench` y `sim_4k_full_wet_120f` en el commit actual (incluyendo el canal de máscara ADR-0009).

### BL-004 · Formatos de pliego personalizados (`Custom(w, h)` acotados por VRAM y múltiplos de tile) + A3 300 ppp si cabe en presupuesto
- **Prioridad:** P2
- **Nivel:** 6 (Funciones nuevas alineadas con el producto)
- **Territorio:** cruce `motor` + `gpu` + `ffi-macos` (asignar a un solo autor o dividir en motor/FFI + UI macOS secuencialmente)
- **Estado:** Abierto
- **Evidencia de origen:** `docs/AUDITORIA-2026-12-11.md` §0.1 («El formato libre sigue pendiente») y §2.2 (P2).
- **Criterio de aceptación comprobable:**
  1. Soportar dimensiones libres alineadas a múltiplos de `TILE_SIZE` (`64 px`), acotadas por presupuesto VRAM y capacidad `DryRtMultiSlabPool` (const assert / validación explícita), serializables en `.avpp` v2 con validación cruzada al cargar.
  2. Exponer validación en `engine-ffi` (sin enums por valor, con `AvppStatus`) y controles accesibles (VoiceOver, teclado, `es`/`en` en `Localizable.xcstrings`, confirmación no destructiva) en la app macOS.
  3. Pruebas de regresión Rust (redondeo/rechazo fuera de rango, roundtrip `.avpp`, rechazo en fuzz/corrupción) y Swift Testing.

### BL-005 · Medir y reducir coste GPU de efectos de cristal SwiftUI durante `isActivelyPainting`
- **Prioridad:** P2
- **Nivel:** 4 (Rendimiento y memoria GPU)
- **Territorio:** `ffi-macos`
- **Estado:** Abierto
- **Evidencia de origen:** `docs/AUDITORIA-2026-12-11.md` §3.2 (P2: 36 materiales/desenfoques y 52 sombras SwiftUI sobre `CAMetalLayer` a 120 Hz; sugiere congelar/rasterizar el cromo mientras `isActivelyPainting`).
- **Criterio de aceptación comprobable:**
  1. Auditar y medir (con benchmark/telemetría reproducible de frame pacing en Swift/Metal) el coste de re-evaluación/composición de cromo durante trazos activos.
  2. Evitar re-renders innecesarios y rasterizar/congelar zonas de cromo atenuadas mientras `isActivelyPainting` sin romper VoiceOver, *Reducir transparencia*, *Aumentar contraste* ni *Reducir movimiento*.
  3. Prueba automatizada en `AVeryPersonalPainterTests` verificando estado y transición limpia al iniciar/terminar trazo.

### BL-006 · Sincronizar documentación viva (`AUDITORIA-2026-12-11.md`, `docs/architecture.md`, `docs/adr/0005`, `README.md`) con el código real
- **Prioridad:** P2
- **Nivel:** 6 (Calidad documental y trazabilidad)
- **Territorio:** `calidad`
- **Estado:** Abierto
- **Evidencia de origen:** `docs/AUDITORIA-2026-12-11.md` §0.1 aún marca «Color semántico» como «En curso» pese a `d78b963` y su tabla de top-10 no refleja los cierres de ronda 2/3; `docs/architecture.md` y `docs/adr/0005` aún omiten el fluido de enmascarar (ADR-0009), `.ora` (ADR-0008), time-lapse y `AvppThumbnail.appex`, y citan `18` útiles en partes donde ya hay `20`.
- **Criterio de aceptación comprobable:**
  1. Todas las afirmaciones técnicas en `README.md`, `docs/architecture.md`, `docs/AUDITORIA-2026-12-11.md` y secciones «Estado actual» de los ADRs coinciden con el código verificado y con `GLOSSARY.md`.
  2. Lista de verificación documentada con evidencia de archivo/símbolo para cada afirmación corregida.

---

## Pendientes de Descubrimiento (Ciclo 0)

Como actualmente solo hay **6 ítems abiertos** (< 8), el Ciclo 0 ejecuta descubrimiento paralelo en los 6 ángulos:
- **Robustez** (`motor`, `gpu`, `ffi-macos`, `calidad`)
- **Física** (`motor`)
- **Rendimiento** (`gpu`)
- **Accesibilidad y UX** (`ffi-macos`)
- **Producto** (`ffi-macos`)
- **Cobertura** (`calidad`)

Los hallazgos verificados se incorporarán aquí como `BL-007+` antes de asignar el Ciclo 1.

---

## Ítems cerrados

*(Ninguno aún — inicio en Ciclo 0.)*
