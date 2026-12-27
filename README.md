# AVeryPersonalPainter

**AVeryPersonalPainter** es un estudio pictórico nativo para macOS (Apple Silicon · Metal · Display P3) dedicado exclusivamente al acto de pintar con **medios reales** y simulación física, diseñado alrededor del principio de ***ligereza***: una interfaz clara, silenciosa y de baja fricción cognitiva que responde de inmediato al trazo sin renunciar al rigor físico ni a la fidelidad cromática.

Su motor portátil combina un modelo sustractivo espectral **Kubelka-Munk de 2 constantes en 8 bandas** con corrección directa e inversa de Saunderson y agua en **`f32` real** para acuarela fluida (lavados independientes de la frecuencia bajo subpasos CFL, difusión capilar Curtis §4.3, solver de presión RB-GS SOR, paredes reflectivas de flujo cero, granulación, borde de secado, reflujos, rehumedecimiento multiciclo, tinción, levantamiento y viraje de secado), **grafito seco insoluble** con bruñido sobre las crestas del papel (basado en Sousa & Buchanan) y **soportes físicos de algodón** con altura, absorción y retención real de agua.

> **Privacidad por diseño:** AVeryPersonalPainter funciona **100 % en local, sin telemetría ni conexiones de red**. No recopila analítica, no abre sockets ni envía datos fuera de tu Mac.

---

## Características incluidas

- **Interfaz nativa AQUA • Atelier en Liquid Glass (macOS 26+ con respaldo óptico en macOS 14–15):**
  - Entorno de estudio traslúcido esmerilado detrás de la ventana (`NSVisualEffectView` + `CAMetalLayer` transparente fuera del papel) mientras el **pliego de algodón Display P3 permanece 100 % opaco** proyectando su sombra física natural.
  - Composición de 4 zonas con simetría completa para diestros y zurdos: cápsula superior de cristal de dos líneas, muelle vertical con 11 iconos de cristal aguamarina 3D y lente deslizante, cinta inferior orgánica de agua con 3 esferas mercuriales de tamaño (`S / M / L`, toque y arrastre 1:1) y microgotas exteriores, y barra lateral derecha con **paleta riñón de cristal transparente**, 4 deslizadores de gota con detentes hápticos (`1.0×`) y tarjeta compacta **Física del estudio** (granulación, rampa triangular de inclinación + nivel esférico 360°, floración, flujo húmedo sobre húmedo y fricción pincel seco).
  - Menú radial rápido **Brújula de cristal** (8 sectores alrededor del cursor), panel flotante traslúcido **Imagen de referencia (`⇧⌘R`)** con estudios de valor (`Color`, `Grises`, `3 tonos`, `5 tonos`) y cuentagotas físico, y fidelidad cromática Display P3 (con soporte automático para pantallas sRGB y *dithering* TPDF en 8 bits) sobre el lienzo, pastillas, porcelana, muestras GPU y foto de referencia.
- **14 pigmentos tradicionales calibrados + 2 tonos personalizados (`+`):** (`PB29`, `PY110`, `PBr7`, `PY3`, `PY43`, `PR254`, `PR177`, `PB28`, `PB15:3`, `PG18`, `PBr7` Siena, `PB29+PBk9`, `PV23`, `PW6`) calibrados frente a literatura espectrofotométrica publicada (trazabilidad en [`NOTICE`](./NOTICE)), organizados en 3 estuches curados (*Clásico*, *Paisaje* y *Botánico*) con códigos de índice de color (C.I.) visibles en la paleta, modo *Armonía limitada* y **2 espacios personalizados (`+`)** sintetizados a 8 bandas con 3 niveles ópticos (*Transparente*, *Semiopaco*, *Cubriente*) que hornean los *tiles* previos al reasignarse para no alterar pintura existente.
- **20 útiles pictóricos curados** en la **Galería de útiles (`B`)** con vistas previas GPU Retina reales, 6 accesos favoritos (`1–6`), dinámica avanzada (opacidad, flujo, granulación extra, espaciado, dispersión y curva de presión), orientación completa por azimut del lápiz en pinceles planos/lengua de gato y memoria independiente de tamaño, humedad y carga:
  - **Acuarela (10):** Pincel Redondo, Mopa / Aguada, Pincel Plano, Delineador, Lengua de Gato, Abanico, Cerda Seca, Salpicadura, Pincel de Agua y Esponja Porosa.
  - **Gouache y Tinta (3):** Gouache Cubriente, Sumi-e Caligráfico y Pluma de Tinta.
  - **Grafito y Secos (5):** Lápiz 2H, Lápiz 2B, Lápiz 6B, Carboncillo Sauce y Borrador Moldeable (actúa solo sobre grafito y medios secos sin alterar la acuarela).
  - **Reserva (2):** Fluido de Enmascarar y Goma de Enmascarar (canal de reserva física por capa con paredes de flujo cero y película amarillenta solo en el estudio; [ADR-0009](./docs/adr/0009-masking-fluid-reserve-channel.md)).
