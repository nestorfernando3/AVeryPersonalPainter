# AVeryPersonalPainter

**AVeryPersonalPainter** es un estudio pictórico nativo para macOS (Apple Silicon · Metal · Display P3) dedicado exclusivamente al acto de pintar con **medios reales** y simulación física, diseñado alrededor del principio de ***ligereza***: una interfaz clara, silenciosa y de baja fricción cognitiva que responde de inmediato al trazo sin renunciar al rigor físico ni a la fidelidad cromática.

Su motor portátil combina un modelo sustractivo espectral **Kubelka-Munk de 2 constantes en 8 bandas** para acuarela fluida (lavados, veladuras, granulación, borde de secado, reflujos, rehumedecimiento, tinción, levantamiento y viraje de secado), **grafito seco insoluble** con bruñido sobre las crestas del papel (basado en Sousa & Buchanan) y **soportes físicos de algodón** con altura, absorción y retención real de agua.

> **Privacidad por diseño:** AVeryPersonalPainter funciona **100 % en local, sin telemetría ni conexiones de red**. No recopila analítica, no abre sockets ni envía datos fuera de tu Mac.

---

## Características incluidas (`0.2.0-beta.1`)

- **Interfaz nativa AQUA • Atelier en Liquid Glass (macOS 26+ con respaldo óptico en macOS 14–15):**
  - Entorno de estudio traslúcido esmerilado detrás de la ventana (`NSVisualEffectView` + `CAMetalLayer` transparente fuera del papel) mientras el **pliego de algodón Display P3 permanece 100 % opaco** proyectando su sombra física natural.
  - Composición de 4 zonas con simetría completa para diestros y zurdos: cápsula superior de cristal de dos líneas, muelle vertical con 11 iconos de cristal aguamarina 3D y lente deslizante, cinta inferior orgánica de agua con 3 esferas mercuriales de tamaño (`S / M / L`, toque y arrastre 1:1) y microgotas exteriores, y barra lateral derecha con **paleta riñón de cristal transparente**, 4 deslizadores de gota con detentes hápticos (`1.0×`) y tarjeta compacta **Física del estudio** (granulación, rampa triangular de inclinación + nivel esférico 360°, floración, flujo húmedo sobre húmedo y fricción pincel seco).
  - Menú radial rápido **Brújula de cristal** (8 sectores alrededor del cursor), panel flotante traslúcido **Imagen de referencia (`⇧⌘R`)** con estudios de valor (`Color`, `Grises`, `3 tonos`, `5 tonos`) y cuentagotas físico, y fidelidad cromática Display P3 estrictamente preservada sobre el lienzo, pastillas, porcelana, muestras GPU y foto de referencia.
- **14 pigmentos tradicionales** (`PB29`, `PY110`, `PBr7`, `PY3`, `PY43`, `PR254`, `PR177`, `PB28`, `PB15:3`, `PG18`, `PBr7` Siena, `PB29+PBk9`, `PV23`, `PW6`), organizados en 3 estuches curados (*Clásico*, *Paisaje* y *Botánico*) con modo *Armonía limitada*, más **2 espacios personalizados (`+`)** sintetizados a 8 bandas con 3 niveles ópticos (*Transparente*, *Semiopaco*, *Cubriente*).
- **18 útiles pictóricos curados** en la **Galería de útiles (`B`)** con vistas previas GPU Retina reales, 6 accesos favoritos (`1–6`), dinámica avanzada (opacidad, flujo, granulación extra, espaciado, dispersión y curva de presión) y memoria independiente de tamaño, humedad y carga:
  - **Acuarela (10):** Pincel Redondo, Mopa / Aguada, Pincel Plano, Delineador, Lengua de Gato, Abanico, Cerda Seca, Salpicadura, Pincel de Agua y Esponja Porosa.
  - **Gouache y Tinta (3):** Gouache Cubriente, Sumi-e Caligráfico y Pluma de Tinta.
  - **Grafito y Secos (5):** Lápiz 2H, Lápiz 2B, Lápiz 6B, Carboncillo Sauce y Borrador Moldeable (actúa solo sobre grafito y medios secos sin alterar la acuarela).
