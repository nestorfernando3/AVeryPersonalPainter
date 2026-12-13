# Política de seguridad (Security Policy)

## Versiones con soporte

AVeryPersonalPainter se encuentra en fase beta (`0.2.x`). Las correcciones de seguridad se aplican sobre la rama principal (`main`) y el lanzamiento más reciente.

| Versión | Soporte de seguridad |
| --- | --- |
| `0.2.x` (rama principal) | Sí |
| `< 0.2.0` | No |

---

## Cómo reportar una vulnerabilidad

**No publiques vulnerabilidades de seguridad en *issues* o *pull requests* públicos.**

Para reportar de forma privada un problema de seguridad (por ejemplo, corrupciones de memoria en la frontera FFI, fallos de validación en el parser `.avpp`, bombas de descompresión LZ4/ZIP o problemas de firma/notarización):

1. Utiliza **GitHub Private Vulnerability Reporting** en la pestaña *Security → Advisories → Report a vulnerability* del repositorio (`https://github.com/nestorfernando3/AVeryPersonalPainter/security/advisories/new`).
2. Incluye en el reporte:
   - Versión o commit exacto (`git rev-parse HEAD`), versión de macOS y modelo de Mac.
   - Pasos mínimos de reproducción o un archivo `.avpp` / muestra de entrada reducida (PoC).
   - Impacto observado (cierre inesperado, agotamiento de memoria, escritura fuera de ruta, comportamiento indefinido en FFI, etc.).

### Tiempos de respuesta orientativos
- **Acuse de recibo:** en un plazo máximo de **5 días hábiles**.
- **Evaluación inicial y plan de mitigación:** en un plazo de **14 días**.
- **Divulgación coordinada:** publicaremos un aviso de seguridad junto con la versión corregida y acreditaremos al informante si así lo desea.

---

## Modelo de amenazas y superficie de ataque

AVeryPersonalPainter es una aplicación local de escritorio **sin telemetría ni conexiones de red**. Su superficie de ataque principal se concentra en el procesamiento de archivos externos potencialmente no confiables y en la frontera ABI C entre Swift y Rust:

### 1. Documentos `.avpp` no confiables
Un archivo `.avpp` es un contenedor ZIP *STORE* que incluye un manifiesto JSON, miniatura PNG y *blobs* binarios comprimidos con LZ4 (canales de *tiles* y mesa de mezcla). Al abrir un `.avpp` recibido de terceros, el motor debe resistir:
- **Bombas de descompresión LZ4 / ZIP:** el lector rechaza compresión ZIP distinta de `STORE`, valida los tamaños declarados frente a los bytes realmente leídos, verifica los prefijos de longitud descomprimida LZ4 antes de reservar memoria y aplica presupuestos por entrada y globales al archivo.
- **Carga corrupta o truncada:** la carga de documentos es transaccional: valida y construye el nuevo estado completo antes de reemplazar el documento abierto en memoria, evitando pérdida de trabajo o estados sin capas.
- **Metadatos malformados o fuera de rango:** validación de versión de esquema, número máximo de capas, correspondencia entre dimensiones y *preset* del lienzo, índices de *tile* y rangos de *slots* de pigmento.
- **Rutas ZIP maliciosas (*Zip Slip*):** los nombres de entradas se resuelven exclusivamente contra rutas lógicas en memoria; nunca se extraen entradas arbitrarias al sistema de archivos.

### 2. Imágenes de referencia y exportación
- La importación de imágenes de referencia se delega a los decodificadores nativos de macOS (`ImageIO` / `NSImage`) en solo lectura.
- La escritura de `.avpp` utiliza archivos temporales hermanos con `sync_all` y reemplazo atómico (`rename`) para impedir escrituras parciales o corrupción ante fallos.

### 3. Frontera FFI C (`engine-ffi` ↔ `CAvppEngine`)
- Toda función `extern "C"` envuelve la ejecución en `catch_unwind` para impedir que los pánicos de Rust crucen la frontera ABI hacia Swift.
- Los enumerados se reciben como enteros primitivos (`uint32_t` / `uint8_t`) y se validan antes de convertirse a tipos de Rust, evitando comportamiento indefinido (UB) ante valores fuera de rango.

### 4. Distribución y cadena de suministro
- **Runtime endurecido (Hardened Runtime):** las versiones firmadas con Developer ID se firman de adentro hacia afuera con *entitlements* mínimos (`apps/macos/Resources/AVeryPersonalPainter.entitlements`, sin excepciones JIT, sin *DYLD* y sin permisos de red) y se notarizan y grapan tanto el `.app` como el `.dmg`.
- **Dependencias Rust:** el CI y `scripts/verify-licenses.sh` ejecutan `cargo deny --locked check` completo (avisos RustSec, paquetes retirados/*yanked*, licencias permisivas OSI/CC0 y fuentes permitidas).
- **Integridad de descargas:** cada lanzamiento incluye `SHA256SUMS.txt` verificable con `shasum -a 256 -c SHA256SUMS.txt`.
