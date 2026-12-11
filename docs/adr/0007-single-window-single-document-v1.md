---
status: accepted
---

# Ventana única y un documento abierto por instancia en v1

AVeryPersonalPainter v1 abre **un solo documento a la vez en una única ventana de estudio**, gestionada por `DocumentController` y no por `NSDocument`/`DocumentGroup`. Abrir otro `.avpp` sustituye al actual tras ofrecer guardar los cambios; los recientes se registran en `NSDocumentController` para el Dock y el menú Archivo.

## Considered Options

- **`NSDocument` con un motor por documento**: daría pestañas, Versiones, Duplicar/Renombrar/Mover y varias ventanas, pero multiplica la VRAM (un `WatercolorEngine` con su `CAMetalLayer`, cachés y simulación por ventana) y obliga a coordinar la simulación activa única ([ADR-0003](./0003-independent-wet-layers-single-active-simulation.md)) entre documentos.
- **`DocumentGroup` + `ReferenceFileDocument` (SwiftUI)**: mismo coste de memoria y menos control sobre la E/S asíncrona con préstamo exclusivo del motor (`EngineFileIOActor`).
- **Ventana única (elegida)**: un motor, presupuesto de memoria predecible en 4K y un flujo de estudio centrado en una obra.

## Consequences

- No hay Versiones de macOS ni varios documentos abiertos; la seguridad de datos descansa en el guardado atómico, la recuperación por documento y el autoguardado.
- La ventana de referencia (`⇧⌘R`) sigue siendo una ventana auxiliar, no un segundo documento.
- Revisar esta decisión cuando la paginación de capas permita un presupuesto de VRAM por documento (requisito previo para varias ventanas).