- **4 soportes físicos de algodón:** *Grano Fino*, *Grano Grueso*, *Satinado* y *Crema Cálido*, con calidez del papel en vivo, prehumedecimiento total del pliego, control de inclinación/gravedad 360° (`0°–45°`), pausa/ritmo de secado y vista auxiliar de mapa de humedad.
- **Paleta física («Godete de Porcelana»):** panel plegable y fijable (`P`) que reúne el estuche de pigmentos arrastrables, la **Mesa de Mezcla de Porcelana interactiva (`672×672`)** con 4 modos (*Mezclar*, *Agua*, *Esponja*, *Muestrear*), **8 pocillos cerámicos de mezclas guardadas** y el **vaso de agua (`W`)** para enjuagar el útil al instante.
- **Muestreo físico (`I` / `⌥⌘I`):** captura directa de la receta de pigmentos en zonas húmedas o en la porcelana, y ajuste espectral no negativo (NNLS) contra el estuche cuando la pintura está seca.
- **Capas húmedas independientes sobre soporte compartido:** simulación fluida activa única en la capa seleccionada, capas inactivas pausadas con memoria dispersa, modos de fusión óptica, intensidad de veladura (`0–100%`), bloqueo, reordenamiento, duplicación y fusión hacia abajo con secado físico automático ([ADR-0003](./docs/adr/0003-independent-wet-layers-single-active-simulation.md)).
- **Deshacer *Copy-on-Write* por *tiles* con LZ4:** historial rápido y de bajo consumo de memoria que captura tanto trazos secos como física húmeda en evolución ([ADR-0006](./docs/adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)).
- **Formato nativo `.avpp` y exportación de color fiel:**
  - Contenedor único ZIP *STORE* atómico con doble clic en Finder, documentos recientes, aviso nativo de cambios sin guardar y guardado automático de recuperación ante cierres inesperados.
  - 5 formatos de pliego: `2K Cuadrado` (`2048×2048`), `4K Cuadrado` (`4096×4096`), `A4 Vertical` (`2048×2880`), `A4 Horizontal` (`2880×2048`) y `3:2 Paisaje` (`3072×2048`).
  - Exportación en **PNG 8-bit Display P3**, **PNG 16-bit Display P3**, **PNG 8-bit sRGB perceptual (OKLCh)**, **JPEG Display P3** y **JPEG sRGB perceptual**.
- **Ergonomía y accesibilidad:** temas neutros (*Claro piedra* y *Oscuro neutro*), disposición para *Diestro* y *Zurdo*, editor visual de curva de presión con zona muerta, estabilización *Directo 1€* / *Suave*, mitigación de picos de apoyo para Apple Pencil vía Sidecar y tabletas Bluetooth, y soporte de accesibilidad en evolución (*Reducir transparencia*, *Aumentar contraste*, *Reducir movimiento*, etiquetas/acciones VoiceOver y navegación por teclado en controles del estudio; consulta [`docs/DIAGNOSTICO-MEJORAS.md`](./docs/DIAGNOSTICO-MEJORAS.md) §3.7 para el estado detallado y la hoja de ruta).

---

## Atajos bimanuales y gestos

Los atajos se generan desde `ShortcutsCatalog` como fuente única de verdad (menús nativos y guía `⌘/`). Los atajos de una sola letra (`B`, `P`, `W`, `D`, `I`, `R`, `F`, `0`, `1–6`, `[`, `]`) y `Espacio` operan únicamente cuando el lienzo tiene el foco y no hay un campo de texto o panel transitorio activo; `Tab` nunca se intercepta y queda libre para el acceso total por teclado de macOS.