- **4 soportes físicos de algodón:** *Grano Fino*, *Grano Grueso*, *Satinado* y *Crema Cálido*, con ruido macroscópico prehorneado `256×256`, calidez del papel en vivo, prehumedecimiento total del pliego, control de inclinación/gravedad 360° (`0°–45°`), pausa/ritmo de secado y vista auxiliar de mapa de humedad.
- **Paleta única plegable (`P`) con riñón de cristal en voladizo y degradado central:** plegada, el riñón de cristal soplado sobresale en voladizo fuera de la barra lateral (`9` pocillos cóncavos en `4` bancos instantáneos: *Esencial*, *Estudio*, *Mezclas* curadas de 2–3 pigmentos y *Mías*, más gota de enjuague `W`, `3` perlas recientes y `⌥+Clic` para mezclar un toque `+35 %`). Mantener pulsado y arrastrar en el charco húmedo central despliega un degradado cromático óptico Display P3 (*Espectro*, *Armonía* o *Tono*) con lupa comparativa y receta física en vivo. Desplegada (`P` o clic rápido en el centro), el riñón se repliega suavemente y abre el panel unido a la barra con el estuche arrastrable, la **Mesa de Mezcla de Porcelana interactiva (`672×672`)** con 4 modos (*Mezclar*, *Agua*, *Esponja*, *Muestrear*) y **8 pocillos cerámicos de mezclas guardadas**, mientras el riñón muestra la mezcla activa, el **vaso de agua (`W`)** y el botón de fijar.
- **Muestreo físico (`I` / `⌥⌘I`):** captura directa de la receta de pigmentos en zonas húmedas o en la porcelana, y ajuste espectral no negativo (NNLS) contra el estuche cuando la pintura está seca.
- **Capas húmedas independientes y arquitectura VRAM dispersa:** simulación fluida activa única en la capa seleccionada ([ADR-0003](./docs/adr/0003-independent-wet-layers-single-active-simulation.md)), cachés de nivel dispersas por *tile* (`0 B` en lienzos 4K vacíos frente a `1,34 GiB` densos), búfer auxiliar compacto `RG16F`, paginación automática **LRU/LZ4** de capas inactivas a RAM con techo consciente de memoria, modos de fusión óptica con opacidad física en $(K, S)$, bloqueo, reordenamiento, duplicación y fusión hacia abajo con secado automático.
- **Deshacer *Copy-on-Write* por *tiles* con LZ4:** historial asíncrono no bloqueante (anillo de *staging* al levantar el lápiz) con verificación transaccional en cada deshacer/rehacer ([ADR-0006](./docs/adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)).
- **Formato nativo `.avpp`, seguridad de datos y E/S asíncrona:**
  - Contenedor ZIP *STORE* atómico (`sync_all` en archivo y directorio padre + `rename`), carga **100 % transaccional** con presupuestos estrictos y LZ4 acotado (un archivo dañado jamás vacía ni corrompe la obra abierta), doble clic en Finder, documentos recientes en el Dock (`NSDocumentController`), aviso nativo de cambios sin guardar y autoguardado de recuperación por documento.
  - **Confirmación no destructiva del formato de pliego:** cambiar entre los 7 formatos predefinidos (`2K Cuadrado` `2048×2048`, `4K Cuadrado` `4096×4096`, `A4 Vertical` `2048×2880`, `A4 Horizontal` `2880×2048`, `3:2 Paisaje` `3072×2048`, `A4 Vertical · 300 ppp` `2496×3520`, `A4 Horizontal · 300 ppp` `3520×2496`) o un formato **Personalizado `Custom(w, h)`** (`512..=8192` px en múltiplos de `64 px`, hasta `4096` *tiles*) solicita confirmación explícita (con opción de guardar primero cuando hay cambios sin guardar) antes de crear un pliego nuevo.
  - **Guardado, apertura, autoguardado y exportación en segundo plano:** ejecutados en `EngineFileIOActor` con indicador de progreso en la interfaz y alertas nativas (`NSAlert`) con el diagnóstico real del motor FFI (`AvppStatus` + `engine_last_error_message`) y acciones de recuperación (*Reintentar*, *Guardar como…*, *Recrear motor gráfico*).
  - **Selección y transformación** (`⇧⌘M`, rectángulo o lazo): mover, escalar, girar, voltear, duplicar, borrar y recortar el pliego trabajando sobre el pigmento real de la capa.
  - **Importar o pegar imágenes** (`⇧⌘I`), **simetría de trazo**, **guías de perspectiva**, **pinceles propios** e **impresión a tamaño real** (`⌘P`).
  - Exportación a **Photoshop por capas (`.psd`)** en sRGB, además de los formatos siguientes.
  - Exportación paralela en **PNG 8-bit Display P3**, **PNG 16-bit Display P3**, **PNG 8-bit sRGB perceptual (OKLCh)**, **JPEG Display P3**, **JPEG sRGB perceptual**, **OpenRaster por capas (`.ora`, [ADR-0008](./docs/adr/0008-layered-openraster-export-in-context-layer-filters.md))** y **Time-lapse (`.mov` H.264)**.
