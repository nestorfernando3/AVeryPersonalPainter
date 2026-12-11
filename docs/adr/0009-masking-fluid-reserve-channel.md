---
status: accepted
---

# Fluido de enmascarar: canal de reserva por capa, paredes de flujo cero y película solo en el *viewport*

La reserva de blancos es la técnica central de la acuarela realista y la auditoría [`docs/AUDITORIA-2026-12-11.md`](../AUDITORIA-2026-12-11.md) la marcó como P1 abierta. Añadimos dos **útiles pictóricos** nuevos, «Fluido de Enmascarar» (látex líquido, `ToolKind::MaskingFluid = 18`) y «Goma de Enmascarar» (crepé de caucho, `ToolKind::MaskRemover = 19`), en una categoría propia «Reserva» (`ToolCategory::Masking = 3`, `MediumKind::Masking = 2`). Ambos escriben un **canal de máscara `R8` disperso por *tile*** dentro del `SparseTileManager` de la capa activa. Cada píxel con cobertura `≥ 0,5` (`MASK_SEAL_THRESHOLD`) queda **sellado**:

- El *dab* de acuarela no deposita ni agua ni pigmento.
- El agua libre, el agua capilar y el pigmento lo tratan como una **pared de flujo cero**, igual que las paredes hacia *tiles* no asignados.
- El horneado a seco no lo vuelve a cocer.

Al retirar la máscara reaparece intacto el papel, o lo que estaba pintado y seco debajo.

## Decisión

### Almacenamiento

- **Formato.** Una `SingleSlabPool` perezosa (`"masking_fluid_r8"`) guarda 4 píxeles por `u32`: 1024 palabras y 4 KiB por *tile*. El *slot* ocupa el antiguo `GpuTileEntry._pad0`, que pasa a llamarse `mask_slot`, así que la entrada sigue midiendo 64 bytes y los sombreadores existentes no cambian de *layout*.
- **Banderas.** `TILE_FLAG_HAS_MASK` (bit 5) marca los *tiles* con máscara. `TileChannelFamily::Mask` y `TileChannelKind::Mask` integran el canal en la asignación, la captura y la restauración.
- **Coste cero sin máscara.** Una capa sin máscara no reserva memoria; los sombreadores ven un *buffer* ficticio de 4 bytes.

### Escritura: *dab* de máscara

- **Ruta propia.** `DAB_FLAG_MASK_APPLY` (bit 14) y `DAB_FLAG_MASK_REMOVE` (bit 15) envían el *dab* al punto de entrada `apply_mask_dab` de `graphite_dab.wgsl`. Reutiliza el *bind group layout* del grafito más el *binding* 10.
- **Sin carreras.** Cada invocación es dueña de una palabra empaquetada (4 píxeles), así que no hacen falta atómicos.
- **Aplicar.** `max(actual, smoothstep(1,0, 0,80, d))`: borde firme, como el látex real.
- **Retirar.** `actual · (1 − frote · presión · flujo)`, con chasquido a 0 por debajo de 0,03. Solo toca *tiles* que ya tienen máscara.
- **Agua y pigmento.** Ambos útiles emiten `water_amount = pigment_load = 0`. El borrador del lápiz sobre un útil de reserva se resuelve como `MaskRemover`.

### Lectura: paredes en la simulación

- **`brush_dab.wgsl`.** Vuelve antes de tiempo en los píxeles sellados, tanto en `apply_dab_tiles` como en `wet_entire_support_pass`.
- **`fluid_full.wgsl`.** Carga cooperativamente `sh_seal` en el halo `10×10`. Las caras con un extremo sellado dan flujo cero de agua libre y capilar. La evaporación sigue viendo al vecino sellado como aire seco, de modo que el lavado conserva su borde oscuro contra la reserva.
- **`fluid_half.wgsl`.** El bloque `2×2` promedia el sellado. Las tres pasadas (advección, divergencia y proyección) combinan las paredes de *tile* con las de máscara, y `classify_half_cell_fast` devuelve una pared de Neumann.
- **Transporte de pigmento.** `pigment_transport.wgsl` y `pigment_transport_multi.wgsl` anulan el flujo de pigmento en las caras selladas. El multibanco pasa a 19 *storage buffers*; Apple admite 31.
- **`bake_dry.wgsl`.** No re-hornea el pigmento asentado de un píxel sellado y deja su `dry_RT` bit-exacto. Si el *slot* seco es nuevo, lo inicializa como papel limpio.

### Visualización: película solo en el *viewport*

