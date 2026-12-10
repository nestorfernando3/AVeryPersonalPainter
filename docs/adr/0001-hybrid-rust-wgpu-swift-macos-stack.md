---
status: accepted
---

# Arquitectura híbrida: núcleo portable Rust + `wgpu` con shell nativo macOS SwiftUI/AppKit

Para entregar en v1 un **estudio pictórico** con calidad de tableta gráfica sin concesiones y **ligereza** nativa en macOS —preservando portabilidad real hacia Windows y Linux en fases posteriores—, construimos el núcleo de simulación física, **medios reales**, mezcla de **pigmentos**, gestión del **soporte** y *compute shaders* WGSL puros en **Rust + `wgpu` v31**, envuelto en un shell nativo macOS en **Swift 6 + SwiftUI + AppKit** comunicado mediante un **C ABI estrecho generado con `cbindgen`**. El objetivo de compilación v1 es exclusivamente **macOS 14+ en Apple Silicon (`arm64`)**, compilable mediante un monorepo Cargo (`staticlib` `aarch64-apple-darwin`) + SwiftPM (`apps/macos/Package.swift`) + script reproducible de empaquetado `.app`/`.dmg` (dejando `Xcode.app` como herramienta opcional para profiling Metal y notarización).

## Considered Options

- **Rust puro (`wgpu` + `winit` + `egui`/`iced`/`Slint`/`GPUI`)**: descartado porque `winit` (`v0.30.13` y `v0.31.0-beta.5` sin PR `#4593` AppKit) bloquea hoy el soporte de presión e inclinación de tableta en macOS en todos los toolkits Rust derivados, lo que obligaría a mantener forks de infraestructura de ventanas en lugar del motor físico.
- **Swift 6 + Metal nativo (MSL) + SwiftUI/AppKit (Apple-only)**: descartado pese a su menor fricción en macOS y su acceso a *Tile Shaders* y ruta directa hacia iPadOS, porque obliga a reescribir shaders MSL y el núcleo si posteriormente se porta a Windows y Linux.
- **C++20 + Qt 6 (`QTabletEvent` + QML) + capa GPU dedicada (`SDL_gpu`/`wgpu-native`)**: descartado porque Windows/Linux no son obligatorios en el Día 1 de v1 y Qt 6 impone un bundle más pesado (~50–100 MB), enlace dinámico `LGPL-3.0` (o licencia `GPL-3.0`) y mayor fricción para lograr la **ligereza** nativa de macOS.
- **`UniFFI` / `swift-bridge` en lugar de `cbindgen`**: descartados como frontera primaria porque el canal crítico exige pasar el puntero crudo `*mut c_void` de `CAMetalLayer` hacia `wgpu::SurfaceTargetUnsafe::CoreAnimationLayer` y lotes contiguos `#[repr(C)]` de muestras de lápiz a 200–300+ Hz sin copias ni serialización; además, un C ABI mínimo es directamente reutilizable por futuros shells en Windows/Linux.

## Consequences

- **Calidad nativa en macOS desde el día 1**: el shell AppKit controla `NSEvent.isMouseCoalescingEnabled = false`, presión, inclinación, rotación axial, borrador, Apple Pencil vía Sidecar (`changeMode(with:)`) y pacing ProMotion 120 Hz mediante `CAMetalDisplayLink` (motivo del piso mínimo **macOS 14+**).
- **Núcleo 100 % Rust + WGSL puro y agnóstico de Apple**: no se enlazan librerías C++ dentro de Cargo (evitando dependencias como `google/ink-stroke-modeler` o `mitsuba-renderer/rgb2spec` en favor de `kurbo`, 1€ Filter en Rust y `nbvdkamp/rgb2spec-rs`), ni se usan escape hatches Metal (`wgpu::Device::as_hal`) salvo que el prototipo físico demuestre un cuello de botella real.
- **Dos toolchains y frontera FFI explícita**: el desarrollo y CI (`macos-15`/`macos-26` `arm64`) coordinan Cargo y SwiftPM, manteniendo una interfaz C ABI estrecha (~15–25 comandos gruesos) cubierta por un *wrapper* idiomático en Swift y cuidando la sincronización de tamaño de drawable entre `CAMetalLayer` y `wgpu::Surface`.
