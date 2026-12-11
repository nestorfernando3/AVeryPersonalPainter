# Arquitectura de AVeryPersonalPainter

**AVeryPersonalPainter** combina un motor portátil de física y colorimetría espectral en **Rust + `wgpu` (WGSL / Metal)** con una interfaz nativa de **macOS en Swift 6 (AppKit + SwiftUI)** enlazados estáticamente a través de un ABI C estrecho ([ADR-0001](./adr/0001-hybrid-rust-wgpu-swift-macos-stack.md)).

---

## 1. Flujo principal del fotograma

Desde el contacto del lápiz o trackpad hasta el píxel Display P3 en pantalla, cada interacción recorre cuatro etapas bien acotadas: **trazo → simulación → composición espectral → presentación**.

```mermaid
flowchart LR
    subgraph macOS["Shell nativo macOS (Swift 6 · AppKit + SwiftUI)"]
        IN["Entrada 120–240 Hz\nNSEvent / Pencil / Trackpad\n(CanvasNSView)"]
        UI["Estado y UI de estudio\n(StudioModel, Paleta, Capas)"]
        DL["CADisplayLink bajo demanda\n120 Hz activo · 0 Hz en reposo"]
    end

    subgraph FFI["Frontera C ABI estática (engine-ffi · libavpp_engine.a)"]
        ABI["avpp_engine.h\n(cbindgen · catch_unwind · enteros validados)"]
    end

    subgraph Rust["Motor portátil Rust + wgpu (Metal)"]
        ST["1. Trazo (CPU · engine-stroke)\nFiltro 1€ · Catmull-Rom por arco\nBrushTipEmitter → FootprintDab (64 B)"]
        SIM["2. Simulación física (GPU · engine-media)\nPiscinas dispersas 64×64 (Storage Buffers)\nFlujo 32×32 Jacobi 3× · Agua 64×64\nTransporte 16 slots · Grafito RG16F"]
        COMP["3. Composición espectral (GPU · engine-gpu)\nKubelka-Munk 8 bandas + Saunderson\nbelow_cache_RT / capa activa / above_cache_RT\nLinear Display P3 + mipmaps sucios"]
        PRES["4. Presentación y E/S (engine-gpu)\nViewport CAMetalLayer Display P3\nDeshacer CoW LZ4 · .avpp · Export PNG/JPEG"]
    end

    IN --> ABI
    UI --> ABI
    DL --> ABI
    ABI --> ST
    ST --> SIM
    SIM --> COMP
    COMP --> PRES
    PRES -. "CAMetalLayer drawable" .-> DL
```

---

## 2. Mapa de módulos del monorepo

### Crates Rust (`crates/`)

| Crate | Responsabilidad principal | Módulos clave |
| --- | --- | --- |
| **`engine-core`** | Dominio puro sin GPU: matemática espectral **Kubelka-Munk de 2 constantes en 8 bandas** (`400–700 nm`), corrección de Saunderson, colorimetría Display P3 / OKLCh, muestreo físico **NNLS**, catálogo de 14 pigmentos + 2 personalizados, perfiles de los 18 útiles, 4 soportes procedurales de algodón (`1024×1024`) y perfil ICC Display P3. | `spectral.rs`, `pigment.rs`, `nnls.rs`, `support.rs`, `icc.rs` |
| **`engine-stroke`** | Procesamiento de entrada en CPU: filtro adaptativo **1€** (posición, presión, altitud y ángulos circulares), suavizado circular, reconstrucción spline *Catmull-Rom* centrípeta remuestreada por longitud de arco y emisor de huellas deformables (`FootprintDab`, 64 bytes). | `one_euro.rs`, `smoothing.rs`, `emitter.rs` |
| **`engine-media`** | Memoria dispersa de *tiles* `64×64` en *slabs* de `Storage Buffers` (`f16` empaquetado), solver híbrido de acuarela fluida de 3 capas, grafito seco insoluble + borrador moldeable, recursos GPU del soporte de algodón y mesa de mezcla cerámica GPU (`672×672`). | `tile_pool.rs`, `watercolor.rs`, `mixing_tray.rs`, `support_gpu.rs`, `shaders/*.wgsl` |
| **`engine-gpu`** | Orquestador del motor (`WatercolorEngine`), pila de capas húmedas independientes ([ADR-0003](./adr/0003-independent-wet-layers-single-active-simulation.md)), compositor espectral en 3 niveles y renderizado de *viewport*, historial de deshacer *Copy-on-Write* LZ4 por *tiles*, persistencia atómica `.avpp` y exportación paralela PNG (8/16-bit Display P3 / sRGB) y JPEG ([ADR-0006](./adr/0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)). | `lib.rs`, `compositor.rs`, `snapshot.rs`, `document.rs`, `shaders/*.wgsl`, `examples/{perf_bench,round2_bench}.rs` |
| **`engine-ffi`** | Biblioteca estática C (`libavpp_engine.a`) y definición del ABI expuesto hacia macOS, con barrera `catch_unwind` y generación automática de cabecera mediante `cbindgen`. | `src/`, `cbindgen.toml` |

