---
status: accepted
---

# Exportación por capas OpenRaster: cada capa como el cambio que produce sobre la pila visible de debajo, con operador elegido por medición

Para exportar la obra por capas a OpenRaster (`.ora`) sin traicionar el compositor sustractivo, cada capa se exporta como **el cambio que produce en la imagen**: se compara el render de las capas visibles que tiene debajo (papel incluido) con el mismo render añadiéndole la capa, y se escribe el píxel OpenRaster que convierte el primero en el segundo. El operador de cada capa se elige midiendo ese cambio: `svg:multiply` si la capa solo oscurece (la veladura transparente típica), `svg:screen` si solo aclara y `svg:src-over` si hace ambas cosas, siempre con el **alfa mínimo** que reproduce el cambio. El papel desnudo es la capa inferior opaca y `mergedimage.png` lleva el compuesto físico del motor. Como los cambios se encadenan, la recomposición de la pila visible es exacta salvo cuantización.

## Contexto

El compositor no conoce el alfa. Cada capa guarda, por píxel y en 8 bandas, un par óptico `(R(λ), T(λ))` ([ADR-0004](./0004-eight-band-kubelka-munk-slots-and-stratified-dry-layers.md)). Las capas se apilan con la composición de Kubelka (1948),

$$R_{12} = R_2 + \frac{T_2^2\,R_1}{1 - R_1 R_2}, \qquad T_{12} = \frac{T_1 T_2}{1 - R_1 R_2},$$

y la pila se evalúa sobre la reflectancia interna del papel con la corrección de Saunderson. El modo Luz (`LAYER_BLEND_SCREEN_LIGHT`) no es un *screen* sobre el color final: aclara la reflectancia de la pila de pigmentos y reduce su transmitancia (`T_out = min(T_bot, 1 − R_out)`), de modo que su efecto depende de lo que haya debajo. Un lector de OpenRaster (Krita, GIMP, MyPaint) solo sabe hacer `co = cb·(1 − αs) + αs·B(cb, cs)` con un alfa **escalar** y unos pocos operadores W3C, sobre valores sRGB codificados.

Hay dos desajustes de fondo:

1. **La transmisión de una veladura tiene color.** Un alfa escalar con `src-over` no expresa un filtro: con una capa aislada, una veladura azul sobre amarillo se convierte en una mezcla turbia, no en el verde de la pintura.
2. **Kubelka no es lineal en el fondo.** Por la interreflexión `1/(1 − R₁R₂)`, el efecto de una capa depende de lo que tenga debajo. Ningún operador de OpenRaster lo reproduce con una imagen independiente del contexto.

## Decisión

### Derivación en contexto

Sea `P` el render del papel desnudo y, para la capa `i`, `B_i` el render de las capas visibles por debajo de `i` (al principio, `P`) y `T_i` el render de `B_i` con la capa `i` añadida, con su opacidad y su modo de fusión tal como los aplica el motor. Todos los renders pasan por el mismo camino de exportación (soporte, macrorruido, Saunderson, mapeo OKLCh a sRGB y codificación) y se comparan en valores sRGB **codificados** normalizados, que es el dominio en que mezclan los lectores.

Para cada píxel se calcula el valor OpenRaster `(C, α)` que lleva `B_i` a `T_i` bajo el operador elegido:

- **`svg:multiply`**: filtro `M = T/B`, `α = 1 − min(M)`, `C = (M − min M)/α`, de modo que `B·(1 − α + α·C) = B·M = T`.
- **`svg:screen`**: `s = 1 − (1 − T)/(1 − B)`, `α = max(s)`, `C = s/α`, de modo que `B + α·C·(1 − B) = T`.
- **`svg:src-over`**: el menor `α` que mantiene `C = B + (T − B)/α` dentro de `[0, 1]` en los tres canales. Es exacto para cualquier cambio.