- **Accesibilidad real y localización bilingüe (`es` / `en`):**
  - **VoiceOver y teclado completos:** `AtelierSlider`, `AtelierRampSlider`, editores de curvas de presión (`P1`/`P2`), nivel de gravedad 360°, Galería de útiles, filas de capas (con acción de renombrar), lienzo y mesa de porcelana exponen etiquetas, valores, acciones ajustables y navegación por teclado; la paleta muestra códigos **C.I.** de pigmento como alternativa no cromática para daltonismo.
  - **Acceso total por teclado de macOS:** `Tab` nunca se intercepta y `Espacio` solo activa el paneo cuando el lienzo es el primer respondedor; el modo enfoque utiliza `⌃⌘F` y `Esc` cierra paneles flotantes y dinámica del útil.
  - ***Reducir movimiento* completo:** todas las transiciones y animaciones SwiftUI y del modelo (menú radial, popovers, *toasts*, deslizadores y barra de herramientas) respetan `accessibilityReduceMotion`, junto con *Reducir transparencia*, *Aumentar contraste*, temas neutros (*Claro piedra* / *Oscuro neutro*) y disposición *Diestro* / *Zurdo*.
  - **Catálogo bilingüe `Localizable.xcstrings` (`es` / `en`):** 832 entradas sincronizadas con `defaultLocalization: "es"` y formateo numérico sensible a la configuración regional.

---

## Atajos bimanuales y gestos

Los atajos se generan desde `ShortcutsCatalog` como fuente única de verdad (menús nativos y guía `⌘/`). Los atajos de una sola letra (`B`, `P`, `W`, `D`, `I`, `R`, `F`, `0`, `1–6`, `[`, `]`) y `Espacio` operan únicamente cuando el lienzo tiene el foco y no hay un campo de texto o panel transitorio activo; `Tab` nunca se intercepta y queda libre para el acceso total por teclado de macOS.