### Shell nativo macOS (`apps/macos/`)

| Target SwiftPM | Responsabilidad principal |
| --- | --- |
| **`CAvppEngine`** | Target de librería del sistema que envuelve la cabecera generada [`avpp_engine.h`](../apps/macos/Sources/CAvppEngine/include/avpp_engine.h) y `module.modulemap`. |
| **`AVeryPersonalPainterCore`** | Puente `@MainActor` hacia el ABI C (`EngineBridge`), modelo de estado del estudio (`StudioState`), autoguardado de recuperación (`AutosaveManager`), catálogo de atajos y documentos recientes (`RecentDocumentsStore`). |
| **`AVeryPersonalPainter`** | Ejecutable nativo AppKit + SwiftUI: vista de lienzo `CanvasNSView` con `CAMetalLayer` Display P3 y `CADisplayLink` bajo demanda, mesa de mezcla `MixingTrayCanvasView` compuesta en GPU, interfaz AQUA • Atelier (Liquid Glass en macOS 26+ con respaldo óptico en macOS 14–15), menús, paneles y hojas modales. |
| **`AVeryPersonalPainterTests`** | Pruebas unitarias Swift 6 sobre la lógica de `AVeryPersonalPainterCore`. |

---

## 3. Pipeline GPU en detalle

### 3.1 Memoria dispersa por *tiles* (`engine-media/src/tile_pool.rs`)
Cada lienzo se divide en una rejilla de *tiles* de `64×64` px (p. ej. `32×32 = 1024` tiles en 2K; `64×64 = 4096` tiles en 4K). Los canales se asignan bajo demanda por familia:
- **`FluidHalf`** (`32×32`, `RGBA16F` *ping-pong*): velocidad `(u, v)`, presión y divergencia a mitad de resolución.
- **`FluidFull`** (`64×64`, `RGBA16F` *ping-pong*): agua libre (`free_w`), agua capilar (`cap_w`), máscara húmeda y borde de evaporación.
- **`WetConcBank(0..4)`** y **`SettledConcBank(0..4)`** (`64×64`, `RGBA16F`): bancos perezosos de 4 *slots* de pigmento (hasta 16 pigmentos simultáneos).
- **`DryRt`** (`64×64`, `4×RGBA16F` multi-*slab*): par óptico estratificado $(R(\lambda), T(\lambda))$ en 8 bandas para el pigmento fijado.
- **`Graphite`** (`64×64`, `RG16F`): densidad y bruñido de grafito/carboncillo aislados de la acuarela.

