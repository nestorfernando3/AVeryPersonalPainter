# Registro de cambios (Changelog)

Todos los cambios relevantes de **AVeryPersonalPainter** se documentan en este archivo siguiendo el formato [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) y [Versionado Semántico](https://semver.org/lang/es/).

---

## [Sin publicar]

### Rendimiento (Optimización integral · Rondas 1 y 2)

#### Shaders WGSL y simulación fluida en Metal (`engine-media` / `engine-gpu`)
- **Solver de presión Jacobi fusionado 3× en memoria compartida (`fluid_half.wgsl`):** el nuevo núcleo `fluid_half_jacobi_3x` (`@workgroup_size(16, 16, 1)` con halo `22×22` de `7.7 KiB`) ejecuta 3 iteraciones exactas de Jacobi por despacho, reduciendo la proyección de presión de 6 despachos a **2 despachos** (3× menos tráfico global).
- **Transporte de pigmentos multibanco fusionado (`pigment_transport_multi.wgsl`):** nuevo shader que procesa hasta los 4 bancos activos (16 *slots* de pigmento) en **un único despacho de cómputo** cuando el adaptador soporta `≥ 17` buffers de almacenamiento (Apple Silicon Metal), compartiendo `sh_ff`, `sh_h`, `sh_vel`, flujos `FaceHydro` y cálculo de asentamiento/rehumedecimiento entre bancos.
- **Coalescencia de simulación en un solo `ComputePass` (`watercolor.rs`, `lib.rs`):** las ráfagas de varios subpasos y los 30 pasos de `dry_instantly()` se agrupan en **1 único `MTLComputeCommandEncoder`** (hasta 420 veces menos cambios de pase en secado instantáneo), reduciendo `dry_instantly()` en 4K de `505.7 ms` a **`147–151 ms`** (**3.4× más rápido**).
- **Cachés de halo `10×10` y salida temprana de bloques secos:** añadidos en `fluid_half.wgsl`, `fluid_full.wgsl` y `pigment_transport.wgsl` mediante banderas `atomicOr` por *workgroup*, recortando lecturas globales redundantes y evitando cómputo sobre bloques secos.
- **Kubelka-Munk vectorizado y compositor acelerado (`common.wgsl`, `composite_dirty_tiles.wgsl`, `bake_level_cache.wgsl`):** `km_vec4_rt` sin ramas (elimina 24 ramificaciones escalares por píxel), evaluación única de `low_freq_sheet_variation` por píxel en el estencil de luz rasante (ahorra 48 llamadas `hash21`/px), bisección cartesiana OKLab sin trigonometría y caché compartida de menisco húmedo (`sh_fw`).
- **Geometría de porcelana precalculada (`mixing_tray.wgsl`, `mixing_tray.rs`):** la forma, normales, glaseado, `well_id` y base Display P3 de la mesa de mezcla `672×672` se precalculan una sola vez en GPU con rechazo de caja delimitadora y ruta rápida de 1 lectura para píxeles limpios.

#### Orquestación `wgpu`, arranque, deshacer CoW y vistas previas (`engine-gpu` / `engine-media`)
- **Deslizador de calidez del papel instantáneo y caché GPU de soportes (`support_gpu.rs`, `lib.rs`):** actualización in-place del uniforme mediante `RwLock<SupportDescriptor>` y caché `(SupportKind, u64)` de texturas GPU (calidez `20×` pasa de `2,233.5 ms` a **`9.2 ms`** envío / **`48.8 ms`** sincronización GPU completa; cambio de soporte en caché **44×–812× más rápido**; redimensión 4K de `111.7 ms` a **`1.7 ms`** envío).
- **Cachés de `BindGroup` y pirámide de *mipmaps* incremental (`watercolor.rs`, `compositor.rs`):** `MediumBindGroupCache` para buffers *ping-pong*, caché de 8 ranuras en el compositor y regeneración de *mipmaps* restringida al rectángulo sucio (`flush_dirty_tiles_to_gpu_with_bounds`), acelerando la pintura 4K alejada de `404.0 ms` a **`129–138 ms`** (**3.1× más rápido**).
- **Arranque paralelo del motor (`lib.rs`):** la síntesis procedural del algodón `1024×1024` corre en paralelo con la inicialización de `wgpu`/Metal y la compilación concurrente de pipelines (`WatercolorPipelines`, `SpectralCompositor`+`ViewportRenderer`, `CeramicMixingTray`), reduciendo el arranque 2K de `156.4 ms` a **`50.6 ms`** (**3.1× más rápido**).
- **Deshacer CoW LZ4 sin pausas + ruta rápida de medios secos (`lib.rs`):** captura asíncrona *before-tile* codificada en el mismo `CommandEncoder` del fotograma (cero `device.poll` durante el trazo), captura exclusiva del canal `Graphite` (`16 KiB`/tile en vez de 12 canales) para grafito/carboncillo/borrador sobre capas secas (**12.5× más rápido**: `221 ms → 17.7 ms` en 60 fotogramas), y comparación previa en bruto antes de LZ4 para omitir compresión en canales intactos.
- **Vistas previas de los 18 útiles en un solo codificador (`tile_pool.rs`, `compositor.rs`, `lib.rs`):** limpieza en sitio sin liberar buffers (`clear_preserving_pools`), caché de `BindGroup` de 25 enlaces en `StandalonePreviewScratch`, fusión de limpieza + trazo + simulación + composición + lectura en un solo envío y conversión directa `f16 → Display P3 RGBA8` por tabla LUT (`181.5 ms → 93.1 ms`, `~5.2 ms` por tarjeta Retina `420×96`).

#### Exportación 4K, formato `.avpp` y CPU (`engine-core` / `engine-gpu`)
- **Exportación PNG paralela en *streaming* directo desde `f16` (`document.rs`, `compositor.rs`):** nuevo codificador PNG RFC-1950/1951/2083 multihilo (`flate2` con `FlushCompress::Sync`/`Finish`, combinación exacta `adler32_combine` y CRC-32 por banda en paralelo) que lee directamente la textura `Rgba16Float` mapeada mediante tablas LUT `f16` residentes en L1/L2 (`64 KiB` / `128 KiB`), eliminando el buffer intermedio de `256 MB` `Vec<f32>` y el búfer descomprimido de fotograma completo:
  - **4K PNG 8-bit Display P3 + ICC:** `3,582.1 ms → 55.7–71.1 ms` (**50×–64× más rápido**).
  - **4K PNG 16-bit Display P3 + ICC:** `6,070.2 ms → 123.8–140.4 ms` (**43×–49× más rápido**).
  - **4K JPEG sRGB perceptual (OKLCh):** `483.5 ms → 68.8–72.9 ms` (**6.6×–7.0× más rápido**).
- **Guardado y carga `.avpp` de cero copias intermedias (`tile_pool.rs`, `document.rs`, `lib.rs`):** compresión LZ4 paralela directa desde el staging mapeado (`capture_layer_tile_lz4`), descompresión paralela hacia un único buffer `mapped_at_creation` con prereserva de piscinas (`restore_layer_tile_lz4`), validación rápida de `preview.png` al abrir (`load_avpp_for_engine`) y eliminación de la composición vacía redundante al cargar:
  - **4K `.avpp` Guardar:** `236.2 ms → 32.8–47.9 ms` (**5×–7× más rápido**).
  - **4K `.avpp` Abrir:** `339.3 ms → 59.2–67.5 ms` (**5×–5.7× más rápido**).
- **Síntesis de algodón y matemática espectral en CPU (`support.rs`, `spectral.rs`):** envoltura sin ramas y paralelización determinista de la generación de papel `1024×1024` (`125.2 ms → 21.2 ms`, **5.9× más rápido**); matriz espectral Display P3 en `const fn` y bisección OKLab cartesiana sin trigonometría.

#### Shell nativo macOS Swift 6 / AppKit / CoreAnimation y empaquetado
- **`CADisplayLink` bajo demanda (`CanvasNSView.swift`, `EngineBridge.swift`, `StudioState.swift`):** presentación a 120 Hz ProMotion durante trazos, gestos o simulación húmeda activa y pausa automática a **0 Hz** en reposo seco (cero consumo GPU/CPU inactivo).
- **Mesa de mezcla de porcelana 100 % compuesta en GPU (`MixingTrayCanvasView.swift`):** migrada a `layerContentsRedrawPolicy = .never` con `CALayer.contents` filtrado por hardware y subcapas `CAShapeLayer` cacheadas centradas en `(0, 0)` para el bisel, previsualización de arrastre y los 4 cursores interactivos (cero redibujados software `CGContext` de `672×672` a 240 Hz).
- **Cursores de lienzo sin asignaciones y paleta Display P3 rasterizada (`CanvasNSView.swift`, `AquaKidneyPaletteView.swift`, `EngineBridge.swift`):** rutas de cursor centradas en `(0, 0)` con clave visual cacheada, presión `@Observable` acotada al popover abierto, lectura directa sin doble copia en `renderMixingTrayImage()` y `.drawingGroup(colorMode: .extendedLinear)` en la paleta riñón.
- **Binario y paquete de lanzamiento optimizados (`Cargo.toml`, `scripts/package-macos.sh`):** poda de *backends* `wgpu` por plataforma (solo Metal en macOS), `lto = "fat"`, `strip = "debuginfo"`, `-Xlinker -dead_strip`, `strip -x` y compresión DMG `zlib-level=9`:
  - **Ejecutable Mach-O:** `17 MB → 9.6 MB` (**-43.5 %**).
  - **Paquete `.app`:** `19 MB → 12 MB` (**-36.8 %**).
  - **Instalador `.dmg`:** `8.0 MB → 6.6 MB` (**-17.5 %**).

### Pruebas
- Añadidas pruebas unitarias para `adler32_combine` y verificación *bit-exact* de ida y vuelta del codificador PNG paralelo multihilo (8-bit Display P3 + ICC, 16-bit Display P3 + ICC y 8-bit sRGB).

---

## [0.2.0-beta.1] — Studio MVP (AQUA • Atelier)

### Añadido
- **Interfaz nativa AQUA • Atelier en Liquid Glass** (macOS 26+ con respaldo óptico en macOS 14–15): entorno traslúcido esmerilado con pliego de algodón Display P3 100 % opaco, composición simétrica de 4 zonas (*Diestro* / *Zurdo*), paleta riñón transparente, 4 deslizadores de gota con detentes hápticos, menú radial *Brújula de cristal* de 8 sectores y panel flotante *Imagen de referencia* (`⇧⌘R`) con estudios de valor y muestreador físico.
- **Motor físico Kubelka-Munk de 8 bandas y 16 *slots*:** 14 pigmentos calibrados en 3 estuches curados + 2 *slots* personalizados (`+`), 18 útiles pictóricos en la Galería (`B`) con vistas previas GPU Retina reales (10 acuarelas, 3 gouache/tinta, 5 grafito/secos), 4 soportes de algodón, gravedad 360°, pausa/secado instantáneo y muestreo físico NNLS.
- **Mesa de mezcla de porcelana (`672×672`)** con 4 modos (*Mezclar*, *Agua*, *Esponja*, *Muestrear*), 8 pocillos de mezclas guardadas, vaso de agua (`W`) y arrastre de pastillas con ajuste SDF a cada pocillo.
- **Capas húmedas independientes** con simulación activa única (ADR-0003), modos de fusión óptica, deshacer *Copy-on-Write* LZ4 por *tiles* (ADR-0006), formato nativo atómico `.avpp` y exportación en 5 formatos (PNG 8/16-bit Display P3, PNG 8-bit sRGB perceptual, JPEG Display P3/sRGB).
- **Empaquetado macOS y CI:** firma *ad-hoc* / Developer ID, instalador `.dmg`, verificación estricta de licencias permisivas (`cargo deny`, ADR-0002) y flujos de GitHub Actions.
