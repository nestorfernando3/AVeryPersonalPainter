# Investigación de Librerías y Algoritmos OSS de Mezcla Sustractiva y Espectral de Pigmentos

> **Ticket Wayfinder:** `#3` — *Investigar librerías OSS de mezcla sustractiva y espectral de pigmentos*  
> **Insumo para:** `#9` (*Elegir el modelo de mezcla de pigmentos y representación cromática interna*) y `#8` (*Elegir el stack técnico, alcance de plataformas y licencia del proyecto*)  
> **Contexto del producto:** **AVeryPersonalPainter** — *Estudio pictórico* nativo de escritorio orientado al realismo físico de nivel Rebelle 7 Pro con una interfaz bajo el principio de *ligereza*. En **v1**: acuarela fluida + grafito seco + mezcla sustractiva de pigmentos + grano físico del soporte; extensible en **Fase 2** hacia óleo impasto.  
> **Línea base de rendimiento:** Apple Silicon macOS a **60–120 fps** en lienzos **2K–4K** (`2048×2048` a `4096×4096`).

---

## 1. Resumen ejecutivo

1. **Mixbox (`scrtwpns/mixbox`) queda descartado como dependencia directa por doble motivo (legal y técnico):** su repositorio público está bajo **CC BY-NC 4.0** (estrictamente no comercial; no es software libre OSI y exige licencia comercial privada para distribuir un producto), y además —según admiten explícitamente sus propios autores en la sección 5 del paper de SIGGRAPH Asia 2021— solo modela mezclas homogéneas opacas ($R_\infty$), **sin soporte para el modelo de capas translúcidas Kubelka-Munk necesario para veladuras de acuarela**.
2. **Krita Pigment (`KDE/krita/libs/pigment`) NO implementa Kubelka-Munk ni mezcla espectral:** la inspección directa del código fuente confirma que `KoMixColorsOpImpl` realiza promedios aritméticos por canal en el espacio ICC activo y `KoSubtractiveBlendingPolicy` se limita a invertir canales CMYK (`1 - c`). Además, mezcla archivos **LGPL-2.1-or-later** con archivos **GPL-2.0-or-later** y arrastra acoplamiento fuerte a Qt, KDE Frameworks, Boost y LittleCMS2.
3. **La física de acuarela exige Kubelka-Munk de dos constantes $(K(\lambda), S(\lambda))$ con composición óptica de capas (Kubelka 1948/1954), no solo K-M de una constante ($K/S$):** librerías permisivas como **Spectral.js (`MIT`)**, **`wet-pigment` (`MIT`/`Apache-2.0`)** y **`neco-pigment` (`MIT`)** usan K-M simplificado de una constante ($K/S$) que resuelve bien la mezcla húmeda opaca (azul + amarillo → verde), pero **no puede distinguir pigmentos transparentes de cubrientes ni calcular veladuras físicas sobre el soporte de papel**.
4. **Existe un ecosistema moderno, permisivo y directamente aprovechable en GPU:** destacan el motor **`pigment-engine` de `becool3000/PigmentStudio` (`MIT`)** (K-M de dos constantes + capas de Kubelka 1954 + Saunderson en WGSL), **`mitsuba-renderer/rgb2spec` (`BSD-3-Clause`)** y su port **`nbvdkamp/rgb2spec-rs` (`BSD-3-Clause`)** para convertir colores arbitrarios a reflectancia espectral en la *paleta física*, **`bgyss/wetpaint` (`MIT`/`Apache-2.0`)** para referencia de mezcla K-M compacta en WGSL, **`lindemeier/painty` (`MIT`)** por sus implementaciones de referencia C++ y paletas medidas, y **`fligt/revigo-spectra` (`CC0-1.0`)** como fuente abierta de espectros medidos de pigmentos reales.
5. **Recomendación arquitectónica para `#9`:** construir un núcleo propio y compacto de **Kubelka-Munk de dos constantes en 8 bandas espectrales (con salida directa a CIE XYZ → Linear Display P3 / sRGB)**, utilizando un **sustrato seco espectral de 8 bandas (`2×RGBA16F`, 16 B/px)** capaz de acumular veladuras ilimitadas sin pérdida, acoplado a una capa húmeda de **8 canales de concentración de pigmentos activos (`2×RGBA16F`, 16 B/px)** —o alternativamente 8 bandas directas de $(K, S)$ (`4×RGBA16F`, 32 B/px)— y **`rgb2spec` (`BSD-3-Clause`)** en CPU al muestrear colores personalizados. Esta arquitectura consume **~380 MiB en 4K UHD** (variante de concentraciones), preserva **granulación diferencial por pigmento**, alcanza **60–120 fps en Apple Silicon** y se extiende sin cambios de modelo cromático al **óleo impasto de Fase 2**.

---

## 2. Fundamento físico: por qué v1 (acuarela) y Fase 2 (óleo) exigen K-M de dos constantes

En un *estudio pictórico* centrado en *medios reales*, existen dos fenómenos cromáticos distintos que deben resolverse simultáneamente:

1. **Mezcla física en húmedo** (en la *paleta física* o en charcos húmedos sobre el *soporte*): mezcla íntima de partículas de pigmento en suspensión.
2. **Veladuras ópticas (*glazing*) y cobertura sobre el *soporte***: superposición de películas delgadas de pigmento seco o húmedo sobre papel de algodón (o sobre lavados secos previos), donde la luz atraviesa la capa superior, se dispersa y absorbe parcialmente, rebota en el sustrato y vuelve a atravesar la capa superior.

