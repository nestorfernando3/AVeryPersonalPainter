# AVeryPersonalPainter

**AVeryPersonalPainter** es un estudio pictórico nativo para macOS (Apple Silicon · Metal · Display P3) dedicado exclusivamente al acto de pintar con **medios reales** y simulación física, diseñado alrededor del principio de ***ligereza***: una interfaz clara, silenciosa y de baja fricción cognitiva que responde de inmediato al trazo sin renunciar al rigor físico ni a la fidelidad cromática.

Su motor portátil combina un modelo sustractivo espectral **Kubelka-Munk de 2 constantes en 8 bandas** para acuarela fluida (lavados, veladuras, granulación, borde de secado, reflujos, rehumedecimiento, tinción, levantamiento y viraje de secado), **grafito seco insoluble** con bruñido sobre las crestas del papel (basado en Sousa & Buchanan) y **soportes físicos de algodón** con altura, absorción y retención real de agua.

---

## Características incluidas (v1)

- **14 pigmentos tradicionales calibrados** (`PB29`, `PY110`, `PBr7`, `PY3`, `PY43`, `PR254`, `PR177`, `PB28`, `PB15:3`, `PG18`, `PBr7` Siena, `PB29+PBk9`, `PV23`, `PW6`), organizados en 3 estuches curados (*Acuarela clásica 14*, *Tríada limitada* y *Tierras y botánica*), más **2 espacios personalizados (`+`)** sintetizados a 8 bandas con 3 niveles ópticos (*Transparente*, *Semiopaco*, *Cubriente*).
- **10 útiles pictóricos curados** con memoria independiente de tamaño, humedad y carga:
  - **Acuarela (6):** Pincel Redondo, Mopa / Aguada, Pincel Plano, Delineador, Pincel de Agua y Esponja Secante.
  - **Grafito seco (4):** Lápiz 2H, Lápiz 2B, Lápiz 6B y Borrador Moldeable (actúa solo sobre grafito seco sin alterar la acuarela).
- **4 soportes físicos de algodón:** *Prensado en frío*, *Grano grueso*, *Prensado en caliente* y *Crema cálido*, con calidez del papel en vivo, prehumedecimiento total del pliego, control de inclinación/gravedad (`0°–45°`), pausa/ritmo de secado y vista auxiliar de mapa de humedad.
- **Paleta física («Godete Primero»):** panel plegable y fijable que reúne el estuche de pigmentos, la **bandeja de mezcla cerámica interactiva (`512×512`)** sensible a la presión y el **vaso de agua (`W`)** para enjuagar el útil al instante.
- **Muestreo físico (`I`):** captura directa de la receta de pigmentos en zonas húmedas o en la bandeja cerámica, y ajuste espectral no negativo (NNLS) contra el estuche cuando la pintura está seca.
- **Capas húmedas independientes sobre soporte compartido:** simulación fluida activa única en la capa seleccionada, capas inactivas pausadas con memoria dispersa, intensidad óptica de veladura (`0–100%`), bloqueo, reordenamiento, duplicación y fusión hacia abajo con secado físico automático ([ADR-0003](./docs/adr/0003-independent-wet-layers-single-active-simulation.md)).
- **Deshacer *Copy-on-Write* por *tiles* con LZ4:** historial rápido y de bajo consumo de memoria que captura tanto trazos secos como física húmeda en evolución ([ADR-0006](./docs/adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)).
- **Formato nativo `.avpp` y exportación de color fiel:**
  - Contenedor único ZIP *STORE* atómico con doble clic en Finder, documentos recientes, aviso nativo de cambios sin guardar y guardado automático de recuperación ante cierres inesperados.
  - 5 formatos de pliego: `2K` (`2048×2048`), `4K` (`4096×4096`), `A4 Vertical` (`2048×2880`), `A4 Horizontal` (`2880×2048`) y `3:2 Paisaje` (`3072×2048`).
  - Exportación en **PNG 8-bit Display P3**, **PNG 16-bit Display P3**, **PNG 8-bit sRGB perceptual (OKLCh)**, **JPEG Display P3** y **JPEG sRGB perceptual**.
- **Ergonomía de estudio:** temas neutros (*Claro piedra* y *Oscuro neutro*), disposición para diestros y zurdos, editor visual de curva de presión con zona muerta, estabilización *1€ Directo* / *Suave* y mitigación de picos de apoyo para Apple Pencil vía Sidecar y tabletas Bluetooth.

---

## Atajos bimanuales y gestos

| Atajo / Gesto | Acción |
| --- | --- |
| `Espacio` + arrastrar | Desplazar el soporte (paneo) |
| `R` + arrastrar | Rotar el soporte (con ajuste suave en `0°`) |
| `⌥ (Option)` + arrastrar | Ajustar tamaño del útil (horizontal) y agua/humedad (vertical) en vivo |
| `I` (pulsar o mantener + clic) | Muestreo físico de receta de pigmentos sobre el soporte |
| `P` | Abrir o cerrar la Paleta física |
| `W` | Enjuagar el útil pictórico en el vaso de agua (carga `0%`) |
| `D` / `⌘D` | Secar la capa activa al instante |
| `[` / `]` | Reducir / aumentar tamaño del útil |
| `F` / `⇧⌘F` | Volteo espejo horizontal del soporte |
| `0` / `⌘0` | Restablecer vista, zoom y rotación `0°` |
| `Tab` | Modo enfoque (oculta la barra flotante y la telemetría) |
| `Esc` | Cerrar menú rápido radial o paleta física |
| `⌘Z` / `⇧⌘Z` | Deshacer / Rehacer |
| `⌘N` / `⌘O` / `⌘S` / `⇧⌘S` | Nuevo pliego / Abrir `.avpp` / Guardar / Guardar como |
| `⇧⌘E` | Exportar imagen (Display P3 / sRGB perceptual) |
| Clic derecho / botón del lápiz | Menú rápido radial alrededor del cursor (gesto o clic) |
| Doble toque Apple Pencil (Sidecar) | Alternar entre útil de acuarela activo y Pincel de Agua |
| Extremo borrador del lápiz | Esponja secante (acuarela) o Borrador moldeable (grafito) |
| Trackpad: 2 dedos / pellizco / giro | Paneo, zoom centrado en el cursor y rotación con imán en `0°` |
| Rueda + `⌥ (Option)` | Zoom centrado en el cursor |

