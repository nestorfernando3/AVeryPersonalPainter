---
status: accepted
---

# Kubelka-Munk de 2 constantes en 8 bandas, 16 *slots* activos por capa y secado estratificado de dos niveles

Para lograr mezcla sustractiva de **pigmentos**, **veladuras** ópticas fieles (tanto transparentes como cubrientes), **granulación** diferencial por especie y **rehumedecimiento** selectivo por **tinción** bajo licencia `Apache-2.0` y con salida nativa en Display P3, adoptamos un núcleo óptico propio de **Kubelka-Munk de dos constantes $(K(\lambda), S(\lambda))$** con composición estratificada de **Kubelka (1948/1954)** y corrección de frontera de **Saunderson (1942)** en **8 bandas espectrales canónicas (`f16`, 400–700 nm)**. Cada capa gestiona una tabla independiente de **16 *slots* de pigmentos activos** (`4×RGBA16F`, 32 B/px; *ping-pong* únicamente en la **capa húmeda** seleccionada según [ADR-0003](./0003-independent-wet-layers-single-active-simulation.md)), divide su estado seco en **pigmento fijado/teñido** como par óptico estratificado independiente del papel (`dry_RT`: `(R(λ), T(λ))` en 8 bandas, `4×RGBA16F`) más **pigmento asentado levantable** (`settled_conc[16]`, `4×RGBA16F` sobre *tiles* pintados, paginable/compactable en capas inactivas), y aísla el grafito insoluble en un canal dedicado `RG16F` por capa.

## Considered Options

- **Mixbox (`scrtwpns/mixbox`) o espacio latente RGB-in/RGB-out *clean-room***: descartados por licencia no comercial (`CC BY-NC 4.0` en Mixbox) y porque un espacio latente opaco ($R_\infty$) no modela **veladuras** translúcidas dependientes de espesor ni separación diferencial de pigmentos en un mismo **lavado**.
- **Kubelka-Munk de 1 constante ($K/S$, estilo `Spectral.js` / `wetpaint`)**: descartado porque no separa absorción $K$ de dispersión $S$, impidiendo distinguir acuarelas transparentes de pigmentos cubrientes o extender el mismo motor al óleo impasto de Fase 2.
- **8 *slots* de concentración en capa húmeda (`2×RGBA16F`)**: descartado pese a consumir la mitad de ancho de banda en la advección fluida, porque entra en conflicto con el **estuche de pigmentos** de 12–14 pastillas + tonos `+` cuando el artista moja toda la capa y pausa el secado (forzaría a fijar/secar un 9.º pigmento en medio de un lavado vivo).
- **8 bandas espectrales directas de $(K, S)$ en capa húmeda (`4×RGBA16F` + propiedades escalares)**: descartado porque supera en canales a 16 *slots*, pierde la **granulación** y **tinción** diferenciales entre dos pigmentos en el mismo charco y destruye la **receta de pigmentos** exacta para el **muestreo físico**.
- **Sustrato seco reflejado único `R(λ)` con papel horneado (`2×RGBA16F`, patrón `PigmentStudio`) o espesor homogéneo `(K·d, S·d)`**: `R(λ)` horneado rompe la composición óptica multicapa independiente y el cambio dinámico de **soporte** de [ADR-0003](./0003-independent-wet-layers-single-active-simulation.md); `(K·d, S·d)` ocupa la misma memoria que `(R, T)` pero pierde la estratificación real al superponer pigmentos cubrientes sobre lavados oscuros.
- **Estado seco únicamente en `dry_RT` + máscara escalar de levantamiento (sin `settled_conc[16]`)**: descartado porque al secar un lavado mixto impide levantar selectivamente un pigmento de baja **tinción** (p. ej. Azul Ultramar) dejando fijado otro teñidor (p. ej. Azul Ftalo) y no permite devolver especies múltiples a los 16 *slots* húmedos al rehumedecer.

## Consequences

