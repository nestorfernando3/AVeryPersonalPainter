# Investigación de stack nativo de escritorio (GPU, ventana, entrada de tableta y UI)

- **Ticket**: [nestorfernando3/AVeryPersonalPainter#5](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/5)
- **Fecha de verificación de fuentes primarias**: 10 de diciembre de 2026
- **Alcance**: Comparación basada estrictamente en fuentes primarias (repositorios oficiales, código fuente, pull requests, documentación oficial de APIs y archivos `LICENSE`) entre los ecosistemas nativos **Rust**, **C++** y **Swift (macOS)** para construir **AVeryPersonalPainter**, un **estudio pictórico** nativo orientado a simulación física en tiempo real (acuarela fluida, grafito seco, mezcla sustractiva de **pigmentos** y grano de **soporte**) con **ligereza** visual y operativa.

---

## 1. Resumen ejecutivo

La investigación directa sobre el código fuente actual de los tres ecosistemas revela una asimetría técnica determinante para un **estudio pictórico** centrado en Apple Silicon y tableta gráfica:

1. **En Rust puro, la capa GPU (`wgpu` v31) es de primer nivel, pero la entrada de tableta en macOS sigue incompleta en toda la pila basada en `winit`.**
   - `winit` estable (`v0.30.13`) carece de soporte de presión/inclinación de tableta en escritorio.
   - `winit` `v0.31.0-beta.5` (`master`) incorporó [`TabletToolData`](https://github.com/rust-windowing/winit/blob/master/winit-core/src/event.rs) para Web, Windows y Wayland ([PR #4318](https://github.com/rust-windowing/winit/pull/4318)), pero **el backend de macOS (`winit-appkit`) sigue sin soporte de tableta fusionado** ([PR #4593](https://github.com/rust-windowing/winit/pull/4593) abierto desde julio de 2026), el backend X11 sigue sin fusionar ([PR #4633](https://github.com/rust-windowing/winit/pull/4633)) y el backend de Windows reporta presión/inclinación bloqueadas por frame en paquetes históricos ([issue #4741](https://github.com/rust-windowing/winit/issues/4741), [PR #4742](https://github.com/rust-windowing/winit/pull/4742)).
   - Por herencia directa, **`egui`**, **`iced`**, **`Slint`** y **`floem`** tampoco ofrecen soporte listo para producción de tableta gráfica en macOS; **`tao`** y **`GPUI`** solo exponen presión de trackpad Force Touch; y **`octotablet`** no implementa macOS.
2. **En C++, existen dos rutas reales para tableta multiplataforma, con perfiles opuestos de UI y licencia.**
   - **`SDL3`** (`release-3.4.22`, licencia `Zlib`) ya entrega una API de lápiz excelente y ligera ([`SDL_pen.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_pen.h)) en macOS, Windows, Wayland y X11, además de [`SDL_gpu.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_gpu.h) con compute shaders sobre Metal/Vulkan/D3D12. Sus brechas verificadas: no incluye toolkit de UI, no desactiva la coalescencia en Cocoa por defecto, y en Windows usa solo Windows Ink `WM_POINTER` sin Wintab ([issue #14498](https://github.com/libsdl-org/SDL/issues/14498)) ni historial `GetPointerFramePenInfoHistory`.
   - **`Qt 6`** (`v6.12.1`, `LGPL-3.0` / `GPL-2.0` / `GPL-3.0` / Comercial) sigue siendo el único framework multiplataforma con soporte dual **Wintab + Windows Ink**, Cocoa, Wayland y X11 en [`QTabletEvent`](https://doc.qt.io/qt-6/qtabletevent.html), pero impone un despliegue más pesado, requisitos de enlace dinámico LGPLv3 (o adopción de GPLv3), una API GPU (`QRhi`) sin garantía de estabilidad binaria/fuente ([`qrhi.h`](https://github.com/qt/qtbase/blob/dev/src/gui/rhi/qrhi.h)) y mayor fricción para lograr la **ligereza** nativa de macOS.
3. **En Swift nativo para macOS (`Metal` + `AppKit`/`SwiftUI`), la entrada de tableta, el rendimiento GPU en Apple Silicon y la estética minimalista alcanzan el techo técnico disponible hoy.**
   - Acceso directo a [`NSEvent.isMouseCoalescingEnabled = false`](https://developer.apple.com/documentation/appkit/nsevent/ismousecoalescingenabled) (flujo crudo de 200–300+ Hz sin coalescencia del SO), todos los ejes de lápiz (`pressure`, `tilt`, `rotation`, `tangentialPressure`), doble toque de Apple Pencil vía Sidecar ([`NSResponder.changeMode(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/changemode(with:))), sincronización ProMotion de 120 Hz mediante [`CAMetalDisplayLink`](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink), memoria unificada cero-copia en Apple Silicon y una interfaz de **ligereza** nativa con `SwiftUI` + `NSView` Metal.

**Recomendación principal (para decisión en ticket #8):**
- **Si se desea preservar portabilidad real a Windows/Linux sin sacrificar calidad en macOS (Recomendación #1 — Arquitectura híbrida)**: construir el **núcleo de simulación física, pigmentos, trazo y shaders de cómputo en Rust + `wgpu` (WGSL)** y envolverlo en un **shell nativo macOS en SwiftUI + AppKit (`NSView` con `CAMetalLayer` vía `SurfaceTargetUnsafe::CoreAnimationLayer` y `NSEvent` directo)** a través de una frontera FFI estrecha (`cbindgen` / `UniFFI`). En macOS se obtiene calidad 100% nativa; en una fase futura Windows/Linux se añade un shell fino (`SDL3` o `Qt 6`) reutilizando íntegro el motor físico y los shaders.
- **Si en el ticket #8 se acepta macOS-first / macOS-only para v1 (Recomendación #2 — Máxima simplicidad e integración Metal/iPadOS)**: **Swift 6 + Metal nativo (MSL) + SwiftUI/AppKit**, aprovechando la interoperabilidad bidireccional nativa Swift–C/C++ para reutilizar librerías OSS en C/C++ sin capa de traducción GPU ni FFI Rust↔Swift.
- **Si Windows y Linux son obligatorios desde el primer día de v1 (Recomendación #3)**: **C++20 + Qt 6 (Qt Quick/QML + `QTabletEvent`) + capa GPU propia sobre `SDL_gpu` o `wgpu-native`** (evitando acoplar los shaders críticos a `QRhi`), asumiendo distribución bajo LGPLv3 dinámico o GPLv3.

---

## 2. Requisitos técnicos base del estudio pictórico

Para evaluar objetivamente los stacks frente a las metas de AVeryPersonalPainter:

- **Simulación física en GPU a 60–120 fps en soportes 2K–4K** (`2048×2048` a `4096×4096`): requiere *compute shaders* eficientes con ping-pong de texturas en coma flotante (`rgba16float` / `rgba32float` para capas de agua, velocidad, presión, **pigmento** y absorción en el **soporte**), lectura/escritura en texturas de almacenamiento (*storage textures*) y mínima sobrecarga de transferencia CPU→GPU para paquetes de trazo.
- **Entrada de tableta gráfica de primera clase**:
  - Presión continua (`0.0–1.0`), inclinación (`tiltX`/`tiltY`, derivable a acimut y altitud), rotación axial (*barrel rotation* en lápices tipo Wacom Art Pen), presión tangencial, botones laterales y detección de borrador (*eraser tip*).
  - **Alta frecuencia real (200–300+ Hz)**: las tabletas Wacom, Huion y XP-Pen emiten paquetes mucho más rápido que el refresco de pantalla (60–120 Hz). Si el SO o el framework fusiona (*coalesces*) eventos por frame, las curvas rápidas se poligonizan y se pierde la fidelidad física al depositar agua o grafito sobre el grano del **soporte**.
  - Compatibilidad con **Wacom, Huion, XP-Pen** y **Apple Pencil vía Sidecar** en macOS.
- **Ligereza de interfaz**: un **soporte** protagonista sin ruido visual, **paleta física** limpia, controles mínimos de alta calidad tipográfica, respuesta inmediata y mantenimiento sostenible.
- **Interoperabilidad OSS y licencias**: capacidad para enlazar librerías en C, C++ o Rust sin fricción excesiva y trazabilidad exacta de licencias (GPL/LGPL permitidas si el beneficio técnico lo justifica).

---

## 3. Análisis por ecosistema (fuentes primarias)

### 3.1 Ecosistema Rust

#### A. GPU y shaders de cómputo: `wgpu`
- **Repositorio y versión**: [`gfx-rs/wgpu`](https://github.com/gfx-rs/wgpu), último release `v31.0.1` (5 dic 2026).
- **Licencia verificada**: `MIT OR Apache-2.0` ([`Cargo.toml`](https://github.com/gfx-rs/wgpu/blob/trunk/Cargo.toml)).
- **Ergonomía de cómputo**:
  - Implementa la API WebGPU nativa con el compilador de shaders `naga` (entrada WGSL, traducción directa a MSL en macOS, SPIR-V en Vulkan y HLSL/DXIL en Direct3D 12).
  - Expone primitivas críticas para simulación de fluidos y **medios reales** en GPU: texturas de almacenamiento con acceso `StorageTextureAccess::ReadWrite` ([`wgpu-types/src/texture.rs`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-types/src/texture.rs)), filtrado de texturas float32 (`FLOAT32_FILTERABLE`), `BGRA8UNORM_STORAGE`, constantes inmediatas (`IMMEDIATES`) y `TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES` ([`wgpu-types/src/features.rs`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-types/src/features.rs)).
  - En macOS, `wgpu-hal` opera directamente sobre Metal mediante los bindings modernos **`objc2-metal`** y **`objc2-quartz-core`** ([`wgpu-hal/Cargo.toml`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-hal/Cargo.toml)).
  - **Interoperabilidad nativa con AppKit/Metal**: `wgpu` ofrece [`SurfaceTargetUnsafe::CoreAnimationLayer(*mut c_void)`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu/src/api/surface.rs) para presentar directamente sobre un `CAMetalLayer` propiedad de un `NSView` en Swift/Objective-C sin copias intermedias, además de `as_hal` y `create_texture_from_hal` ([`wgpu/src/api/device.rs`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu/src/api/device.rs)) si en algún momento se necesita escapar a Metal nativo.
- **Limitaciones frente a Metal puro**: no expone funciones exclusivas de Apple Silicon TBDR como *Tile Shaders* / *Imageblocks* ni depuración directa del código fuente WGSL en Xcode Metal Debugger (se depura el MSL generado por `naga`), aunque para simulaciones 2D de acuarela/grafito en `rgba16float` a 2K–4K el rendimiento sobre Apple Silicon alcanza sobradamente 60–120 fps.

#### B. Ventana y entrada de tableta en Rust (estado real verificado)

| Crate / vía | Versión verificada | Licencia | macOS (tableta) | Windows (tableta) | Linux (tableta) | Coalescencia / alta frecuencia |
|---|---|---|---|---|---|---|
| **`winit`** (estable) | `v0.30.13` | `Apache-2.0` | **No** (solo Force Touch trackpad) | **No** | **No** | No |
| **`winit`** (`master` / beta) | `v0.31.0-beta.5` | `Apache-2.0` | **No fusionado** ([PR #4593](https://github.com/rust-windowing/winit/pull/4593) abierto) | Sí (`WM_POINTER`), **presión/tilt congelados por frame** ([#4741](https://github.com/rust-windowing/winit/issues/4741)) | Wayland parcial ([PR #4318](https://github.com/rust-windowing/winit/pull/4318)); X11 abierto ([PR #4633](https://github.com/rust-windowing/winit/pull/4633)) | Parcial; historial Win32 pendiente ([PR #4742](https://github.com/rust-windowing/winit/pull/4742)), nulo en AppKit |
| **`tao`** | `v0.38.0` | `Apache-2.0` | **No** (solo Force Touch trackpad) | **No** | **No** | No |
| **`octotablet`** | `v0.1.0` | `MIT` | **No implementado** ("Help needed") | Sí (Windows Ink `RealTimeStylus`) | Wayland (`tablet_unstable_v2`); X11 experimental | Depende del backend |
| **`objc2` + `objc2-app-kit`** (directo) | `0.3.2` (framework crates) | `MIT` (core) / `Zlib OR Apache-2.0 OR MIT` (frameworks) | **Completo** (acceso directo a `NSEvent`) | N/A (solo Apple) | N/A (solo Apple) | **Sí** (`NSEvent::setMouseCoalescingEnabled(false)`) |

Evidencia directa de código fuente:
- **`winit`**: el [PR #4318](https://github.com/rust-windowing/winit/pull/4318) (fusionado en julio de 2026) definió `PointerSource::TabletTool` y [`TabletToolData`](https://github.com/rust-windowing/winit/blob/master/winit-core/src/event.rs) (`force`, `tangential_force`, `twist`, `tilt`, `angle`) exclusivamente para Web, Windows y Wayland con limitaciones. Al inspeccionar [`winit-appkit/src/view.rs`](https://github.com/rust-windowing/winit/blob/master/winit-appkit/src/view.rs) en `master`, existen **0** ocurrencias de `tablet`, `tilt`, `TabletTool` o `coalesc`; las únicas referencias a `pressure` corresponden a `pressureChangeWithEvent:` → `WindowEvent::TouchpadPressure` (trackpad Force Touch). El [PR #4593](https://github.com/rust-windowing/winit/pull/4593) (*AppKit: Add tablet tool support*) permanece abierto sin fusionar y documenta además dos peculiaridades críticas de AppKit que deben gestionarse con cuidado (excepción al leer `NSEvent.subtype` en `mouseEntered`/`mouseExited` y necesidad de cachear `pointingDeviceType` desde eventos de proximidad). En Windows, el [issue #4741](https://github.com/rust-windowing/winit/issues/4741) demuestra que `winit-win32` recupera posiciones históricas pero llama a `GetPointerPenInfo` del mensaje actual, duplicando la misma presión e inclinación en todos los paquetes del frame (corrección abierta en [PR #4742](https://github.com/rust-windowing/winit/pull/4742)).
- **`tao`**: en [`src/platform_impl/macos/view.rs`](https://github.com/tauri-apps/tao/blob/dev/src/platform_impl/macos/view.rs) tampoco existe soporte de `tablet`, `tilt` ni coalescencia; únicamente `pressureChangeWithEvent:` para `WindowEvent::TouchpadPressure`.
- **`octotablet`**: [`Fuzzyzilla/octotablet`](https://github.com/Fuzzyzilla/octotablet) (40 estrellas, único release `v0.1.0` de marzo de 2024) declara explícitamente en su tabla de soporte que macOS requiere contribuidores (`Help needed`) y que Wintab / Winuser Pointer API no están planeados.
- **`objc2`** ([`madsmtm/objc2`](https://github.com/madsmtm/objc2)): bindings Rust modernos y mantenidos para AppKit/Metal. Como nota de licencia verificada en [`LICENSE.md`](https://github.com/madsmtm/objc2/blob/main/LICENSE.md), los crates base (`objc2`, `block2`, `objc2-foundation`, `objc2-encode`) son `MIT` y los crates de frameworks (`objc2-app-kit`, `objc2-metal`, etc.) son `Zlib OR Apache-2.0 OR MIT` (con el aviso de que se derivan automáticamente de encabezados del SDK de Xcode). Permite construir en Rust un receptor AppKit nativo completo, aunque a costa de escribir y depurar subclases de `NSView` en código `unsafe` en lugar de usar Swift directamente.

#### C. Toolkits de UI en Rust y arquitectura híbrida

1. **`egui`** ([`emilk/egui`](https://github.com/emilk/egui), `0.38.0`, **`MIT OR Apache-2.0`**):
   - Integración madura con `wgpu` (`egui-wgpu`) y accesibilidad vía `AccessKit`.
   - **Brecha de tableta**: sigue en `winit 0.30` ([PR #7731](https://github.com/emilk/egui/pull/7731) para `winit 0.31` abierto) y su enumeración `Event` en [`crates/egui/src/data/input/event.rs`](https://github.com/emilk/egui/blob/main/crates/egui/src/data/input/event.rs) solo incluye `Event::Touch { force: Option<f32>, ... }` con **0** referencias a `tilt`, `tablet` o `stylus`.
   - **Estética y ligereza**: su paradigma de modo inmediato brilla en herramientas de ingeniería/depuración, pero exige mucho trabajo visual personalizado para igualar la delicadeza tipográfica, controles nativos y menús macOS de un estudio pictórico minimalista.
2. **`iced`** ([`iced-rs/iced`](https://github.com/iced-rs/iced), `0.14.0` / `0.15.0-dev`, **`MIT`**):
   - Arquitectura Elm limpia, backend `iced_wgpu` con widget `Shader` extensible.
   - **Brecha de tableta**: depende de un fork propio de `winit`; el soporte unificado de puntero y tableta está todavía en desarrollo abierto en [PR #3417](https://github.com/iced-rs/iced/pull/3417) (*Unify pointer events and support tablet event*).
3. **`GPUI`** ([`zed-industries/gpui`](https://github.com/zed-industries/gpui), `v0.3.0`, **`Apache-2.0`** — repositorio independiente separado del editor Zed GPLv3):
   - Renderizado GPU de altísimo rendimiento (Metal directo en [`gpui_platform_apple`](https://github.com/zed-industries/gpui/blob/main/crates/gpui_platform_apple/src/metal_renderer.rs) y `gpui_renderer_wgpu`), estética moderna y muy ágil.
   - **Brechas críticas para pintura**: en [`crates/gpui_platform_macos/src/events.rs`](https://github.com/zed-industries/gpui/blob/main/crates/gpui_platform_macos/src/events.rs) hay **0** soporte de `tablet` o `tilt` (`NSEventType::Pressure` solo captura Force Touch de trackpad como `MousePressureEvent`). Además, su elemento [`Surface`](https://github.com/zed-industries/gpui/blob/main/crates/gpui/src/elements/surface.rs) solo acepta `CVPixelBuffer` en Apple, no un `CAMetalLayer` o `wgpu::Texture` arbitrario para dibujo interactivo de baja latencia multiplataforma.
4. **`Slint`** ([`slint-ui/slint`](https://github.com/slint-ui/slint), `v1.19.1` / `1.20.0`, triple licencia **`GPL-3.0-only OR LicenseRef-Slint-Royalty-free-2.0 OR LicenseRef-Slint-Software-3.0`** — ver [`LICENSE.md`](https://github.com/slint-ui/slint/blob/master/LICENSE.md)):
   - DSL declarativo muy limpio y pulido, con APIs para Rust y C++, y soporte explícito de texturas GPU con `wgpu` 30/31 (`unstable-wgpu-30` / `unstable-wgpu-31` con Skia, FemtoVG o Vello).
   - **Brecha de tableta**: su backend desktop sigue anclado a **`winit 0.30.2`** ([`internal/backends/winit/Cargo.toml`](https://github.com/slint-ui/slint/blob/master/internal/backends/winit/Cargo.toml)) y su modelo de eventos [`internal/core/input.rs`](https://github.com/slint-ui/slint/blob/master/internal/core/input.rs) tiene **0** campos de presión o inclinación.
   - **Licencia**: gratuita bajo GPLv3 para OSS, o gratuita bajo *Royalty-free 2.0* para apps de escritorio propietarias si se muestra atribución a Slint (excluye sistemas embebidos).
5. **`floem`** ([`lapce/floem`](https://github.com/lapce/floem), `v0.2.0`, **`MIT`**):
   - UI reactiva con renderizadores `vger`/`skia`/`tiny_skia` sobre `wgpu 27.0` y un fork `floem-winit`. Menor cadencia de versiones (último release `v0.2.0` en nov 2024) y sin soporte de tableta.
6. **`Tauri`** ([`tauri-apps/tauri`](https://github.com/tauri-apps/tauri), `v2.13.0`, **`Apache-2.0 OR MIT`**):
   - Basado en WebView del sistema (`WKWebView` en macOS) y `tao`. Introduce copias/IPC incompatibles con un motor nativo de fluidos en GPU a 120 fps en 4K y restringe la tableta a `PointerEvent` del navegador (sin control de coalescencia AppKit ni `CAMetalDisplayLink`). **No recomendado** para este dominio.
7. **Shell nativo SwiftUI/AppKit + núcleo Rust (FFI)**:
   - Permite unir lo mejor de ambos mundos: núcleo de simulación física, mezcla de **pigmentos**, gestión del **soporte** y compute shaders WGSL en Rust (`wgpu`), enlazado a una aplicación macOS en SwiftUI + `NSView` (`CAMetalLayer` + `NSEvent` crudo) vía C ABI generado con [`cbindgen`](https://github.com/mozilla/cbindgen) (`MPL-2.0`), [`UniFFI`](https://github.com/mozilla/uniffi-rs) (`MPL-2.0`) o [`swift-bridge`](https://github.com/chinedufn/swift-bridge) (`Apache-2.0 OR MIT`).
   - Los eventos de lápiz se acumulan en un *ring buffer* sin bloqueos en Swift/C y se envían por lote al núcleo Rust en cada paso de simulación; el renderizador Rust dibuja directamente en el `CAMetalLayer` provisto por AppKit (`SurfaceTargetUnsafe::CoreAnimationLayer`).

---

### 3.2 Ecosistema C++

#### A. APIs GPU para compute shaders
1. **`metal-cpp`** ([Apple Developer — Metal-cpp](https://developer.apple.com/metal/cpp/), **`Apache-2.0`**):
   - Encabezados C++ oficiales de Apple sin sobrecosto (*inline* sobre `objc_msgSend`), con acceso completo a Metal, memoria unificada Apple Silicon y compute shaders en MSL. Requiere un mínimo archivo puente Objective-C++ (`.mm`) para la ventana/capa `CAMetalLayer`. Exclusivo de plataformas Apple.
2. **`SDL3 GPU API` (`SDL_gpu.h`) + `SDL_shadercross`** ([`SDL_gpu.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_gpu.h), [`SDL_shadercross`](https://github.com/libsdl-org/SDL_shadercross), ambos **`Zlib`**):
   - API GPU moderna, estable desde SDL 3.2, que unifica **Metal, Vulkan y Direct3D 12** con soporte explícito de cómputo (`SDL_CreateGPUComputePipeline`, `num_readwrite_storage_textures`, `num_readwrite_storage_buffers`) y compilación/traducción de shaders SPIR-V/HLSL→MSL/DXIL mediante `SDL_shadercross`. Compilación muy rápida y sin el peso de Chromium/Vulkan SDK.
3. **Vulkan + `MoltenVK`** ([`KhronosGroup/MoltenVK`](https://github.com/KhronosGroup/MoltenVK), `v1.4.2`, **`Apache-2.0`**):
   - Estándar industrial en Linux/Windows con excelente rendimiento de cómputo, pero en macOS traduce Vulkan a Metal mediante MoltenVK: añade complejidad de empaquetado, verbosidad extrema de boilerplate y menor ergonomía de depuración en Xcode frente a Metal o `wgpu`.
4. **`Dawn` (WebGPU C++ de Chromium)** ([`google/dawn`](https://github.com/google/dawn), **`BSD-3-Clause`** — ver [`LICENSE`](https://github.com/google/dawn/blob/main/LICENSE)):
   - Implementa `webgpu.h` / `webgpu_cpp.h` + compilador WGSL `Tint` sobre Metal, Vulkan y D3D12. Sin embargo, su sistema de compilación está diseñado alrededor de Chromium ([`docs/building.md`](https://github.com/google/dawn/blob/main/docs/building.md): `GN`/`depot_tools` o CMake complejo, Python 3, Go 1.23+, Clang 19+ / macOS SDK, tiempos elevados de compilación y CI). Para proyectos C/C++ pequeños que quieran WebGPU, [`wgpu-native`](https://github.com/gfx-rs/wgpu-native) (`v29.0.1.1`, `MIT OR Apache-2.0`) o `SDL_gpu` ofrecen un costo operativo mucho menor.

#### B. Ventana y entrada de tableta en C++

##### 1. `SDL3` ([`libsdl-org/SDL`](https://github.com/libsdl-org/SDL), `release-3.4.22`, **`Zlib`**)
- **API de lápiz verificada en [`include/SDL3/SDL_pen.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_pen.h)**:
  - Eventos dedicados: `SDL_EVENT_PEN_PROXIMITY_IN/OUT`, `SDL_EVENT_PEN_DOWN/UP`, `SDL_EVENT_PEN_MOTION`, `SDL_EVENT_PEN_BUTTON_DOWN/UP`, `SDL_EVENT_PEN_AXIS`.
  - Ejes completos (`SDL_PenAxis`): `PRESSURE` (`0..1`), `XTILT` (`-90..90°`), `YTILT` (`-90..90°`), `DISTANCE` (`0..1`), `ROTATION` (`-180..179.9°`), `SLIDER` (`0..1`) y `TANGENTIAL_PRESSURE`.
  - Flags de borrador (`SDL_PEN_INPUT_ERASER_TIP`), proximidad (`SDL_PEN_INPUT_IN_PROXIMITY`, desde 3.4.0), hasta 5 botones y diferenciación entre tableta con pantalla vs. indirecta (`SDL_GetPenDeviceType`, desde 3.4.0).
- **Backends verificados en el código fuente**:
  - **macOS Cocoa** ([`src/video/cocoa/SDL_cocoapen.m`](https://github.com/libsdl-org/SDL/blob/main/src/video/cocoa/SDL_cocoapen.m)): intercepta tanto `NSEventTypeTabletPoint`/`TabletProximity` como subtipos embebidos `NSEventSubtypeTabletPoint` dentro de eventos de ratón; lee `pressure`, `tilt`, `rotation`, `tangentialPressure`, `buttonMask` y borrador. **Detalle crítico**: el código de SDL3 no invoca `[NSEvent setMouseCoalescingEnabled:NO]` (0 ocurrencias en todo el repo), por lo que en macOS la aplicación debe desactivar la coalescencia explícitamente con una llamada Objective-C al iniciar.
  - **Windows** ([`src/video/windows/SDL_windowsevents.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/windows/SDL_windowsevents.c)): implementado mediante Windows Ink (`WM_POINTER` + `GetPointerPenInfo`). **Limitaciones verificadas**: no soporta Wintab (tracking abierto en [issue #14498](https://github.com/libsdl-org/SDL/issues/14498) — relevante si el artista desactiva Windows Ink en drivers Wacom/Huion) ni lee `GetPointerFramePenInfoHistory` para paquetes sub-frame.
  - **Linux**: soporta Wayland (`zwp_tablet_v2` en [`SDL_waylandevents.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/wayland/SDL_waylandevents.c)) y X11 (XInput2 en [`SDL_x11pen.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/x11/SDL_x11pen.c)).
- **UI**: SDL3 **no es un toolkit de interfaz**; requiere emparejarse con Dear ImGui, Skia, Slint o una capa propia.

##### 2. `Qt 6` ([`qt/qtbase`](https://github.com/qt/qtbase), `v6.12.1`)
- **Licencia exacta verificada módulo por módulo** ([documentación oficial](https://doc.qt.io/qt-6/licensing.html)):
  - `qtbase` (Core, Gui, Widgets), `qtdeclarative` (Qt Quick/QML) y la librería en tiempo de ejecución `qtshadertools` (`QShaderBaker`, ver [`qshaderbaker.h`](https://github.com/qt/qtshadertools/blob/dev/src/shadertools/qshaderbaker.h) y [Qt Shader Tools docs](https://doc.qt.io/qt-6/qtshadertools-index.html)): **`LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only OR Commercial`**.
  - La herramienta de compilación `qsb` ([`qsb.cpp`](https://github.com/qt/qtshadertools/blob/dev/tools/qsb/qsb.cpp)): **`GPL-3.0-only WITH Qt-GPL-exception-1.0 OR Commercial`** (al ser herramienta de build, no impone GPL al binario generado).
  - *Implicación en macOS*: bajo LGPLv3 se requiere **enlace dinámico** (empaquetar `.framework`/`.dylib` dentro del `.app` de forma reemplazable, añadiendo ~40–80 MB al bundle) o licenciar la app completa bajo GPLv3.
- **Entrada de tableta ([`QTabletEvent`](https://doc.qt.io/qt-6/qtabletevent.html), [`qevent.h`](https://github.com/qt/qtbase/blob/dev/src/gui/kernel/qevent.h))**:
  - La más completa en multiplataforma hoy: expone `pressure()`, `xTilt()`, `yTilt()`, `rotation()`, `tangentialPressure()`, `z()` y dispositivos identificados.
  - **macOS** ([`qnsview_tablet.mm`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/cocoa/qnsview_tablet.mm)): maneja `NSEventTypeTabletPoint` y `NSEventSubtypeTabletPoint` con todos los ejes (nota: tampoco llama a `setMouseCoalescingEnabled:NO` en `qtbase`; desactivar coalescencia a nivel Cocoa requiere una llamada propia de una línea).
  - **Windows**: mantiene **ambos backends**: **Wintab** ([`qwindowstabletsupport.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/windows/qwindowstabletsupport.cpp)) y **Windows Ink `WM_POINTER`** ([`qwindowspointerhandler.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/windows/qwindowspointerhandler.cpp)), además del atributo `Qt::AA_CompressTabletEvents` para controlar la compresión de eventos.
  - **Linux**: Wayland (`zwp_tablet_v2` en [`qwaylandtabletv2.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/wayland/qwaylandtabletv2.cpp)) y X11.
- **GPU (`QRhi`)**: [`QRhi`](https://doc.qt.io/qt-6/qrhi.html) soporta Metal, Vulkan y D3D12 con `QRhiComputePipeline`, pero su encabezado oficial [`src/gui/rhi/qrhi.h`](https://github.com/qt/qtbase/blob/dev/src/gui/rhi/qrhi.h) advierte explícitamente: *"This file is part of the RHI API, with limited compatibility guarantees. Usage of this API may make your code source and binary incompatible with future versions of Qt."* Para un motor de acuarela con decenas de compute shaders complejos, depender de `QRhi` implica riesgo de mantenimiento entre versiones menores de Qt.
- **UI y ligereza**: Qt Quick/QML permite diseñar interfaces modernas y personalizadas, pero en macOS se percibe menos nativo que SwiftUI/AppKit (especialmente tipografía, vibrancia, menús y peso del bundle) y exige disciplina fuerte para no caer en la densidad visual tipo suite clásica.

#### C. UI y gráficos 2D ligeros en C++
- **`Dear ImGui`** ([`ocornut/imgui`](https://github.com/ocornut/imgui), `v1.93.1`, **`MIT`** — ver [`LICENSE.txt`](https://github.com/ocornut/imgui/blob/master/LICENSE.txt)): posee backends oficiales para Metal, Metal 4, SDL3, SDLGPU3, Vulkan y WebGPU. Excelente para prototipos técnicos (como el futuro ticket #11 de validación física), pero insuficiente por sí solo para ofrecer una estética de estudio pictórico serena, barra de menús macOS nativa y accesibilidad completa sin trabajo sustancial.
- **`Skia`** ([`google/skia`](https://github.com/google/skia), **`BSD-3-Clause`** — ver [`LICENSE`](https://github.com/google/skia/blob/main/LICENSE)): motor 2D de referencia con backend moderno Graphite sobre Metal (`src/gpu/graphite/mtl`), Dawn y Vulkan. No es un framework de UI (no trae widgets ni layout de ventanas) y su build con GN/Bazel es pesado para un proyecto ágil.

---

### 3.3 Ecosistema Swift nativo macOS

#### A. GPU: `Metal` + `CAMetalLayer` + `CAMetalDisplayLink`
- **API y arquitectura**: [Metal](https://developer.apple.com/metal/) ejecuta sin capas de traducción sobre la arquitectura TBDR y **Memoria Unificada** de Apple Silicon ([`MTLStorageMode.shared`](https://developer.apple.com/documentation/metal/mtlstoragemode/shared)), permitiendo compartir buffers de trazos y mapas de grano entre CPU y GPU sin copias PCIe.
- **Cómputo de fluidos y medios reales**: [`MTLComputeCommandEncoder`](https://developer.apple.com/documentation/metal/mtlcomputecommandencoder) en Metal Shading Language (MSL, basado en C++14) con texturas de lectura/escritura ([`MTLTextureUsage.shaderWrite`](https://developer.apple.com/documentation/metal/mtltextureusage/shaderwrite)) y acceso exclusivo a *Tile Shaders* ([`dispatchThreadsPerTile(_:)`](https://developer.apple.com/documentation/metal/mtlrendercommandencoder/dispatchthreadspertile(_:))) que operan en memoria *on-chip* del tile para compositing de capas de **pigmento** con ancho de banda mínimo.
- **Presentación a 60–120 fps (ProMotion)**: aunque [`MTKView`](https://developer.apple.com/documentation/metalkit/mtkview) agiliza el arranque, para un estudio pictórico de baja latencia conviene respaldar un `NSView` directamente con [`CAMetalLayer`](https://developer.apple.com/documentation/quartzcore/cametallayer) y sincronizar los cuadros con [`CAMetalDisplayLink`](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink) (introducido en macOS 14 Sonoma), logrando pacing exacto a 120 Hz y control fino de `maximumDrawableCount` y entrega de drawables.
- **Depuración**: Xcode GPU Frame Capture y Metal System Trace ofrecen inspección directa de cada textura de simulación (`rgba16float`), ocupación de shaders y tiempos de frame por pasada, muy superior a depurar shaders traducidos.

#### B. Entrada de tableta en macOS: `NSEvent` / `AppKit` y Sidecar
- **Alta frecuencia sin coalescencia**: una aclaración técnica importante frente al enunciado del ticket — `coalescedTouches(for:)` pertenece a **UIKit/iPadOS**, no a AppKit. En macOS nativo, el mecanismo oficial equivalente es establecer [`NSEvent.isMouseCoalescingEnabled = false`](https://developer.apple.com/documentation/appkit/nsevent/ismousecoalescingenabled), lo que desactiva la fusión de eventos del servidor de ventanas y entrega cada lectura individual de la tableta (200–300+ Hz reales).
- **Telemetría completa del lápiz en [`NSEvent`](https://developer.apple.com/documentation/appkit/nsevent/pressure)**:
  - [`pressure`](https://developer.apple.com/documentation/appkit/nsevent/pressure) (`Float`, `0.0–1.0`)
  - [`tilt`](https://developer.apple.com/documentation/appkit/nsevent/tilt) (`NSPoint`, X/Y normalizados `-1.0..1.0`, convertibles trigonométricamente a inclinación en grados y acimut/altitud)
  - [`rotation`](https://developer.apple.com/documentation/appkit/nsevent/rotation) (`Float`, grados de rotación axial *barrel rotation*)
  - [`tangentialPressure`](https://developer.apple.com/documentation/appkit/nsevent/tangentialpressure) (`Float`, rueda de aerógrafo/presión tangencial)
  - [`pointingDeviceType`](https://developer.apple.com/documentation/appkit/nsevent/pointingdevicetype-swift.property) (`.pen`, `.eraser`, `.cursor`) y [`subtype`](https://developer.apple.com/documentation/appkit/nsevent/subtype) (`.tabletPoint`, `.tabletProximity`), recibidos vía [`tabletPoint(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/tabletpoint(with:)), [`tabletProximity(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/tabletproximity(with:)) y también embebidos en `mouseDown`/`mouseDragged`/`mouseMoved`.
- **Wacom, Huion y XP-Pen en macOS**: sus drivers macOS inyectan eventos Cocoa `NSEvent` estándar (combinando eventos dedicados y eventos de ratón con `subtype == .tabletPoint`). El manejo directo en `NSView` permite aplicar sin fricción las prácticas robustas que ya exigen Cocoa y Qt/SDL (cachear `pointingDeviceType` al entrar en proximidad, evitar consultar `subtype` en `mouseEntered`/`mouseExited`, y escuchar ambos caminos).
- **Apple Pencil vía Sidecar**:
  - macOS traduce el trazo del Apple Pencil en Sidecar a `NSEvent` con presión e inclinación, y expone oficialmente el gesto de **doble toque lateral** del Apple Pencil en [`NSResponder.changeMode(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/changemode(with:)).
  - *Peculiaridades a contemplar en el diseño*: es necesario registrar `NSTrackingArea` explícita con `.mouseMoved` para hover, prever mitigación de picos de presión en el primer paquete tras el contacto (*down-event* sobre Sidecar), y documentar al usuario posibles conflictos si coexisten drivers antiguos de terceros en el mismo sistema.

#### C. UI de ligereza nativa: `SwiftUI` + `AppKit`
- Combinar **SwiftUI** (paleta flotante, controles mínimos de humedad/carga/**pigmento**, menús nativos, ajustes, modo claro/oscuro, SF Symbols, VoiceOver) con un **`NSView` AppKit** embebido mediante [`NSViewRepresentable`](https://developer.apple.com/documentation/swiftui/nsviewrepresentable) dedicado exclusivamente al **soporte** Metal y los eventos `NSEvent` de alta frecuencia.
- Así se obtiene lo mejor de la declaratividad visual para la **ligereza** del estudio sin que el ciclo de layout de SwiftUI toque jamás el hilo crítico de trazo y simulación GPU.
- **Licencia**: los frameworks de Apple forman parte del SDK del sistema operativo; la aplicación no hereda ninguna restricción copyleft de UI y puede publicarse bajo la licencia que el proyecto decida (MIT, Apache-2.0, GPLv3, etc.).

#### D. Interoperabilidad C / C++ / Rust desde Swift y CI en GitHub
- **C**: interoperabilidad directa sin capa de pegamento (*modulemap* / *bridging header*).
- **C++**: [interoperabilidad bidireccional oficial Swift–C++](https://www.swift.org/documentation/cxx-interop/) (madura en Swift 6.x), permitiendo importar clases, `std::vector`, funciones y plantillas C++ directamente desde Swift.
- **Rust**: integración estándar compilando el crate Rust como librería estática (`staticlib` `.a` / `XCFramework`) con encabezados C (`cbindgen`) o bindings seguros de alto nivel (`UniFFI`, `swift-bridge`).
- **Empaquetado y CI en GitHub Actions**: GitHub provee runners nativos Apple Silicon (`macos-15` y `macos-26` / `macos-latest`, arquitectura `arm64`, ver [`actions/runner-images`](https://github.com/actions/runner-images/blob/main/README.md) y [documentación de runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)). El empaquetado a `.app`/`.dmg` usa herramientas estándar (`xcodebuild` / `swift build`, `codesign`, `hdiutil`), y para distribución pública sin avisos de Gatekeeper requiere Apple Developer ID + [`xcrun notarytool`](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) (mientras que las builds comunitarias de desarrollo pueden firmarse *ad-hoc* gratuitamente en CI).

---

## 4. Matriz comparativa estructurada

| Dimensión | Rust puro (`wgpu` + `winit` + `egui`/`iced`/`Slint`) | Rust + `wgpu` + **Shell SwiftUI/AppKit** *(Híbrido)* | C++ + **`SDL3`** (`SDL_gpu` o `wgpu-native`) + ImGui/UI propia | C++ + **`Qt 6`** (`QTabletEvent` + QML + `SDL_gpu`/`wgpu-native` o `QRhi`) | **Swift nativo macOS** (`Metal` + `AppKit`/`SwiftUI`) |
|---|---|---|---|---|---|
| **Compute shaders GPU (2K–4K, 60–120 fps Apple Silicon)** | **Muy alta**: `wgpu` v31 (WGSL→MSL sobre `objc2-metal`, `ReadWrite` storage textures, `FLOAT32_FILTERABLE`). Sin Tile Shaders. | **Muy alta**: `wgpu` v31 directo en `CAMetalLayer` (`CoreAnimationLayer`) + `CAMetalDisplayLink` 120 Hz. | **Muy alta**: `SDL_gpu` (Metal/Vulkan/D3D12 compute) o `metal-cpp` en macOS. | **Alta con cautela**: `QRhi` carece de estabilidad ABI/API ([`qrhi.h`](https://github.com/qt/qtbase/blob/dev/src/gui/rhi/qrhi.h)); mejor acoplar GPU externa (`SDL_gpu`/`wgpu-native`/Metal). | **Máxima**: Metal nativo (MSL), UMA `StorageModeShared`, Tile Shaders, `CAMetalDisplayLink` y Xcode GPU Frame Capture. |
| **Tableta gráfica — macOS (Wacom/Huion/XP-Pen/Sidecar)** | **Incompleta / bloqueante hoy**: `winit 0.30` nulo; `winit 0.31-beta` aún sin AppKit ([PR #4593](https://github.com/rust-windowing/winit/pull/4593)); `octotablet` sin macOS; GPUI/egui/Slint sin tilt. | **Excelente (100% nativa)**: `NSEvent` directo, `isMouseCoalescingEnabled = false`, todos los ejes + Sidecar `changeMode(with:)`. | **Muy buena**: `SDL_cocoapen.m` soporta todos los ejes; requiere 1 línea Obj-C++ para `setMouseCoalescingEnabled:NO`. | **Muy buena**: `qnsview_tablet.mm` muy probado; requiere 1 línea Obj-C++ si se quiere desactivar coalescencia Cocoa. | **Excelente (100% nativa)**: control total de `NSEvent`, `isMouseCoalescingEnabled = false` y Sidecar `changeMode(with:)`. |
| **Tableta gráfica — Windows / Linux** | **Parcial/inmadura**: `winit 0.31-beta` tiene presión congelada por frame en Win32 ([#4741](https://github.com/rust-windowing/winit/issues/4741)) y X11 pendiente ([#4633](https://github.com/rust-windowing/winit/pull/4633)). | **Extensible por fases**: núcleo 100% portable; al portar a Win/Linux se añade shell `SDL3` o `Qt 6`. | **Buena (con brecha Wintab)**: Wayland + X11 + Windows Ink; sin Wintab ([#14498](https://github.com/libsdl-org/SDL/issues/14498)) ni historial Win32. | **Máxima del mercado**: Wintab + Windows Ink + Wayland `tablet-v2` + X11 + `AA_CompressTabletEvents`. | **Nula** (solo macOS; reutilizable hacia iPadOS). |
| **Belleza, minimalismo y ligereza de UI** | **Media**: `egui` luce técnico; `iced`/`Slint` son más limpios pero no nativos macOS; `GPUI` es bello pero sin tableta. | **Excelente en macOS**: SwiftUI + AppKit nativo (vibrancia, menús, SF Symbols, VoiceOver, cero ruido). | **Baja-Media**: SDL3 no trae UI; Dear ImGui luce a herramienta técnica; diseñar UI custom/Skia añade gran carga. | **Media-Alta**: Qt Quick/QML permite diseño limpio y personalizado, pero menos nativo en macOS y bundle más pesado. | **Excelente en macOS**: estándar de oro en fluidez visual, minimalismo e integración con el sistema. |
| **Facilidad de FFI con OSS en C / C++ / Rust** | **Alta** para Rust y C (`bindgen`/`cc`); **media** para C++ (`cxx` requiere puente explícito). | **Alta**: Rust nativo + C fácil vía `cc`; Swift enlaza C/C++ nativamente; frontera Swift↔Rust exige diseño de ABI limpio (`cbindgen`/`UniFFI`). | **Máxima para C/C++** (cero fricción con `libmypaint`, Eigen, etc.); Rust vía C ABI (`cbindgen`). | **Máxima para C/C++**; Rust vía C ABI (`cbindgen`). | **Muy alta para C y C++** (Swift C++ interop oficial); **alta** para Rust vía `.a`/`XCFramework` + `cbindgen`/`UniFFI`. |
| **Empaquetado macOS y CI GitHub Actions** | Bueno (`cargo` en `macos-15`/`macos-26`), ensamblado de `.app`/`.dmg` manual o vía `cargo-bundle`/scripts. | Bueno: `cargo build` + `xcodebuild`/`swift build` en `macos-15`/`macos-26` (2 toolchains en CI, pipeline estable). | Excelente: CMake + Ninja + SDL3 estático/ligero en `macos-15`/`macos-26`; binario pequeño (~10–25 MB). | Complejo: descargar/cachear Qt 6 + `macdeployqt` + frameworks dinámicos LGPLv3; bundle ~50–100 MB. | **Óptimo**: 1 sola toolchain (`swift`/`xcodebuild` preinstalada en `macos-15`/`macos-26`), bundle mínimo (~5–15 MB). |
| **Licencias exactas verificadas** | `wgpu` (`MIT OR Apache-2.0`), `winit`/`tao`/`GPUI` (`Apache-2.0`), `egui` (`MIT OR Apache-2.0`), `iced`/`floem`/`octotablet` (`MIT`), `Slint` (`GPL-3.0 OR Royalty-free-2.0 OR Commercial`). | `wgpu` (`MIT OR Apache-2.0`), `cbindgen`/`UniFFI` (`MPL-2.0`) o `swift-bridge` (`Apache-2.0 OR MIT`), SDK Apple (sistema). Sin copyleft forzado. | `SDL3` + `SDL_shadercross` (`Zlib`), `Dear ImGui` (`MIT`), `metal-cpp`/`MoltenVK` (`Apache-2.0`), `Dawn`/`Skia` (`BSD-3-Clause`). 100% permisivo. | `qtbase`/`qtdeclarative`/`QShaderBaker`: `LGPL-3.0 OR GPL-2.0 OR GPL-3.0 OR Commercial`; CLI `qsb`: `GPL-3.0 WITH Qt-GPL-exception-1.0`. | SDK Apple (sistema) + `metal-cpp` (`Apache-2.0` si se usa C++). Sin restricciones de licencia de terceros en UI/GPU. |

---

## 5. Recomendación arquitectónica para AVeryPersonalPainter

Los hallazgos de fuentes primarias descartan tres rutas que a primera vista podrían parecer atractivas:
1. **Descartar Rust puro sobre `winit` + UI Rust para v1 en macOS**: adoptar `winit` hoy obligaría a parchear/mantener forks privados de `winit-appkit` y del toolkit de UI elegido solo para obtener presión, inclinación y coalescencia básica en macOS, consumiendo esfuerzo en infraestructura de ventanas en lugar de simulación física de **medios reales**.
2. **Descartar `Tauri` / WebView**: introduce latencia, pérdida de control de coalescencia y copias de memoria incompatibles con 2K–4K a 120 fps.
3. **Descartar `Dawn` y `Skia` como base inicial**: su complejidad de compilación (`GN`/`depot_tools`/Bazel) penaliza la agilidad de un proyecto pequeño en GitHub Actions frente a `wgpu`, `SDL_gpu` o `Metal`.

Quedan **tres arquitecturas sólidas**, cuya elección depende directamente de la decisión de alcance de plataformas que se cerrará en el ticket #8:

### Opción A (Recomendada por defecto — Mejor equilibrio multiplataforma futura + calidad macOS sin concesiones)
> **Núcleo portable en Rust + `wgpu` (WGSL) + Shell nativo macOS en SwiftUI/AppKit**

- **Arquitectura de fronteras**:
  - **Núcleo (`painter-core`, Rust + `wgpu` v31)**: motor de simulación de acuarela fluida, grafito seco, mezcla sustractiva de **pigmentos**, gestión del **soporte**, historial y shaders WGSL (compilados a Metal hoy, Vulkan/D3D12 mañana).
  - **Frontera FFI delgada (C ABI vía `cbindgen` o `UniFFI`)**: expone comandos gruesos (`init_with_metal_layer(layer_ptr)`, `push_stylus_batch(samples)`, `set_brush_state(...)`, `step_and_render(dt)`), manteniendo la API limpia y auditable.
  - **Shell macOS (`StudioMac`, SwiftUI + AppKit)**: UI minimalista de máxima **ligereza** en SwiftUI (paleta física, controles esenciales, menús nativos) + un `NSView` puro respaldado por `CAMetalLayer` y `CAMetalDisplayLink` (120 Hz) con `NSEvent.isMouseCoalescingEnabled = false`, captura completa de Wacom/Huion/XP-Pen y soporte oficial de Apple Pencil vía Sidecar (`changeMode(with:)`).
  - **Expansión futura a Windows/Linux**: el 100% del motor físico, **pigmentos** y shaders WGSL se reutiliza sin cambios; únicamente se añade un shell delgado para Windows/Linux (en `SDL3` o `Qt 6`, o en `winit` una vez fusionados los PR `#4593`/`#4633`/`#4742`).
- **Riesgo principal a mitigar**: mantener dos lenguajes (Swift + Rust) en la compilación macOS y cuidar la sincronización del tamaño de drawable entre `CAMetalLayer` y `wgpu::Surface`.

### Opción B (Recomendada si el proyecto acepta ser macOS-first / Apple-only en v1)
> **Swift 6 + Metal nativo (MSL) + SwiftUI/AppKit + módulos OSS directos en C/C++**

- **Cuándo gana sobre la Opción A**: si en el ticket #8 se decide priorizar **velocidad de desarrollo, simplicidad radical y techo físico máximo en Apple Silicon** (aceptando no publicar builds de Windows/Linux en v1).
- **Ventajas diferenciales**: elimina la frontera FFI Rust↔Swift y la doble toolchain en CI; desbloquea *Tile Shaders*, memoria unificada directa y el profiler de Metal en Xcode; enlaza librerías OSS en C y C++ directamente mediante [Swift C++ Interop](https://www.swift.org/documentation/cxx-interop/); y abre una ruta natural hacia **iPadOS + Apple Pencil nativo** compartiendo casi todo el código Metal y SwiftUI.
- **Costo**: portar posteriormente a Windows/Linux requeriría reescribir los shaders MSL y la capa de aplicación (a menos que el motor físico se escriba en C++20 desacoplado).

### Opción C (Solo si Windows + Linux + macOS son obligatorios desde el Día 1 de v1)
> **Núcleo C++20 + `Qt 6` (`QTabletEvent` + Qt Quick/QML) + capa GPU dedicada (`SDL_gpu` o `wgpu-native`)**

- **Cuándo gana**: exclusivamente si entregar binarios nativos simultáneos para Windows, Linux y macOS es un requisito duro de v1.
- **Justificación**: `Qt 6` es hoy el único framework que resuelve a la vez Wintab + Windows Ink en Windows, Cocoa en macOS y Wayland/X11 en Linux. Separar la capa GPU de `QRhi` (usando `SDL_gpu` o `wgpu-native`) evita atarse a una API interna sin estabilidad binaria.
- **Costo**: mayor peso de empaquetado (~50–100 MB), cumplimiento de LGPLv3 dinámico (o licencia GPLv3 para todo el proyecto) y mayor trabajo de diseño para acercarse a la **ligereza** nativa de macOS.

### Guía rápida de decisión para el ticket #8

```text
¿Windows y Linux son obligatorios desde el Día 1 de v1?
 ├── SÍ ──▶ Opción C (C++20 + Qt 6 QTabletEvent/QML + capa GPU estable)
 └── NO  ──▶ ¿Se quiere preservar portabilidad limpia del motor físico y shaders para Fase 2+?
              ├── SÍ ──▶ Opción A (Rust + wgpu núcleo portable + Shell nativo SwiftUI/AppKit macOS) ★
              └── NO  ──▶ Opción B (Swift 6 + Metal nativo + SwiftUI/AppKit + C/C++ OSS directos)
```

---

## 6. Referencias de fuentes primarias verificadas

### Rust (`wgpu`, `winit`, `tao`, `octotablet`, `objc2`, UI y FFI)
- `wgpu` (`v31.0.1`, `MIT OR Apache-2.0`): https://github.com/gfx-rs/wgpu | [`SurfaceTargetUnsafe::CoreAnimationLayer`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu/src/api/surface.rs) | [`features.rs`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-types/src/features.rs) | [`wgpu-hal/Cargo.toml`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-hal/Cargo.toml)
- `wgpu-native` (`v29.0.1.1`, `MIT OR Apache-2.0`): https://github.com/gfx-rs/wgpu-native
- `winit` (`v0.30.13` / `v0.31.0-beta.5`, `Apache-2.0`): [PR #4318 (tablet core/Web/Win/Wayland)](https://github.com/rust-windowing/winit/pull/4318) | [PR #4593 (AppKit abierto)](https://github.com/rust-windowing/winit/pull/4593) | [PR #4633 (X11 abierto)](https://github.com/rust-windowing/winit/pull/4633) | [Issue #4741 (Win32 presión por frame)](https://github.com/rust-windowing/winit/issues/4741) | [PR #4742 (Win32 historial)](https://github.com/rust-windowing/winit/pull/4742) | [`winit-core/src/event.rs`](https://github.com/rust-windowing/winit/blob/master/winit-core/src/event.rs) | [`winit-appkit/src/view.rs`](https://github.com/rust-windowing/winit/blob/master/winit-appkit/src/view.rs)
- `tao` (`v0.38.0`, `Apache-2.0`): https://github.com/tauri-apps/tao | [`macos/view.rs`](https://github.com/tauri-apps/tao/blob/dev/src/platform_impl/macos/view.rs)
- `octotablet` (`v0.1.0`, `MIT`): https://github.com/Fuzzyzilla/octotablet
- `objc2` (`MIT` / `Zlib OR Apache-2.0 OR MIT`): https://github.com/madsmtm/objc2 | [`LICENSE.md`](https://github.com/madsmtm/objc2/blob/main/LICENSE.md)
- `egui` (`0.38.0`, `MIT OR Apache-2.0`): [PR #7731 (winit 0.31)](https://github.com/emilk/egui/pull/7731) | [`data/input/event.rs`](https://github.com/emilk/egui/blob/main/crates/egui/src/data/input/event.rs)
- `iced` (`0.14.0`, `MIT`): [PR #3417 (pointer/tablet)](https://github.com/iced-rs/iced/pull/3417)
- `GPUI` (`v0.3.0`, `Apache-2.0`): https://github.com/zed-industries/gpui | [`Cargo.toml`](https://github.com/zed-industries/gpui/blob/main/crates/gpui/Cargo.toml) | [`gpui_platform_macos/src/events.rs`](https://github.com/zed-industries/gpui/blob/main/crates/gpui_platform_macos/src/events.rs) | [`elements/surface.rs`](https://github.com/zed-industries/gpui/blob/main/crates/gpui/src/elements/surface.rs)
- `Slint` (`v1.19.1` / `1.20.0`, triple licencia): [`LICENSE.md`](https://github.com/slint-ui/slint/blob/master/LICENSE.md) | [`internal/backends/winit/Cargo.toml`](https://github.com/slint-ui/slint/blob/master/internal/backends/winit/Cargo.toml) | [`internal/core/input.rs`](https://github.com/slint-ui/slint/blob/master/internal/core/input.rs)
- `floem` (`v0.2.0`, `MIT`): https://github.com/lapce/floem
- `Tauri` (`v2.13.0`, `Apache-2.0 OR MIT`): https://github.com/tauri-apps/tauri
- FFI Rust↔Swift/C: [`UniFFI` (`MPL-2.0`)](https://github.com/mozilla/uniffi-rs) | [`swift-bridge` (`Apache-2.0 OR MIT`)](https://github.com/chinedufn/swift-bridge) | [`cbindgen` (`MPL-2.0`)](https://github.com/mozilla/cbindgen)

### C++ (`SDL3`, `Qt 6`, `metal-cpp`, `MoltenVK`, `Dawn`, `Dear ImGui`, `Skia`)
- `SDL3` (`release-3.4.22`, `Zlib`): [`SDL_pen.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_pen.h) | [`SDL_cocoapen.m`](https://github.com/libsdl-org/SDL/blob/main/src/video/cocoa/SDL_cocoapen.m) | [`SDL_windowsevents.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/windows/SDL_windowsevents.c) | [`SDL_waylandevents.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/wayland/SDL_waylandevents.c) | [`SDL_x11pen.c`](https://github.com/libsdl-org/SDL/blob/main/src/video/x11/SDL_x11pen.c) | [`SDL_gpu.h`](https://github.com/libsdl-org/SDL/blob/main/include/SDL3/SDL_gpu.h) | [Issue #14498 (Wintab)](https://github.com/libsdl-org/SDL/issues/14498) | [`SDL_shadercross` (`Zlib`)](https://github.com/libsdl-org/SDL_shadercross)
- `Qt 6` (`v6.12.1`): [Qt Licensing](https://doc.qt.io/qt-6/licensing.html) | [`QTabletEvent`](https://doc.qt.io/qt-6/qtabletevent.html) | [`qevent.h`](https://github.com/qt/qtbase/blob/dev/src/gui/kernel/qevent.h) | [`qnsview_tablet.mm`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/cocoa/qnsview_tablet.mm) | [`qwindowstabletsupport.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/windows/qwindowstabletsupport.cpp) | [`qwindowspointerhandler.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/windows/qwindowspointerhandler.cpp) | [`qwaylandtabletv2.cpp`](https://github.com/qt/qtbase/blob/dev/src/plugins/platforms/wayland/qwaylandtabletv2.cpp) | [`QRhi`](https://doc.qt.io/qt-6/qrhi.html) | [`qrhi.h`](https://github.com/qt/qtbase/blob/dev/src/gui/rhi/qrhi.h) | [Qt Shader Tools](https://doc.qt.io/qt-6/qtshadertools-index.html) | [`qshaderbaker.h`](https://github.com/qt/qtshadertools/blob/dev/src/shadertools/qshaderbaker.h) | [`qsb.cpp`](https://github.com/qt/qtshadertools/blob/dev/tools/qsb/qsb.cpp)
- `metal-cpp` (`Apache-2.0`): https://developer.apple.com/metal/cpp/
- `MoltenVK` (`v1.4.2`, `Apache-2.0`): https://github.com/KhronosGroup/MoltenVK
- `Dawn` (`BSD-3-Clause`): https://github.com/google/dawn | [`LICENSE`](https://github.com/google/dawn/blob/main/LICENSE) | [`docs/building.md`](https://github.com/google/dawn/blob/main/docs/building.md)
- `Dear ImGui` (`v1.93.1`, `MIT`): https://github.com/ocornut/imgui | [`LICENSE.txt`](https://github.com/ocornut/imgui/blob/master/LICENSE.txt)
- `Skia` (`BSD-3-Clause`): https://github.com/google/skia | [`LICENSE`](https://github.com/google/skia/blob/main/LICENSE)

### Swift nativo macOS, Apple Silicon Metal, AppKit y CI
- Metal y presentación: [Metal](https://developer.apple.com/metal/) | [`MTLStorageMode.shared`](https://developer.apple.com/documentation/metal/mtlstoragemode/shared) | [`MTLComputeCommandEncoder`](https://developer.apple.com/documentation/metal/mtlcomputecommandencoder) | [`MTLTextureUsage.shaderWrite`](https://developer.apple.com/documentation/metal/mtltextureusage/shaderwrite) | [`dispatchThreadsPerTile(_:)`](https://developer.apple.com/documentation/metal/mtlrendercommandencoder/dispatchthreadspertile(_:)) | [`CAMetalLayer`](https://developer.apple.com/documentation/quartzcore/cametallayer) | [`CAMetalDisplayLink`](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink) | [`MTKView`](https://developer.apple.com/documentation/metalkit/mtkview)
- AppKit / tableta / Sidecar / SwiftUI: [`NSEvent.isMouseCoalescingEnabled`](https://developer.apple.com/documentation/appkit/nsevent/ismousecoalescingenabled) | [`NSEvent.pressure`](https://developer.apple.com/documentation/appkit/nsevent/pressure) | [`NSEvent.tilt`](https://developer.apple.com/documentation/appkit/nsevent/tilt) | [`NSEvent.rotation`](https://developer.apple.com/documentation/appkit/nsevent/rotation) | [`NSEvent.tangentialPressure`](https://developer.apple.com/documentation/appkit/nsevent/tangentialpressure) | [`NSEvent.pointingDeviceType`](https://developer.apple.com/documentation/appkit/nsevent/pointingdevicetype-swift.property) | [`NSEvent.subtype`](https://developer.apple.com/documentation/appkit/nsevent/subtype) | [`NSResponder.tabletPoint(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/tabletpoint(with:)) | [`NSResponder.tabletProximity(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/tabletproximity(with:)) | [`NSResponder.changeMode(with:)`](https://developer.apple.com/documentation/appkit/nsresponder/changemode(with:)) | [`NSViewRepresentable`](https://developer.apple.com/documentation/swiftui/nsviewrepresentable)
- Interop y distribución macOS: [Swift C++ Interoperability](https://www.swift.org/documentation/cxx-interop/) | [Notarizing macOS Software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) | [GitHub Actions Runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) | [`actions/runner-images`](https://github.com/actions/runner-images/blob/main/README.md)