- **Compositor.** `composite_dirty_tiles.wgsl` escribe en el alfa de la textura `rgba16float` el valor `1 + cobertura`. El filtro GPU de huellas por *tile* hashea la máscara para que cada trazo de reserva recomponga su *tile*.
- **Película amarillenta.** `viewport.wgsl` dibuja una película translúcida de látex (≈ 42 % de mezcla multiplicativa cálida) solo si está activo el bit 5 del uniforme (`show_mask_overlay`). Solo lo activan la vista viva del estudio y la captura completa del *viewport*.
- **Exportaciones limpias.**
  - El modo *direct canvas*, las miniaturas y las previsualizaciones nunca activan el bit 5.
  - Todas las exportaciones recortan el alfa a `[0, 1]`, tanto las LUT `f16` como `unit_f32_to_u8`.
  - `readback_linear_p3_f32` fija el alfa a 1.

  Así, la película no puede llegar a ninguna exportación aunque una ruta futura lea el alfa.
- **Prueba.** La exportación es bit-idéntica con y sin máscara.

### Persistencia, deshacer y *fuzzing*

- **Formato `.avpp`.** El canal se serializa como `layers/<id>/tiles_mask.lz4` (`SnapshotChannel::Mask`). `AVPP_SCHEMA_VERSION` sube de 1 a 2 con el paso `migrate_v1_to_v2`. La migración es trivial, porque un documento v1 no tiene máscaras; `MIN_SUPPORTED` sigue en 1.
- **Deshacer.** El deshacer CoW por *tile* captura la máscara junto con el resto de canales. Un trazo de reserva sobre una capa seca usa `StrokeCaptureScope::MaskOnly` y captura solo 4 KiB por *tile*. Este enum reemplaza al booleano `dry_media_only`.
- **Fuzzing.** El objetivo `decode_tile_blob` incluye el canal de máscara.

### Alcance por capa

La máscara pertenece a la capa, igual que su agua y su pigmento ([ADR-0003](./0003-independent-wet-layers-single-active-simulation.md): capas húmedas independientes y una sola simulación activa). Consecuencias:

- **Qué protege.** Reserva el papel frente a la simulación de su propia capa. Una capa superior sin máscara pinta encima.
- **Qué se ve.** El compositor solo lee la máscara de la capa activa, así que la película muestra la reserva de la capa en la que se trabaja.
- **Fusionar hacia abajo.** Conserva la máscara de la capa de destino. La de la capa superior se descarta con ella.

## Considered Options

- **Máscara global de documento** (una sola reserva que atraviesa todas las capas): es más fiel al látex físico, que sella el papel para todo lo que venga después. Pero exige enlazar un *pool* de documento en cada simulación y en cada recomposición de cachés de nivel, y rompe la independencia de capas de ADR-0003. Queda como trabajo futuro, compatible con este formato.
- **Selecciones o cinta de enmascarar vectorial**: resuelven otro problema (recortes geométricos) y no reproducen el gesto pictórico de reservar con pincel.
- **Canal `R16F` o `f32`**: cuadruplica la memoria sin beneficio, porque la reserva es casi binaria.
- **Película dibujada como pasada aparte en Swift** (*overlay* de `CALayer`): habría que leer la máscara a la CPU en cada trazo y sincronizar transformaciones de cámara. El canal alfa del composite ya viaja con la imagen y sigue zoom, rotación y espejo sin coste.
- **Codificar la película en RGB y restarla al exportar**: frágil, y contamina cualquier lectura de color, como el cuentagotas o el análisis espectral.

## Consequences

- **Lavados con blancos limpios.** Un lavado sobre la reserva no deja agua ni pigmento, ni siquiera por capilaridad; el borde del lavado se oscurece contra el látex como en papel real.
- **Coste acotado.** 4 KiB por *tile* enmascarado y un *storage buffer* de solo lectura en cada pasada de fluido. Sin máscara, el coste es nulo.
- **Convención de alfa.** Cualquier código nuevo que lea el alfa del composite debe tratarlo como 1. Las rutas actuales ya lo hacen.
- **Compatibilidad.** Los documentos v1 abren sin cambios. Los documentos v2 no abren en versiones anteriores, que rechazan un `schema_version` mayor.

## Verificación

`crates/engine-gpu/tests/masking_fluid.rs`, *headless* en GPU, comprueba cinco casos:

1. Un lavado cruzado sobre una banda enmascarada deja exactamente 0 de agua libre, 0 de agua capilar y 0 de pigmento en la reserva durante 60 pasos, mientras el píxel de control se moja y se pigmenta.
2. La goma retira la máscara y revela el amarillo seco intacto en las 8 bandas de `dry_RT`. Después, un nuevo lavado sí llega al papel.
3. Deshacer y rehacer funcionan para trazos de fluido y de goma.
4. La máscara se guarda y se carga desde `.avpp` bit-exacta y sigue funcionando como pared.
5. La exportación es bit-idéntica con y sin máscara, con alfa 255, mientras el *viewport* vivo sí muestra la película.