| Atajo / Gesto | Ámbito | Acción |
| --- | --- | --- |
| `B` | Lienzo | Abrir o cerrar la Galería de 20 útiles |
| `1` – `6` | Lienzo | Cambiar entre los 6 útiles favoritos |
| `[` / `]` | Lienzo | Reducir / aumentar tamaño del útil |
| `⌥ (Option)` + arrastrar | Gesto | Ajustar tamaño del útil (horizontal) y agua / humedad (vertical) en vivo |
| `Clic derecho` / botón del lápiz | Gesto | Menú radial rápido Brújula de cristal |
| Doble toque Apple Pencil (Sidecar) | Gesto | Alternar entre útil activo y Pincel de Agua |
| Extremo borrador del lápiz | Gesto | Esponja porosa (acuarela) o Borrador moldeable (grafito) |
| `Esc` | Lienzo / Panel | Cerrar menú radial, dinámica del útil, galería o paleta |
| `P` | Lienzo | Desplegar o plegar la paleta |
| `Mantener pulsado / arrastrar` (centro del riñón) | Paleta riñón | Abrir degradado cromático en vivo (*Espectro* / *Armonía* / *Tono*; `Espacio`/clic der. cambia modo, rueda ajusta dilución, `Esc` cancela) |
| `⌥ + Clic` (pocillo o perla reciente) | Paleta riñón | Mezclar un toque (`+35 %`) en la receta activa |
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

El núcleo pictórico y físico se compila en **Rust + `wgpu` (Metal)** y se enlaza estáticamente con el shell nativo **macOS Swift 6 (AppKit + SwiftUI)** mediante un ABI C mínimo y validado generado con `cbindgen` ([ADR-0001](./docs/adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)). Consulta el diagrama completo del flujo y el árbol detallado de módulos en [`docs/architecture.md`](./docs/architecture.md).

```text
.
├── crates/
│   ├── engine-core/    # Kubelka-Munk 8 bandas, 14 pigmentos calibrados, NNLS, 4 soportes, perfiles ICC y propiedades espectrales
│   ├── engine-stroke/  # Filtro 1€, suavizado circular, spline Catmull-Rom con azimut completo y emisor de los 20 útiles
│   ├── engine-media/   # Contrato MediumModule/LayerMedium, piscinas dispersas + agua f32, RB-GS SOR, Curtis §4.3 y porcelana 672×672
│   ├── engine-gpu/     # Motor modular (engine/*, gpu_context, stroke_undo, export), cachés dispersas, LRU/LZ4, .avpp, benchmarks y goldens ΔE
│   └── engine-ffi/     # Biblioteca estática C ABI modular (`libavpp_engine.a`, AvppStatus, TryFrom u32/u8) y cabecera (`avpp_engine.h`)
├── apps/macos/
│   ├── Package.swift   # Paquete Swift 6 (defaultLocalization: "es", enlaza target/release por defecto)
│   ├── Resources/      # Info.plist, AVeryPersonalPainter.entitlements, AppIcon.icns y texturas
│   ├── Sources/        # Core modular (EngineFileIOActor, Localizable.xcstrings es/en) + Shell nativo 120 Hz AQUA • Atelier
│   └── Tests/          # Suites Swift Testing (lógica Core, ABI/errores FFI, localización y pruebas headless Swift↔Rust)
├── fuzz/               # Workspace aislado cargo-fuzz / libFuzzer (`load_avpp`, `decode_tile_blob`, `decode_tray_blob`)
├── scripts/            # Compilación Rust + cbindgen, empaquetado/notarización `.app`/`.dmg` y verificación supply-chain
└── docs/               # Arquitectura (`architecture.md`), benchmarks (`perf.md`), diagnóstico y ADRs (0001–0009)
```

---

## Compilación local, pruebas y benchmarks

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

### Comandos verificados