El operador de cada capa se decide midiendo cuántos píxeles aclara y cuántos oscurece (umbral de 1/255): `multiply` si los que aclaran no pasan del 0,2 % de los que cambian, `screen` en el caso simétrico y `src-over` en cualquier otro. Donde el papel no cambia, la capa queda **transparente** (`α = 0`), así que se ve y se edita con sentido en cualquier programa.

Si la capa es visible, `T_i` pasa a ser el fondo de la siguiente. Una capa oculta se deriva igual (sobre las visibles de debajo, con ella añadida), se exporta con `visibility="hidden"` y no cambia el fondo de las siguientes. Como los cambios se encadenan, `P` más las capas visibles reproduce el compuesto del documento.

### Contenedor

- OpenRaster 0.0.6: entrada `mimetype` (`image/openraster`) primero y sin comprimir; todas las entradas `STORE` (los PNG ya van comprimidos); `stack.xml` con `<image version="0.0.6" w h>` y una `<stack>` de arriba abajo; un PNG por capa en `data/`; `mergedimage.png` y `Thumbnails/thumbnail.png` (lado mayor ≤ 256 px).
- El papel es la capa inferior «Paper», opaca, `svg:src-over` y `edit-locked="true"` (extensión de Krita y MyPaint que los demás ignoran).
- Capas, papel y `mergedimage.png` en PNG RGBA de **16 bits** sin *dithering* (el ruido independiente por capa se acumularía al recomponer), con un **perfil ICC sRGB incrustado** (`iCCP`, generado en `engine-core` como el de Display P3). No se usa el *chunk* `sRGB`: Krita 5 se bloquea al importar un PNG de 16 bits que lo lleva y trata uno sin etiquetar como luz lineal (medido: ΔE76 medio de 21,9 al recomponer). La miniatura va en 8 bits.
- Los nombres de capa se escapan como atributos XML. La opacidad ya va horneada en los píxeles (`opacity="1.000"`).
- Las capas húmedas se exportan en su estado óptico actual, sin avanzar la simulación. El grafito queda dentro del render de su capa, como en pantalla.

### Documento abierto

La exportación cambia la visibilidad de las capas solo de forma transitoria (sin pasar por el historial) y la restaura, recompone y devuelve el control con la misma imagen en pantalla, las mismas propiedades de capa y los mismos pasos de deshacer y rehacer. Corre en el préstamo exclusivo del motor de la E/S en segundo plano, con la píldora de progreso de las exportaciones.

## Opciones consideradas

- **Cada capa sola sobre el papel real, siempre con `svg:multiply`** (la primera propuesta de este ADR). Hace exacta una capa aislada (ΔE₀₀ medio 0,017), pero se midió y se descartó: con tres veladuras (Amarillo Indio, Azul Ftalo, Carmín) el ΔE₀₀ fue de 3,3 de media y 14,4 en el percentil 95, y el modo Luz quedó irreconocible (ΔE₀₀ medio 27,8), porque su efecto sobre el papel desnudo es casi nulo. Tampoco puede aclarar: un blanco cubriente sobre Sombra Tostada dio ΔE₀₀ medio 28,5.
- **Matizado con dos fondos (capa sobre papel blanco ideal frente a papel negro)** para obtener una capa `src-over` independiente del contexto. El alfa sale por canal y OpenRaster admite uno: al colapsarlo, una veladura coloreada deja de ser un filtro. Hereda además el error de interreflexión de la opción anterior.
- **Dos capas por capa (`svg:multiply` para `T²` más `svg:plus` para `R`).** Es la linealización de primer orden de Kubelka. Duplica la pila, sigue dependiendo del contexto por la interreflexión, y `svg:plus` sobre valores codificados no es invariante a la curva de tono.
- **Pila acumulada (cada PNG es la obra hasta la capa `i`, opaca).** Recompone igual de bien, pero cada capa tapa a las de debajo: no se pueden ocultar ni retocar por separado.
- **Datos espectrales propios dentro del `.ora`.** Ningún lector los usaría, y para conservar la física ya existe el `.avpp` ([ADR-0006](./0006-native-avpp-document-format-and-cow-lz4-tile-undo.md)).