---

## Arquitectura del monorepo

El núcleo pictórico y físico se compila en **Rust + `wgpu` (Metal)** y se enlaza estáticamente con el shell nativo **macOS Swift 6 (AppKit + SwiftUI)** mediante un ABI C mínimo generado con `cbindgen` ([ADR-0001](./docs/adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)).

```text
.
├── crates/
│   ├── engine-core/    # Kubelka-Munk 8 bandas, 14 pigmentos, NNLS, 4 soportes, perfiles ICC Display P3/sRGB
│   ├── engine-stroke/  # Filtro 1€, suavizado circular, spline de presión y emisor de los 10 útiles
│   ├── engine-media/   # Piscinas dispersas de tiles, acuarela fluida 16 slots, grafito insoluble y bandeja 512×512
│   ├── engine-gpu/     # Compositor estratificado, cámara O(1), capas húmedas, deshacer CoW LZ4, .avpp y exportación
│   └── engine-ffi/     # Biblioteca estática C ABI (`libavpp_engine.a`) y cabecera generada (`avpp_engine.h`)
├── apps/macos/
│   ├── Package.swift   # Paquete Swift 6: CAvppEngine, AVeryPersonalPainterCore, AVeryPersonalPainter y Tests
│   ├── Sources/        # Shell nativo 120 Hz (`CADisplayLink` + `CAMetalLayer` Display P3) y UI de estudio
│   └── Tests/          # Suite de pruebas unitarias Swift 6 (`swift test`)
├── scripts/            # Compilación Rust + cbindgen, empaquetado `.app`/`.dmg` y verificación de licencias
└── docs/adr/           # Registros de decisiones de arquitectura (ADR-0001 a ADR-0006)
```

---

## Compilación local (sin Xcode)

No se requiere instalar Xcode completo; bastan las **Apple Command Line Tools** (Swift 6) y la cadena de herramientas estable de Rust en macOS 14+ (Apple Silicon):

```bash
# Dependencias de compilación (una sola vez)
xcode-select --install
cargo install cbindgen cargo-deny
```

### Comandos habituales

```bash
# 1. Compilar y empaquetar AVeryPersonalPainter.app y el instalador .dmg en dist/
./scripts/package-macos.sh --release --dmg

# 2. Ejecutar todas las pruebas Rust (incluidas pruebas GPU headless sobre Metal)
cargo test --workspace

# 3. Ejecutar las pruebas unitarias del shell macOS Swift 6
#    (requiere haber compilado la biblioteca estática Rust con ./scripts/build-rust.sh o package-macos.sh)
swift test --package-path apps/macos

# 4. Verificar la política estricta de licencias permisivas (OSI / CC0)
cargo deny check licenses
```

---

## Apertura en macOS (builds comunitarias con firma *ad-hoc*)

Las compilaciones locales y las descargas comunitarias sin certificado de Apple Developer ID se firman en modo *ad-hoc* (`codesign --sign -`). Si macOS Gatekeeper muestra un aviso al abrir la aplicación por primera vez tras descargarla:

1. Haz **clic derecho** (o `Control` + clic) sobre `AVeryPersonalPainter.app` en `/Applications` y elige **Abrir** → **Abrir**; o
2. Elimina el atributo de cuarentena desde Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/AVeryPersonalPainter.app
```

Las versiones publicadas desde etiquetas con firma **Developer ID + notarización** se abren directamente sin este paso.

---

## Documentación y licencia

- **Licencia:** [Apache License 2.0](./LICENSE) — consulta las atribuciones y referencias físicas en [NOTICE](./NOTICE) y la política de dependencias en [ADR-0002](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md).
- **Vocabulario del dominio:** [GLOSSARY.md](./GLOSSARY.md)
- **Decisiones de arquitectura:** [`docs/adr/`](./docs/adr/)
  - [ADR-0001 · Arquitectura híbrida Rust + `wgpu` y shell nativo macOS](./docs/adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)
  - [ADR-0002 · Licencia Apache-2.0 y política de dependencias OSS permisivas](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md)
  - [ADR-0003 · Capas húmedas independientes con simulación activa única](./docs/adr/0003-independent-wet-layers-single-active-simulation.md)
  - [ADR-0004 · Kubelka-Munk de 8 bandas, 16 *slots* y secado estratificado](./docs/adr/0004-eight-band-kubelka-munk-slots-and-stratified-dry-layers.md)
  - [ADR-0005 · Piscinas dispersas de *tiles*, solver híbrido y contrato `MediumModule`](./docs/adr/0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md)
  - [ADR-0006 · Formato nativo `.avpp` y deshacer *Copy-on-Write* con LZ4](./docs/adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)