| Atajo / Gesto | Ámbito | Acción |
| --- | --- | --- |
| `B` | Lienzo | Abrir o cerrar la Galería de 18 útiles |
| `1` – `6` | Lienzo | Cambiar entre los 6 útiles favoritos |
| `[` / `]` | Lienzo | Reducir / aumentar tamaño del útil |
| `⌥ (Option)` + arrastrar | Gesto | Ajustar tamaño del útil (horizontal) y agua / humedad (vertical) en vivo |
| `Clic derecho` / botón del lápiz | Gesto | Menú radial rápido Brújula de cristal |
| Doble toque Apple Pencil (Sidecar) | Gesto | Alternar entre útil activo y Pincel de Agua |
| Extremo borrador del lápiz | Gesto | Esponja porosa (acuarela) o Borrador moldeable (grafito) |
| `Esc` | Lienzo / Panel | Cerrar menú radial, dinámica del útil, galería o paleta |
| `P` | Lienzo | Mostrar u ocultar la Paleta física y porcelana |
| `W` | Lienzo | Vaso de agua · enjuagar el útil pictórico (carga `0 %`) |
| `D` / `⌘D` / `⌥ + Clic en Vaso` | Menú + Lienzo | Secar la capa activa al instante |
| `I` / `⌥⌘I` | Menú + Lienzo | Muestrear receta física de pigmentos sobre el soporte |
| `Arrastrar pastilla` | Gesto | Depositar pigmento en la mesa de porcelana |
| `⌥ + Clic` / `Clic der.` (porcelana) | Gesto | Muestrear porcelana sin alterar charcos |
| `Clic en Inclinación` | Gesto | Abrir nivel de inclinación / gravedad 360° |
| `Espacio` + arrastrar | Lienzo (enfocado) | Desplazar el soporte (paneo) |
| `R` + arrastrar | Lienzo (enfocado) | Rotar pliego con imán a `0°` |
| `⌥⌘[` / `⌥⌘]` / `⌥⌘0` | Menú | Rotar pliego `−15°` / `+15°` / restablecer rotación a `0°` |
| `⌘=` / `⌘−` | Menú | Acercar / alejar el pliego |
| `0` / `⌘0` | Menú + Lienzo | Ajustar pliego a la ventana |
| `⌘1` | Menú | Ver pliego al `100 %` real |
| `F` / `⇧⌘F` | Menú + Lienzo | Volteo espejo horizontal del lienzo |
| `⇧⌘R` | Menú | Mostrar u ocultar imagen de referencia |
| `⌃⌘F` | Menú | Alternar modo enfoque (ocultar paneles) |
| `⌘Z` / `⇧⌘Z` | Menú | Deshacer / Rehacer |
| `⇧⌘N` / `⌘J` / `⌘E` | Menú | Nueva capa / Duplicar capa activa / Fusionar capa activa hacia abajo |
| `⌘N` / `⌘O` / `⌘S` / `⇧⌘S` / `⌘W` | Menú | Nuevo pliego / Abrir `.avpp` / Guardar / Guardar como / Cerrar ventana activa |
| `⇧⌘E` | Menú | Exportar imagen PNG/JPEG Display P3 o sRGB perceptual |
| `⌘,` / `⌘/` | Menú | Preferencias del estudio / Guía del estudio y atajos |
| Trackpad: 2 dedos / pellizco / giro | Gesto | Paneo, zoom centrado en el cursor y rotación con imán en `0°` |
| Rueda + `⌥ (Option)` | Gesto | Zoom centrado en el cursor |

---

## Arquitectura del monorepo

El núcleo pictórico y físico se compila en **Rust + `wgpu` (Metal)** y se enlaza estáticamente con el shell nativo **macOS Swift 6 (AppKit + SwiftUI)** mediante un ABI C mínimo generado con `cbindgen` ([ADR-0001](./docs/adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)). Consulta el diagrama completo del flujo (*trazo → simulación → composición → presentación*) en [`docs/architecture.md`](./docs/architecture.md).

```text
.
├── crates/
│   ├── engine-core/    # Kubelka-Munk 8 bandas, 14 pigmentos, NNLS, 4 soportes, perfiles ICC Display P3/sRGB
│   ├── engine-stroke/  # Filtro 1€, suavizado circular, spline de presión y emisor de los 18 útiles
│   ├── engine-media/   # Piscinas dispersas de tiles, acuarela fluida 16 slots, grafito insoluble y porcelana 672×672
│   ├── engine-gpu/     # Compositor estratificado, cámara O(1), capas húmedas, deshacer CoW LZ4, .avpp, exportación y benchmarks
│   └── engine-ffi/     # Biblioteca estática C ABI (`libavpp_engine.a`) y cabecera generada (`avpp_engine.h`)
├── apps/macos/
│   ├── Package.swift   # Paquete Swift 6 (defaultLocalization: "es", enlaza target/release por defecto)
│   ├── Resources/      # Info.plist, AVeryPersonalPainter.entitlements, AppIcon.icns y texturas
│   ├── Sources/        # Shell nativo 120 Hz (`CADisplayLink` + `CAMetalLayer` Display P3) y UI de estudio
│   └── Tests/          # Suite de pruebas unitarias Swift 6 (`swift test`, requiere Xcode TestingMacros)
├── scripts/            # Compilación Rust + cbindgen, empaquetado/notarización `.app`/`.dmg` y verificación supply-chain
└── docs/               # Arquitectura, benchmarks reproducibles (`perf.md`), diagnóstico y ADRs (0001–0006)
```

---

## Compilación local y pruebas

### Requisitos de entorno

- **Ejecución:** macOS 14 Sonoma o posterior en Apple Silicon (`arm64`, Metal + Display P3).
- **Rust:** versión fijada en [`rust-toolchain.toml`](./rust-toolchain.toml) (`1.100.1` con `rustfmt` y `clippy`).
- **Swift / SDK macOS:**
  - Para **compilar y empaquetar** (`swift build`, `./scripts/package-macos.sh`) bastan las **Apple Command Line Tools** con Swift 6 (`xcode-select --install`).
  - Para ejecutar **`swift test --package-path apps/macos`** se recomienda **Xcode completo** (CI). En entornos solo con **Command Line Tools** donde SwiftPM omita la ruta del plugin `TestingMacros` de Swift Testing, pasa explícitamente `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
  - Las APIs de *Liquid Glass* (macOS 26) están protegidas tras `#if compiler(>=6.2)` y se compilan automáticamente con Xcode 26 / Swift 6.2+; en macOS 14–15 se usa el respaldo óptico nativo.