### 3.2 Shaders WGSL por pase
1. **Deposición de trazo (`brush_dab.wgsl`):** proyecta cada `FootprintDab` sobre los *tiles* intersectados, transfiriendo agua y pigmento con el depósito vivo del pincel (o depositando/borrando grafito en `Graphite` cuando `DAB_FLAG_DRY_MEDIA` está activo).
2. **Hidrodinámica a media resolución (`fluid_half.wgsl`):** gravedad 360°, difusión viscosa, divergencia y proyección de presión con **Jacobi 3× fusionado en memoria compartida** (`2` despachos para `6` iteraciones).
3. **Agua y capilaridad (`fluid_full.wgsl`):** advección conservativa en caras, absorción al papel, evaporación y borde de secado con cachés de halo `10×10` y salida temprana en bloques secos.
4. **Transporte de pigmentos (`pigment_transport_multi.wgsl` / `pigment_transport.wgsl`):** advecta hasta 4 bancos (16 *slots*) en un único despacho cuando Metal expone `≥ 17` buffers de almacenamiento, aplicando granulación, asentamiento, rehumedecimiento selectivo por tinción y horneado a `dry_RT`.
5. **Composición espectral (`bake_level_cache.wgsl`, `composite_dirty_tiles.wgsl`):** combina la pila de capas en 8 bandas mediante Kubelka-Munk vectorizado (`km_vec4_rt`), luz rasante sobre el relieve del papel y Saunderson dependiente del agua, generando una textura `Rgba16Float` en **Linear Display P3** y actualizando únicamente los *mipmaps* del rectángulo sucio.
6. **Presentación (`viewport.wgsl`):** transforma el pliego en $O(1)$ (paneo, zoom, rotación, volteo espejo), aplica la sombra física del pliego y emite al `CAMetalLayer` Display P3.
7. **Mesa de mezcla (`mixing_tray.wgsl`):** ejecuta mezcla sustractiva sobre porcelana `672×672` con geometría, normales y SDF de pocillos precalculados una sola vez en GPU.

---

## 4. Persistencia, deshacer y privacidad

- **Deshacer *Copy-on-Write* LZ4 (`snapshot.rs`, `lib.rs`):** antes de modificar un *tile*, el motor captura los canales afectados (o solo `Graphite` en ruta rápida para medios secos) de forma asíncrona en el mismo `CommandEncoder` y comprime únicamente los canales que realmente cambiaron con LZ4.
- **Formato `.avpp` (`document.rs`):** contenedor ZIP *STORE* (sin doble compresión) escrito atómicamente mediante archivo temporal hermano + `sync_all` + `rename`, con `manifest.json`, `preview.png`, canales de *tiles* en LZ4 (`AVPT`) y estado de la mesa de mezcla (`AVPM`).
- **Exportación en *streaming* (`document.rs`):** lee la textura `Rgba16Float` lineal Display P3 mediante tablas LUT `f16`, comprime bandas PNG en paralelo (`flate2` + combinación exacta `adler32_combine`) incrustando perfil ICC Display P3 o aplicando mapeo perceptual OKLCh a sRGB.
- **Privacidad por diseño:** ninguna capa del monorepo incluye clientes HTTP, analítica ni telemetría; toda la computación y almacenamiento son estrictamente locales.

---

## 5. Limitaciones arquitectónicas conocidas (hoja de ruta)

Consulta [`docs/DIAGNOSTICO-MEJORAS.md`](./DIAGNOSTICO-MEJORAS.md) y las secciones *Estado actual* de [ADR-0004](./adr/0004-eight-band-kubelka-munk-slots-and-stratified-dry-layers.md) y [ADR-0005](./adr/0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md) para el detalle completo de los frentes activos:
- **VRAM en 4K:** las cachés `below_cache_RT` y `above_cache_RT` son aún densas (`~1,34 GiB` fijos en 4K) y la paginación LRU/LZ4 de capas inactivas está prevista para Fase 2.
- **Contrato `MediumModule`:** `WatercolorMedium` aún gestiona tanto acuarela como grafito de forma concreta; desacoplar medios polimórficos está programado para Fase 2.
- **E/S fuera del hilo principal:** la migración de guardado, autoguardado y exportación fuera de `@MainActor` en macOS corresponde a Fase 1.