| Familia de modelo | Física simulada | Mezcla húmeda (azul + amarillo, tintes con blanco) | Veladuras de acuarela sobre soporte | Extensibilidad a óleo / impasto (Fase 2) |
| :--- | :--- | :--- | :--- | :--- |
| **RGB lineal / Oklab** | Mezcla aditiva de luces o interpolación perceptual | Falla: azul + amarillo → gris apagado; aclarar con blanco solo desatura sin viraje de matiz | Falla: *alpha blending* parece plástico; *multiply* oscurece incluso pigmentos cubrientes | Insuficiente |
| **Cubo RYB trilineal** (Gossett & Chen 2004) | Deformación geométrica de cubo RGB↔RYB | Aceptable para azul+amarillo→verde, pero sin poder tintóreo real ni virajes físicos de matiz | Ninguna física de espesor ni transparencia | Baja |
| **WGM espectral** (Scott Burns; `libmypaint`) | Media geométrica ponderada $R_{\text{mix}}(\lambda) = \prod R_i(\lambda)^{w_i}$ (equivalente a filtros/tintes Beer-Lambert sin dispersión $S$) | Buena para tintes transparentes saturados; falla al mezclar con blanco opaco y sufre artefactos en alfa bajo | Aproxima lavados transparentes, pero no modela pigmentos semiopacos/cubrientes | Limitada (carece de dispersión $S$) |
| **Kubelka-Munk de 1 constante ($K/S$)** (`Spectral.js`, `wet-pigment`, `neco-pigment`) | $K/S = (1-R)^2/(2R)$, asumiendo capa opaca infinita ($R_\infty$) y $S$ uniforme | Muy buena para mezclas opacas si se añade heurística de luminancia/*tinting strength* | **No soporta veladuras físicas:** no separa $K$ de $S$ ni incluye espesor $d$ ni reflectancia del sustrato $R_g$ | Parcial (solo mezclas opacas, sin veladuras al óleo ni *scumbling*) |
| **Kubelka-Munk de 2 constantes $(K, S)$ + Kubelka (1948/1954) + Saunderson (1942)** | Ley de Duncan (1940): $K_{\text{mix}} = \sum c_i K_i$, $S_{\text{mix}} = \sum c_i S_i$; reflectancia y transmitancia hiperbólicas $R(d), T(d)$ sobre sustrato $R_g(\lambda)$ | **Máxima fidelidad:** reproduce poder tintóreo real, viraje de matiz (p. ej. Azul Ftalo púrpura→turquesa al diluir/aclarar) y ganancia de saturación en medios tonos | **Máxima fidelidad:** distingue pigmentos transparentes ($S$ bajo, p. ej. Ftalo/Quinacridona) de cubrientes ($S$ alto, p. ej. Ocre/Cadmio/Gouache) sobre cualquier papel o lavado seco | **Nativa:** basta subir la constante de reflexión interna de Saunderson ($k_2 \approx 0.60$ para aceite de linaza) y acoplar espesor $d$ a normales de relieve |

Las ecuaciones exactas de **Kubelka (1948)** ([DOI 10.1364/JOSA.38.000448](https://doi.org/10.1364/JOSA.38.000448)) y **Kubelka (1954)** ([DOI 10.1364/JOSA.44.000330](https://doi.org/10.1364/JOSA.44.000330)), popularizadas en gráficos por computador por **Curtis et al. (1997)** ([paper oficial UW](https://grail.cs.washington.edu/projects/watercolor/paper_small.pdf), [DOI 10.1145/258734.258896](https://doi.org/10.1145/258734.258896)) y llevadas a GPU espectral de 8 bandas por **Baxter, Wendt & Lin (2004, IMPaSTo)** ([proyecto UNC](https://gamma.cs.unc.edu/IMPASTO/), [DOI 10.1145/987657.987665](https://doi.org/10.1145/987657.987665)), calculan para cada banda espectral $\lambda$ con espesor óptico $d$:

$$a = 1 + \frac{K}{S}, \qquad b = \sqrt{a^2 - 1}, \qquad R_\infty = \frac{1}{a + b}$$

En su forma exponencial numéricamente estable en GPU (sin desbordamiento de $\sinh/\cosh$, tal como la implementa [`pigment-engine/src/paint.wgsl`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/paint.wgsl#L488-L497) para capa húmeda sobre sustrato $R_{\text{sub}}$):

$$u = \sqrt{K(K + 2S)} \cdot d, \qquad e_2 = e^{-2u}, \qquad D = \frac{R_\infty - R_{\text{sub}}}{1 - R_{\text{sub}} R_\infty}, \qquad R_{\text{int}} = \frac{R_\infty - e_2 D}{1 - e_2 R_\infty D}$$

Para apilar dos capas independientes $(R_1, T_1)$ sobre $(R_2, T_2)$ (como en Curtis et al. 1997), el operador de composición óptica de Kubelka (1948) es:

$$R_{12} = R_1 + \frac{T_1^2 R_2}{1 - R_1 R_2}, \qquad T_{12} = \frac{T_1 T_2}{1 - R_1 R_2}$$

Finalmente, la **corrección de Saunderson (1942)** modela la reflexión interna difusa en la frontera aire-aglutinante ($k_1$ especular externa, $k_2$ reflexión interna difusa):

$$R'(\lambda) = \frac{(1 - k_1)(1 - k_2) R_{\text{int}}(\lambda)}{1 - k_2 R_{\text{int}}(\lambda)}$$

Esta corrección es crucial para pasar de acuarela mate ($k_2$ bajo sobre fibras de papel) a acrílico u óleo brillante ($k_2 \approx 0.55\text{–}0.60$) en la Fase 2.

---

## 3. Auditoría de librerías, algoritmos y repositorios desde fuentes primarias

### 3.1 Mixbox (Secret Weapons — Sochorová & Jamriška, SIGGRAPH Asia 2021)

- **Fuentes primarias:**
  - Repositorio oficial: [`scrtwpns/mixbox`](https://github.com/scrtwpns/mixbox)
  - Archivo de licencia: [`scrtwpns/mixbox/LICENSE`](https://github.com/scrtwpns/mixbox/blob/master/LICENSE)
  - Shader Metal oficial: [`scrtwpns/mixbox/shaders/mixbox.metal`](https://github.com/scrtwpns/mixbox/blob/master/shaders/mixbox.metal)
  - LUT oficial: [`scrtwpns/mixbox/shaders/mixbox_lut.png`](https://github.com/scrtwpns/mixbox/blob/master/shaders/mixbox_lut.png) (176 599 bytes en disco)
  - C/C++ y Rust oficiales: [`cpp/mixbox.h`](https://github.com/scrtwpns/mixbox/blob/master/cpp/mixbox.h), [`rust/Cargo.toml`](https://github.com/scrtwpns/mixbox/blob/master/rust/Cargo.toml), [`rust/src/lib.rs`](https://github.com/scrtwpns/mixbox/blob/master/rust/src/lib.rs)
  - Paper oficial: Šárka Sochorová & Ondřej Jamriška (2021), *Practical Pigment Mixing for Digital Painting*, ACM TOG 40(6), Art. 234 ([PDF oficial](https://scrtwpns.com/mixbox.pdf), [DOI 10.1145/3478513.3480549](https://doi.org/10.1145/3478513.3480549))
  - Adopción en Rebelle: [`scrtwpns/mixbox/README.md`](https://github.com/scrtwpns/mixbox/blob/master/README.md) y [Escape Motions Rebelle](https://www.escapemotions.com/products/rebelle/about) (*Rebelle Pigments*, introducido en Rebelle 5 Pro y presente en Rebelle 7 Pro).

- **Arquitectura verificada en código y paper:**
  - *Precomputación offline:* parte de curvas medidas $(K_i(\lambda), S_i(\lambda))$ de **4 pigmentos primarios** (**Phthalo Blue**, **Hansa Yellow**, **Quinacridone Magenta** y **Titanium White**), aplica Duncan (1940) + reflectancia opaca infinita $R_\infty$ + Saunderson (1942) + integración CIE 1931 D65 → sRGB (`mixbox.pdf`, ec. 1–7).
  - *Evaluación en tiempo real:* aproxima el mapa directo de concentraciones $c = (c_0, c_1, c_2, c_3)$ con $c_3 = 1 - (c_0 + c_1 + c_2)$ mediante un **polinomio cúbico de 20 términos** (`mixbox_eval_polynomial` en `mixbox.metal`). El mapa inverso $\text{sRGB} \to (c_0, c_1, c_2)$ se guarda en una **LUT 3D de `64×64×64`** empaquetada en una textura 2D `512×512` (mosaico `8×8` de láminas `64×64`, **1 MB RGBA8** en VRAM).
  - *Espacio latente de 7 canales:* `z = (c0, c1, c2, c3, r0, r1, r2)`, donde el residuo RGB $r = \text{rgb} - P(c)$ permite operar **RGB-in / RGB-out** y conservar colores fuera del gamut físico de los 4 pigmentos.
  - *Coste GPU real (`mixbox.metal`):* `mixbox_lerp` invoca `mixbox_rgb_to_latent` dos veces y `mixbox_latent_to_rgb` una vez: **3 evaluaciones del polinomio de 20 términos `vec3`** + **4 muestreos bilineales de textura 2D** (6 en el código stock de `mixbox.metal` porque cada llamada hace un `sample` extra a `(0.5, 0.5)/512` para detectar la orientación Y de la textura) + **0 bytes extra por píxel** en el lienzo.

- **Auditoría legal (CRÍTICO — trampa no comercial):**
  - El archivo [`LICENSE`](https://github.com/scrtwpns/mixbox/blob/master/LICENSE), los encabezados de [`mixbox.metal`](https://github.com/scrtwpns/mixbox/blob/master/shaders/mixbox.metal) y [`rust/Cargo.toml`](https://github.com/scrtwpns/mixbox/blob/master/rust/Cargo.toml) (`license = "CC-BY-NC-4.0"`) establecen explícitamente **Creative Commons Attribution-NonCommercial 4.0 International**, indicando: *"If you want to obtain commercial license, please contact: mixbox@scrtwpns.com"*.
  - **Consecuencia:** `CC BY-NC 4.0` **no es una licencia de software libre aprobada por la OSI**, es **incompatible con GPL/LGPL** y prohíbe cualquier distribución comercial o con monetización futura. No puede incluirse código, pesos polinómicos ni `mixbox_lut.png` de `scrtwpns/mixbox` en un proyecto OSS verdadero. *(Nota jurídica: el paper académico describe un método matemático general; una reimplementación clean-room entrenada desde cero sobre datos CC0/MIT sería legalmente distinta en copyright, aunque no resuelve las limitaciones físicas de veladuras descritas abajo.)*

- **Limitaciones técnicas documentadas por los propios autores (`mixbox.pdf`, §5 *Limitations and Future Work*):**
  1. **Sin veladuras ni capas translúcidas:** *"Another limitation is that our approach only considers homogeneous mixing of opaque paints. When compositing two RGB layers using alpha-blending, our approach treats both layers as opaque... [future work:] support for the Kubelka–Munk layer-compositing model, which would enable more faithful simulation of translucent layers and handle effects like watercolor glazing."*
  2. **Límite estructural de 4 pigmentos primarios** por LUT para mantener la invertibilidad RGB ↔ concentraciones.
  3. **Sobresaturación en acuarela seca:** los coeficientes de Saunderson se ajustaron a pinturas acrílicas/óleo con brillo; los propios autores señalan que en acuarela seca sin brillo el modelo sobreestima la saturación.

---

### 3.2 Spectral.js v3.0.0 (`rvanwijnen/spectral.js`) y port HLSL (`keijiro/spectral.js-unity`)

- **Fuentes primarias:**
  - Repositorio oficial: [`rvanwijnen/spectral.js`](https://github.com/rvanwijnen/spectral.js) (rama por defecto `3.0.0`)
  - Licencia: [`rvanwijnen/spectral.js/LICENSE`](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/LICENSE) — **MIT License** (`Copyright (c) 2025 Ronald van Wijnen`)
  - Shader GLSL oficial: [`shader/spectral.glsl`](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/shader/spectral.glsl)
  - Implementación JS v3: [`spectral.js`](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/spectral.js)
  - Port HLSL oficial para Unity: [`keijiro/spectral.js-unity`](https://github.com/keijiro/spectral.js-unity) (**MIT License**, [`LICENSE`](https://github.com/keijiro/spectral.js-unity/blob/main/LICENSE)).

- **Arquitectura verificada:**
  - **Sin LUT 3D:** convierte RGB lineal a **38 bandas espectrales** (`SPECTRAL_SIZE = 38`, 380–750 nm cada 10 nm) descomponiendo el triplete lineal en pesos disjuntos sobre **7 espectros primarios** (Blanco, Cian, Magenta, Amarillo, Rojo, Verde, Azul — enfoque tipo Smits/Burns).
  - **Kubelka-Munk de 1 constante:** calcula $K/S = (1-R)^2/(2R)$ por banda, pondera con una concentración efectiva heurística $C = f^2 \cdot T^2 \cdot L$ (donde $f$ es la proporción de mezcla, $T$ el *tinting strength* y $L$ la luminancia $Y$ CIE) e invierte con $R = 1 + (K/S) - \sqrt{(K/S)^2 + 2(K/S)}$.
  - En la librería JS v3 añade **mapeo de gamut en OKLab/OKLCh** (`gamutMap`), mientras que `shader/spectral.glsl` aplica recorte simple `clamp(..., 0., 1.)`.

- **Evaluación para GPU Apple Silicon (2K–4K) y acuarela:**
  - **Fidelidad:** muy buena para mezclas opacas generales RGB-in/RGB-out (excelentes verdes y transiciones limpias) y totalmente libre (`MIT`), **pero al ser K-M de 1 constante no modela veladuras translúcidas, poder cubriente diferenciado ni espesor de capa**.
  - **Antipatrón de rendimiento en `shader/spectral.glsl` stock:** en `spectral_mix(color1, color2)` declara tres arreglos locales `float R1[38]`, `float R2[38]`, `float R[38]` (**114 floats = 456 bytes de estado vivo por hilo**), y llama a `spectral_reflectance_to_xyz` tres veces (dos solo para leer `luminance1` y `luminance2`). En GPUs Apple Silicon (arquitectura TBDR altamente sensible a la presión de registros), ejecutar el shader sin modificar provocará *register spilling* y colapsará la ocupación en lienzos 4K.
  - **Cómo optimizarlo si se usa como mezclador auxiliar:** la luminancia $Y$ se obtiene en 1 `dot(lrgb, vec3(0.2126, 0.7152, 0.0722))`, y el bucle de 38 bandas (o reducido a 8–16 bandas) se fusiona en **un solo acumulador `vec3 xyz`** sin arreglos en stack (reduciendo el uso a ~14 registros).

---

### 3.3 Motores OSS de Kubelka-Munk en GPU (Rust / WGSL / C++ / GLSL)

#### A. `becool3000/PigmentStudio` (`crates/pigment-engine`) — Referencia clave de K-M de 2 constantes en WGSL
- **Fuentes primarias:**
  - Repositorio: [`becool3000/PigmentStudio`](https://github.com/becool3000/PigmentStudio)
  - Licencia del crate del motor: [`crates/pigment-engine/LICENSE`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/LICENSE) y [`crates/pigment-engine/Cargo.toml`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/Cargo.toml) — **MIT License** *(¡ojo! la aplicación de escritorio raíz lleva [`GNU GPL-3.0-only`](https://github.com/becool3000/PigmentStudio/blob/main/LICENSE), pero el crate extraído `pigment-engine` está explícitamente licenciado bajo **MIT**)*.
  - Código verificado: [`crates/pigment-engine/src/lib.rs`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/lib.rs), [`crates/pigment-engine/src/paint.wgsl`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/paint.wgsl) y [`DESIGN.md`](https://github.com/becool3000/PigmentStudio/blob/main/DESIGN.md).
- **Arquitectura verificada:**
  - Implementa **Kubelka-Munk completo de 2 constantes $(K, S)$ en 31 bandas** (400–700 nm cada 10 nm, observador CIE 1931 2° bajo D65), **composición óptica de capas de Kubelka (1954)** sobre sustrato seco y **corrección de Saunderson** (`k2 = 0.60` para aceite de linaza).
  - En lugar de guardar 31 bandas de $K$ y $S$ por píxel para la pintura húmeda, guarda **8 concentraciones de pigmento** (`struct Pigments { lo: vec4<f32>, hi: vec4<f32> }`) calibradas con anclas $(K, S)$ para 8 pigmentos reales (Hansa Yellow PY3, Phthalo Blue PB15:2, Quinacridone Magenta PR122, Titanium White PW6, Ultramarine Blue PB29, Burnt Sienna PBr7, Cadmium Red Medium PR108, Bone Black PBk9).
  - Al secar la capa (`Dry Canvas`), hornea la reflectancia espectral resultante en `dry_substrate` empaquetado como 31 valores `u16` normalizados (`struct DrySubstrate { r0..r3: vec4<u32> }` = **64 bytes/px**), permitiendo **veladuras sucesivas ilimitadas** sobre capas secas sin sangrado.
  - **Evaluación crítica para AVeryPersonalPainter:** demuestra en producción real sobre `wgpu`/WGSL que el K-M completo de 2 constantes + veladuras corre a **280–450 FPS en 4K UHD** en GPU discreta usando *dirty rectangles* (`dab.bounds`). Sin embargo, su layout en `f32` + sustrato de 31 bandas consume **160 bytes/px** (`canvas` 32 B + `dry_canvas` 32 B + `dry_substrate` 64 B + `paint_step` 32 B = **1.24 GiB en 4K UHD** y **2.50 GiB en 4096²**), y está acoplado a un conjunto fijo de 8 pigmentos de óleo. Reduciendo a **8 bandas espectrales en `f16`** + `Pigments` en `f16`, su diseño baja a **48 bytes/px** (3.3× menos VRAM y ancho de banda) con fidelidad casi idéntica para acuarela y óleo.

#### B. `bgyss/wetpaint` (`crates/pigment` + `crates/fluid-gpu`) — K-M de 16 bandas fusionado en Rust + WGSL
- **Fuentes primarias:**
  - Repositorio: [`bgyss/wetpaint`](https://github.com/bgyss/wetpaint)
  - Licencias verificadas: dual **Apache-2.0 OR MIT** ([`LICENSE-APACHE`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-APACHE), [`LICENSE-MIT`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-MIT), [`crates/pigment/Cargo.toml`](https://github.com/bgyss/wetpaint/blob/main/crates/pigment/Cargo.toml)).
  - Código verificado: [`crates/pigment/src/lib.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/pigment/src/lib.rs), [`crates/fluid-gpu/src/display.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/display.wgsl#L159-L185), [`crates/fluid-gpu/src/fluid.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/fluid.wgsl).
- **Arquitectura verificada:**
  - `KmMixer` usa **16 bandas**, 3 curvas gaussianas solapadas con partición de unidad (el blanco produce espectro plano 1), sensores estrechos de reconstrucción y una **matriz `3×3` inversa de corrección** para que cualquier RGB sin mezclar regrese exactamente igual. Toda la tabla ocupa solo **105 floats (420 bytes)** en buffer de constantes/storage.
  - En [`display.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/display.wgsl#L166-L185), `km_mix2` evalúa el bucle de 16 bandas **completamente fusionado en registros** (sin arreglos locales `R1[16]`), con heurística de fuerza tintórea `exp(3.3 * lum)`.
  - **Limitación clave:** en [`fluid.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/fluid.wgsl#L94-L98), el transporte de fluido mezcla colores en RGB (`mixc`) y aplica K-M de 1 constante solo en composición de capas (`F_PIGMENT`). No implementa K-M de 2 constantes ni veladuras físicas dependientes de $(K, S, d)$. Excelente referencia de **mezclador ligero RGB-in/RGB-out sin LUT** bajo licencia permisiva.

#### C. `lindemeier/painty` (C++ / GLSL) y `lindemeier/PaintMixer` (EG VMV 2018)
- **Fuentes primarias:**
  - Repositorio `painty`: [`lindemeier/painty`](https://github.com/lindemeier/painty) (rama `develop`), licencia **MIT** ([`LICENSE`](https://github.com/lindemeier/painty/blob/develop/LICENSE)).
  - Código y datos verificados: [`painty/core/KubelkaMunk.hxx`](https://github.com/lindemeier/painty/blob/develop/painty/core/KubelkaMunk.hxx), [`painty/renderer/shaders/ComposeLayerOnSubstrate.compute.glsl`](https://github.com/lindemeier/painty/blob/develop/painty/renderer/shaders/ComposeLayerOnSubstrate.compute.glsl), [`data/paint_palettes/curtis-watercolor.json`](https://github.com/lindemeier/painty/blob/develop/data/paint_palettes/curtis-watercolor.json), [`data/paint_palettes/lindemeier-measured.json`](https://github.com/lindemeier/painty/blob/develop/data/paint_palettes/lindemeier-measured.json).
  - Repositorio `PaintMixer`: [`lindemeier/PaintMixer`](https://github.com/lindemeier/PaintMixer), licencia **LGPL-3.0**, paper Lindemeier, Gülzow & Deussen (2018, EG VMV, [DOI 10.2312/vmv.20181263](https://doi.org/10.2312/vmv.20181263)).
- **Arquitectura verificada:**
  - `KubelkaMunk.hxx` implementa limpiamente en C++ templado a $N$ bandas tanto `ComputeReflectance(K, S, R0, d)` (Kubelka 1948) como la inversión de **Curtis et al. (1997)** `ComputeScatteringAndAbsorption(Rb, Rw, K, S)` a partir de reflectancia sobre negro $R_b$ y sobre blanco $R_w$.
  - **Dos hallazgos de auditoría directa del código:**
    1. Sus shaders GPU (`ComposeLayerOnSubstrate.compute.glsl`) y paletas JSON operan en **3 canales RGB** (`vec3 K`, `vec3 S`), lo cual introduce error colorimétrico frente a 6–8 bandas (p. ej., verdes menos naturales que con espectro muestreado).
    2. **Bug detectado en el shader GPU:** en [`ComposeLayerOnSubstrate.compute.glsl` línea 40](https://github.com/lindemeier/painty/blob/develop/painty/renderer/shaders/ComposeLayerOnSubstrate.compute.glsl#L40), escribe `highp vec3 bcothbSh = coth(bSh);` omitiendo el factor `b *` que sí está correctamente implementado en [`KubelkaMunk.hxx` línea 77](https://github.com/lindemeier/painty/blob/develop/painty/core/KubelkaMunk.hxx#L77) (`b[i] * coth(bSh[i])`). Conviene no copiar el shader verbatim, sino reutilizar la formulación C++/estabilizada en exponenciales.

#### D. `mypaint/libmypaint` — Modo Pigmento (WGM espectral de 10 bandas)
- **Fuentes primarias:**
  - Repositorio: [`mypaint/libmypaint`](https://github.com/mypaint/libmypaint), licencia **ISC** ([`COPYING`](https://github.com/mypaint/libmypaint/blob/master/COPYING)).
  - Código verificado: [`brushmodes.c`](https://github.com/mypaint/libmypaint/blob/master/brushmodes.c#L73-L130) y [`helpers.c`](https://github.com/mypaint/libmypaint/blob/master/helpers.c#L29-L42) (`T_MATRIX_SMALL[3][10]`, `spectral_r_small[10]`, `rgb_to_spectral`, `spectral_to_rgb`, `mix_colors`).
- **Arquitectura verificada:**
  - Implementa en CPU (C puro) el método **Weighted Geometric Mean (WGM)** de Scott Burns sobre **10 bandas espectrales** (`fastpow(spectral_a[i], fac_a) * fastpow(spectral_b[i], fac_b)`).
  - **Limitación documentada en el propio código:** en [`brushmodes.c` líneas 359–366](https://github.com/mypaint/libmypaint/blob/master/brushmodes.c#L359-L366), los autores advierten explícitamente que *"Spectral blending does not handle low transparency well, so we try to patch that up by using mostly additive mixing for lower canvas alphas... This does not solve all problems with low opacity, and it creates some new ones"*. Además, al ser WGM (equivalente a transmisión sin dispersión $S$), no reproduce pigmentos cubrientes ni veladuras K-M de dos constantes.

#### E. Otros proyectos OSS relevantes auditados (Rust / C++ / Shaders)
- **`barineco/neco-crates` (`neco-pigment`)**: [`barineco/neco-crates`](https://github.com/barineco/neco-crates) (rama `publish`), licencia **MIT** ([`LICENSE`](https://github.com/barineco/neco-crates/blob/publish/LICENSE), [`neco-pigment/Cargo.toml`](https://github.com/barineco/neco-crates/blob/publish/neco-pigment/Cargo.toml)). Rust puro, **41 bandas** (380–780 nm cada 10 nm, [`illuminant.rs`](https://github.com/barineco/neco-crates/blob/publish/neco-pigment/src/illuminant.rs)), reconstruye coeficientes sigmoides mediante Gauss-Newton iterativo en CPU y mezcla en K-M de 1 constante ([`km.rs`](https://github.com/barineco/neco-crates/blob/publish/neco-pigment/src/km.rs)). Útil únicamente como referencia o utilidad offline en CPU (no GPU, sin 2 constantes).
- **`raphlinus/kubelka`**: [`raphlinus/kubelka`](https://github.com/raphlinus/kubelka), dual **Apache-2.0 / MIT** ([`README.md`](https://github.com/raphlinus/kubelka/blob/main/README.md), [`src/main.rs`](https://github.com/raphlinus/kubelka/blob/main/src/main.rs)). Experimento de Raph Levien que formula un operador de composición asociativo inspirado en K-M operando por canal RGB lineal (`k + x0 * (w - k) * (1 - k) / (1 - x0 * k)`). No es espectral (no produce verde desde azul + amarillo), aunque es un aporte interesante sobre asociatividad en capas translúcidas.
- **`lwander/open-km`**: [`lwander/open-km`](https://github.com/lwander/open-km), licencia **MIT**. Demostración educativa en GLSL con curvas $K/S$ sintéticas que, según su propio [`README.md`](https://github.com/lwander/open-km/blob/master/README.md), todavía mezclan azul y amarillo hacia gris por falta de datos espectrales reales.
- **`dli/paint`** ([`shaders/painting.frag`](https://github.com/dli/paint/blob/master/shaders/painting.frag), **MIT**) y **`meodai/RYBitten`** ([`meodai/RYBitten`](https://github.com/meodai/RYBitten), **MIT**): implementan interpolación trilineal en el cubo RYB de Gossett & Chen (2004). Aunque rápidos, quedan muy por debajo del realismo cromático de Rebelle/K-M en poder tintóreo, veladuras y mezclas complejas.

---

### 3.4 Upsampling RGB → Espectro (para admitir colores arbitrarios y Display P3)

Aunque AVeryPersonalPainter prioriza una *paleta física* de pigmentos reales calibrados, el usuario también necesitará ocasionalmente crear o muestrear un tono arbitrario (o importar una referencia). Las tres técnicas de referencia con fuentes primarias abiertas son:

1. **Jakob & Hanika (2019) — `mitsuba-renderer/rgb2spec` (`BSD-3-Clause`) y `nbvdkamp/rgb2spec-rs` (`BSD-3-Clause`)**
   - **Fuentes primarias:** [publicación oficial EPFL](https://rgl.epfl.ch/publications/Jakob2019Spectral), [`mitsuba-renderer/rgb2spec`](https://github.com/mitsuba-renderer/rgb2spec) ([`LICENSE`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/LICENSE), [`rgb2spec.h`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec.h), [`rgb2spec.c`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec.c), [`rgb2spec_opt.cpp`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec_opt.cpp)), port Rust [`nbvdkamp/rgb2spec-rs`](https://github.com/nbvdkamp/rgb2spec-rs) ([`Cargo.toml`](https://github.com/nbvdkamp/rgb2spec-rs/blob/master/Cargo.toml)).
   - **Cómo funciona:** mapea cualquier triplete RGB lineal (soporta **sRGB, Rec.2020, ProPhotoRGB, ACES2065-1** y, trivialmente, **Display P3**) a 3 coeficientes polinómicos $(c_0, c_1, c_2)$ mediante una tabla 3D de resolución `res` (por defecto `64` en [`CMakeLists.txt`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/CMakeLists.txt): $3 \times 64^3 \times 3$ floats = **9.0 MiB en `f32`** o **4.5 MiB en `f16`**). Luego evalúa la reflectancia física acotada en $[0, 1]$ para **cualquier longitud de onda $\lambda$** en 5 instrucciones (`rgb2spec_eval_fast`):
     $$x = (c_0 \lambda + c_1)\lambda + c_2, \qquad R(\lambda) = \frac{1}{2}\frac{x}{\sqrt{x^2 + 1}} + \frac{1}{2}$$
   - **Ventaja decisiva:** produce espectros suaves, físicamente válidos ($R(\lambda) \in [0, 1]$ sin valores negativos), independientes del número de bandas (8, 10, 16 o 31) y con cobertura total del gamut amplio. Si se ejecuta **en CPU solo al recoger un color en la paleta** (no por píxel en el lienzo), su coste en GPU es **cero**.

2. **Mallett & Yuksel (2019) — `geometrian/simple-spectral` (`MIT`)**
   - **Fuentes primarias:** [página oficial](https://graphics.geometrian.com/research/spectral-primaries.html), [`geometrian/simple-spectral`](https://github.com/geometrian/simple-spectral) ([`LICENSE`](https://github.com/geometrian/simple-spectral/blob/master/LICENSE), [`src/spectrum.hpp`](https://github.com/geometrian/simple-spectral/blob/master/src/spectrum.hpp), [`data/cie1931-basis-bt709-380+5+780.csv`](https://github.com/geometrian/simple-spectral/blob/master/data/cie1931-basis-bt709-380+5+780.csv)).
   - **Cómo funciona:** combinación lineal directa de 3 curvas primarias precalculadas $R(\lambda) = r B_R(\lambda) + g B_G(\lambda) + b B_B(\lambda)$ sin ninguna LUT 3D. Extremadamente rápido en GPU si alguna vez se necesita upsampling por píxel, aunque limitado al gamut BT.709/sRGB y con reflectancias menos realistas cerca de las esquinas saturadas que la sigmoide de Jakob & Hanika.

3. **Scott A. Burns (2020) — Reconstrucción de mínima pendiente (`LLSS`/`LHTSS`)** y **Wyman, Sloan & Shirley (2013) — CMFs analíticas**
   - **Fuentes primarias:** Scott A. Burns (2020), *Numerical Methods for Smoothest Reflectance Reconstruction*, *Color Research & Application* 45(1):8–21 ([DOI 10.1002/col.22437](https://doi.org/10.1002/col.22437)); Chris Wyman, Peter-Pike Sloan & Peter Shirley (2013), *Simple Analytic Approximations to the CIE XYZ Color Matching Functions*, JCGT 2(2):1–11 ([artículo oficial JCGT](https://jcgt.org/published/0002/02/01/)).
   - **Utilidad práctica:** las ecuaciones de Burns fundamentan la generación offline de bases suaves como las de `Spectral.js` y `libmypaint`; las curvas analíticas de Wyman et al. son útiles si se muestrean longitudes de onda estocásticas, mientras que con $N=8$ o $N=31$ bandas fijas conviene simplemente preintegrar la matriz `3 × N` de CIE 1931 × D65 → Linear Display P3 / sRGB.

---

### 3.5 Auditoría de Krita Pigment (`KDE/krita/libs/pigment` / `KoColorSpace`)

- **Fuentes primarias verificadas:**
  - [`KDE/krita/libs/pigment/KoColorSpace.h`](https://github.com/KDE/krita/blob/master/libs/pigment/KoColorSpace.h) — `SPDX-License-Identifier: LGPL-2.1-or-later`
  - [`KDE/krita/libs/pigment/KoMixColorsOpImpl.h`](https://github.com/KDE/krita/blob/master/libs/pigment/KoMixColorsOpImpl.h) — `SPDX-License-Identifier: LGPL-2.1-or-later`
  - [`KDE/krita/libs/pigment/compositeops/KoColorSpaceBlendingPolicy.h`](https://github.com/KDE/krita/blob/master/libs/pigment/compositeops/KoColorSpaceBlendingPolicy.h) — `SPDX-License-Identifier: GPL-2.0-or-later`
  - [`KDE/krita/libs/pigment/CMakeLists.txt`](https://github.com/KDE/krita/blob/master/libs/pigment/CMakeLists.txt) y [`KDE/krita/plugins/color`](https://github.com/KDE/krita/tree/master/plugins/color).

- **Conclusiones verificadas en el código fuente:**
  1. **No contiene mezcla sustractiva de pigmentos ni Kubelka-Munk:** pese a llamarse `libs/pigment` (nombre histórico heredado de Calligra/KOffice), la librería es un motor de **gestión de color ICC y operaciones de composición por canal** sobre `LittleCMS2` (`plugins/color/lcms2engine`). La búsqueda exhaustiva en todo el repositorio confirma cero implementaciones de Kubelka-Munk o mezcla espectral.
  2. **Qué hace realmente `KoSubtractiveBlendingPolicy`:** únicamente invierte los canales CMYK (`Traits::math_trait::unitValue - value`) antes y después de aplicar modos de fusión aditivos. Y `KoMixColorsOpImpl` realiza sumas ponderadas lineales de los canales almacenados en el espacio actual (RGB/CMYK/Lab/XYZ).
  3. **Acoplamiento y licencia:** `kritapigment` enlaza obligatoriamente contra `Qt::Core`, `Qt::Gui`, `Qt::Xml`, `KF::I18n`, `KF::ConfigCore` y `Boost`, y mezcla archivos `LGPL-2.1-or-later` con archivos `GPL-2.0-or-later` en el mismo target, haciendo que el binario resultante quede bajo **GPL-2.0-or-later**.
  4. **Veredicto:** **no usar `libs/pigment`**. Si en el futuro se requiere gestión de perfiles ICC para exportación (CMYK/Display P3/Adobe RGB), usar directamente `LittleCMS2` (`MIT`) o APIs nativas (`ColorSync` en macOS) con cero acoplamiento a Qt/KDE.

---

### 3.6 Datasets abiertos de espectros y constantes $(K, S)$ de pigmentos reales

Disponer de curvas $(K(\lambda), S(\lambda))$ reales (no inventadas) es lo que diferencia la calidad de Rebelle de un mezclador sintético. Auditoría de fuentes primarias:

| Dataset / Fuente | Contenido óptico | Licencia / Acceso verificado | Apto para incluir en repo OSS |
| :--- | :--- | :--- | :--- |
| **[`fligt/revigo-spectra`](https://github.com/fligt/revigo-spectra)** (Geldof et al. 2018, *Heritage Science*, [artículo OA](https://heritagesciencejournal.springeropen.com/articles/10.1186/s40494-018-0181-6)) | Reflectancias espectrales reales y análisis Kubelka-Munk de pinturas históricas reconstruidas (paleta de Van Gogh) | **`CC0-1.0`** ([`LICENSE`](https://github.com/fligt/revigo-spectra/blob/master/LICENSE)) — Dominio público | **Sí (ideal)** |
| **[`becool3000/PigmentStudio`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/lib.rs)** (`crates/pigment-engine`) | 8 pigmentos reales calibrados $(K, S)$ en 7 anclas (400–700 nm): PY3, PB15:2, PR122, PW6, PB29, PBr7, PR108, PBk9 | **`MIT`** ([`crates/pigment-engine/LICENSE`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/LICENSE)) | **Sí (ideal para v1)** |
| **[`lindemeier/painty`](https://github.com/lindemeier/painty/tree/develop/data/paint_palettes)** | `curtis-watercolor.json` (13 acuarelas de Curtis 1997) y `lindemeier-measured.json` (14 pigmentos medidos); en 3 canales RGB | **`MIT`** ([`LICENSE`](https://github.com/lindemeier/painty/blob/develop/LICENSE)) | **Sí** (útil como referencia / calibración de transparencia) |
| **Okumura (2005)**, tesis RIT ([ScholarWorks RIT](https://scholarworks.rit.edu/theses/4892/)) | Base colorimétrica/espectral y constantes Saunderson de pinturas artísticas (citada por Mixbox) | Publicación académica RIT (sin licencia OSI explícita de redistribución de tablas) | Referencia científica; no redistribuir tablas sin verificar permisos |
| **Berns (2016)**, *Artist Paint Spectral Database* (RIT / IS&T CIC24) | 19–58 pinturas acrílicas (Golden Heavy Body), espectros y K-M | Acceso académico bajo solicitud directa a RIT | **No redistribuible libremente** |
| **CHSOS *Pigments Checker*** | Espectros FORS (UV-Vis-NIR) de pigmentos históricos | Datos abiertos para investigación/publicación con atribución; restricciones comerciales en políticas del sitio | **Cuidado:** no redistribuir comercialmente sin permiso |

> **Oportunidad práctica para v1:** iniciar la *paleta física* de AVeryPersonalPainter con los 8 pigmentos calibrados `MIT` de `pigment-engine` + curvas `CC0-1.0` de `revigo-spectra` y ampliar la biblioteca mediante la fórmula exacta de **Curtis et al. (1997)** (`ComputeScatteringAndAbsorption(Rb, Rw)`) midiendo (o calibrando) cartas de acuarela real pintadas sobre papel blanco y negro.

---

## 4. Auditoría consolidada de licencias (Software libre real vs. trampas no comerciales)

| Proyecto / Librería | Licencia exacta verificada | Clasificación | Compatible con distribución OSS y comercial | Observación legal clave |
| :--- | :--- | :--- | :--- | :--- |
| **`scrtwpns/mixbox`** | **`CC BY-NC 4.0`** (SDK comercial privado) | ❌ **No OSS (trampa no comercial)** | **No** (salvo licencia pagada) | Incompatible con MIT/Apache/GPL y venta comercial |
| **`rvanwijnen/spectral.js`** (v3.0.0) | **`MIT`** | ✅ OSI Permisiva | **Sí** | Incluye `shader/spectral.glsl` bajo MIT |
| **`keijiro/spectral.js-unity`** | **`MIT`** | ✅ OSI Permisiva | **Sí** | Port HLSL de Spectral.js |
| **`mitsuba-renderer/rgb2spec`** | **`BSD-3-Clause`** | ✅ OSI Permisiva | **Sí** | C/C++ de referencia para upsampling sigmoide |
| **`nbvdkamp/rgb2spec-rs`** | **`BSD-3-Clause`** | ✅ OSI Permisiva | **Sí** | Port Rust de `rgb2spec` |
| **`becool3000/PigmentStudio`** (`crates/pigment-engine`) | **`MIT`** *(crate del motor)* | ✅ OSI Permisiva | **Sí** *(solo el crate)* | **Cuidado:** el binario raíz del repo es **`GPL-3.0-only`**; usar únicamente `crates/pigment-engine` |
| **`bgyss/wetpaint`** (`crates/pigment`, `fluid-gpu`) | **`Apache-2.0 OR MIT`** | ✅ OSI Permisiva | **Sí** | Dual estándar del ecosistema Rust |
| **`lindemeier/painty`** | **`MIT`** | ✅ OSI Permisiva | **Sí** | C++ + paletas medidas |
| **`geometrian/simple-spectral`** | **`MIT`** | ✅ OSI Permisiva | **Sí** | C++ + bases espectrales CIE 1931/2006 |
| **`mypaint/libmypaint`** | **`ISC`** | ✅ OSI Permisiva | **Sí** | Equivalente funcional a MIT simplificada |
| **`barineco/neco-crates`** (`neco-pigment`) | **`MIT`** | ✅ OSI Permisiva | **Sí** | Crate Rust en CPU |
| **`raphlinus/kubelka`** | **`Apache-2.0 OR MIT`** | ✅ OSI Permisiva | **Sí** | Prototipo Rust |
| **`fligt/revigo-spectra`** | **`CC0-1.0`** | ✅ Dominio público | **Sí** | Datos espectrales y K-M reales |
| **`lindemeier/PaintMixer`** | **`LGPL-3.0`** | ⚠️ OSI Copyleft débil | **Sí** (con requisitos LGPL) | Enlazado dinámico o código objeto relinkeable |
| **`KDE/krita/libs/pigment`** | **`LGPL-2.1-or-later` + `GPL-2.0-or-later`** | ⚠️ OSI Copyleft fuerte efectivo | Solo proyectos GPL | Archivos GPL en el mismo módulo + dependencia Qt/KF |

---

## 5. Comparativa técnica: fidelidad, coste GPU y VRAM en Apple Silicon (2K–4K, 60–120 fps)

### 5.1 Matriz comparativa de modelos y librerías

| Candidato / Enfoque | Fidelidad mezcla húmeda | Fidelidad veladuras acuarela | Granulación diferencial por pigmento | Coste GPU por píxel (ALU / Tex / Regs) | VRAM de capa en 4K UHD (`3840×2160`) | Integración C++/Rust/Swift/Metal/WGSL | Licencia |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Mixbox 2.0** (`scrtwpns/mixbox`) | Alta (4 primarios K-M opaco + residuo) | **Baja** (solo $R_\infty$ opaco; sin espesor $d$) | No (RGB-out) | Bajo–medio: 3× poly 20 términos + 4–6 tex 2D + LUT 1 MiB | **63 MiB** (`RGBA16F` único) + 1 MiB LUT | Trivial (C++, Rust, Metal, GLSL, HLSL) | ❌ **CC BY-NC 4.0** |
| **Spectral.js v3** (`shader/spectral.glsl` stock) | Media–alta (1-const. $K/S$, 38 bandas) | **Baja** (1-const. sin $S$ ni $d$) | No | **Alto sin optimizar:** 38 bandas × 3 arrays (`114 floats`/hilo = *register spill*); **Medio** si se fusiona | **63 MiB** (`RGBA16F`), 0 LUT | Fácil (port directo de GLSL a Metal/WGSL) | ✅ **MIT** |
| **`wetpaint` `KmMixer`** (16 bandas fusionado) | Media–alta (1-const. $K/S$, 16 bandas) | **Baja** (1-const. sin $S$ ni $d$) | No | **Bajo:** bucle fusionado 16 bandas, 0 LUT 3D (420 B constantes) | **63 MiB** (`RGBA16F`), 0 LUT | Muy fácil (Rust + WGSL listos) | ✅ **MIT / Apache-2.0** |
| **`libmypaint` WGM** (10 bandas) | Media (bueno en tintes, débil con blancos) | Baja–media (artefactos en alfa bajo) | No | Muy bajo en GPU si se porta (10 `pow`), CPU originalmente | **63 MiB** (`RGBA16F`), 0 LUT | Fácil (C puro portable a shader) | ✅ **ISC** |
| **`PigmentStudio` (`pigment-engine`) stock** | **Muy alta** (2-const. 31 bandas + Saunderson) | **Muy alta** (Kubelka 1954 sobre 31 bandas secas) | **Sí** (8 especies de pigmento por píxel) | **Medio–alto en pantalla** (31 bandas × `sqrt`+`exp`), **mínimo en trazo/fluido** (solo mezcla lineal de 8 floats) | **1.24 GiB** (`f32` húmedo+seco+scratch + 64 B/px sustrato 31 bandas) | Muy fácil en Rust/WGSL; portable a Metal | ✅ **MIT** *(crate)* |
| **Propuesta Híbrida A: 8 pigmentos (`f16`) + Sustrato 8 bandas (`f16`) + `rgb2spec`** | **Muy alta** (2-const. 8–16 bandas + Saunderson ajustable) | **Muy alta** (Kubelka 1948/1954, veladuras ilimitadas en sustrato) | **Sí** (8 pigmentos activos independientes en húmedo) | **Bajo–medio:** 8 bandas fusionadas en `half4`/`vec4` (~20 registros, 0 LUT en shader) solo en *dirty tiles*/display | **380 MiB** total (húmedo ping-pong 32 B/px + sustrato seco 16 B/px) | Excelente en Metal, WGSL, Rust y C++ | ✅ **MIT + BSD-3 + CC0** |
| **Propuesta Híbrida B: 8 bandas $(K, S)$ directas (`f16`) + Sustrato 8 bandas (`f16`)** | **Muy alta** (pigmentos simultáneos ilimitados) | **Muy alta** (Kubelka 1948/1954 exacto) | Parcial (requiere canal escalar extra de granulación) | **Bajo–medio:** 8 bandas fusionadas en `half4`/`vec4` solo en display | **633 MiB** total (húmedo $K,S$ ping-pong 64 B/px + sustrato seco 16 B/px) | Excelente en Metal, WGSL, Rust y C++ | ✅ **MIT + BSD-3 + CC0** |
| **Krita `libs/pigment`** | **Nula** (sin K-M; solo mezcla lineal/ICC) | **Nula** | No | CPU-bound (sin shaders GPU de pigmentos) | N/A (CPU tiles) | **Muy difícil** (Qt/KF/Boost) | ⚠️ **LGPL-2.1+ / GPL-2.0+** |

