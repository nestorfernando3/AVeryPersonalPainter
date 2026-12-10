# Investigación OSS: Simulación física de acuarela en GPU en tiempo real

- **Ticket**: [`nestorfernando3/AVeryPersonalPainter#2`](https://github.com/nestorfernando3/AVeryPersonalPainter/issues/2)
- **Bloquea**: `#8` (stack técnico, alcance de plataformas y licencia) y `#10` (arquitectura extensible del motor de soporte, acuarela y medios)
- **Objetivo**: Evaluar desde **fuentes primarias** (repositorios oficiales, código fuente, archivos `LICENSE`, artículos SIGGRAPH/Eurographics/IEEE y especificaciones de hardware) qué librerías open source, motores reutilizables e implementaciones de referencia en GPU existen hoy para simular acuarela física en tiempo real en lienzos 2K–4K (60–120 fps en Apple Silicon), comparando fidelidad frente a Rebelle 7 Pro, licencias exactas y facilidad de integración en un núcleo nativo propio.

---

## 1. Resumen ejecutivo y veredicto

1. **No existe hoy una librería OSS «lista para enchufar» (drop-in) y madura en producción que replique la simulación de acuarela de Rebelle 7 Pro en GPU a 2K–4K.** Los proyectos grandes de pintura libre como **Krita** (`GPL-3.0-or-later`) no cuentan con un motor de dinámica de fluidos en GPU (su arquitectura de pinceles y compositing opera en *tiles* en CPU y sus experimentos históricos de acuarela fueron retirados).
2. **Sin embargo, sí existe un ecosistema reciente y muy valioso de implementaciones OSS de referencia en GPU** con licencias permisivas verificadas (`MIT` y `MIT OR Apache-2.0`) que resuelven piezas clave del problema:
   - **[`bgyss/wetpaint`](https://github.com/bgyss/wetpaint)** (`MIT OR Apache-2.0`, Rust + `wgpu`/WGSL): es el motor OSS nativo más completo localizado en cobertura de fenómenos físicos de acuarela (difusión de velocidad, gravedad/inclinación, goteo, proyección, transporte conservativo agua-pigmento, evaporación, deposición, rehumedecimiento, bordes oscurecidos y granulación), con pruebas de paridad CPU/GPU. **Cautelas**: es un repositorio muy joven (creado en noviembre de 2026, 6 commits), su backend GPU almacena 44 planos `f32` sin comprimir (~2.95 GB por capa en 4K), todavía no porta la mezcla sustractiva de pigmentos al shader WGSL y realiza el estampado del pincel en CPU con copia de rectángulos.
   - **[`msurguy/watercolor-playground`](https://github.com/msurguy/watercolor-playground)** (`MIT`, TypeScript + WebGL2 GLSL ES 3.0, derivado de [`johnowhitaker/inkwash`](https://github.com/johnowhitaker/inkwash) `MIT` y [`PavelDoGreat/WebGL-Fluid-Simulation`](https://github.com/PavelDoGreat/WebGL-Fluid-Simulation) `MIT`): aporta los patrones arquitectónicos más pragmáticos para alcanzar 60–120 fps en 2K–4K — **malla de velocidad/presión desacoplada a menor resolución** (`SIM_BASE = 256`), pigmento espectral de 7 bandas en `2×RGBA16F` a resolución completa del documento, flujos conservativos en caras de téxel confinados por movilidad de humedad y recorte dinámico de región húmeda activa (`wetMaskFS`).
   - **[`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink)** (`MIT OR Apache-2.0`, Rust + `wgpu`/WGSL) y **[`komietty/unity-moxi-ink`](https://github.com/komietty/unity-moxi-ink)** (`MIT`, HLSL Compute): referencias limpias del método Lattice Boltzmann (LBM D2Q9) de Chu & Tai (2005) con *pinning* y percolación fibrosa, sobresalientes para papeles muy absorbentes pero costosas en VRAM y pasos por píxel en 4K.
   - **[`jfernand/curtis-watercolor`](https://github.com/jfernand/curtis-watercolor)** (`MIT OR Apache-2.0`, Rust + `kubelka_munk.wgsl`): referencia limpia y determinista de Curtis et al. (1997) sobre malla escalonada (*staggered MAC grid*), aunque la simulación corre en CPU y omite la capa capilar (*backruns*).
3. **Trampas legales detectadas en la auditoría de licencias**:
   - Varias implementaciones GPU llamativas **carecen por completo de archivo `LICENSE`** (todos los derechos reservados por defecto; no pueden copiarse legalmente, solo estudiarse como bibliografía): [`ivanyou028/ink-canvas`](https://github.com/ivanyou028/ink-canvas) (Metal/Swift MoXi), [`ScherbakovAl/watercolor_gpu`](https://github.com/ScherbakovAl/watercolor_gpu) (Rust/wgpu LBM multipigmento), [`mattatz/unity-lbm-ink-simulation`](https://github.com/mattatz/unity-lbm-ink-simulation), [`Dubu911/Watercolor_simulation`](https://github.com/Dubu911/Watercolor_simulation), [`whiteki3011s/aquarelle`](https://github.com/whiteki3011s/aquarelle) y [`mrKyrik/watercolor-simulator`](https://github.com/mrKyrik/watercolor-simulator) (su README muestra una insignia «MIT» rota que apunta a un `LICENSE` inexistente).
   - Solvers GPU LBM genéricos de alto rendimiento como **[`ProjectPhysX/FluidX3D`](https://github.com/ProjectPhysX/FluidX3D)** usan una **licencia personalizada no comercial** que prohíbe distribución comercial y entrenamiento de IA; deben descartarse.
4. **Recomendación arquitectónica para `AVeryPersonalPainter` v1**: Construir un **núcleo nativo propio de simulación fluida en GPU** (en WGSL sobre `wgpu` o en Metal MSL, alineado con `#5`/`#8`) basado en un **modelo híbrido de 3 capas sobre el soporte (agua libre + fluido capilar poroso + pigmento depositado/fijado)** con **ecuaciones de aguas someras / Navier-Stokes confinado a humedad** (linaje Curtis 1997 + Van Laerhoven 2005), adoptando:
   - representación compacta nativa en **`FP16` (`RGBA16F`/`RG16F`/`R16F`) + mapas del soporte en `R8`/`RGBA8`** (~58–74 B/celda en lugar de 176 B/celda),
   - **desacoplamiento de resolución** (velocidad/presión a 1/2 resolución; humedad, capilaridad, pigmento y grano del soporte a resolución completa 2K–4K),
   - **despacho disperso por *tiles* activos** (bloques de `64×64` con agua > ε; coste cero en regiones secas),
   - **desacoplamiento temporal** (física fluida a 30–60 Hz constantes; entrada de lápiz, estampado del medio real en GPU y visualización a 60–120 fps),
   - y una interfaz de campos del soporte que permita extender el mismo motor en **Fase 2 a óleo/impasto** añadiendo espesor/relieve y viscosidad no newtoniana (como [`dli/paint`](https://github.com/dli/paint) y Chen et al. 2015).

---

## 2. Fundamentos algorítmicos y familias de simulación física (fuentes primarias)

Toda simulación física interactiva de acuarela acopla tres subsistemas sobre el **soporte** (papel definido por su altura microscópica, rugosidad y porosidad/absorbencia): **(a) transporte de agua**, **(b) advección, difusión, deposición y rehumedecimiento de pigmentos**, y **(c) composición óptica sustractiva** (analizada en detalle en el ticket `#3`). En la literatura gráfica existen cuatro familias principales:

| Familia algorítmica | Artículo fundacional (fuente primaria) | Ecuaciones / Estado por celda | Fenómenos naturales que resuelve mejor | Limitaciones para tiempo real 2K–4K |
|---|---|---|---|---|
| **1. Aguas someras / Navier-Stokes en malla MAC + 3 capas** | Curtis, Anderson, Seims, Fleischer & Salesin (SIGGRAPH 1997), [*Computer-Generated Watercolor*](https://grail.cs.washington.edu/projects/watercolor/) (DOI: `10.1145/258734.258896`) | 3 capas: agua libre $(u, v, p)$ en malla escalonada, capa de pigmento suspendido/depositado $(g_k, d_k)$ y capa capilar saturada $s$ + altura del soporte $h$. | Bordes oscurecidos (*edge darkening*), *backruns* (coliflores), granulación en valles del papel, veladuras ópticas Kubelka-Munk. | El algoritmo original de 1997 es *offline*: relajación iterativa de divergencia hasta 50 pasadas por paso y paso explícito con viscosidad acotada ($\mu < 0.25$). |
| **2. Modelo distribuido / GPU interactivo de pintura acuosa (3 capas simplificadas)** | Van Laerhoven, Liesenborgs & Van Reeth (CGI 2004, DOI: `10.1109/CGI.2004.1309281`) y Van Laerhoven & Van Reeth (CAVW 2005), [*Real-Time Simulation of Watery Paint*](https://doi.org/10.1002/cav.95) | Aguas someras / Navier-Stokes semi-lagrangiano ([Stam 1999](https://doi.org/10.1145/311535.311548); [Harris, GPU Gems Ch. 38](https://developer.nvidia.com/gpugems/gpugems/part-vi-beyond-triangles/chapter-38-fast-fluid-dynamics-simulation-gpu)) + flujo capilar + gravedad/inclinación + deposición/elevación en GPU. | Interactividad en tiempo real, difusión húmedo-sobre-húmedo, inclinación/gravedad, secado y rehumedecimiento, granulación y extensibilidad a gouache/medios densos. | Requiere diseñar flujos conservativos de masa (evitar pérdida de pigmento o difusión numérica en semi-lagrangiano puro) y acotar presión/estabilidad con 1–4 iteraciones de Jacobi. |
| **3. Lattice Boltzmann Method (LBM D2Q9) en medios porosos** | Chu & Tai (SIGGRAPH 2005), [*MoXi: Real-Time Ink Dispersion in Absorbent Paper*](https://doi.org/10.1145/1073204.1073221) | 9 distribuciones $f_0 \dots f_8$ por celda (D2Q9 BGK) + bloqueo de fibras $\kappa$ + umbral de *pinning* del frente húmedo + 3 capas (superficie, flujo, fijación). | Percolación capilar orgánica (*feathering* fibroso), frentes de secado con bordes dentados y *backruns* realistas en papeles muy absorbentes (xuan/sumi-e y algodón poroso). | Memoria alta ($\ge 9$ floats × doble buffer solo para agua, $>200$ B/celda en `f32`; `f16` introduce pérdida de pigmento según [Chu & Tai 2005](https://doi.org/10.1145/1073204.1073221) y [`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink/blob/main/src/gpu.rs)). Velocidad máxima acotada ($Ma \ll 1$), dificultando goteos rápidos por inclinación; escala mal en 4K sin *sparse tiling*. |
| **4. Híbrido geométrico / poligonal procedural** | DiVerdi, Krishnaswamy, Měch & Ito (IEEE TVCG 2013), [*Painting with Polygons: A Procedural Watercolor Engine*](https://doi.org/10.1109/TVCG.2012.295) | Polígonos vectoriales deformados + mapas de humedad/textura + sombreado procedural. | Escalabilidad casi independiente de la resolución, memoria mínima y rapidez en dispositivos limitados. | No simula fluidos verdaderos: las coliflores, mezclas húmedo-sobre-húmedo complejas y la gravedad/goteo sobre trazos superpuestos resultan artificiales frente a Rebelle 7 Pro. |

**Nota de extensibilidad hacia Fase 2 (óleo / impasto)**: El enfoque de malla Euleriana en GPU con campo de velocidad + espesor/altura del medio real conecta de forma directa con la literatura de pintura viscosa en GPU — en particular Chen, Kim, Ito & Wang (SIGGRAPH Asia 2015), [*Wetbrush: GPU-based 3D Painting Simulation at the Bristle Level*](https://doi.org/10.1145/2816795.2818066), y la implementación WebGL MIT [`dli/paint`](https://github.com/dli/paint). Mantener una representación de capas sobre el soporte basada en campos 2D (`FP16`) permite reutilizar el mismo pipeline de soporte, cámara, *tiling* y renderizado al añadir óleo/impasto en Fase 2.

---

## 3. Catálogo auditado de librerías, motores y referencias OSS

Todas las licencias listadas abajo fueron verificadas **leyendo directamente los archivos de licencia y código fuente** en los repositorios oficiales.

### 3.1. Candidatos principales en GPU (con licencia OSS verificada)

#### A. [`bgyss/wetpaint`](https://github.com/bgyss/wetpaint) (`wet-fluid` + `wet-fluid-gpu`)
- **Lenguaje / API GPU**: Rust (edition 2024) + `wgpu 30` / WGSL compute shaders ([`crates/fluid-gpu/src/fluid.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/fluid.wgsl), [`crates/fluid-gpu/src/lib.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/lib.rs)).
- **Licencia exacta verificada**: Dual **`MIT OR Apache-2.0`** ([`Cargo.toml`](https://github.com/bgyss/wetpaint/blob/main/Cargo.toml), [`LICENSE-MIT`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-MIT), [`LICENSE-APACHE`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-APACHE)). En [`CLAUDE.md`](https://github.com/bgyss/wetpaint/blob/main/CLAUDE.md) declara explícitamente desarrollo limpio sin código ni activos propietarios de terceros.
- **Madurez y mantenimiento**: **Muy temprana / experimental** — repositorio creado el 2 de noviembre de 2026, 6 commits, 1 estrella, 0 forks, mantenido por un solo autor (Brian Gyss). Aunque está bien estructurado en 11 crates desacoplados con pruebas de paridad CPU/GPU ([`crates/fluid-gpu/tests/parity.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/tests/parity.rs)) y benchmark ([`crates/fluid-gpu/examples/bench.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/examples/bench.rs)), no está probado en producción ni publicado como librería estable.
- **Modelo físico real (auditado en `fluid.wgsl` y `crates/fluid/src/kernels/`)**:
  - Simulación en malla Euleriana sobre región húmeda activa (`k_bbox` / `k_bbox_final` con `atomicMin`/`atomicMax`).
  - **Dos capas de pigmento** (`Dens` = suspendido móvil; `Mid` = depositado en el soporte) con color, cantidad y espesor; mapa de agua libre (`P_W`); velocidad (`P_U`, `P_V`); y 6 mapas del soporte (`active`, `open`/máscara húmeda, `factor` de amortiguación, `absorb` absorbencia, `height` relieve con signo, más un mosaico de granulación `1024×1024`).
  - **15 *entry points* WGSL**: difusión rápida/completa de velocidad con pendiente de altura del soporte y gravedad por inclinación (`gx`, `gy`), confinamiento al área húmeda (*lookahead* 1.5 celdas), advección semi-lagrangiana, proyección de presión en 1 pasada (`k_divergence` → `k_relax` → `k_project`), transporte conservativo de masa en dos pases (*scatter* de pesos bilineales + *gather*), secado con evaporación dependiente de absorbencia, limitador de borde (*edge darkening*), granulación en la ventana de secado (`w ∈ (0.01, 0.02)`), rehumedecimiento (`k_rewet`) y **goteo discreto por gravedad** (`k_drip_spawn` / `k_drip_move` en GPU).
- **Limitaciones técnicas críticas detectadas en el código fuente**:
  1. **Huella de memoria en GPU excesiva para 4K**: `GpuLayer::upload_on` asigna `N_PLANES = 32` + `N_MAPS = 6` + `out` (6 floats) = **44 floats `f32` por celda (176 B/celda)**, cuantizando a `f16` por software (`pack2x16float`) dentro de buffers `f32` para igualar la referencia CPU. En `4096×4096` consume **~2.95 GB por capa húmeda** (más el buffer `readback`).
  2. **Mezcla sustractiva aún ausente en GPU**: [`crates/fluid-gpu/src/lib.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/lib.rs) afirma explícitamente `assert!(layer.pigment.is_none(), "GPU backend supports normal mixing only")` — el mezclador Kubelka-Munk de `wet-pigment` solo corre en CPU.
  3. **Estampado de pincel en CPU**: Según [`CLAUDE.md`](https://github.com/bgyss/wetpaint/blob/main/CLAUDE.md), los trazos se estampan en CPU y se sincroniza el rectángulo afectado (`k_pack`/`k_unpack`) con la GPU, lo que introduce latencia CPU↔GPU bajo trazos rápidos a 120 Hz.
  4. **Calidad y constantes empíricas**: Emplea numerosas constantes afinadas empíricamente (`params.rs`: `plaster_flow_limit`, `dryme_edge`, `border_curve`) y una proyección de presión de 1 sola iteración; su calidad visual en veladuras complejas aún no ha sido validada a gran escala frente a Rebelle 7 Pro.
- **Facilidad de reutilización**: Alta a nivel de diseño e inspiración arquitectónica (crates `wet-fluid` y `wet-fluid-gpu` limpios, sin dependencia de UI), **pero requiere refactorización profunda** (empaquetado `FP16` nativo, mezcla sustractiva en GPU y estampado directo en GPU) antes de usarse en producción a 4K.

#### B. [`msurguy/watercolor-playground`](https://github.com/msurguy/watercolor-playground) (y su base [`johnowhitaker/inkwash`](https://github.com/johnowhitaker/inkwash))
- **Lenguaje / API GPU**: TypeScript + WebGL2 / GLSL ES 3.0 ([`src/engine/shaders.ts`](https://github.com/msurguy/watercolor-playground/blob/main/src/engine/shaders.ts), [`src/engine/Engine.ts`](https://github.com/msurguy/watercolor-playground/blob/main/src/engine/Engine.ts)).
- **Licencia exacta verificada**: **`MIT`** ([`LICENSE`](https://github.com/msurguy/watercolor-playground/blob/main/LICENSE) y [`THIRD_PARTY_NOTICES.md`](https://github.com/msurguy/watercolor-playground/blob/main/THIRD_PARTY_NOTICES.md), documentando las atribuciones MIT a [`PavelDoGreat/WebGL-Fluid-Simulation`](https://github.com/PavelDoGreat/WebGL-Fluid-Simulation/blob/master/LICENSE), [`rvanwijnen/spectral.js`](https://github.com/rvanwijnen/spectral.js), [`1000ship/water-brush`](https://github.com/1000ship/water-brush/blob/master/LICENSE) y [`johnowhitaker/inkwash`](https://github.com/johnowhitaker/inkwash/blob/main/licence.txt)).
- **Madurez y mantenimiento**: Activo y popular (112 estrellas, 18 forks en `watercolor-playground`; 93 estrellas en `inkwash`), enfocado a navegador web (funciona con Apple Pencil e iPad).
- **Modelo físico real (auditado en `shaders.ts` y `Engine.ts`)**:
  - **Desacoplamiento inteligente de mallas**: resuelve Navier-Stokes (advección de velocidad confinada al área húmeda, vorticidad, divergencia, Jacobi de presión y resta de gradiente) sobre una malla de velocidad reducida (`SIM_BASE = 256` en el lado corto, `RG16F`/`R16F`), mientras almacena la humedad (`R16F`), el pigmento móvil y el pigmento fijado (`2 × RGBA16F` = 7 coeficientes espectrales + gouache blanco) y el soporte (`RGBA8`: relieve iluminado, altura, moteado y fibras) a **resolución completa del documento**.
  - **Transporte conservativo en caras de téxel (`advectInkFS`)**: combina advección semi-lagrangiana + difusión entre téxeles húmedos + flujo capilar hacia el gradiente seco (*tide lines* / bordes oscurecidos), modulado por `mobility(w) = smoothstep(0.02, 0.45, w)` para conservar masa y mantener bordes nítidos en húmedo-sobre-seco.
  - **Recorte de región activa (`wetMaskFS`)**: cada 10 cuadros reduce bloques de `8×8` para acotar la simulación exclusivamente al rectángulo con agua.
  - **Fijación y elevación (*lifting*)**: soporta secado progresivo (`settleFS`), blanqueo por gouache opaco (`bleachFS`) y absorción con papel/esponja (`liftFS`).
- **Limitaciones**: No implementa inclinación/gravedad ni goteo, no posee capa capilar de percolación fibrosa (los bordes son más suaves que un MoXi o Rebelle en papel prensado en frío), la granulación se modela en depósito/renderizado más que por sedimentación en flujo, y al estar escrito en WebGL2/TypeScript requiere portar sus shaders a WGSL/Metal para un estudio nativo.
- **Facilidad de reutilización**: **Muy alta como plantilla de shaders GPU** — el código de `shaders.ts` es conciso, limpio y directamente traducible a WGSL o Metal MSL.

#### C. [`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink)
- **Lenguaje / API GPU**: Rust (edition 2024) + `wgpu 29` / WGSL compute shaders ([`shaders/moxi.wgsl`](https://github.com/jfernand/moxi-ink/blob/main/shaders/moxi.wgsl), [`src/gpu.rs`](https://github.com/jfernand/moxi-ink/blob/main/src/gpu.rs)).
- **Licencia exacta verificada**: Dual **`MIT OR Apache-2.0`** ([`Cargo.toml`](https://github.com/jfernand/moxi-ink/blob/main/Cargo.toml), [`LICENSE-MIT`](https://github.com/jfernand/moxi-ink/blob/main/LICENSE-MIT), [`LICENSE-APACHE`](https://github.com/jfernand/moxi-ink/blob/main/LICENSE-APACHE)).
- **Madurez y mantenimiento**: Crate limpio y determinista creado en noviembre de 2026 (0 estrellas, con CI y pruebas GPU/CPU en [`tests/gpu.rs`](https://github.com/jfernand/moxi-ink/blob/main/tests/gpu.rs)).
- **Modelo físico real**: Reproducción fiel de Chu & Tai (2005) *MoXi* en 7 pases compute (`block_and_pin`, `collide`, `stream`, `gather_water`, `fix_ink`, `move_ink`, `deposit`), todo en `f32` para evitar los artefactos de `f16` descritos en el paper. Soporta hasta 4 canales de pigmento (`vec4<f32>`), fibras/alum/cola del soporte, *pinning* desordenado, evaporación en borde y fijación irreversible.
- **Rendimiento verificado en fuente primaria**: El README documenta **~600 pasos/s en `512×512`** en una RTX 3050 Ti portátil (~25× más rápido que 1 núcleo CPU). Como usa **200 B/celda** en `f32` y un solo paso avanza máximo 1 celda, escalar directamente a `4096×4096` (64× más celdas) implica **~3.36 GB por capa** y ~9–10 pasos/s en malla llena (inviable para 4K sin *sparse tiling* o simulación submuestreada). No incluye inclinación/gravedad ni rehumedecimiento.

#### D. [`komietty/unity-moxi-ink`](https://github.com/komietty/unity-moxi-ink)
- **Lenguaje / API GPU**: Unity C# + HLSL Compute Shaders ([`LBE.compute`](https://github.com/komietty/unity-moxi-ink/blob/master/Assets/Moxi/Resources/LBE.compute), [`Moxi.compute`](https://github.com/komietty/unity-moxi-ink/blob/master/Assets/Moxi/Resources/Moxi.compute)).
- **Licencia exacta verificada**: **`MIT`** ([`LICENSE.md`](https://github.com/komietty/unity-moxi-ink/blob/master/LICENSE.md)).
- **Madurez**: 84 estrellas, 9 forks, último push abril de 2022 (sin mantenimiento activo).
- **Evaluación**: Implementación concisa y didáctica del núcleo D2Q9 de MoXi en shaders de cómputo (colisión BGK, streaming con *bounce-back* y *pinning*, deposición superficie→flujo, advección con *hindrance* y fijación). Monocromática (tinta), acoplada a Unity `RenderTexture`, sin gravedad, sin granulación ni rehumedecimiento. Útil solo como referencia de traducción de LBM a *compute shaders*.

#### E. [`dli/paint`](https://github.com/dli/paint) (*Fluid Paint* de David Li)
- **Lenguaje / API GPU**: JavaScript + WebGL / GLSL ([`simulator.js`](https://github.com/dli/paint/blob/master/simulator.js), [`shaders/advect.frag`](https://github.com/dli/paint/blob/master/shaders/advect.frag), [`shaders/painting.frag`](https://github.com/dli/paint/blob/master/shaders/painting.frag)).
- **Licencia exacta verificada**: **`MIT`** ([`LICENSE`](https://github.com/dli/paint/blob/master/LICENSE)).
- **Madurez**: Referencia clásica muy probada (2,992 estrellas, 268 forks; mantenimiento esporádico hasta 2023).
- **Evaluación**: Implementa Navier-Stokes en GPU (advección RK2, divergencia, Jacobi de 2 iteraciones, proyección) restringido a rectángulos activos de trazo (`SplatArea`, simulando 60 cuadros tras cada trazo), un pincel 3D de cerdas en GPU y mezcla sustractiva RYB con relieve especular por operador Sobel. **Crucial**: simula **pintura viscosa opaca (acrílico/óleo)**, **no acuarela** — carece de soporte poroso, evaporación, absorción capilar, granulación, veladuras transparentes o *backruns*. Es una referencia excelente para la **Fase 2 (óleo/impasto)** y para el patrón de *dirty rectangles*, no para la hidrología de acuarela en v1.

#### F. [`mattatz/unity-cellular-automaton-based-ink-simulation`](https://github.com/mattatz/unity-cellular-automaton-based-ink-simulation)
- **Lenguaje / API GPU**: Unity C# + GLSL/Cg ([`Suibokuga.shader`](https://github.com/mattatz/unity-cellular-automaton-based-ink-simulation/blob/master/Suibokuga/Assets/Shaders/Suibokuga.shader)).
- **Licencia exacta verificada**: **`MIT`** ([`LICENSE`](https://github.com/mattatz/unity-cellular-automaton-based-ink-simulation/blob/master/LICENSE)).
- **Madurez**: 74 estrellas, 19 forks, sin cambios desde 2016.
- **Evaluación**: Autómata celular 2D simple para tinta *suibokuga*; rápido en GPU pero demasiado esquemático para reproducir la física continua de acuarela (sin advección por velocidad, sin gravedad, sin granulación ni mezcla de pigmentos).

### 3.2. Proyectos de escritorio GPL (evaluación explícita sin prejuicio de licencia)

#### G. **Krita** ([`invent.kde.org/graphics/krita`](https://invent.kde.org/graphics/krita) / espejo [`KDE/krita`](https://github.com/KDE/krita))
- **Lenguaje / Arquitectura**: C++ / Qt; motor de imagen basado en *tiles* en CPU (`libs/image`) con visualización acelerada por OpenGL/ANGLE ([Krita FAQ](https://docs.krita.org/en/KritaFAQ.html)).
- **Licencia exacta verificada**: **`GPL-3.0-or-later`** ([`COPYING`](https://github.com/KDE/krita/blob/master/COPYING)).
- **Verificación directa de `plugins/paintops`**: El listado actual de motores de pincel en [`plugins/paintops/`](https://github.com/KDE/krita/tree/master/plugins/paintops) contiene `colorsmudge`, `curvebrush`, `defaultpaintops`, `deform`, `experiment`, `filterop`, `gridbrush`, `hairy`, `hatching`, `mypaint`, `particle`, `roundmarker`, `sketch`, `spray` y `tangentnormal`. **No existe ningún motor de simulación física de fluidos/acuarela en GPU.** Los experimentos tempranos de Krita 1.x/2.x de espacios de color *wet/watercolor* inspirados en Curtis fueron retirados hace años; hoy Krita emula apariencia húmeda mediante el motor [Color Smudge](https://docs.krita.org/en/reference_manual/brushes/brush_engines/color_smudge_engine.html) en CPU y presets comunitarios (sin difusión temporal del agua en el lienzo, sin gravedad/inclinación ni *backruns* físicos).
- **Veredicto**: Descartado para simulación de acuarela en GPU (no por ser GPL, sino porque **no tiene** un motor físico de fluidos en GPU).

#### H. [`electroheadfx/efx-motion-editor`](https://github.com/electroheadfx/efx-motion-editor) (`@efxlab/efx-watercolor`)
- **Lenguaje / Arquitectura**: Tauri + TypeScript; paquete modular [`packages/efx-watercolor`](https://github.com/electroheadfx/efx-motion-editor/tree/main/packages/efx-watercolor).
- **Licencia exacta verificada**: **`GPL-3.0-or-later`** ([`LICENSE`](https://github.com/electroheadfx/efx-motion-editor/blob/main/LICENSE) y [`packages/efx-watercolor/package.json`](https://github.com/electroheadfx/efx-motion-editor/blob/main/packages/efx-watercolor/package.json)).
- **Evaluación auditada en código (`src/engine/fluid.ts`)**: Simulación determinista sobre arreglos **`Float32Array` en CPU** a 60 Hz en *ticks* enteros (velocidad, humedad, pigmento móvil/fijado, *tide lines*, granulación, mezcla espectral en `efx-spectral`), diseñada para animación *stop-motion*/rotoscopia con límite de 1920 px de trabajo. Aunque sus pruebas de contrato determinista y leyes visuales son interesantes como referencia de pruebas unitarias, **no corre en GPU** ni escala a 2K–4K interactivo a 60–120 fps.

### 3.3. Referencias CPU OSS de valor algorítmico (licencia verificada)

- **[`jfernand/curtis-watercolor`](https://github.com/jfernand/curtis-watercolor)** (`MIT OR Apache-2.0`, Rust + [`shaders/kubelka_munk.wgsl`](https://github.com/jfernand/curtis-watercolor/blob/main/shaders/kubelka_munk.wgsl)): Implementación extremadamente limpia y sin dependencias (`libm`) del modelo de Curtis et al. (1997) en malla escalonada MAC con 12 pigmentos calibrados (densidad, poder tintóreo y granulación). **Limitaciones**: corre únicamente en CPU (solo la composición óptica tiene shader WGSL), y [`src/sim.rs`](https://github.com/jfernand/curtis-watercolor/blob/main/src/sim.rs) documenta explícitamente que omite la capa capilar (§4.6, *backruns*) y opera sobre máscaras húmedas fijas por veladura (no pintura continua interactiva con inclinación). Excelente referencia matemática y de parámetros base.
- **[`inchkev/watercolor`](https://github.com/inchkev/watercolor)** (`MIT` en [`LICENSE`](https://github.com/inchkev/watercolor/blob/main/LICENSE), C++, 9 estrellas): Implementación académica en CPU de Curtis et al. (1997) sobre malla MAC; útil como lectura en C++, demasiado lenta para 2K–4K interactivo.
- **[`alderjhuynh/watercolor`](https://github.com/alderjhuynh/watercolor)** (`MIT` en [`LICENSE`](https://github.com/alderjhuynh/watercolor/blob/main/LICENSE), C + SDL2): Prototipo didáctico CPU de un solo archivo (`620×900`, flujo difusivo por altura de agua, sin GPU ni gravedad).

### 3.4. Repositorios GPU sin licencia explícita y trampas no comerciales (NO reutilizar código)

La auditoría directa de árboles de archivos reveló **dos riesgos legales críticos** que deben quedar explícitamente registrados para el equipo:

| Repositorio | Tecnología / Modelo | Estado legal exacto verificado | Veredicto de uso |
|---|---|---|---|
| **[`ivanyou028/ink-canvas`](https://github.com/ivanyou028/ink-canvas)** | Swift + **Metal MSL** compute shaders en Apple Silicon (reproducción MoXi D2Q9, 512×512, monocromo). | **Sin archivo `LICENSE`** ni cláusula de licencia en el repo (todos los derechos reservados por defecto). | **Solo estudio técnico** de ergonomía Metal/Swift; prohibido copiar código. |
| **[`ScherbakovAl/watercolor_gpu`](https://github.com/ScherbakovAl/watercolor_gpu)** | Rust + `wgpu`/WGSL (y CUDA): LBM D2Q9 para agua + LBM por cada uno de 4 pigmentos + capilaridad + granulación + Kubelka-Munk. | **Sin archivo `LICENSE`** en la raíz del repo ni metadato de licencia. | **Solo referencia conceptual**; además su layout `45×2` floats/celda (360 B/celda) consumiría ~6.0 GB en 4K. |
| **[`mattatz/unity-lbm-ink-simulation`](https://github.com/mattatz/unity-lbm-ink-simulation)** | Unity + GLSL fragment shaders LBM D2Q9 (34 estrellas, 2015). | **Sin archivo `LICENSE`** en el repositorio. | **No reutilizar código.** |
| **[`mrKyrik/watercolor-simulator`](https://github.com/mrKyrik/watercolor-simulator)** | Python / PyTorch GPU (SWE + papel poroso + Kubelka-Munk). | **Trampa documental**: el README enlaza a un badge MIT (`LICENSE`), pero el archivo **`LICENSE` no existe** en el repositorio. | **No reutilizar código** (además depende de PyTorch, impropio para estudio nativo). |
| **[`Dubu911/Watercolor_simulation`](https://github.com/Dubu911/Watercolor_simulation)** y **[`whiteki3011s/aquarelle`](https://github.com/whiteki3011s/aquarelle)** | Godot 4.4 / WebGL2 FBO 4 bandas KM. | **Sin archivo `LICENSE`** en sus repositorios. | **No reutilizar código.** |
| **[`ProjectPhysX/FluidX3D`](https://github.com/ProjectPhysX/FluidX3D)** | OpenCL/GPU LBM de altísimo rendimiento (CFD 3D/2D). | **Licencia personalizada NO COMERCIAL** ([`LICENSE.md`](https://github.com/ProjectPhysX/FluidX3D/blob/master/LICENSE.md)): prohíbe uso comercial, servicios pagos, uso militar y entrenamiento de IA; no es licencia OSI. | **Descartar.** Trampa de *source-available* no comercial (además es CFD genérico sin hidrología de papel). |
| **[Sudo Aquarelle](https://sudoaquarelle.com/)** / **[Expresii](https://www.expresii.com/)** / **[Rebelle 7 Pro](https://www.escapemotions.com/products/rebelle/about)** | Simuladores completos de acuarela / MoXi (web cerrada, Windows DX/GPU, macOS/Windows). | **Propietarios / cerrados** (sin código fuente OSS). | **Referencias funcionales y visuales de benchmark únicamente.** |

---

## 4. Matriz comparativa de fenómenos físicos y encaje arquitectónico

| Candidato / Referencia | Licencia verificada | Ejecución | Húmedo-sobre-húmedo | *Backruns* / bordes oscuros | Granulación | Gravedad / inclinación / goteo | Absorción / capilaridad | Secado y rehumedecimiento | Base para Fase 2 (óleo) |
|---|---|---|---|---|---|---|---|---|---|
| **Rebelle 7 Pro** *(benchmark propietario)* | Propietario | Fluido CPU multi-hilo + OpenGL 3.3 viewport | Excelente | Excelente | Excelente | Excelente (*Tilt* + *Blow* + goteo) | Excelente (papel con mapa de altura raytraced) | Excelente (secado gradual + *Fast Dry* + *Rewet*) | Sí (óleo/acrílico impasto) |
| **`bgyss/wetpaint` (`wet-fluid-gpu`)** | `MIT OR Apache-2.0` | **GPU (`wgpu`/WGSL)** + CPU ref | Sí | Sí (limitador de borde + difusión) | Sí (tile + ventana de secado) | Sí (`gx`/`gy` + goteo GPU) | Sí (mapa de absorbencia + máscara húmeda) | Sí (`k_rewet` + 2 capas Dens/Mid) | Sí (ya incluye relieve/altura) |
| **`msurguy/watercolor-playground`** | `MIT` | **GPU (WebGL2 GLSL)** | Sí | Sí (flujo capilar en caras + *tide lines*) | Parcial (depósito/render) | No | Parcial (extensión de humedad + fijación) | Parcial (secado + *lifting*; sin rehumedecimiento completo de capa fijada) | Baja (espectral acuarela/gouache) |
| **`jfernand/moxi-ink`** | `MIT OR Apache-2.0` | **GPU (`wgpu`/WGSL)** + CPU | Sí | Sí (evaporación de borde + *pinning*) | No (solo bloqueo por fibra) | No | Excelente (percolación fibrosa LBM D2Q9) | Solo secado/fijación (sin rehumedecimiento) | No (específico para tinta/acuarela porosa) |
| **`komietty/unity-moxi-ink`** | `MIT` | **GPU (HLSL Compute)** | Sí | Sí (LBM *pinning*) | No | No | Alta (percolación MoXi) | Solo fijación | No |
| **`jfernand/curtis-watercolor`** | `MIT OR Apache-2.0` | CPU (solo KM en WGSL) | Limitado (1 veladura/glaze) | Solo borde oscuro (sin capa capilar) | Excelente (modelo Curtis) | No (solo pendiente de papel) | Parcial | No interactivo | No |
| **`KDE/krita`** | `GPL-3.0-or-later` | CPU *tiles* + GPU display | Simulado por *Color Smudge* | No físico | Textura de pincel | No | No | No | Empasto simulado por pincel |
| **`efx-motion-editor` (`efx-watercolor`)** | `GPL-3.0-or-later` | CPU (`Float32Array` TS) | Sí | Sí (*tide lines*) | Sí | No | Parcial | Secado (60 Hz) | No |
| **`dli/paint`** | `MIT` | **GPU (WebGL GLSL)** | Sí (mezcla viscosa) | No | No | No | No | No | **Excelente** (cerdas 3D + relieve Sobel) |

---

## 5. Análisis de rendimiento esperado en 2K–4K sobre Apple Silicon (60–120 fps)

Para validar la viabilidad real de **60–120 fps** en macOS Apple Silicon (objetivo base del proyecto), anclamos el cálculo en el ancho de banda de memoria unificada publicado por Apple ([Apple Newsroom, oct. 2024](https://www.apple.com/newsroom/2024/10/apple-introduces-m4-pro-and-m4-max/)):

- **Apple M4**: **120 GB/s** (memoria unificada hasta 32 GB) — *y los chips base M1/M2 anteriores se sitúan por debajo (~68–100 GB/s)*.
- **Apple M4 Pro**: **273 GB/s** (hasta 64 GB).
- **Apple M4 Max**: **546 GB/s** (hasta 128 GB).

La simulación de fluidos en malla 2D en GPU está **estrictamente limitada por ancho de banda de memoria** (*memory-bandwidth bound*), no por FLOPS de ALU. Comparación cuantitativa en **`2048×2048` (4.19 Mpx)** y **`4096×4096` (16.78 Mpx)** por capa húmeda activa:

### 5.1. Huella de VRAM por capa húmeda

| Arquitectura de estado | Bytes / celda | VRAM en 2K (`2048²`) | VRAM en 4K (`4096²`) | Observación clave |
|---|---:|---:|---:|---|
| **`bgyss/wetpaint` actual (`fluid.wgsl`)** (`32` planos + `6` mapas + `6` salida en `f32`) | **176 B** | ~738 MB | **~2.95 GB** | Innecesariamente caro en 4K por guardar planos `f16` dentro de buffers `f32`. |
| **`jfernand/moxi-ink` (LBM D2Q9 `f32`, 4 pigmentos)** | **200 B** | ~839 MB | **~3.36 GB** | LBM en `f16` degrada la conservación de masa y empalidece el pigmento ([Chu & Tai 2005](https://doi.org/10.1145/1073204.1073221)). |
| **Núcleo híbrido SWE/NS optimizado en `FP16` nativo (malla unificada)** *(vel `RG16F`×2, pres/div `R16F`×3, agua+capilar `RG16F`×2, pigmento móvil+fijado `2×RGBA16F`×2 o `RGBA16F`×2, soporte `RGBA8`)* | **~58–74 B** | **~243–310 MB** | **~0.97–1.24 GB** | Aceptable en 2K y viable en 4K en memoria unificada Apple Silicon (16–24+ GB). |
| **Núcleo híbrido `FP16` con velocidad/presión a 1/2 resolución** *(velocidad/presión en `2048²` para lienzo `4096²`, humedad+pigmento+soporte a resolución completa)* | **~48–60 B** eq. | **~200–250 MB** | **~800–1,000 MB** | Recorta **75%** del tráfico de proyección/Jacobi sin pérdida visual porque el campo de velocidad del agua es espacialmente suave. |

### 5.2. Presupuesto de ancho de banda y cuadros por segundo (2K–4K)

Supongamos un paso completo del núcleo híbrido SWE/NS en `FP16` (~6–8 pases de cómputo fusionados leyendo/escribiendo ~140 B acumulados por celda activa):

- **Peor caso (100% del lienzo `4096×4096` húmedo a la vez, malla completa)**:
  - Tráfico por paso = $16.78\text{M} \times 140\text{ B} \approx 2.35\text{ GB/paso}$.
  - A **60 pasos/s**: `~141 GB/s` → cómodo en M4 Pro (273 GB/s, ~52% del ancho de banda), pero **satura un M4 base (120 GB/s)** o un M1/M2 base.
  - A **120 pasos/s**: `~282 GB/s` → **satura incluso un M4 Pro**.
- **Con las tres optimizaciones arquitectónicas obligatorias**:
  1. **Reloj físico desacoplado del *framerate***: simular física a **30–60 Hz** fijos (paso determinista $\Delta t$ constante; Rebelle y `wetpaint` operan en ~25–60 pasos/s), mientras la entrada del lápiz, el estampado en GPU y el compositor del lienzo corren a **60–120 fps** (ProMotion).
  2. **Despacho disperso por *tiles* activos (`64×64` px)**: mantener una lista indirecta (`dispatch_indirect`) de *tiles* con `agua > ε` o `|v| > ε`. En pintura real, la fracción húmeda simultánea suele estar entre **5% y 35%** del lienzo (salvo lavados *wet-on-wet* a página completa).
  3. **Velocidad y presión a 1/2 resolución + fusión de pases en *threadgroup memory*** (aprovechando la memoria on-chip y el pipeline TBDR/Compute de Apple Silicon, además de memoria unificada sin copias PCIe):
  - En **`2048×2048`**: incluso con 100% del papel mojado a 60 Hz, el tráfico cae a **~25–35 GB/s** → **120 fps sobrados en cualquier Mac Apple Silicon (M1 a M4 Max)**.
  - En **`4096×4096`**: con 25% de *tiles* húmedos a 60 Hz de física (y 100% húmedo adaptando dinámicamente a 30 Hz de física cuando se moja todo el pliego), el tráfico se mantiene en **~25–65 GB/s** → **120 fps fluidos de trazo y cámara en M4 / M4 Pro**, y **60–120 fps estables incluso en M1/M2 base**.
- **¿Por qué descartar LBM D2Q9 puro a resolución completa en 4K?**
  - Como demuestra el benchmark real de [`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink) (~600 pasos/s en `512×512` en una GPU dedicada RTX 3050 Ti), LBM necesita **múltiples sub-pasos por cuadro** porque el frente húmedo avanza como máximo 1 celda/paso. En `4096×4096` (8× más lineal, 64× más píxeles), cubrir la misma distancia en pantalla en el mismo tiempo físico exigiría **512× más trabajo total** que en `512×512`. Por ello, LBM solo es viable en 4K si se ejecuta en una sub-malla (p. ej. `1024×1024`) o como efecto localizado por *tiles* para pinceles de papel muy absorbente, nunca como solver único a resolución nativa 4K.

---

## 6. Comparativa frente a Rebelle 7 Pro y oportunidad estratégica

Según la documentación oficial de [Escape Motions (Rebelle 7)](https://www.escapemotions.com/products/rebelle/about) y sus requisitos del sistema ([página oficial de descarga](https://www.escapemotions.com/products/rebelle/download)):

- **Qué hace excepcional a Rebelle 7 Pro**:
  1. **Física viva y expresiva**: difusión húmedo-sobre-húmedo orgánica, inclinación (*Tilt*) con gravedad real y goteo, herramienta de soplado (*Blow*), granulación controlable en valles del soporte, control fino de secado (*Dry* / *Fast Dry*) y rehumedecimiento (*Rewet*) de capas previas.
  2. **Soporte y óptica de primer nivel**: mapas de altura de papel con sombreado/raytracing, mezcla sustractiva mediante Mixbox (*Pigments*) y **NanoPixel** (reconstrucción fractal/ML que amplía microdetalles del grano y bordes al exportar o hacer zoom).
- **Dónde existe una brecha arquitectónica real a favor de `AVeryPersonalPainter`**:
  - En Rebelle 7, la simulación central de fluidos depende fuertemente de la **CPU multi-hilo** (por eso sus requisitos oficiales recomiendan Intel i7 / Apple Silicon CPU rápida mientras piden apenas OpenGL 3.3 con 1–2 GB de VRAM para el viewport). En lienzos grandes (3K–4K) con amplias zonas húmedas, la simulación en CPU se vuelve un cuello de botella y obliga a bajar la fluidez o esperar a que el agua se asiente.
  - Además, Rebelle acumula decenas de paneles, parámetros y modos heredados que aumentan la fricción cognitiva.
- **Ventaja de `AVeryPersonalPainter`**: Un motor **GPU-first nativo en Apple Silicon** (sin round-trips de pincel en CPU, con *tiles* activos en GPU y memoria unificada) puede **igualar el realismo físico de acuarela de Rebelle 7 Pro** en difusión, bordes oscurecidos, *backruns*, granulación, inclinación/gravedad y rehumedecimiento, ofreciendo **mayor fluidez sostenida en 2K–4K (60–120 fps)** y una experiencia definida por la **ligereza** (pocos controles con sentido físico directo: carga de agua, carga de pigmento, inclinación del soporte y secado).

---

## 7. Recomendación arquitectónica concreta (insumo para `#8` y `#10`)

### 7.1. Decisión principal: motor propio en GPU compuesto a partir de algoritmos e implementaciones OSS verificadas

**No adoptar ni forkar ningún motor completo como caja negra**, y **no depender de repositorios sin licencia ni de licencias no comerciales**. Diseñar un crate/módulo nativo propio (`watercolor-sim` / `fluid-gpu`) con **arquitectura híbrida SWE/Navier-Stokes de 3 capas en GPU**, reutilizando ideas y contratos probados de tres fuentes OSS permisivas:

1. **Modelo de 3 capas del soporte (Curtis 1997 + Van Laerhoven 2005)**:
   - **Capa 1 — Agua superficial libre (`water`, `u`, `v`, `p`)**: ecuaciones de aguas someras / Navier-Stokes confinado a la máscara húmeda (`mobility(w)`), forzado por el gradiente de altura del **soporte** $-\nabla h$, la inclinación gravitatoria $(g_x, g_y)$ y la evaporación acelerada en el perímetro de la mancha húmeda (responsable natural de *edge darkening* y *backruns*).
   - **Capa 2 — Agua capilar en poros del soporte (`capillary`)**: absorbe agua de la Capa 1 según la absorbencia del soporte y se expande hacia celdas vecinas con un umbral de *pinning* modulado por las fibras del papel (tomado del principio de Chu & Tai 2005 / [`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink) `MIT OR Apache-2.0`, pero con un solo canal `R16F` en lugar de 9 distribuciones LBM). Esto permite **expansión capilar fibrosa y coliflores (*backruns*)** sin pagar el coste de VRAM de LBM en 4K.
   - **Capa 3 — Pigmento móvil vs. pigmento depositado/fijado (`wet_pigment`, `dry_pigment`)**: dos bancos de pigmento acoplados con el espacio sustractivo que defina `#3` (p. ej. coeficientes espectrales compactos en `2×RGBA16F` como en [`msurguy/watercolor-playground`](https://github.com/msurguy/watercolor-playground), o pesos de pigmentos / K-S). El pigmento móvil se transporta con **flujos conservativos en caras de téxel** (evitando fuga a papel seco), sedimenta preferentemente en los valles del soporte según su parámetro de **granulación** al secarse, y puede volver a suspenderse parcialmente cuando recibe agua nueva (**rehumedecimiento**, regulado por el poder tintóreo/*staining* del pigmento).

2. **Patrones de ingeniería GPU a heredar directamente de las fuentes OSS auditadas**:
   - **De [`msurguy/watercolor-playground`](https://github.com/msurguy/watercolor-playground) (`MIT`)**: desacoplamiento de malla (`vel/pressure` a 1/2 resolución vs `wet/pigment/paper` a resolución completa), flujos conservativos en caras de téxel (`advectInkFS`), y máscara de bloques húmedos (`wetMaskFS`) para no gastar GPU en papel seco.
   - **De [`bgyss/wetpaint`](https://github.com/bgyss/wetpaint) (`MIT OR Apache-2.0`)**: esquema de pruebas de paridad CPU↔GPU (mantener una referencia CPU pequeña y determinista para test automatizados de regresión física), lógica de inclinación/gravedad + goteo discreto en GPU (`k_drip_spawn`/`k_drip_move`), y separación limpia en módulos sin acoplar la simulación a la UI. **Corrigiendo sus tres cuellos de botella**: usar `FP16` nativo en vez de `f32` empaquetado, ejecutar la mezcla sustractiva en GPU y estampar el pincel directamente en GPU sin copiar rectángulos a CPU.
   - **De [`jfernand/curtis-watercolor`](https://github.com/jfernand/curtis-watercolor) (`MIT OR Apache-2.0`) y [`jfernand/moxi-ink`](https://github.com/jfernand/moxi-ink) (`MIT OR Apache-2.0`)**: tablas de parámetros físicos de pigmentos (densidad, *staining*, granulación) y calibración del umbral de *pinning* capilar en bordes.

3. **Contrato de extensibilidad para grafito (v1) y óleo/impasto (Fase 2)**:
   - El **soporte** expone un mapa inmutable por documento (`RGBA8` o `RGBA16F`: altura $h$, rugosidad/diente, absorbencia $A$, dirección/moteado de fibra) consumido tanto por la acuarela (flujo, capilaridad, granulación) como por el **grafito seco** en v1 (deposición por umbral de altura en picos del papel — coordinado con `#4`).
   - Cada capa pictórica define un perfil de **medio real** sobre los mismos buffers base:
     - **Acuarela (v1)**: baja viscosidad, evaporación/absorción activas, transporte capilar, pigmento móvil + fijado con rehumedecimiento.
     - **Óleo / impasto (Fase 2)**: alta viscosidad / límite elástico (sin evaporación rápida ni capilaridad), activación del canal de **espesor/relieve** (`height`) con normales Sobel e iluminación especular (patrón de [`dli/paint`](https://github.com/dli/paint) y [Chen et al. 2015](https://doi.org/10.1145/2816795.2818066)).

4. **Implicación directa para `#8` (elección de stack y licencia)**:
   - Tanto **WGSL (`wgpu`, Rust)** como **Metal MSL (Swift/C++)** soportan de forma nativa `compute shaders`, texturas/buffers `f16`, *indirect dispatch* por *tiles* activos y memoria unificada en Apple Silicon.
   - Todos los candidatos aprovechables como base de código o traducción directa son **`MIT` o `MIT OR Apache-2.0`**, por lo que **la simulación de acuarela no impone ninguna obligación copyleft (GPL/LGPL)** sobre la licencia de `AVeryPersonalPainter`.

---

## 8. Referencias primarias

### Artículos científicos fundacionales
1. Curtis, C. J., Anderson, S. E., Seims, J. E., Fleischer, K. W., & Salesin, D. H. (1997). *Computer-Generated Watercolor*. SIGGRAPH 1997. Página oficial UW GRAIL: <https://grail.cs.washington.edu/projects/watercolor/> · DOI: <https://doi.org/10.1145/258734.258896>
2. Stam, J. (1999). *Stable Fluids*. SIGGRAPH 1999. DOI: <https://doi.org/10.1145/311535.311548>
3. Harris, M. J. (2004). *Fast Fluid Dynamics Simulation on the GPU*. GPU Gems, Chapter 38, NVIDIA Developer: <https://developer.nvidia.com/gpugems/gpugems/part-vi-beyond-triangles/chapter-38-fast-fluid-dynamics-simulation-gpu>
4. Van Laerhoven, T., Liesenborgs, J., & Van Reeth, F. (2004). *Real-Time Watercolor Painting on a Distributed Paper Model*. CGI 2004. DOI: <https://doi.org/10.1109/CGI.2004.1309281>
5. Van Laerhoven, T., & Van Reeth, F. (2005). *Real-Time Simulation of Watery Paint*. Computer Animation and Virtual Worlds, 16(3–4), 429–439. DOI: <https://doi.org/10.1002/cav.95>
6. Chu, N. S.-H., & Tai, C.-L. (2005). *MoXi: Real-Time Ink Dispersion in Absorbent Paper*. ACM Transactions on Graphics (SIGGRAPH 2005), 24(3), 504–511. DOI: <https://doi.org/10.1145/1073204.1073221>
7. DiVerdi, S., Krishnaswamy, A., Měch, R., & Ito, D. (2013). *Painting with Polygons: A Procedural Watercolor Engine*. IEEE TVCG, 19(5), 723–735. DOI: <https://doi.org/10.1109/TVCG.2012.295>
8. Chen, Z., Kim, B., Ito, D., & Wang, H. (2015). *Wetbrush: GPU-based 3D Painting Simulation at the Bristle Level*. ACM Transactions on Graphics (SIGGRAPH Asia 2015), 34(6). DOI: <https://doi.org/10.1145/2816795.2818066>

### Repositorios OSS y archivos de licencia auditados directamente
9. `bgyss/wetpaint` (`MIT OR Apache-2.0`): <https://github.com/bgyss/wetpaint> · [`fluid.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/fluid.wgsl) · [`fluid-gpu/src/lib.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/lib.rs) · [`LICENSE-MIT`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-MIT) · [`LICENSE-APACHE`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-APACHE)
10. `msurguy/watercolor-playground` (`MIT`): <https://github.com/msurguy/watercolor-playground> · [`shaders.ts`](https://github.com/msurguy/watercolor-playground/blob/main/src/engine/shaders.ts) · [`Engine.ts`](https://github.com/msurguy/watercolor-playground/blob/main/src/engine/Engine.ts) · [`LICENSE`](https://github.com/msurguy/watercolor-playground/blob/main/LICENSE) · [`THIRD_PARTY_NOTICES.md`](https://github.com/msurguy/watercolor-playground/blob/main/THIRD_PARTY_NOTICES.md)
11. `johnowhitaker/inkwash` (`MIT`): <https://github.com/johnowhitaker/inkwash> · [`licence.txt`](https://github.com/johnowhitaker/inkwash/blob/main/licence.txt)
12. `PavelDoGreat/WebGL-Fluid-Simulation` (`MIT`): <https://github.com/PavelDoGreat/WebGL-Fluid-Simulation> · [`LICENSE`](https://github.com/PavelDoGreat/WebGL-Fluid-Simulation/blob/master/LICENSE)
13. `jfernand/moxi-ink` (`MIT OR Apache-2.0`): <https://github.com/jfernand/moxi-ink> · [`moxi.wgsl`](https://github.com/jfernand/moxi-ink/blob/main/shaders/moxi.wgsl) · [`gpu.rs`](https://github.com/jfernand/moxi-ink/blob/main/src/gpu.rs) · [`LICENSE-MIT`](https://github.com/jfernand/moxi-ink/blob/main/LICENSE-MIT)
14. `jfernand/curtis-watercolor` (`MIT OR Apache-2.0`): <https://github.com/jfernand/curtis-watercolor> · [`sim.rs`](https://github.com/jfernand/curtis-watercolor/blob/main/src/sim.rs) · [`LICENSE-MIT`](https://github.com/jfernand/curtis-watercolor/blob/main/LICENSE-MIT)
15. `komietty/unity-moxi-ink` (`MIT`): <https://github.com/komietty/unity-moxi-ink> · [`LBE.compute`](https://github.com/komietty/unity-moxi-ink/blob/master/Assets/Moxi/Resources/LBE.compute) · [`Moxi.compute`](https://github.com/komietty/unity-moxi-ink/blob/master/Assets/Moxi/Resources/Moxi.compute) · [`LICENSE.md`](https://github.com/komietty/unity-moxi-ink/blob/master/LICENSE.md)
16. `dli/paint` (`MIT`): <https://github.com/dli/paint> · [`simulator.js`](https://github.com/dli/paint/blob/master/simulator.js) · [`painting.frag`](https://github.com/dli/paint/blob/master/shaders/painting.frag) · [`LICENSE`](https://github.com/dli/paint/blob/master/LICENSE)
17. `mattatz/unity-cellular-automaton-based-ink-simulation` (`MIT`): <https://github.com/mattatz/unity-cellular-automaton-based-ink-simulation> · [`LICENSE`](https://github.com/mattatz/unity-cellular-automaton-based-ink-simulation/blob/master/LICENSE)
18. `inchkev/watercolor` (`MIT`): <https://github.com/inchkev/watercolor> · [`LICENSE`](https://github.com/inchkev/watercolor/blob/main/LICENSE)
19. `alderjhuynh/watercolor` (`MIT`): <https://github.com/alderjhuynh/watercolor> · [`LICENSE`](https://github.com/alderjhuynh/watercolor/blob/main/LICENSE)
20. `KDE/krita` (`GPL-3.0-or-later`): <https://invent.kde.org/graphics/krita> · [`plugins/paintops`](https://github.com/KDE/krita/tree/master/plugins/paintops) · [`COPYING`](https://github.com/KDE/krita/blob/master/COPYING) · [Krita Color Smudge](https://docs.krita.org/en/reference_manual/brushes/brush_engines/color_smudge_engine.html) · [Krita FAQ](https://docs.krita.org/en/KritaFAQ.html)
21. `electroheadfx/efx-motion-editor` (`GPL-3.0-or-later`): <https://github.com/electroheadfx/efx-motion-editor> · [`packages/efx-watercolor/src/engine/fluid.ts`](https://github.com/electroheadfx/efx-motion-editor/blob/main/packages/efx-watercolor/src/engine/fluid.ts) · [`LICENSE`](https://github.com/electroheadfx/efx-motion-editor/blob/main/LICENSE)
22. Repositorios sin licencia explícita o con licencia no comercial auditados: [`ivanyou028/ink-canvas`](https://github.com/ivanyou028/ink-canvas) (sin licencia), [`ScherbakovAl/watercolor_gpu`](https://github.com/ScherbakovAl/watercolor_gpu) (sin licencia), [`mattatz/unity-lbm-ink-simulation`](https://github.com/mattatz/unity-lbm-ink-simulation) (sin licencia), [`mrKyrik/watercolor-simulator`](https://github.com/mrKyrik/watercolor-simulator) (sin `LICENSE`), [`Dubu911/Watercolor_simulation`](https://github.com/Dubu911/Watercolor_simulation) (sin licencia), [`whiteki3011s/aquarelle`](https://github.com/whiteki3011s/aquarelle) (sin licencia), [`ProjectPhysX/FluidX3D`](https://github.com/ProjectPhysX/FluidX3D/blob/master/LICENSE.md) (no comercial).

### Benchmarks comerciales y especificaciones de hardware
23. Escape Motions — *Rebelle 7*: <https://www.escapemotions.com/products/rebelle/about> · Requisitos de sistema: <https://www.escapemotions.com/products/rebelle/download>
24. Expresii (Nelson Chu, sucesor comercial de MoXi): <https://www.expresii.com/>
25. Sudo Aquarelle (simulador web cerrado basado en Curtis et al. 1997): <https://sudoaquarelle.com/>
26. Apple Newsroom (octubre 2024) — *Apple introduces M4 Pro and M4 Max* (ancho de banda de memoria unificada: M4 120 GB/s, M4 Pro 273 GB/s, M4 Max 546 GB/s): <https://www.apple.com/newsroom/2024/10/apple-introduces-m4-pro-and-m4-max/>
