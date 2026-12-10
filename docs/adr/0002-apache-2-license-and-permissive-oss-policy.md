---
status: accepted
---

# Licencia `Apache-2.0` y política estricta de dependencias OSS permisivas

Adoptamos **`Apache-2.0`** como licencia única para todo el repositorio de **AVeryPersonalPainter** (núcleo Rust, shaders WGSL y shell macOS Swift), acompañada de una política estricta de aceptar únicamente dependencias enlazadas en tiempo de ejecución bajo licencias permisivas aprobadas por la OSI (`MIT`, `Apache-2.0`, `BSD-*`, `ISC`, `Zlib`) o dominio público (`CC0-1.0`). Esta decisión es posible porque las investigaciones previas demostraron que todos los bloques recomendados para acuarela GPU, mezcla sustractiva de **pigmentos**, dinámica de trazo y grano del **soporte** son permisivos o `CC0-1.0` (ningún componente del motor exige copyleft).

## Considered Options

- **`GPL-3.0-or-later` (copyleft fuerte)**: descartada porque, aunque impediría forks propietarios del motor físico, es incompatible con los términos de distribución de la Mac App Store / iPadOS App Store (cláusulas anti-DRM/tivoización) y ninguno de los bloques elegidos del motor requiere copyleft.
- **`MIT OR Apache-2.0` dual**: descartada frente a `Apache-2.0` única para mantener un solo archivo `LICENSE` en todo el repositorio y preservar de forma uniforme la cláusula explícita de concesión y defensa de patentes de Apache 2.0 (manteniendo total compatibilidad con crates `MIT`/`BSD`/`CC0`).
- **`MPL-2.0` (copyleft débil por archivo)**: descartada por innecesaria complejidad de cumplimiento cuando el objetivo es máxima simplicidad de contribución y adopción en el ecosistema Rust/Swift.

## Consequences

- **Compatibilidad total de distribución**: permite publicar código fuente y `.dmg` en GitHub Releases hoy y mantiene abierta una futura distribución en la Mac App Store sin relicenciamiento.
- **Frontera legal explícita para herramientas y referencias**:
  - Se permite `MPL-2.0` únicamente en herramientas de compilación que no entran al binario final (como `cbindgen`).
  - Se prohíbe incorporar librerías con licencia no comercial (`Mixbox` `CC BY-NC 4.0`, `FluidX3D`), repositorios sin archivo `LICENSE`, o código copyleft (`Krita`/`Drawdance` `GPL-3.0-or-later`, el binario raíz `GPL-3.0-only` de `becool3000/PigmentStudio` —usando solo `crates/pigment-engine` `MIT` como referencia— y los scripts raíz `GPL-2.0+` de `mypaint-brushes` —usando solo activos `CC0-1.0`—).
- **Trazabilidad en entregas**: los paquetes `.app`/`.dmg` distribuidos en GitHub Releases deben incluir `LICENSE` y las atribuciones correspondientes (`NOTICE` / avisos `MIT`, `BSD-3-Clause` y `CC0-1.0`).
