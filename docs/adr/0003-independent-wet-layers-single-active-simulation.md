---
status: accepted
---

# Capas húmedas independientes sobre soporte compartido con simulación activa única

Para equilibrar el flujo de trabajo creativo que esperan los artistas acostumbrados a Rebelle 7 Pro (aislar un cielo, un fondo o una **veladura** sin estropear otras áreas de la obra) con un presupuesto de cómputo y memoria acotado en lienzos 2K–4K a 60–120 fps, adoptamos un modelo de **humedad independiente por capa sobre un único soporte físico compartido**, en el que **únicamente la capa húmeda seleccionada ejecuta la simulación física en tiempo real** (flujo, difusión, evaporación y gravedad). Al cambiar de capa, cualquier otra **capa húmeda** permanece en pausa con su agua y pigmento en suspensión intactos hasta que el artista vuelve a seleccionarla o la seca; las capas secas se compactan eliminando sus búferes de fluido, y fusionar capas que incluyan al menos una **capa húmeda** ejecuta primero **secar al instante** (evaporación física acelerada) de forma automática antes de combinar sus pigmentos secos.

## Considered Options

- **Un único pliego físico para toda la acuarela + capas únicamente secas**: maximiza la pureza analógica y minimiza la VRAM en 4K, pero impide trabajar lavados o veladuras húmedas aisladas por planos y elimina una de las ventajas clave de un **estudio pictórico** digital frente al papel físico.
- **Simulación física concurrente en todas las capas húmedas abiertas**: mantiene vivas y secándose en segundo plano todas las capas a la vez, pero multiplica el costo GPU por *N* capas activas en 4K y provoca cambios impredecibles fuera de foco (gotas por inclinación o **reflujos** en capas que el artista no está mirando).
- **Acoplamiento físico vertical entre capas húmedas** (el agua de una capa superior atraviesa y rehumedece la inferior): eleva la complejidad de simulación y memoria y contradice el propósito principal de separar la pintura en capas.

## Consequences

- **Presupuesto de cómputo GPU constante (1×) en 2K–4K**: el motor de fluidos solo despacha *tiles* activos para la capa seleccionada en cada instante; las capas secas liberan sus campos temporales de agua/velocidad y conservan únicamente su estado de pigmento seco sobre el **soporte**.
- **Previsibilidad creativa al inclinar y cambiar de capa**: la inclinación del **soporte** (gravedad y goteo) y el ciclo de secado afectan exclusivamente al **lavado** activo, sin alterar capas húmedas dejadas en espera.
- **Invariantes claros de composición, fusión y cambio de soporte**: todas las capas heredan el mismo grano/relieve y absorbencia del **soporte** y se superponen visualmente mediante **veladura** sustractiva; al fusionar una **capa húmeda** se ejecuta evaporación acelerada previa (evitando mezclar campos de velocidad/agua incompatibles); al cambiar de papel con la obra iniciada, la pintura ya seca conserva su distribución asentada mientras el agua activa y los nuevos trazos responden al nuevo soporte.
- **Implicaciones aguas abajo**: [Diseñar la arquitectura extensible del motor de soporte, acuarela y medios](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/10) y [Definir capas esenciales, historial de deshacer y formato de documento v1](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/12) deben modelar estados explícitos `seca` / `húmeda en pausa` / `húmeda activa` y la transición limpia al caer bajo el umbral mínimo de humedad.