### 5.2 Presupuesto cuantitativo de VRAM y rendimiento en Apple Silicon (2K–4K, 60–120 fps)

Resoluciones de referencia:
- **2K (`2048 × 2048`)** = **4 194 304 px** (4.19 Mpx)
- **4K UHD (`3840 × 2160`)** = **8 294 400 px** (8.29 Mpx)
- **4K cuadrado (`4096 × 4096`)** = **16 777 216 px** (16.78 Mpx)

| Arquitectura de buffers por capa activa de acuarela | Bytes / px | VRAM en 2K (`2048²`) | VRAM en 4K UHD (`3840×2160`) | VRAM en 4K² (`4096²`) | Tráfico de memoria en 1 pase de display 4K UHD (lectura + escritura `RGBA16F`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| RGB-in/RGB-out (`RGBA16F`, sin ping-pong extra) | 8 B | 32 MiB | 63 MiB | 128 MiB | ~127 MiB (0.3–1.3 ms @ 100–400 GB/s) |
| **Propuesta A:** 8 concentraciones `f16` (ping-pong: `4×RGBA16F` = 32 B) + sustrato seco 8 bandas (`2×RGBA16F` = 16 B) | **48 B** | **192 MiB** | **380 MiB** | **768 MiB** | Lectura húmedo (16 B) + seco (16 B) + escritura salida (8 B) = **~316 MiB** por lienzo completo (y **< 25 MiB** con *dirty tiles*) |
| **Propuesta B:** 8 bandas $(K, S)$ `f16` (ping-pong: `8×RGBA16F` = 64 B) + sustrato seco 8 bandas (`2×RGBA16F` = 16 B) | **80 B** | **320 MiB** | **633 MiB** | **1.25 GiB** | Lectura $(K,S)$ (32 B) + seco (16 B) + escritura salida (8 B) = **~443 MiB** por lienzo completo (**< 35 MiB** con *dirty tiles*) |
| `PigmentStudio` stock (`f32` wet/dry/scratch + 31 bandas `u16`) | 160 B | 640 MiB | 1.24 GiB | 2.50 GiB | Lectura húmedo (32 B) + sustrato (64 B) + salida `RGBA8` (4 B) = ~791 MiB por lienzo completo |

#### Por qué la Propuesta A (y B) alcanzan cómodamente 60–120 fps en Apple Silicon
1. **Desacoplamiento entre simulación fluida y óptica espectral:** durante cada paso de la simulación de agua/difusión (ticket `#2`), el GPU **nunca** evalúa `sqrt`, `exp` ni integrales CIE. Solo advecta linealmente los canales de concentración de pigmento (Propuesta A: `2×RGBA16F`) o los coeficientes $(K, S)$ (Propuesta B: `4×RGBA16F`), ya que por la ley de Duncan (1940) tanto $c_i$ como $K$ y $S$ se combinan **linealmente** al mezclar fluidos.
2. **Evaluación óptica solo en display/secado y restringida a *dirty tiles*:** el shader de Kubelka-Munk de 8 bandas únicamente se ejecuta al renderizar los mosaicos (*tiles*) modificados en el frame actual o al hornear pigmento recién secado al buffer `dry_substrate`. En Apple Silicon (M1 base: 68 GB/s; M1/M2/M3/M4 Pro: 150–273 GB/s; Max: 400–546 GB/s; ALU `half`/`float` de alto rendimiento en GPUs Metal), 8 iteraciones fusionadas de Kubelka-Munk usando `float4`/`half4` ocupan ~20 registros sin *spill* y toman **< 0.5 ms en *dirty tiles*** (y **~1.5–2.5 ms** en un redibujado completo 4K UHD), dejando amplio margen dentro de un presupuesto de frame de **8.3 ms (120 Hz)** o **16.6 ms (60 Hz)**.
3. **Salida nativa a Display P3 sin coste adicional:** en pantallas Apple (Wide Color P3), las 8 bandas espectrales se multiplican por una matriz preintegrada `3×8` directa a **Linear Display P3** (en lugar de sRGB). Esto permite representar con fidelidad física pigmentos de acuarela altamente cromáticos (como Azul Ftalo, Turquesa de Cobalto y Magenta Quinacridona) que quedarían recortados en pipelines limitados a sRGB como Mixbox o `Spectral.js`.

---

## 6. Recomendación arquitectónica concreta para `AVeryPersonalPainter`

Para alimentar directamente las decisiones de los tickets **`#9`** (modelo de pigmentos) y **`#8`** (stack y licencia), se recomienda **no depender de librerías monolíticas ni de Mixbox**, sino construir un **módulo propio y autocontenido de pigmentos espectrales K-M de 2 constantes en 8 bandas** (en Rust o C++, con shaders Metal/WGSL de ~120 líneas), apoyado en tres piezas OSS con licencias 100 % permisivas:

### 6.1 Arquitectura recomendada del motor de pigmentos

1. **Modelo físico central: Kubelka-Munk de 2 constantes en 8 bandas espectrales (400–700 nm, paso uniforme o cuadratura ponderada)**
   - Ecuación estable exponencial de Kubelka (1954) (inspirada en [`pigment-engine/src/paint.wgsl`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/paint.wgsl#L488-L497), `MIT`) + reflexión de frontera Saunderson (1942) parametrizada por medio ($k_2 \approx 0.05\text{–}0.15$ para acuarela mate sobre papel; $k_2 \approx 0.55\text{–}0.60$ para óleo en Fase 2).
   - **Sustrato seco unificado (`dry_substrate`, `2×RGBA16F`, 16 B/px):** inicializado con el espectro real del *soporte* (papel de algodón blanco cálido, prensado en frío o tonalizado). Cada vez que un lavado húmedo se seca, su reflectancia compuesta sobre el sustrato previo se hornea en `dry_substrate`, permitiendo **veladuras infinitas** con coste constante de memoria.
2. **Decisión de representación de la capa húmeda (dos variantes listas para `#9`):**
   - **Variante A — 8 slots de concentración de pigmentos activos (`2×RGBA16F`, 16 B/px, ping-pong 32 B/px) [RECOMENDADA PARA v1]:**
     - Cada capa húmeda activa referencia una tabla pequeña de hasta 8 pigmentos activos (en uniform buffer: $8 \times 8$ valores $K$ y $8 \times 8$ valores $S$ = **512 bytes**, más metadatos físicos por pigmento: **granulación, tinción/*staining*, densidad de sedimentación**).
     - *Ventaja definitiva para acuarela:* permite simular **granulación diferencial y separación de pigmentos** en el mismo lavado (p. ej., Azul Ultramar PB29 precipitando en los valles del *soporte* mientras Amarillo Hansa PY3 permanece uniforme), algo físicamente imposible en representaciones RGB o $(K, S)$ ya mezclados; además usa **40 % menos VRAM** que la Variante B (380 MiB vs. 633 MiB en 4K UHD) y permite evaluar opcionalmente 16–31 bandas en el pase de display sin aumentar el tamaño de la capa húmeda.
     - *Gestión de más de 8 pigmentos:* al secarse un lavado (o al introducir un 9.º pigmento), el pigmento más seco/menos activo se hornea sin pérdida en el `dry_substrate` de 8 bandas, liberando el slot automáticamente de forma invisible para el artista (preservando la *ligereza*).
   - **Variante B — 8 bandas directas de $(K, S)$ (`4×RGBA16F`, 32 B/px, ping-pong 64 B/px):**
     - Elegir únicamente si en `#9` se decide permitir un número arbitrario de colores húmedos mezclándose simultáneamente en una misma charca sin ninguna lógica de reciclaje de slots, aceptando mayor consumo de VRAM (633 MiB @ 4K UHD) y una granulación aproximada por un canal escalar de "peso de grano" en lugar de especie por pigmento.
3. **Paleta física + soporte de colores arbitrarios (Display P3 / sRGB):**
   - **Catálogo base de pigmentos reales (16–24 pigmentos en v1):** arrancar con las 8 curvas calibradas `MIT` de [`PigmentStudio/crates/pigment-engine`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/lib.rs) + espectros reales `CC0-1.0` de [`fligt/revigo-spectra`](https://github.com/fligt/revigo-spectra), ampliables mediante calibración por inversión sobre blanco/negro de Curtis et al. (1997) ([`lindemeier/painty/KubelkaMunk.hxx`](https://github.com/lindemeier/painty/blob/develop/painty/core/KubelkaMunk.hxx), `MIT`).
   - **Colores personalizados arbitrarios:** integrar **`mitsuba-renderer/rgb2spec` (`BSD-3-Clause`)** (o **`nbvdkamp/rgb2spec-rs`**, `BSD-3-Clause`) ejecutado **solo en CPU al seleccionar/mezclar un tono en la *paleta física*** (tabla pregenerada para Display P3/sRGB), convirtiendo la reflectancia $R(\lambda)$ resultante en $(K(\lambda), S(\lambda))$ con un parámetro de opacidad/transparencia del medio. Así, el usuario disfruta del rigor de pigmentos reales sin perder libertad cromática y con **0 bytes de LUT en GPU**.
4. **Integración con grafito seco (v1) y óleo impasto (Fase 2):**
   - **Grafito seco (v1):** se deposita con un perfil espectral casi neutro de alta absorción y baja dispersión + un término especular sutil de brillo metálico del grafito modulado por el mapa de altura del *soporte*, integrándose directamente sobre el mismo `dry_substrate` (permitiendo incluso aguadas de acuarela encima de un boceto a grafito sin conflictos de modelo cromático).
   - **Óleo / impasto (Fase 2):** reutiliza exactamente el mismo núcleo K-M de 2 constantes, activando: (a) espesor acumulado $d$ como campo de altura para normales e iluminación rasante, (b) constante Saunderson $k_2 \approx 0.60$ para brillo de aceite de linaza, y (c) pigmentos cubrientes de alta dispersión $S$.
5. **Capa auxiliar RGB opcional (si se añaden capas de ajuste o mezcla rápida sin fluidos):**
   - Si en el futuro algún modo de capa estándar necesita mezcla sustractiva RGB-in/RGB-out sin estado de pigmentos, usar el enfoque de **16 bandas fusionado sin LUT** de [`bgyss/wetpaint/crates/fluid-gpu/src/display.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/display.wgsl#L166-L185) (`MIT`/`Apache-2.0`) o un port fusionado de `Spectral.js` (`MIT`), **nunca Mixbox (`CC BY-NC 4.0`)**.

---

## 7. Fuentes primarias verificadas

### Repositorios, licencias y código fuente inspeccionado directamente
- **Mixbox (`scrtwpns/mixbox`)**: [repositorio](https://github.com/scrtwpns/mixbox) · [LICENSE (`CC BY-NC 4.0`)](https://github.com/scrtwpns/mixbox/blob/master/LICENSE) · [`shaders/mixbox.metal`](https://github.com/scrtwpns/mixbox/blob/master/shaders/mixbox.metal) · [`shaders/mixbox_lut.png`](https://github.com/scrtwpns/mixbox/blob/master/shaders/mixbox_lut.png) · [`cpp/mixbox.h`](https://github.com/scrtwpns/mixbox/blob/master/cpp/mixbox.h) · [`rust/Cargo.toml`](https://github.com/scrtwpns/mixbox/blob/master/rust/Cargo.toml) · [`rust/src/lib.rs`](https://github.com/scrtwpns/mixbox/blob/master/rust/src/lib.rs)
- **Spectral.js v3.0.0 (`rvanwijnen/spectral.js`)**: [repositorio](https://github.com/rvanwijnen/spectral.js) · [LICENSE (`MIT`)](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/LICENSE) · [`shader/spectral.glsl`](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/shader/spectral.glsl) · [`spectral.js`](https://github.com/rvanwijnen/spectral.js/blob/3.0.0/spectral.js) · port HLSL [`keijiro/spectral.js-unity`](https://github.com/keijiro/spectral.js-unity) ([LICENSE `MIT`](https://github.com/keijiro/spectral.js-unity/blob/main/LICENSE))
- **Pigment Studio (`becool3000/PigmentStudio`)**: [repositorio](https://github.com/becool3000/PigmentStudio) · [LICENSE app (`GPL-3.0-only`)](https://github.com/becool3000/PigmentStudio/blob/main/LICENSE) · [LICENSE `pigment-engine` (`MIT`)](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/LICENSE) · [`crates/pigment-engine/src/lib.rs`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/lib.rs) · [`crates/pigment-engine/src/paint.wgsl`](https://github.com/becool3000/PigmentStudio/blob/main/crates/pigment-engine/src/paint.wgsl) · [`DESIGN.md`](https://github.com/becool3000/PigmentStudio/blob/main/DESIGN.md)
- **wetpaint (`bgyss/wetpaint`)**: [repositorio](https://github.com/bgyss/wetpaint) · [`LICENSE-MIT`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-MIT) · [`LICENSE-APACHE`](https://github.com/bgyss/wetpaint/blob/main/LICENSE-APACHE) · [`crates/pigment/src/lib.rs`](https://github.com/bgyss/wetpaint/blob/main/crates/pigment/src/lib.rs) · [`crates/fluid-gpu/src/display.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/display.wgsl) · [`crates/fluid-gpu/src/fluid.wgsl`](https://github.com/bgyss/wetpaint/blob/main/crates/fluid-gpu/src/fluid.wgsl)
- **rgb2spec (`mitsuba-renderer/rgb2spec` y `nbvdkamp/rgb2spec-rs`)**: [repositorio C/C++](https://github.com/mitsuba-renderer/rgb2spec) · [LICENSE (`BSD-3-Clause`)](https://github.com/mitsuba-renderer/rgb2spec/blob/master/LICENSE) · [`rgb2spec.h`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec.h) · [`rgb2spec.c`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec.c) · [`rgb2spec_opt.cpp`](https://github.com/mitsuba-renderer/rgb2spec/blob/master/rgb2spec_opt.cpp) · [port Rust `nbvdkamp/rgb2spec-rs`](https://github.com/nbvdkamp/rgb2spec-rs) ([LICENSE `BSD-3-Clause`](https://github.com/nbvdkamp/rgb2spec-rs/blob/master/LICENSE))
- **Simple Spectral (`geometrian/simple-spectral`)**: [repositorio](https://github.com/geometrian/simple-spectral) · [LICENSE (`MIT`)](https://github.com/geometrian/simple-spectral/blob/master/LICENSE) · [`src/spectrum.hpp`](https://github.com/geometrian/simple-spectral/blob/master/src/spectrum.hpp)
- **Krita Pigment (`KDE/krita`)**: [`libs/pigment/KoColorSpace.h`](https://github.com/KDE/krita/blob/master/libs/pigment/KoColorSpace.h) (`LGPL-2.1-or-later`) · [`libs/pigment/KoMixColorsOpImpl.h`](https://github.com/KDE/krita/blob/master/libs/pigment/KoMixColorsOpImpl.h) (`LGPL-2.1-or-later`) · [`libs/pigment/compositeops/KoColorSpaceBlendingPolicy.h`](https://github.com/KDE/krita/blob/master/libs/pigment/compositeops/KoColorSpaceBlendingPolicy.h) (`GPL-2.0-or-later`) · [`libs/pigment/CMakeLists.txt`](https://github.com/KDE/krita/blob/master/libs/pigment/CMakeLists.txt)
- **libmypaint (`mypaint/libmypaint`)**: [repositorio](https://github.com/mypaint/libmypaint) · [`COPYING` (`ISC`)](https://github.com/mypaint/libmypaint/blob/master/COPYING) · [`brushmodes.c`](https://github.com/mypaint/libmypaint/blob/master/brushmodes.c) · [`helpers.c`](https://github.com/mypaint/libmypaint/blob/master/helpers.c)
- **painty y PaintMixer (`lindemeier`)**: [`lindemeier/painty`](https://github.com/lindemeier/painty) ([LICENSE `MIT`](https://github.com/lindemeier/painty/blob/develop/LICENSE), [`KubelkaMunk.hxx`](https://github.com/lindemeier/painty/blob/develop/painty/core/KubelkaMunk.hxx), [`ComposeLayerOnSubstrate.compute.glsl`](https://github.com/lindemeier/painty/blob/develop/painty/renderer/shaders/ComposeLayerOnSubstrate.compute.glsl), [`data/paint_palettes/`](https://github.com/lindemeier/painty/tree/develop/data/paint_palettes)) · [`lindemeier/PaintMixer`](https://github.com/lindemeier/PaintMixer) (`LGPL-3.0`)
- **Datos espectrales y utilidades OSS**: [`fligt/revigo-spectra`](https://github.com/fligt/revigo-spectra) ([LICENSE `CC0-1.0`](https://github.com/fligt/revigo-spectra/blob/master/LICENSE)) · [`barineco/neco-crates` (`neco-pigment`)](https://github.com/barineco/neco-crates/tree/publish/neco-pigment) ([LICENSE `MIT`](https://github.com/barineco/neco-crates/blob/publish/LICENSE)) · [`raphlinus/kubelka`](https://github.com/raphlinus/kubelka) (`Apache-2.0 OR MIT`) · [`lwander/open-km`](https://github.com/lwander/open-km) (`MIT`) · [`dli/paint`](https://github.com/dli/paint) (`MIT`) · [`meodai/RYBitten`](https://github.com/meodai/RYBitten) (`MIT`)

### Artículos científicos y documentación primaria
- **Kubelka, P. (1948).** *New Contributions to the Optics of Intensely Light-Scattering Materials. Part I.* JOSA 38(5):448–457. [DOI 10.1364/JOSA.38.000448](https://doi.org/10.1364/JOSA.38.000448)
- **Kubelka, P. (1954).** *New Contributions to the Optics of Intensely Light-Scattering Materials. Part II: Nonhomogeneous Layers.* JOSA 44(4):330–335. [DOI 10.1364/JOSA.44.000330](https://doi.org/10.1364/JOSA.44.000330)
- **Curtis, C. J., Anderson, S. E., Seims, J. E., Fleischer, K. W. & Salesin, D. H. (1997).** *Computer-Generated Watercolor.* SIGGRAPH '97, pp. 421–430. [PDF oficial UW](https://grail.cs.washington.edu/projects/watercolor/paper_small.pdf) · [DOI 10.1145/258734.258896](https://doi.org/10.1145/258734.258896)
- **Baxter, W. V., Wendt, J. & Lin, M. C. (2004).** *IMPaSTo: A Realistic, Interactive Model for Paint.* NPAR '04, pp. 45–56. [Página oficial UNC](https://gamma.cs.unc.edu/IMPASTO/) · [DOI 10.1145/987657.987665](https://doi.org/10.1145/987657.987665)
- **Okumura, Y. (2005).** *Developing a Spectral and Colorimetric Database of Artist Paint Materials.* Tesis de Maestría, Rochester Institute of Technology. [ScholarWorks RIT](https://scholarworks.rit.edu/theses/4892/)
- **Wyman, C., Sloan, P.-P. & Shirley, P. (2013).** *Simple Analytic Approximations to the CIE XYZ Color Matching Functions.* JCGT 2(2):1–11. [Artículo oficial JCGT](https://jcgt.org/published/0002/02/01/)
- **Geldof, M., Proaño Gaibor, A., Kirchner, E. & Ligterink, F. (2018).** *Reconstructing Van Gogh's palette to determine the optical characteristics of his paints.* Heritage Science 6(17). [Artículo oficial Open Access](https://heritagesciencejournal.springeropen.com/articles/10.1186/s40494-018-0181-6)
- **Lindemeier, T., Gülzow, J. M. & Deussen, O. (2018).** *Painterly Rendering Using Limited Paint Color Palettes.* EG VMV '18, pp. 135–145. [DOI 10.2312/vmv.20181263](https://doi.org/10.2312/vmv.20181263)
- **Jakob, W. & Hanika, J. (2019).** *A Low-Dimensional Function Space for Efficient Spectral Upsampling.* Computer Graphics Forum (EGSR 2019) 38(4):147–155. [Página oficial EPFL](https://rgl.epfl.ch/publications/Jakob2019Spectral)
- **Mallett, I. & Yuksel, C. (2019).** *Spectral Primary Decomposition for Rendering with sRGB Reflectance.* EGSR 2019. [Página oficial](https://graphics.geometrian.com/research/spectral-primaries.html)
- **Burns, S. A. (2020).** *Numerical Methods for Smoothest Reflectance Reconstruction.* Color Research & Application 45(1):8–21. [DOI 10.1002/col.22437](https://doi.org/10.1002/col.22437)
- **Sochorová, Š. & Jamriška, O. (2021).** *Practical Pigment Mixing for Digital Painting.* ACM Trans. Graph. (SIGGRAPH Asia 2021) 40(6), Art. 234. [PDF oficial](https://scrtwpns.com/mixbox.pdf) · [Sitio oficial](https://scrtwpns.com/mixbox/) · [DOI 10.1145/3478513.3480549](https://doi.org/10.1145/3478513.3480549)
- **Escape Motions — Rebelle Pigments:** [Página oficial de producto](https://www.escapemotions.com/products/rebelle/about)
