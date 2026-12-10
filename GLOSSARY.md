# AVeryPersonalPainter

Estudio pictórico nativo enfocado en el acto de pintar con medios reales y simulación física, diseñado para ofrecer resultados comparables a herramientas profesionales con una interfaz clara y sencilla.

## Language

### Estudio y materiales

**Estudio pictórico**:
Aplicación de pintura dedicada exclusivamente al acto de pintar con medios reales, libre de herramientas ajenas como retoque fotográfico, vectores o animación.
_Avoid_: suite gráfica, editor multipropósito

**Soporte**:
La superficie física simulada sobre la que se deposita el material artístico (como papel de acuarela o lienzo), definida por su grano y capacidad de absorción.
_Avoid_: fondo, textura base

**Medio real**:
Material pictórico con comportamiento físico propio al interactuar con el soporte y los fluidos (en v1: acuarela fluida y grafito seco; extensible a futuro hacia óleo impasto).
_Avoid_: pincelada, filtro artístico

**Pigmento**:
Sustancia cromática que se mezcla de forma sustractiva al combinarse en la paleta o superponerse sobre el soporte, produciendo mezclas y veladuras naturales.
_Avoid_: color RGB, tinta genérica

**Paleta física**:
Superficie de mezcla en pantalla que reúne el estuche de pigmentos, la bandeja de mezcla y el vaso de agua para preparar pigmentos y humedad antes de aplicarlos sobre el soporte.
_Avoid_: selector de color, muestras

**Estuche de pigmentos**:
Colección curada de pastillas de pigmentos reales disponibles dentro de la paleta física.
_Avoid_: biblioteca de colores, muestras

**Bandeja de mezcla**:
Superficie cerámica integrada en la paleta física donde el artista combina pigmentos y dilución con el útil pictórico antes de llevarlos al soporte.
_Avoid_: mixer, lienzo auxiliar

**Vaso de agua**:
Punto de enjuague de la paleta física que descarga pigmento del útil pictórico y regula su humedad con agua limpia.
_Avoid_: botón limpiar color, reset de pincel

**Útil pictórico**:
Cada instrumento físico curado del estudio —pincel de acuarela, pincel de agua, esponja secante, lápiz de grafito o borrador moldeable— con comportamiento propio sobre el soporte.
_Avoid_: herramienta genérica, preset de pincel

**Carga y humedad**:
Cantidad de pigmento y proporción de agua retenidas por el útil pictórico al entrar en contacto con el soporte.
_Avoid_: opacidad, flujo digital

**Receta de pigmentos**:
Proporción específica de pigmentos y agua preparada en la bandeja de mezcla, cargada en un útil pictórico o presente en un lavado húmedo.
_Avoid_: color mezclado, código RGB, valor hexadecimal

**Muestreo físico**:
Captura directa de la receta de pigmentos desde una zona húmeda o la bandeja de mezcla, o su aproximación equivalente con pigmentos del estuche cuando la pintura ya está seca.
_Avoid_: cuentagotas RGB, copiar hex

**Ligereza**:
Principio del estudio que une una interfaz clara, limpia y de baja fricción cognitiva con respuesta fluida al trazo, sin renunciar al realismo físico.
_Avoid_: app básica, física simplificada

### Acuarela física

**Lavado**:
Aplicación fluida de agua y pigmento sobre una zona del soporte, ya sea en seco o sobre superficie previamente humedecida.
_Avoid_: relleno, mancha plana

**Veladura**:
Aplicación delgada y translúcida de pigmento sobre pintura ya seca para modular tono y luminosidad mediante superposición óptica sustractiva.
_Avoid_: transparencia, capa con opacidad

**Granulación**:
Asentamiento del pigmento en los valles del grano del soporte durante el secado, generando textura orgánica moteada.
_Avoid_: ruido, filtro de textura

**Borde de secado**:
Contorno oscurecido que se forma en el perímetro de un lavado húmedo al arrastrar la evaporación el pigmento hacia la frontera.
_Avoid_: edge darkening, anillo de café, trazo duro

**Reflujo**:
Marca orgánica de contorno nítido (coliflor) producida cuando agua fresca invade una zona semihúmeda y empuja el pigmento hacia el borde.
_Avoid_: backrun, bloom

**Rehumedecimiento**:
Reactivación de pigmento seco sobre el soporte al aplicar nuevamente agua o un pincel húmedo encima.
_Avoid_: re-disolución total, deshacer secado

**Tinción**:
Grado en que un pigmento se fija a las fibras del soporte al secarse y resiste el rehumedecimiento y el levantamiento.
_Avoid_: permanencia, opacidad, fijeza

**Levantamiento**:
Extracción controlada de pigmento húmedo o rehumedecido del soporte mediante un útil absorbente (pincel limpio o esponja secante) para aclarar tonos o rescatar luces.
_Avoid_: borrador de acuarela, goma

**Pincel seco**:
Comportamiento físico en el que un pincel con mínima carga de agua deposita pigmento solo sobre las crestas del grano del soporte, dejando blancos naturales en los valles.
_Avoid_: textura áspera, brocha rasgada

**Viraje de secado**:
Cambio sutil hacia un acabado más mate y ligeramente más luminoso que experimenta la acuarela al evaporarse el agua superficial y reaparecer el grano seco del soporte.
_Avoid_: decoloración, pérdida de saturación

**Capa húmeda**:
Capa de pintura con agua activa sobre el soporte compartido cuya dinámica física evoluciona únicamente mientras está seleccionada, quedando en pausa al cambiar a otra capa.
_Avoid_: lienzo independiente, capa de fluidos

### Medios secos

**Bruñido**:
Compactación y brillo satinado metálico que aparece sobre las crestas del soporte al presionar grafito blando, reduciendo la mordida posterior del papel en esa zona.
_Avoid_: brillo metálico, pulido digital