```bash
# 1. Compilar y empaquetar AVeryPersonalPainter.app y el instalador .dmg en dist/
./scripts/package-macos.sh --release --dmg

# 2. Formato, lint y todas las pruebas Rust (incluidas pruebas GPU headless, física, VRAM, propiedades y goldens ΔE)
cargo fmt --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --release --locked --workspace

# 3. Ejecutar la suite de regresión visual golden (CIELAB ΔE contra crates/engine-gpu/tests/golden/*.png)
cargo test --release --locked -p engine-gpu --test golden_visual_regression

# 4. Compilar la biblioteca FFI y el shell macOS Swift 6 (target/release por defecto)
cargo build --release --locked -p engine-ffi
AVPP_RUST_PROFILE=release swift build --package-path apps/macos

# 5. Ejecutar las pruebas Swift 6 (Xcode; o CLT con -plugin-path explícito)
AVPP_RUST_PROFILE=release swift test --package-path apps/macos
# Con Command Line Tools independientes si SwiftPM no localiza TestingMacros automáticamente:
AVPP_RUST_PROFILE=release swift test --package-path apps/macos \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# 6. Verificar cadena de suministro completa (advisories, bans, licenses, sources)
./scripts/verify-licenses.sh

# 7. Ejecutar benchmarks GPU reproducibles (ver resultados y metodología en docs/perf.md)
cargo run --release --locked -p engine-gpu --example perf_bench
cargo run --release --locked -p engine-gpu --example round2_bench

# 8. Ejecutar fuzzing coverage-guided con cargo-fuzz / nightly (ver detalles en fuzz/README.md)
cargo +nightly fuzz run load_avpp -- -max_total_time=60 -rss_limit_mb=2048
```

---

## Apertura en macOS y distribución

- **Lanzamientos oficiales (`v*`):** las versiones publicadas desde etiquetas en GitHub Releases se compilan en entorno limpio sin caché compartida, se firman de adentro hacia afuera con **Apple Developer ID** (Hardened Runtime + *entitlements* mínimos), se notarizan mediante `notarytool` y llevan el ticket grapado (`stapler`) tanto en `AVeryPersonalPainter.app` (en `.app.zip` y dentro del `.dmg`) como en el propio `.dmg`. Los lanzamientos por etiqueta fallan en cerrado si faltan credenciales de firma/notarización.
- **Compilaciones locales de desarrollo (firma *ad-hoc*):** al ejecutar `./scripts/package-macos.sh` sin `--sign-identity`, el paquete se firma localmente en modo *ad-hoc*. Si transfieres una compilación local firmada en *ad-hoc* y Gatekeeper muestra aviso, puedes abrirla con clic derecho → **Abrir** o limpiar la cuarentena con:

```bash
xattr -dr com.apple.quarantine /Applications/AVeryPersonalPainter.app
```

---

## Documentación, seguridad y licencia

- **Licencia:** [Apache License 2.0](./LICENSE) — consulta las atribuciones y procedencia de calibración espectral en [NOTICE](./NOTICE) y la política de dependencias en [ADR-0002](./docs/adr/0002-apache-2-license-and-permissive-oss-policy.md).
- **Arquitectura:** [`docs/architecture.md`](./docs/architecture.md)
- **Sistema de diseño (Apple HIG · Liquid Glass):** [`DESIGN.md`](./DESIGN.md)
- **Rendimiento y benchmarks reproducibles:** [`docs/perf.md`](./docs/perf.md)
- **Fuzzing de parsers no confiables:** [`fuzz/README.md`](./fuzz/README.md)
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
  - [ADR-0007 · Arquitectura de ventana y documento único en v1](./docs/adr/0007-single-window-single-document-v1.md)
  - [ADR-0008 · Exportación OpenRaster por capas mediante filtros en contexto](./docs/adr/0008-layered-openraster-export-in-context-layer-filters.md)
  - [ADR-0009 · Canal de reserva / fluido de enmascarar por capa](./docs/adr/0009-masking-fluid-reserve-channel.md)
