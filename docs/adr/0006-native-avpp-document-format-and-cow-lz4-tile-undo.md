---
status: accepted
---

# Formato nativo `.avpp` en contenedor único y deshacer *Copy-on-Write* por *tiles* con LZ4 sobre física húmeda

Para preservar fielmente el estado físico completo de una obra de **AVeryPersonalPainter** —8 bandas espectrales `dry_RT`, 16 *slots* activos por capa (`settled_conc` y, cuando corresponde, **capas húmedas** vivas o en pausa), canal aislado `graphite RG16F`, metadatos deterministas del **soporte** y el estado de la **bandeja de mezcla** cerámica `512×512`— sin disparar la RAM durante `⌘Z` / `⇧⌘Z` en lienzos 4K, adoptamos un **formato nativo abierto `.avpp` de archivo único** (contenedor ZIP en modo `STORE` con bloques internos de *tiles* `64×64` comprimidos en **LZ4** + `manifest.json` + `preview.png` en Display P3) junto con un **historial de deshacer por acciones discretas del artista basado en deltas *Copy-on-Write* (CoW) únicamente sobre los *tiles* modificados**, comprimidos en RAM con LZ4 bajo un techo configurable (~1.5–2 GiB por defecto).

## Considered Options

- **OpenRaster (`.ora`) extendido como formato nativo v1**: descartado porque `.ora` asume capas rasterizadas PNG RGBA en sRGB y carece de soporte nativo para pares espectrales `(R(λ), T(λ))` en 8 bandas, tablas de 16 *slots* levantables, estado húmedo en pausa, grafito insoluble `RG16F` y **bandeja de mezcla** persistida; incrustar todos esos canales como blobs propietarios anularía la interoperabilidad real y duplicaría el tamaño del archivo.
- **Paquete-directorio macOS (`.avpp` como bundle de carpetas estilo `.rtfd`)**: descartado porque los directorios-paquete se rompen fácilmente al compartirse por GitHub, servicios web o al abrirse en futuros *ports* de Windows y Linux; un archivo único ZIP `STORE` + payloads LZ4 ofrece acceso aleatorio por entrada y portabilidad total.
- **Capturas completas de lienzo o grabación por *tick* de simulación para deshacer**: descartadas porque en un lienzo 4K con física a 30–60 Hz consumirían decenas de gigabytes en pocos segundos; registrar únicamente acciones discretas (`pen_up`, **secar al instante**, mojar capa, limpiar, fusionar, cambio de soporte u orden de capas) sobre los *tiles* `64×64` efectivamente tocados mantiene ≥ 50 pasos dentro de ~1.5–2 GiB de RAM.
- **Forzar secado automático al guardar el documento**: descartado porque interrumpiría sesiones de trabajo sobre un **lavado** abierto; serializar opcionalmente `fluid_half`, `fluid_full` y `wet_conc` únicamente cuando existen **capas húmedas** permite cerrar y retomar la pintura exactamente donde se dejó.

## Consequences

- **Cero pérdida física entre sesiones y compatibilidad con Finder/QuickLook**: reabrir un `.avpp` restaura la **bandeja de mezcla**, la calidez y semilla del **soporte**, las veladuras fijadas, el pigmento levantable por **tinción** y cualquier **capa húmeda** en pausa; `preview.png` (Display P3 con perfil ICC) habilita vistas previas instantáneas en Finder y en la vista de recientes.
- **Seguridad contra corrupción y recuperación**: todo guardado escribe a un archivo temporal y ejecuta reemplazo atómico (`replaceItemAt`), complementado con autoguardado de respaldo gestionado por `NSDocument`.
- **Coherencia con el motor de *tiles* ([ADR-0005](./0005-sparse-storage-tile-pools-hybrid-fluid-and-medium-module-contract.md))**: la misma unidad de *tile* `64×64` comprimida con LZ4 sirve para paginación LRU de capas inactivas, deltas CoW de deshacer/rehacer y serialización en `.avpp`, eliminando traducciones intermedias de formato.
- **Exportación separada de la persistencia**: la interoperabilidad externa en v1 se resuelve mediante exportación a PNG (8/16-bit) y JPEG con el grano del **soporte** compuesto en Display P3 (ICC embebido) u opción perceptual OKLCh → sRGB; `.ora` y PSD permanecen fuera del alcance de v1.

## Estado actual

*Última revisión: 2026-12-19 (`.avpp` esquema v2, `Custom(w, h)` y campaña `cargo-fuzz` en Kaggle).*

- **Esquema `.avpp` v2 (`AVPP_SCHEMA_VERSION = 2`):** incluye el canal de reserva `tiles_mask.lz4` y el indicador `has_mask` en `LayerInfo` ([ADR-0009](./0009-masking-fluid-reserve-channel.md)), migración automática v1→v2 en carga transaccional, soporte de formatos `Custom(w, h)` (`512..=8192` px, múltiplos de `64 px`, `≤ 4096` *tiles*), bandeja de mezcla cerámica `672×672` y miniatura Quick Look (`AvppThumbnail.appex`).
- **Endurecimiento y *fuzzing*:** carga 100 % transaccional con descompresión LZ4 acotada (`ArchiveBudgets`), cero `.unwrap()` en producción y **`828.795` ejecuciones** de `cargo-fuzz` (`load_avpp`, `decode_tile_blob`, `decode_tray_blob`) con `0` fallos.
- **Exportaciones externas ampliadas:** además de PNG/JPEG Display P3/sRGB, se incorporaron exportación por capas OpenRaster (`.ora` en $O(N)$, [ADR-0008](./0008-layered-openraster-export-in-context-layer-filters.md)) y *time-lapse* `.mov` H.264 reproducido desde el historial CoW, manteniendo `.avpp` v2 como formato nativo físico sin pérdida.