## Consecuencias

- **Fidelidad**: la obra visible se recompone fuera de la app como se ve dentro, con cualquier combinación de modos, pigmentos cubrientes o capas en modo Luz.
- **El precio es la independencia de las capas**: cada PNG es el efecto de su capa *sobre lo que tenía debajo al exportar*. Si en otro programa se oculta o se repinta una capa inferior, las superiores no se recalculan. Las capas que solo oscurecen (`multiply`) siguen comportándose como un filtro plausible; las `src-over` llevan el color de la pintura tal como se veía. La hoja de exportación lo resume en una línea y remite al `.avpp` para seguir pintando.
- **Pocas capas salen como `multiply`**: muchos pigmentos de acuarela dispersan algo de luz y, en el modelo, aclaran algún canal sobre papel o sobre fondos oscuros (Amarillo Indio sobre papel aclara algún canal en el 96 % de los píxeles que cambia, y en el 90 % lo hace en 7/255 o más). En esos casos la medición escoge `src-over`, que es exacto.
- **Coste**: `N + 2` composiciones completas (fusionada, papel y una por capa) y dos imágenes sRGB de 16 bits en memoria (fondo y capa). La derivación y la codificación PNG van en paralelo por bandas de filas.

## Validación

1. **Prueba headless en Rust** (`crates/engine-gpu/tests/openraster_export.rs`, en CI): un lector OpenRaster mínimo comprueba la estructura (primera entrada `mimetype` sin comprimir, `stack.xml`, miniatura ≤ 256 px, orden, nombres escapados, visibilidad y papel transparente fuera de lo pintado), recompone con las fórmulas W3C de `svg:src-over`, `svg:multiply` y `svg:screen` en valores codificados y compara con `mergedimage.png` en CIEDE2000 sobre los píxeles pintados. Resultados en Canvas2K:

   | Caso | Operadores elegidos | ΔE₀₀ medio | p95 | máx. |
   |---|---|---|---|---|
   | Una capa (Azul Ultramar) | `multiply` | 0,017 | 0,154 | 0,338 |
   | Tres veladuras (Amarillo Indio, Azul Ftalo, Carmín en modo Veladura) | `src-over` ×3 | 0,000 | 0,001 | 0,003 |
   | Modo Luz sobre lavado | `multiply`, `src-over` | 0,008 | 0,027 | 0,325 |
   | Blanco de Titanio sobre Sombra Tostada | `multiply`, `src-over` | 0,001 | 0,001 | 0,002 |

   Umbrales de la prueba: media ≤ 0,5 y p95 ≤ 1,0 en los casos de varias capas; media ≤ 0,5 y máximo ≤ 1,5 con una capa. La misma batería comprueba que el documento abierto no cambia.
2. **Lectura externa con Krita 5** (manual, fuera de CI): `krita --nosplash --export --export-filename recompuesto.png glazes.ora` sobre el `.ora` de las tres veladuras que deja la prueba con `AVPP_ORA_EXPORT_DIR`. Frente a `mergedimage.png`, el aplanado de Krita (en 8 bits) da ΔE76 medio 0,27, p95 0,57 y máximo 1,27 sobre los 784.156 píxeles pintados.

## Estado actual

*Implementado el 2026-12-11.* `WatercolorEngine::export_openraster` (`crates/engine-gpu/src/engine/document_io.rs`) y la derivación, el contenedor y el perfil (`crates/engine-gpu/src/export.rs`, `crates/engine-core/src/icc.rs`); `ExportFormat::OpenRasterLayers` / `AvppExportFormat_OpenRasterLayers = 5` por `engine_export_image`; opción «OpenRaster por capas» en la hoja de exportación de la app.