```bash
# Dependencias de compilación (una sola vez)
xcode-select --install
cargo install cbindgen --version 0.29.4 --locked
cargo install cargo-deny --version 0.22.3 --locked
```

### Comandos habituales

```bash
# 1. Compilar y empaquetar AVeryPersonalPainter.app y el instalador .dmg en dist/
./scripts/package-macos.sh --release --dmg

# 2. Ejecutar todas las pruebas Rust (incluidas pruebas GPU headless sobre Metal)
cargo test --locked --workspace

# 3. Compilar el shell macOS Swift 6 (enlaza target/release/libavpp_engine.a por defecto;
#    pasa AVPP_RUST_PROFILE=debug únicamente si compilaste con ./scripts/build-rust.sh --debug)
swift build --package-path apps/macos

# 4. Ejecutar las pruebas unitarias del shell macOS Swift 6 (con Xcode; o en CLT pasando -plugin-path)
AVPP_RUST_PROFILE=release swift test --package-path apps/macos
# Con Command Line Tools independientes si SwiftPM no localiza TestingMacros automáticamente:
# AVPP_RUST_PROFILE=release swift test --package-path apps/macos \
#   -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# 5. Verificar cadena de suministro completa (advisories, bans, licenses, sources)
./scripts/verify-licenses.sh

# 6. Ejecutar benchmarks GPU reproducibles (ver docs/perf.md)
cargo run --release --locked -p engine-gpu --example perf_bench
cargo run --release --locked -p engine-gpu --example round2_bench
```

---

## Apertura en macOS y distribución

- **Lanzamientos oficiales (`v*`):** las versiones publicadas desde etiquetas en GitHub Releases se compilan en entorno limpio, se firman de adentro hacia afuera con **Apple Developer ID** (Hardened Runtime + *entitlements* mínimos), se notarizan mediante `notarytool` y llevan el ticket grapado (`stapler`) tanto en `AVeryPersonalPainter.app` (en `.app.zip` y dentro del `.dmg`) como en el propio `.dmg`. Se abren directamente en macOS sin avisos de Gatekeeper.
- **Compilaciones locales de desarrollo (firma *ad-hoc*):** al ejecutar `./scripts/package-macos.sh` sin `--sign-identity`, el paquete se firma localmente en modo *ad-hoc*. Si transfieres una compilación local firmada en *ad-hoc* y Gatekeeper muestra aviso, puedes abrirla con clic derecho → **Abrir** o limpiar la cuarentena con:

```bash
xattr -dr com.apple.quarantine /Applications/AVeryPersonalPainter.app
```

---

## Documentación, seguridad y licencia

- **Licencia:** [Apache License 2.0](./LICENSE) — consulta las atribuciones y referencias físicas en [NOTICE](./NOTICE) y la política de dependencias en [ADR-0002](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md).
- **Arquitectura:** [`docs/architecture.md`](./docs/architecture.md)
- **Rendimiento y benchmarks reproducibles:** [`docs/perf.md`](./docs/perf.md)
- **Seguridad y reporte de vulnerabilidades:** [`SECURITY.md`](./SECURITY.md)
- **Guía de contribución:** [`CONTRIBUTING.md`](./CONTRIBUTING.md)
- **Registro de cambios:** [`CHANGELOG.md`](./CHANGELOG.md)
- **Vocabulario del dominio:** [`GLOSSARY.md`](./GLOSSARY.md)
- **Decisiones de arquitectura:** [`docs/adr/`](./docs/adr/)
  - [ADR-0001 · Arquitectura híbrida Rust + `wgpu` y shell nativo macOS](./docs/adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)
  - [ADR-0002 · Licencia Apache-2.0 y política de dependencias OSS permisivas](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md)
  - [ADR-0003 · Capas húmedas independientes con simulación activa única](./docs/adr/0003-independent-wet-layers-single-active-simulation.md)
  - [ADR-0004 · Kubelka-Munk de 8 bandas, 16 *slots* y secado estratificado](./docs/adr/0004-eight-band-kubelka-munk-slots-and-stratified-dry-layers.md)
  - [ADR-0005 · Piscinas dispersas de *tiles*, solver híbrido y contrato `MediumModule`](./docs/adr/0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md)
  - [ADR-0006 · Formato nativo `.avpp` y deshacer *Copy-on-Write* con LZ4](./docs/adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)