- **Cero salto cromático húmedo→seco y fidelidad física completa**: unificar las mismas 8 bandas canónicas al renderizar la capa húmeda y al hornear en `dry_RT` elimina discontinuidades al concluir el secado; modular $k_2(w)$ según la altura de agua produce un **viraje de secado** sutil y continuo, y elevar $k_2 \approx 0.55\text{–}0.60$ extiende el mismo núcleo al óleo impasto en Fase 2 sin rediseñar el modelo cromático.
- **Catálogo ilimitado por obra sin límite rígido de 16 pigmentos**: al asignar una tabla de 16 *slots* por capa y hornear automáticamente en `dry_RT` el *slot* menos activo si una capa supera 16 pigmentos simultáneos (y consolidar a `dry_RT` al fusionar capas), el artista disfruta de todo el estuche + tonos `+` sin fricción ni topes visibles.
- **Aislamiento del grafito y borrado selectivo**: el canal `RG16F` independiente por capa (evaluado ópticamente sobre la fibra del **soporte**, debajo de las veladuras de acuarela dentro de la misma capa) garantiza que el borrador moldeable actúe únicamente sobre medios secos sin alterar la acuarela.
- **Colorimetría Display P3 nativa y tonos personalizados sin LUT en GPU**: la conversión CIE 1931 2° D65 → Linear Display P3 con mapeo perceptual OKLCh evita recortes artificiales de pigmentos cromáticos; `nbvdkamp/rgb2spec-rs` (`BSD-3-Clause`) se ejecuta solo en CPU al crear tonos `+`, y el **muestreo físico** sobre `dry_RT` proyecta por NNLS en CPU (< 0.2 ms) hacia las pastillas del estuche activo (con respaldo sintético si $\Delta E_{2000} > 2.0$).
- **Implicaciones de memoria para arquitectura del motor y formato de documento**: [Diseñar la arquitectura extensible del motor de soporte, acuarela y medios](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/10) y [Definir capas esenciales, historial de deshacer y formato de documento v1](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/12) deben implementar asignación dispersa por *tiles* (`64×64`), caché compuesto `(R, T)` y paginación/compactación de `settled_conc[16]` en capas inactivas para mantener el consumo de VRAM acotado en lienzos 4K con múltiples capas.

## Estado actual

*Última revisión: 2026-12-11 (`0.2.0-beta.1`, ver [`docs/DIAGNOSTICO-MEJORAS.md`](../DIAGNOSTICO-MEJORAS.md) §3.3, §3.4 y §3.10).*

### Implementado
- Modelo óptico Kubelka-Munk de 2 constantes $(K(\lambda), S(\lambda))$ en 8 bandas canónicas (`400–700 nm`) con composición estratificada de Kubelka (1948/1954) y corrección de Saunderson (1942), vectorizado sin ramas en WGSL y en `f64` en CPU (`crates/engine-core/src/spectral.rs`, `crates/engine-media/src/shaders/common.wgsl`).
- 14 pigmentos tradicionales + 2 *slots* personalizados (`+`, índices `14` y `15`), estado seco estratificado `dry_RT` (`4×RGBA16F`), pigmento asentado levantable `settled_conc[16]` en 4 bancos perezosos y canal `graphite RG16F` aislado con borrador moldeable selectivo.
- Colorimetría nativa Linear Display P3 con mapeo perceptual OKLCh y muestreo físico NNLS en CPU sobre `dry_RT`.

### Pendiente / divergencias actuales (Fases 1–2)
- **Paginación y compactación LRU/LZ4 de `settled_conc[16]` en capas inactivas:** aún no implementada; los *tiles* asentados de capas inactivas permanecen residentes en VRAM (programado para Fase 2).
- **Tabla de *slots* por capa con horneado automático al superar 16 pigmentos:** actualmente los *slots* `14` y `15` son globales al documento; redefinir un tono personalizado recolorea pintura existente en esos *slots* y no invalida capas inactivas (programado para Fase 2).
- **Calibración espectral medida:** las tablas $(K, S)$ de los 14 pigmentos en `crates/engine-core/src/pigment.rs` son curvas analíticas iniciales y quedan pendientes de ajuste contra espectros publicados o *drawdowns* medidos y citados en `NOTICE` (Fase 2).
- **Síntesis de tonos `+`:** se realiza mediante inversión espectral propia en `engine-core` en lugar de integrar `nbvdkamp/rgb2spec-rs`.
