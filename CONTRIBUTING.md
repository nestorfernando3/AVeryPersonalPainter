# Contribuir a AVeryPersonalPainter

Gracias por tu interés en mejorar **AVeryPersonalPainter**. Este repositorio sigue una política de desarrollo orientada a la **estabilidad, la fidelidad física y la ligereza** (consulta [`GLOSSARY.md`](./GLOSSARY.md) y [`docs/adr/`](./docs/adr/)).

---

## 1. Requisitos del entorno local

- **Hardware / SO:** Mac con Apple Silicon (`arm64`, Metal) y **macOS 14 Sonoma** o posterior.
- **Rust:** cadena de herramientas fijada en [`rust-toolchain.toml`](./rust-toolchain.toml) (`1.100.1` con `clippy` y `rustfmt`). `rustup` la seleccionará automáticamente.
- **Herramientas de compilación Rust (versiones alineadas con CI):**
  ```bash
  cargo install cbindgen --version 0.29.4 --locked
  cargo install cargo-deny --version 0.22.3 --locked
  ```
- **Swift / macOS SDK:**
  - Para **compilar y empaquetar** la app (`swift build`, `./scripts/package-macos.sh`) bastan las **Apple Command Line Tools** con Swift 6 (`xcode-select --install`).
  - Para ejecutar **`swift test --package-path apps/macos`** se recomienda **Xcode completo**. En instalaciones independientes de Command Line Tools donde SwiftPM no añade automáticamente el plugin `TestingMacros` de Swift Testing, pásalo con `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
  - Las ramas condicionales de *Liquid Glass* (`#if compiler(>=6.2)`) se compilan cuando hay disponible un SDK de macOS 26 / Xcode 26; en macOS 14–15 se compila automáticamente el respaldo óptico nativo.

---

## 2. Flujo de desarrollo habitual

```bash
# 1. Compilar la biblioteca estática Rust y regenerar avpp_engine.h
./scripts/build-rust.sh --release

# 2. Compilar el paquete macOS (usa target/release por defecto; añade AVPP_RUST_PROFILE=debug solo para depuración)
swift build --package-path apps/macos

# 3. Empaquetar AVeryPersonalPainter.app (y opcionalmente .dmg / .app.zip) en dist/
./scripts/package-macos.sh --release --dmg
```

> **Importante:** `apps/macos/Package.swift` enlaza siempre `target/release/libavpp_engine.a` por defecto para evitar enlazar accidentalmente un motor *debug* lento. Si necesitas enlazar un build *debug*, compílalo explícitamente con `./scripts/build-rust.sh --debug` y pasa `AVPP_RUST_PROFILE=debug`.

---

## 3. Lista de verificación antes de abrir un Pull Request

Ejecuta estos comandos localmente antes de enviar tus cambios:

```bash
# Formato y lint estricto en Rust (cero avisos)
cargo fmt --check
cargo clippy --locked --workspace --all-targets -- -D warnings

# Deriva de cabecera C ABI (sin cambios sin commitear tras regenerar)
cbindgen --config crates/engine-ffi/cbindgen.toml --crate engine-ffi \
  --output apps/macos/Sources/CAvppEngine/include/avpp_engine.h
git diff --exit-code apps/macos/Sources/CAvppEngine/include/avpp_engine.h

# Suite completa de pruebas Rust (unitarias + GPU headless en Metal)
cargo test --locked --workspace

# Política de cadena de suministro, avisos de seguridad y licencias (ADR-0002)
./scripts/verify-licenses.sh

# Compilación del shell macOS Swift 6 y sintaxis de scripts
AVPP_RUST_PROFILE=release swift build --package-path apps/macos
bash -n scripts/build-rust.sh scripts/package-macos.sh scripts/verify-licenses.sh

# Con Xcode completo (o con CLT pasando la ruta del plugin TestingMacros):
AVPP_RUST_PROFILE=release swift test --package-path apps/macos
# En CLT independientes si SwiftPM no localiza TestingMacros:
# AVPP_RUST_PROFILE=release swift test --package-path apps/macos \
#   -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

Si tu cambio afecta al rendimiento de GPU, simulación, exportación o `.avpp`, ejecuta los benchmarks reproducibles descritos en [`docs/perf.md`](./docs/perf.md) y adjunta los resultados en la descripción del PR.

---

## 4. Disciplina de iteración y Definición de Terminado (DoD)

Para evitar que el pulido estético avance por delante de la robustez (ver [`docs/DIAGNOSTICO-MEJORAS.md`](./docs/DIAGNOSTICO-MEJORAS.md) §3.10):

1. **Primero robustez, después pulido visual:** los fallos de integridad de datos, seguridad FFI, física y accesibilidad tienen prioridad sobre ajustes cosméticos.
2. **Prueba de regresión obligatoria:** toda corrección de fallo (especialmente en `.avpp`, LZ4, FFI, deshacer, física o gestión de documentos) debe incluir una prueba automatizada que falle antes de la corrección y pase después.
3. **Criterio de accesibilidad en cambios de UI:** todo control personalizado en SwiftUI/AppKit debe exponer etiqueta (`accessibilityLabel`), valor (`accessibilityValue`), acción ajustable o foco de teclado cuando corresponda, no secuestrar `Tab`/`Espacio` fuera del lienzo y respetar *Reducir movimiento*, *Reducir transparencia* y *Aumentar contraste*.
4. **Vocabulario y arquitectura coherentes:** respeta los términos definidos en [`GLOSSARY.md`](./GLOSSARY.md), mantén la política estricta de licencias permisivas (`Apache-2.0` / OSI / `CC0-1.0`, [ADR-0002](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md)) y actualiza los ADRs si cambias una decisión estructural.
5. **Commits claros y acotados:** agrupa cambios relacionados en commits enfocados con mensajes descriptivos (p. ej. `fix(engine): ...`, `perf(gpu): ...`, `docs(adr): ...`) y sin mezclar refactors masivos con arreglos puntuales.

---

## 5. Reporte de vulnerabilidades

Si descubres un fallo de seguridad, **no abras un issue público**; sigue las instrucciones de [`SECURITY.md`](./SECURITY.md).
