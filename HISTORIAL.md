# Historial de cambios de PRC AI 2.0

Qué cambió, por qué y qué se aprendió en cada paso. El cómo se usa está en el
[README](README.md); aquí queda la razón de cada decisión, para no volver a
discutirla sin datos nuevos.

Las fechas son las de los commits. Lo más nuevo va arriba.

---

## 2026-11-28 — Con más contexto en el servidor, viaja más texto

**La petición.** Al revisar cómo se usa Gemma 4 E4B salió que su contexto
podía pasar de 4096 a 8192 tokens casi gratis, y se subió en el servidor
(`ctx-size = 8192` en la sección `[gemma-4-e4b]` de `modelos.ini`). Se pidió
subir también los topes del cliente, que estaban pensados para 4096.

**Por qué doblar el contexto es barato en este modelo.** De sus 42 capas solo
4 guardan memoria proporcional al contexto; las demás atienden con una
ventana deslizante de 512 tokens. Medido en la laptop (GTX 1650, 32 capas en
la gráfica): de 4096 a 8192 son unos 55 MiB más de gráfica y la misma
velocidad (lee a 303–309 tokens/s y escribe a 17–18 en los dos casos). Con
16384 pasa de leer a 300 a leer a 190 pasados los 6500 tokens.

**No bastaba con cambiar dos cifras.** `gemma3` y `qwen` siguen con 4096 en el
mismo servidor, y este cliente corre también en `sentinel020`, cuyo servidor
no se ha tocado. Los topes dependen ahora del contexto real de cada modelo:
`Get-AIContexto` (`lib/core.ps1`) se lo pregunta al servidor local en
`/v1/models`, que en modo router da los argumentos con que lanza cada modelo
y no despierta al que duerme. Se pregunta una vez por modelo y sesión.
`Get-AIHolgura` lo convierte en un factor: 1 con 4096 o si el servidor no lo
dice (Ollama, los de internet), 2 con 8192, y nunca más de 2, porque más
texto es más tiempo de lectura y solo está medido hasta ahí. Se prefirió
preguntar a apuntar el contexto en `providers.ps1` para que haya un solo
sitio donde cambiarlo: si un día se vuelve a 4096 en `modelos.ini`, el
cliente lo sigue solo.

**Qué crece con el factor.**

- Documentos: el tope real no eran los 3000 caracteres sino los 4 fragmentos
  (de 700 como mucho: 2800). Crecen los dos, a 8 fragmentos y 6000
  caracteres. No cambia cuáles son los mejores ni si la pregunta es
  relevante; solo cuántos de los siguientes caben.
- Búsqueda web: de 1800 a 3600 caracteres por página (de 1200 a 2400 en la
  segunda búsqueda del turno).

Lo demás sigue igual: el recorte a la mitad cuando una petición no cabe, las
muestras de `/consulta` y la salida de los comandos guardados.

**Medido.** La batería del negocio con el modelo (`tests\negocio.ps1
-Modelo`), el mismo día, con el código anterior y con este: 91 de 91 en los
dos. El tiempo por pregunta pasa de 4,5 a 5,0 s de media con el modelo ya
cargado. En esa batería, 12 de 31 preguntas llevan ahora más fragmentos (de
647 a 835 caracteres de media: sus fragmentos son cortos). Lo que la batería
no puede decir es cuánto mejora, porque ya acertaba todo con 4 fragmentos:
el cambio se notará en documentos largos, donde la respuesta cae en el
quinto fragmento o más allá, y eso está sin medir. En la búsqueda, la misma
consulta trae la segunda página con 3606 caracteres en vez de 1806.

**Pruebas.** `tests\documentos.ps1` comprueba sin servidor cómo se lee el
contexto (`--ctx-size`, repartido entre peticiones simultáneas, `meta.n_ctx`,
por alias, 0 si no lo dice), el factor y que con el doble viajan más
fragmentos sin cambiar los primeros. `tests\probar.ps1`: las 8 pasan.

**Sin tocar, de la misma revisión.** El cliente quita y pone herramientas
según el turno, y la plantilla de Gemma 4 las escribe antes de la
conversación: cada cambio obliga al servidor a releerla entera (medido: 4,2 s
frente a 0,8 s en el cuarto turno de una charla). Una charla que no cabe en
el contexto falla en cada pregunta hasta `/new`, y una respuesta cortada por
llenarse el contexto se da por completa. La búsqueda manda el principio de
cada página y no los párrafos que tocan la pregunta.

---

## 2026-11-24 — La hora, al final de la pregunta

**La petición.** Al medir Gemma 4 E4B en equipos más modestos (Docker con
los límites de un portátil antiguo, y `sentinel020`, sin gráfica dedicada)
salió que la mitad del tiempo de una pregunta corta era releer el principio
de la petición. Se pidió mover la hora al final para que los equipos lentos
no relean todo cada minuto.

**Por qué pasaba.** `llama-server` reaprovecha lo que ya leyó mientras el
principio de la petición no cambie. La nota del reloj iba al principio de la
instrucción de sistema, y la hora cambia cada minuto: la primera pregunta de
cada minuto releía todo lo de detrás (las notas, las herramientas y, en el
modo interactivo, la conversación entera). En el modo de una respuesta casi
todas las preguntas caen en un minuto nuevo.

**Al final de la instrucción de sistema no bastaba.** La plantilla de Gemma 4
escribe las declaraciones de herramientas DETRÁS del texto de sistema
(comprobado con `/apply-template`), así que la hora habría seguido delante de
ellas. Ahora la nota del reloj va al final del mensaje del usuario de este
turno, solo en la petición, detrás del anexo si lo hay, con «Nota del
programa, no del usuario:» delante. En la memoria queda la pregunta tal como
se escribió, igual que con los anexos. El aviso de que las horas de
respuestas anteriores ya no valen va con ella, y solo cuando hay turnos
anteriores (antes saltaba también en la segunda vuelta de un turno con
herramientas). La instrucción de sistema ya no cambia de un minuto a otro ni
del primer turno al segundo.

**Medido con el cliente real** (`-NoWeb`, sin preferencias ni documentos),
lo que relee el servidor en cada pregunta:

| Equipo | Minuto nuevo, antes → ahora | Mismo minuto, antes → ahora |
|---|---|---|
| Laptop, GTX 1650 | 572 tok, 2,7 s → 117 tok, 1,2 s | 9–15 tok, 0,6 s → 114–120 tok, 1,0 s |
| `sentinel020`, Vulkan en Radeon Vega 8 | 572 tok, 14,1 s → 117 tok, 9,0 s | 9–15 tok, 5,4 s → 114–120 tok, 9,0 s |

Lo que se paga: unos 100 tokens fijos en cada pregunta, porque la nota se
lee siempre. Dentro del mismo minuto es algo más lento que antes (0,4 s en
la laptop, 3,5 s en `sentinel020`, donde la gráfica integrada cobra unos 5 s
fijos por petición). Lo que se gana es mayor: la primera pregunta de cada
minuto, y en el modo interactivo ya no se relee la conversación entera, solo
el turno anterior y el nuevo.

**Pruebas.** `tests/equipo.ps1` comprueba sin modelo dónde va la nota (nueve
casos). `probar.ps1 -Modelo` pasa entero: el negocio 86 de 86 (media de 6,9 s
por pregunta, antes 6,5), el diálogo 41 de 41 y `/comando agregar` sin
fallos. «¿Qué hora es?» y «¿qué día es hoy?» siguen contestándose bien con el
reloj.

**Con la versión en inglés.** Este cambio se hizo sobre un `main` local que
no tenía aún la versión en inglés, y se juntó con ella el 2026-11-28. La
etiqueta «Nota del programa, no del usuario:» y el aviso de las horas
anteriores van ahora en los dos idiomas, con `L`, igual que la propia nota del
reloj, y `tests/equipo.ps1` lo comprueba también en inglés. El README en
inglés y `README.es.md` explican dónde va la hora.

---

## 2026-11-19 — En inglés y en español

**La petición.** Que el repositorio tenga una versión en inglés y otra en
español; el video también, con un negocio popular en inglés; y explicar
cuánta RAM hace falta para usarlo con fluidez. Decisiones del usuario:
traducir el programa además de la documentación (si no, el video en inglés
no podría enseñar salida real), el inglés primero en GitHub, una cafetería
para el negocio y el video público en el canal A.M.

**El programa habla los dos idiomas (`lib/idioma.ps1`).**

- **`L 'es' 'en'`** devuelve el mensaje del idioma activo, en el sitio
  donde se usa. Así no hay ficheros de traducciones que mantener aparte. El
  español quedó igual byte a byte (las pruebas lo comprueban).
- **Lo que escribe el usuario se entiende en los dos idiomas** siempre:
  sí/yes, cancelar/cancel, «recuerda que…»/"remember that…", «aprende de los
  documentos de…»/"learn from the documents in…", «olvida lo de…»/"forget
  about…", «agrégame un comando para…»/"add a command to…". Las órdenes
  tienen nombre en inglés (`/documents search`, `/command add`...) y los
  dos nombres funcionan.
- **Lo que va al modelo** (instrucciones, herramientas) también va en el
  idioma activo, para que conteste en él.
- **Cómo se elige.** Primero `-Lang`, luego `AI_LANG` y luego `"language"`
  en settings.json. Si no hay nada de eso y la carpeta de datos ya existe,
  español; si es la primera vez, el idioma de Windows. Lo de la carpeta es
  por el autor: su Windows está en inglés y usa el programa en español.
  Con solo el idioma de Windows, la actualización le habría cambiado el
  idioma sin pedirlo. `/language en|es` lo cambia y lo guarda.
- **La búsqueda en los documentos** tiene palabras vacías, terminaciones y
  sinónimos en inglés, siempre activos: un negocio en español puede tener un
  documento en inglés. Las etiquetas que el programa añade a los fragmentos
  («Hoja:», «Diapositiva») se guardan en español y se traducen al
  enseñarlas, así que cambiar de idioma no obliga a releer nada. La
  excepción es Excel: en inglés, las fechas, las horas y los importes salen
  a la americana (10/15/2026, 8:00 AM, $4.95), y sus ficheros se releen al
  cambiar.
- **Se hizo en paralelo**, con cuatro agentes, cada uno en su copia del
  repositorio y con sus ficheros: el programa y las órdenes; los comandos y
  las consultas web; los documentos, el PDF y el equipo; la cafetería de
  prueba. Lo que quedaba en el fichero de otro se pasó de uno a otro, por
  ejemplo el diálogo de los comandos, que vive en `ai.ps1`.
- **Lo que cazaron las pruebas al juntarlo.** «Write a short poem about the
  sea» traía el documento de vacaciones: «write» se queda en «writ», que
  coincide con «writing» y «written». Se añadió a las palabras vacías, como
  ya estaban «dime» y «explica». Las capturas, por su parte, enseñaron que
  los grupos del equipo salían en español en inglés («reading from this
  computer: memoria»).

**La cafetería de prueba** (`tests/negocio-en.ps1`, `negocio.ps1 -Idioma en`)
es Linden Street Coffee House: dos locales, precios en dólares y los mismos
tipos de fichero que la panadería, con un catálogo en PDF y una factura
escaneada como trampa.

**La RAM, medida** en la laptop del autor (i5-10300H, 31,8 GB, GTX 1650 de
4 GB):

- Con Gemma 4 E4B cargado, llama-server usa unos 3,5 GB de RAM y 2,1 GB de
  la gráfica, y escribe a unos 9 tokens por segundo. El programa en sí, unos
  105 MB.
- **Conclusión.** Con una gráfica NVIDIA de 4 GB, 8 GB de RAM como mínimo
  (justo) y 16 para ir holgado. Sin gráfica, 16 como mínimo, y más lento.
- No se midió sin gráfica ni en un equipo de 8 GB: esas cifras son
  estimaciones y el README lo dice.

**La documentación:**

- `README.md` en inglés y `README.es.md` en español, con la sección del
  idioma y la de la RAM.
- La guía de los documentos en inglés (`docs/documents-guide.md`), con
  ejemplos reales de la captura en inglés.
- Este historial sigue solo en español.

**El video en inglés** (`docs/video/en`), 2:09: las capturas reales del
programa en inglés con la cafetería, la misma voz y el mismo montaje.
Publicado en A.M., público: https://www.youtube.com/watch?v=7vM_9QslKjo. El
título y la descripción los aprobó el usuario. La descripción del video en
español no enlaza al de inglés: el token solo tiene permiso para subir y
leer, no para editar.

**Pruebas:**

- `tests\probar.ps1`: las 8 pasan, con más comprobaciones en inglés (por
  ejemplo, comandos 295, documentos 225, reconocer peticiones 90).
- Las baterías del negocio sin el modelo: 0 fallos de 55 en español y 0 de
  64 en inglés.
- Con el modelo: 0 fallos de 91 en español y 0 de 102 en inglés.

## 2026-11-18 — El video, en YouTube

**La petición.** Publicar el video en el canal de YouTube y referenciarlo en
la documentación.

- **Publicado** en el canal A.M., público:
  https://www.youtube.com/watch?v=FhrSBxF6vFE. El título y la descripción
  los aprobó el usuario antes de subirlo; la descripción dice que la
  terminal es salida real y que la voz es generada por IA, y enlaza el
  repositorio y la guía.
- **Con el subidor del canal de LinkedIn** (`D:\PRC Channel Linkedin`,
  `services\security-alerts\lib\youtube.mjs`), no con uno nuevo: ya tiene el
  token autorizado y antes de subir comprueba que es del canal A.M. Se mandó
  `containsSyntheticMedia: true`; al leer el video, la API no devuelve ese
  campo (pasa lo mismo con los videos diarios del canal), así que se ve en
  YouTube Studio.
- **Dónde se enlaza:** al principio del README, en la guía de los
  documentos (con el minuto en que empieza la parte del negocio, 1:01) y en
  `docs/video/GUION.md`.

## 2026-11-18 — El video, narrado

**La petición.** Ponerle audio al video: «una narración sin depender
únicamente del texto, no una música», con la voz que ya usan los videos de
`D:\PRC Channel Linkedin`.

**Cómo.** Una línea de narración por escena (`docs/video/narracion.txt`) y
`docs/video/voz.ps1`, que la convierte en voz por la misma vía que ese
proyecto: `gpt-4o-mini-tts` con la voz `cedar`, en español latinoamericano
neutro, silencio de los bordes fuera, compresión y volumen igualado con
ffmpeg, y whisper-1 para comprobar que la toma dice el guion. Está escrito en
PowerShell, con `HttpClient` de .NET, sin añadir nada al equipo. `montar.ps1`
pone cada toma medio segundo después de que empiece su escena y alarga la
escena si la voz no cabe.

- **Lo que se descartó.** Las voces de Windows (solo hay en inglés) y una
  voz local (Kokoro pide Python, que no está). La música tampoco: no se pidió.
- **Lo que cazó Whisper.** La escena «pregunta» acababa en «No lo inventa.»,
  y en las tres tomas esa frase no se oía. Se reescribió («no lo inventa: te
  dice que no viene») y pasó a la primera. En la final, una toma sonó «PRC,
  ahí, 2.0»: «a i» dicho deprisa suena a «ahí». Se repitió hasta que Whisper
  oyó «PRC AI 2.0».
- **Duración.** De 1:59 a 2:13: la voz manda, y cinco escenas se alargan
  entre 0,4 y 4 s, quedándose en su último fotograma.
- **Las tomas van en git** (1,7 MB en MP3) con `voz.json`: con ellas el video
  se vuelve a montar sin volver a pagar la voz. Costó unos 5 centavos.

**Pruebas.** `hyperframes check`: 0 errores y el audio sin avisos. El render
(2:13, 8,6 MB) se midió con ffmpeg: la pista de audio dura lo mismo que el
video, la voz entra a los 0,5 s, el volumen integrado es de −13,6 LUFS y el
pico, de −2,2 dBTP. Medido, no escuchado: falta que alguien lo oiga.
`tests\probar.ps1`: las 8 pasan.

## 2026-11-18 — Leer los PDF

**La petición.** Que lea los PDF: «es de los documentos más comunes que
existen». Hasta ahora se decía cuáles había y que se pasaran a Word.

**Por qué ahora sí, y qué cambió de la decisión anterior.** Se habían dejado
fuera porque, sin una biblioteca, sus tipos de letra dan texto roto en
muchos ficheros, y un texto roto acaba en datos falsos. El riesgo sigue: lo
que cambia es que ahora se mide. Se cuentan las letras que no se pudieron
descifrar y se mira si lo leído parece texto. Un PDF que no pasa no se lee, y
se dice por qué. Así se leen los PDF normales y se rechazan los raros, en
vez de rechazarlos todos.

**Cómo, sin dependencias (`lib/pdf.ps1`).**

- **Fichero en Latin-1.** Se lee así, que es un carácter por byte, y las
  expresiones regulares de .NET hacen el trabajo pesado: los objetos, los
  streams (Flate con el `DeflateStream` de .NET, ASCII85, hexadecimal), los
  objetos guardados dentro de streams (`/ObjStm`, lo que hacen Word y Chrome)
  y el contenido de cada página.
- **No se lee la tabla xref:** se recorre el fichero. Vale también cuando la
  tabla está mal, y si un objeto sale dos veces vale el último.
- **Cada letra se descifra con su tipo de letra:** con su tabla ToUnicode
  y, si no la trae, con su codificación (WinAnsi, MacRoman) y los nombres de
  `/Differences` (`/aacute` es «á»).
- **La posición decide el texto.** Con la matriz de texto y la de la
  página, y el ancho de cada letra: un hueco pequeño es un espacio, uno de
  columna es ` | `, un salto grande es un párrafo. Los títulos se sacan por
  el tamaño de la letra (o por ser una línea corta toda en negrita) y salen
  como `# título`, igual que con Word, para que los fragmentos lleven su
  apartado y se pueda olvidar un apartado de un PDF.
- **Lo que no se lee:** escaneados (sin texto; la capa de un OCR sí se lee),
  protegidos (se propone imprimirlos en «Microsoft Print to PDF») y los que
  tienen más de un 5 % de letras sin descifrar o no parecen texto.
- **Lo leído se guarda como lo demás.** Un PDF que antes salió como
  «todavía no sé leerlos» se vuelve a probar solo, sin `/documentos
  actualizar`.

**Velocidad, lo que más costó.** La primera versión tardaba 25 s en 15
páginas de Chrome, que coloca cada letra por separado (53.000 operaciones).
En PowerShell 5.1 cada llamada a una función cuesta unos 85 µs, y había
varias por letra (convertir un número, por ejemplo: 87 µs como función,
2,5 µs con `[double]::TryParse` en línea). El bucle del contenido se
reescribió sin llamadas por letra, con variables locales y con una tabla por
código para la letra y su ancho. `[void]` se cambió por `$null =`, que es
cuatro veces más rápido. Quedó en 3 s: unas 8 veces más rápido. Es el peor
caso, y solo la primera vez.

**Una regresión que sacó el PDF.** Con el catálogo de pasteles ya legible,
«¿cuánto cuesta el horno que necesitamos?» dejó de traer la presentación del
horno. El catálogo dice «cuesta» y «costo», y esas palabras pesaban lo mismo
que «horno». Las palabras de una categoría, las que tienen sinónimos
(precio, horario, empleado…), dicen de qué va la pregunta, no de qué cosa:
ahora pesan 0,6, y sus sinónimos 0,3. No se cambió el texto de la prueba
para esquivarlo: en un negocio de verdad los catálogos dicen «cuesta».

**Pruebas.**

- **`tests/hacer-pdf.ps1`** escribe PDF de verdad, sin bibliotecas.
  Pueden ir comprimidos, con objetos dentro de streams y tabla xref en
  stream, con tipos de letra recortados con ToUnicode, con letras por su
  nombre, con palabras separadas solo por desplazamientos y con tablas en
  columnas.
- **`documentos.ps1`** prueba doce casos de PDF, incluidos los que no se
  leen: escaneado, protegido, sin tabla de letras y roto.
- **`negocio.ps1`**: el catálogo de pasteles es ahora un PDF, coherente
  con los precios del Excel. La trampa pasa a ser una factura escaneada.
  Hay dos preguntas nuevas que salen del PDF; son 34 en total y pasan
  todas.
- **Comprobado a mano** con PDF reales de Edge (`--print-to-pdf`) y de
  «Microsoft Print to PDF» (TrueType de Windows, dos páginas): salen los
  títulos, las tablas y los acentos. Con un PDF hecho por Word no se probó:
  no estaba instalado. Las 8 pruebas de `tests\probar.ps1` pasan.

**El video** se volvió a grabar con la captura 3 nueva. La segunda pregunta
es el precio de un pastel, que sale del PDF, y `/documentos buscar` enseña
ese fragmento con su apartado. Lo que dice que no puede leer ya no es «el
PDF», sino la factura escaneada.

---

## 2026-11-18 — Guía de los documentos y un video de presentación

**Las peticiones.** «La documentación correspondiente» de lo último que se
añadió (las carpetas de documentos, olvidar y la batería `negocio.ps1`), y un
video corto con lo más relevante de PRC AI 2.0, hecho por la misma vía barata
que los videos de `D:\PRC Channel Linkedin`.

**La guía, `docs/guia-documentos.md`.** El README explica cómo funciona; la
guía es para el dueño de un negocio sin conocimientos técnicos: preparar la
carpeta, qué formatos sirven y qué hacer con los PDF, cómo preguntar, cómo
comprobar de dónde sale un dato, olvidar y deshacer, privacidad, preguntas
frecuentes y una chuleta. Sus ejemplos son salidas reales con Gemma 4 E4B y
la panadería de las pruebas, no inventadas.

**Lo que no cuadraba en el README con el código:**

- **Deshacer un olvido.** Decía que todo se deshace con `/documentos
  recordar`. No es así con una carpeta ni con «todo»: la carpeta sale de la
  lista (y «todo» borra también la lista de olvidos). Se vuelve a leer con
  `/documentos agregar`.
- **Formatos.** Faltaban `.docm`, `.xlsm`, `.pptm`, `.markdown`, `.htm` y
  `.yaml`, que sí se leen, y que se saltan los ocultos y los temporales de
  Office.
- **`/documentos quitar`** pide el nombre corto de la carpeta (`mi-negocio`),
  no la ruta; no lo decía.
- **La tabla del modo interactivo** no tenía ni las preferencias ni los
  documentos.

**El video, `docs/video/`.** 1:59, 1920×1080, en español, sin voz ni música:
en LinkedIn el video arranca sin sonido, así que todo se lee. Coste cero: no
usa ningún modelo de pago.

- **Misma vía que el canal de LinkedIn:** HyperFrames, HTML que se renderiza
  a MP4 fotograma a fotograma, con GSAP. Se usó la versión ya descargada en
  el equipo (0.8.221).
- **La terminal del video es real.** `capturar.ps1` lanza el `AI` de verdad
  con lo que se teclea ya escrito, y `montar.ps1` copia las líneas de esas
  capturas por su número; donde se salta un trozo sale `...`. Solo cambia el
  ritmo, y el pie de cada escena lo dice.
  - **La primera idea**, sacar las funciones del árbol de sintaxis como en
    `negocio.ps1`, servía para las preguntas pero no para los diálogos
    (aprender, olvidar, comandos), que viven en el bucle del REPL. Se probó
    a darle la entrada por tubería al REPL entero, y con la entrada
    redirigida `ai.ps1` la toma toda como una sola pregunta (el modo
    `type fichero | AI`). La captura corre sobre una copia de `bin\` y
    `lib\` con dos cambios, los dos de la entrada: se salta ese desvío y
    `Read-AILine` repite lo leído, para que se vea qué se tecleó.
  - **Con `-File` o `.` (dot-source), no con `&`.** Lanzado con `& ai.ps1`,
    el bloque `{ Add-AIToken ... }.GetNewClosure()` del streaming no
    encuentra la función y el turno falla: las funciones del script no
    quedan en el ámbito global.
- **Sin datos personales.** La captura usa una carpeta de datos vacía
  (`LOCALAPPDATA` propio) y el usuario «usuario», así que el prompt sale como
  `Usuario >`. Las preguntas se eligieron para no enseñar la IP, la wifi ni el
  nombre del equipo.
- **Lo que cazó la revisión de fotogramas:** líneas sin prefijo a las que el
  montaje les ponía un `ia >` que el programa no escribió (habría sido un
  dato falso en pantalla), y el cursor al final de la línea mientras se
  tecleaba.
- **El tiempo de lectura manda sobre la duración.** `hyperframes check` avisó
  de que las respuestas finales se iban a los 2,5 s, cuando una frase de 30
  palabras pide unos 7. Ahora la pausa tras cada respuesta crece con lo que
  hay que leer, y para seguir por debajo de 2 minutos se teclea más rápido y
  se quitaron dos confirmaciones intermedias. Aun así, las respuestas largas
  están por debajo de ese mínimo: con once funciones en 2 minutos, el título
  de cada escena lleva el mensaje y la terminal es la prueba.
- **El MP4 no va en git** (`docs/video/renders/` está en `.gitignore`).
  `tools/build.ps1` pasa ahora también por `docs\`, porque los dos scripts
  del video llevan acentos y necesitan BOM.

**Pruebas.** `tests\probar.ps1`: las 8 pasan. No se tocó el código del programa (`bin\` y `lib\`).

## 2026-11-17 — Olvidar, y una batería con un negocio entero

Esta entrada y la de documentos, de la rama `documentos`, se fusionaron
juntas en main el mismo día.

**Las peticiones.**

- «También quiero una opción para quitar dicho aprendizaje, o que olvide
  algunos aspectos».
- Después: unos documentos de prueba de todo lo que se había comentado (el
  negocio, sus servicios, empleados, funcionamiento, procedimientos,
  horarios y políticas), y que lo probara yo primero, con una batería de
  conocimiento y otra de procesamiento de documentos.

**Olvidar.** Son reglas en `documentos-olvidos.json`; los ficheros del
usuario no se tocan.

- **Qué se olvida:** todo, una carpeta, un documento, un apartado o un tema.
- **Cómo se pide:** con «olvida lo de los sueldos» o con
  `/documentos olvidar`. Siempre se enseña qué se va a olvidar, con
  ejemplos, y se pide un sí.
- **Cómo se deshace:** con `/documentos recordar`.
- **Un documento olvidado ni se lee,** y lo leído de él se borra del equipo.
- **Un tema** se quitaba al principio con su fragmento entero. Al olvidar
  «pintura» se iba también la fila de «Corte de llaves», que estaba en el
  mismo fragmento. Ahora se quitan solo las líneas del tema, y en una fila
  de tabla solo su dato («Sueldo: 25000»). Si el dato es el primero de la
  fila, se va la fila entera, para no dejar un precio huérfano.
- **El orden de búsqueda importa.** «Permisos» se tomaba por el documento
  «Vacaciones y permisos», porque su nombre lo contiene. Ahora gana lo
  exacto, sea un documento o un apartado.

**La batería, `tests/negocio.ps1`.** Es la Panadería y Cafetería La Espiga,
inventada:

- 13 ficheros en los doce formatos, más un PDF, una imagen y un temporal de
  Word.
- Trampas: datos que no están (sueldos, tarjeta, domicilio, correo) y dos
  sucursales con horarios distintos.
- **Procesamiento (sin modelo, 52 comprobaciones):** lo que se lee de cada
  fichero, que cada una de las 32 preguntas lleve su documento al modelo, y
  olvidar.
  - **El primer fallo era del propio generador:** PowerShell aplanaba las
    listas de párrafos y salían Word rotos. La batería lo cazó.
- **Conocimiento (con Gemma 4 E4B, 34 preguntas, 6,5 s de media):**
  - Dio bien los 26 datos con su documento, incluidas tablas de Word, horas
    de Excel, una pregunta de seguimiento y el texto en Windows-1252.
  - Las 4 que no están contestaron «no viene en los documentos», sin
    inventar.
  - La lista de documentos salió bien, y lo olvidado ya no lo sabía.
  - **Lo que se arregló:** sin internet, a «¿cuál es la capital de
    Francia?» contestó «no tengo esa información». La nota de no inventar
    lo cohibía también fuera de los documentos. Ahora la nota dice que lo
    demás se contesta como siempre, y contestó «París».
  - **Tres fallos más eran de la corrección, no del modelo:** exigía la
    hora de cierre cuando se preguntaba la de apertura, y «prohíbe» no
    casaba por el acento.
- **`tests\negocio.ps1 -Crear <carpeta>`** deja los documentos para probarlos
  a mano. Están hechos para el lector, no para Office: llevan solo el XML
  con el texto, y Word o Excel pueden negarse a abrirlos.

---

## 2026-11-17 — Documentos: contestar con lo que dicen los del negocio

**La petición.** Que la terminal, a partir de una carpeta de ficheros,
«pueda aprender acerca de un tema». El motivo del dueño: «permite
identificar todo acerca de un negocio, sus necesidades, sus servicios, sus
empleados, su funcionamiento interno, los procedimientos establecidos,
horarios de servicio, políticas internas».

**Qué se hizo** (`lib/documentos.ps1`, órdenes `/documentos` y la frase
«aprende de los documentos de D:\...»):

- La carpeta se lee una vez.
- En cada pregunta se buscan los fragmentos que vienen al caso, y viajan
  con ella, cada uno con su fichero.
- El modelo contesta con ellos y dice de qué documento sale el dato.

**Las decisiones:**

- **Buscar, no entrenar.** «Aprender» no puede ser reentrenar el modelo: en
  un equipo modesto no se puede, y un modelo ajustado con unos documentos
  los mezcla y rellena los huecos inventando. Eso choca con la primera
  prioridad del dueño, que es no dar nunca un dato falso. Buscando, cada
  dato sale de un fichero que se nombra, y lo que no está se dice.
- **Búsqueda por palabras, sin embeddings.**
  - Los embeddings habrían exigido arrancar llama-server con `--embeddings`
    o con un segundo modelo, y ese servidor solo lo reinicia el dueño.
  - Un modelo de 4B tampoco da buenos vectores.
  - BM25 sobre las palabras recortadas no pide nada más (sin acentos, sin
    plural ni género, sin las terminaciones verbales -an/-en/-ar...) y
    tiene unos pocos sinónimos de negocio.
- **Cuándo viajan los fragmentos.** El mejor fragmento tiene que traer una
  palabra de la pregunta que no salga en media colección, y al menos la
  quinta parte del peso de la pregunta. Se prefirió mandar de más:
  - unos fragmentos que no vienen al caso cuestan unos segundos, y el
    modelo los ignora;
  - una pregunta del negocio contestada sin ellos sale inventada.
  - El primer umbral, la mitad del peso, dejaba fuera «¿de qué color es el
    uniforme?», donde «color» no sale en ningún documento.
- **Las tablas, sin emparejar a ciegas.** Una primera fila solo se toma por
  cabecera («Precio: 50») si es todo texto y alguna columna trae cifras
  debajo. Si no, va como «Columnas (primera fila)» y cada fila tal cual.
  Una tabla de dos columnas «Gerente | Ana Pérez» tomada por cabecera
  habría dado «Gerente: Cajero». En Excel, las fechas y horas se convierten
  según el formato de la celda: 45971 tal cual no es «10/11/2025».
- **Formatos sin instalar nada.** Word, Excel, PowerPoint y OpenDocument son
  zips con XML, y se leen con lo que trae .NET. RTF, CSV (con punto y coma,
  como guarda el Excel en español), HTML y texto se leen en UTF-8 o
  Windows-1252. Los PDF no: sin una biblioteca, sus tipos de letra dan texto
  roto en muchos ficheros, y un texto roto acabaría en datos falsos. Se
  dice cuáles no se leyeron y qué hacer.
- **Solo a los proveedores locales.** Los documentos de un negocio llevan
  datos de empleados y clientes. A xAI u OpenAI no se mandan salvo
  `/documentos nube on` o `"documentos_nube": true`.

**Velocidad** (400 documentos inventados, 2,4 MB de texto):

- La primera versión tardaba 13 s en leerlos y otros 11 s en cada arranque,
  para montar el índice palabra a palabra en PowerShell.
  - El recorte de palabras pasó a expresiones de .NET sobre el texto
    entero. Bajó a 7 s.
  - El índice pasó a ser un solo texto con un fragmento por fila. Cada
    palabra se busca de una pasada. Bajó a 4 s.
  - Ahora el índice se guarda, y si nada cambió se carga en 0,3 s.
- Hoy: 5 s la primera vez, 0,3 s al arrancar, unos 0,2 s por pregunta.
- **Un fallo de esa prisa:** los fragmentos se armaban con `AppendLine`,
  que en Windows mete `\r\n`. Al guardar el índice, cada `\r` partía un
  fragmento en dos líneas y el índice no volvía a cargar. Lo cazó la prueba
  que compara el índice guardado con el recién hecho.

**Lo que se midió con Gemma 4 E4B:**

- **Las preguntas:** 22 preguntas seguidas sobre la ferretería inventada de
  las pruebas (`tests\documentos.ps1 -Crear`), entre 3 y 12 s cada una.
- **Lo que salió bien:**
  - Horarios, la gerente y su turno, un precio y su fecha, la política de
    devoluciones, las vacaciones, quién cierra la caja los sábados (una
    tabla de Word), las existencias (una hoja de OpenDocument) y el
    proveedor (una página HTML), cada dato con su documento.
  - «¿y los domingos?» se buscó junto con la pregunta anterior.
  - «¿Cuánto gana Luis Mora?»: «no especifica su salario», sin inventarlo.
  - «¿Cuál es la capital de Francia?» no sacó documentos.
- **Tres arreglos tras la primera vuelta:**
  - **«¿Qué hora es?»** mandaba fragmentos de horarios y tardaba el doble.
    Ahora las preguntas del reloj no buscan en los documentos.
  - **«¿Venden cemento?»** no encontraba «Vendemos», y el modelo, en vez de
    usar la herramienta, preguntó «¿quieres que use consultar_documentos?».
    Ahora se recortan también los verbos, y la nota le dice que la use sin
    preguntar. Contestó «los documentos no indican si venden cemento».
  - **«¿Qué documentos tienes?»:** dijo que el PDF no se pudo leer «porque
    está dañado», y no lo está. La lista no llevaba el motivo y lo inventó.
    Ahora lo lleva.
- **Abierto:** a «¿a qué hora abren los sábados?» dio la hora de la bodega,
  que estaba en otra hoja del Excel. La de la tienda también le llegó y
  coincidía. Con dos horarios distintos podría elegir mal.

**Pruebas:** `tests/documentos.ps1`, 94 comprobaciones sin modelo.

- Cubren cada lector, los fragmentos y lo que se relee y lo que no: un
  fichero cambiado, uno nuevo, uno borrado y una carpeta que no está.
- También el índice guardado, 15 preguntas que deben encontrar su
  fragmento y 6 que no deben sacar ninguno, las peticiones conversadas y el
  orden de las órdenes `/documentos`.
- Los documentos se crean al vuelo, así que en el repositorio no hay
  binarios.
- La web (Gemma Portable) no tiene documentos: es solo de la terminal.

---

## 2026-11-16 — Consultas web: datos de una página, en JSON

**La petición.** «Agrégame un comando para obtener los datos del último
sorteo de la lotería de Nicaragua. Podrías usar curl para consultarlo a
través de DuckDuckGo […] y entregármelos en JSON». Hacía falta una consulta
fácil de definir que lea el HTML de una página fija y saque datos concretos.

**Por qué no bastaban los comandos guardados.** Las reglas ya dejan
`Invoke-WebRequest` contra una dirección fija, pero detrás solo pueden ir
filtros como `Select-String`, que devuelven filas de HTML, no datos. Y un
comando que trocee HTML necesitaría variables o bloques `{ }`, que las
reglas prohíben con razón.

**Qué se hizo: un segundo tipo de comando guardado** (`"tipo": "web"` en
`comandos.json`, código en `lib/consultas.ps1`). Lleva la dirección y una
lista de campos, cada uno con su **rótulo**: el texto fijo que en la página
va justo antes del dato («Ganador:» → «12010»). Se lista, se ejecuta y
dispara el atajo igual que los demás.

**Las decisiones:**

- **Rótulos, no expresiones regulares.** Un rótulo se escribe sin saber
  programar, el modelo lo copia de la página y el programa comprueba que
  está en ella. Además, solo se buscan textos: ninguna expresión que venga de
  fuera puede dejar colgada la consola.
- **El modelo no saca los datos.** Solo propone los rótulos al guardar la
  consulta. Los valores los saca el programa, tal cual vienen en la página
  («09065» conserva su cero), y los ves antes de guardarla. Al ejecutarla, el
  modelo no interviene hasta redactar la respuesta.
- **Bloques.** El rótulo que sale primero en la página marca dónde empieza
  cada bloque, y los demás datos se buscan solo dentro del suyo. Si al
  primer sorteo le falta un dato, sale `null` en vez del dato del sorteo
  siguiente. Así lo comprueba la página de prueba (`tests/datos/consulta.html`).
- **DuckDuckGo se usa para encontrar la página, al guardarla.** Después se
  va directo a ella. Así es más rápido (1,7 s en leer la página de la
  lotería y sacar los datos) y la fuente es siempre la misma: si cada vez se
  tomara el primer resultado de una búsqueda, podría salir otra lotería.
- **Sin curl.** La página se lee con lo mismo que usa la búsqueda
  (`Get-AIWebPage`): sin instalar nada, con plazo, tope de tamaño, solo
  `https` a servidores públicos y cada redirección revisada antes de
  seguirla.
- **Cuándo es una consulta web.** Cuando la petición del comando habla de
  internet, de una página, de una web, de DuckDuckGo o de curl, o trae una
  dirección. Si un comando de PowerShell no sale, escribir «web» lo intenta
  en internet.

**Lo que se midió con Gemma 4 E4B y la frase del dueño, tal cual:**

- **Primer intento: un dato falso a un Enter de distancia.** El modelo
  buscó «API lotería Nicaragua datos sorteo JSON», porque la frase pedía
  JSON. El primer resultado era `loteriasapi.com`, una API de la lotería de
  **España**, con fecha 2026-09-26. Además, como esa página es JSON, los
  valores salían mal cortados (`": "2026-09-26",`).
  - **Arreglo:** la búsqueda ya no lleva el formato, «API», «curl» ni
    «DuckDuckGo» (lo pide la instrucción y lo quita el programa).
  - **Arreglo:** en una página JSON, el valor es lo que va entre comillas.
- **Después:** buscó «Resultados sorteo lotería Nicaragua página oficial»,
  y los cinco resultados eran de `loterianacional.com.ni`. Los rótulos
  propuestos fueron `Sorteo`, `Ganador:`, `Premio:`, `Fecha:` y `Sucursal:`.
  Sacó el sorteo 2304 exacto y el diálogo duró 19 s.
- **«Quita la sucursal y dame los últimos 3 sorteos»:** quitó el campo y
  puso `registros=3`, a la primera.
- **Al preguntar** «¿cuál fue el último sorteo de la lotería de
  nicaragua?», el atajo ejecutó la consulta y la respuesta copió los cinco
  datos con la página de origen (9 s). Pidiéndolo «en json», devolvió el
  JSON sin tocarlo.

**Pruebas:** `tests/consultas.ps1`, 58 comprobaciones sin red y 6 más con
`-Red`, contra la página de verdad. `tests/agregar.ps1` ya contaba las
órdenes de `/comando` y su orden: ahora son ocho, y se comprueba que
`/comando web` a medias da el modo de uso y no ejecuta nada.

**La rama salió de `hora-y-preferencias`** porque las dos tocan los mismos
ficheros (el atajo, `comandos.ps1`, el README). Se fusionaron juntas en main.

---

## 2026-11-16 — Una hora inventada, y las preferencias

**La incidencia.** El dueño preguntó tres veces seguidas «dame la fecha y
hora, y el precio de btc, en un formato json». Tenía guardados `fecha-hora`
(`Get-Date`, local) y `precio-btc` (la API de Coinbase). La tercera respuesta
decía «8:04:07 AM» cuando ya eran más de las 8:05: ni se ejecutó el comando
ni se miró el reloj. El modelo copió su respuesta anterior y cambió los
segundos. El precio era también el de antes.

**Por qué pasó.**

- **El atajo no saltó.** La pregunta nombraba los dos comandos, pero el atajo
  tiene un freno para las compras que salta con «precio», y «precio» es parte
  del nombre `precio-btc`. Además, el atajo solo ejecutaba un comando.
- **Sin atajo, el modelo decide.** Unas veces pedía los dos comandos y otras
  no pedía nada. En la memoria solo quedan la pregunta y la respuesta, no lo
  leído, y la respuesta anterior tenía los datos a la vista.

Se reprodujo con la sesión del dueño (diez turnos): en el décimo, Gemma 4 E4B
contestó «8:30:19» a una pregunta hecha a las 8:30:30, sin ejecutar nada.

**Qué cambia.**

- **El atajo ejecuta hasta dos comandos por pregunta**, el mismo tope que
  cuando los pide el modelo.
- **Los frenos del atajo** miran la pregunta sin las palabras de los nombres
  que encajan. «Cuál es el mejor precio de btc» sigue frenado por «mejor».
- **Una nota nueva al modelo** cuando hay turnos anteriores: las horas y los
  precios de respuestas anteriores eran de aquel momento, así que no se
  copian. Se vuelven a leer con el reloj de la nota o con la herramienta.

Con el arreglo, la misma sesión de diez turnos ejecuta los dos comandos en
cada una de las tres preguntas, y la hora es la del momento.

**Las preferencias.** El dueño pidió una memoria de preferencias: el uso de
comandos, dólares para las cifras y córdobas para la lotería de Nicaragua.

- **Cómo se guardan:** con «recuerda que...» (y otros arranques parecidos) o
  con `/preferencia agregar`. Siempre se pide confirmación antes de guardar.
- **Dónde viven:** en `preferencias.json`, como mucho 12 de hasta 200
  caracteres.
- **Cómo llegan al modelo:** al final de la instrucción de sistema y, después
  de una búsqueda, otra vez detrás de los resultados. Solo con la instrucción
  de sistema, Gemma 4 E4B las pasaba por alto al redactar con una página
  delante.
- **El modelo no tiene herramienta para guardarlas**, para que una página web
  no pueda colarle una preferencia que dure.
- **Sin preferencias, la nota avisa** de que el modelo no puede recordar nada
  por su cuenta. A «te lo explico para que lo recuerdes» contestaba como si
  fuera a recordarlo; ahora dice que no puede y explica cómo guardarlo.

**Lo que se arregló de paso.**

- **Un fallo que la búsqueda dejaba apagado.** Con dos búsquedas en un turno,
  la petición no cabía en los 4096 tokens del servidor local. El programa
  tomaba ese HTTP 400 por «el modelo no acepta herramientas» y apagaba la
  búsqueda el resto de la sesión: las dos preguntas siguientes contestaron
  «No puedo buscar». Ahora la segunda búsqueda de un turno lee menos (una
  página de 1200 caracteres). Si aun así no cabe, se recortan a la mitad los
  resultados del turno y se repite, como mucho dos veces. Se probó con una
  búsqueda falsa de 26.000 caracteres: contestó con el dato, y la pregunta
  siguiente volvió a buscar.

**Lo que no se consiguió.** Con «cifras en dólares» guardado y una página en
córdobas, Gemma 4 E4B casi nunca busca el tipo de cambio:

- da la cifra de la fuente y ofrece convertirla;
- o, con un precio en dólares a mano, da ese;
- la vez que sí lo buscó fue la que desbordó el contexto.

En ningún caso inventó un cambio. Con la lotería sí respeta los córdobas.

**Cómo se probó.**

- `tests\probar.ps1 -Red -Modelo`: 6 de 6 pruebas sin fallos. Son 244
  comprobaciones de comandos (cinco nuevas sobre el atajo), 37 de preferencias
  (prueba nueva), 41 del diálogo y los nueve casos de `/comando agregar`.
- Aparte, con un arnés:
  - la confirmación en el modo interactivo;
  - el duplicado;
  - el fichero roto, que no se sobrescribe;
  - `/preferencia quitar` hasta dejar la lista vacía. La primera versión
    fallaba al quitar la última.

---

## 2026-11-15 — Las pruebas, dentro del repositorio

**Qué cambia.** Hay una carpeta `tests/` nueva. `tests\probar.ps1` pasa las
pruebas y sale con el número de las que fallan. Sin opciones son cuatro
pruebas sin modelo, de unos 20 segundos. `-Red` añade peticiones a internet y
`-Modelo` añade el diálogo y `/comando agregar` con el modelo de verdad. El
README lo explica en «Pruebas». `tools/build.ps1` también pone el BOM a los
`.ps1` de `tests/`.

**Por qué.** Las pruebas de los comandos guardados, de los datos del equipo y
del diálogo se escribieron mientras se hacían esas funciones, pero vivían en
una carpeta temporal de la sesión de trabajo y se iban a perder. Sin ellas,
un cambio en las reglas no se podía comprobar sin rehacerlas.

**Qué se tocó al pasarlas.**

- Cada prueba encuentra sola la raíz del repositorio y sus datos.
- Las tres que no lo hacían salen ahora con su número de fallos.
- En la salida, el usuario se llama «Usuario».
- Los ejemplos ya no llevan datos reales: la ruta de la clave SSH es
  `C:\Users\usuario\` y la frase de la memoria dice «me llamo Ana».
- La comprobación de `hostname` compara con `$env:COMPUTERNAME`, así que no
  deja el nombre del equipo en ningún fichero.
- `tests\agregar.ps1` se había quedado atrás. Cuando el diálogo se partió en
  piezas, `Add-AIComando` pasó a usar `Show-AIComandoRevision` y
  `Save-AIComandoNuevo`, y la prueba no las cargaba. Ahora las carga, y si
  falta una función lo dice en vez de romperse a mitad.

**Cómo se probó.**

- Sin modelo y con `-Red`: cero fallos en las cuatro pruebas. Son 239
  comprobaciones de comandos (235 sin `-Red`), 60 frases del equipo, los datos
  del equipo y 23 peticiones.
- Con `-Modelo` y Gemma 4 E4B: cero fallos en las cinco pruebas.
  - Las once escenas del diálogo dan 41 comprobaciones bien, en 130 s.
  - Los nueve casos de `/comando agregar` pasan en 29 s.

---

## 2026-11-15 — Gemma por defecto

**Commit:** `636d930`

**Qué cambia.** Sin `-Provider`, sin `AI_PROVIDER` y sin `settings.json`, `AI`
arranca con `gemma` (Gemma 4 E4B en el llama-server local de
`http://127.0.0.1:8080`). Antes arrancaba con `xai` (Grok).

**Por qué.** Lo pidió el dueño. Además `xai` sin `XAI_API_KEY` no arrancaba y
mandaba la conversación a la nube. `gemma` no pide clave y nada sale de la
laptop, salvo las búsquedas en internet cuando hacen falta.

**Qué no cambia.** El orden de precedencia sigue siendo `-Provider`,
`AI_PROVIDER`, `settings.json` y, si no hay nada, el de fábrica. Grok sigue
disponible con `-Provider grok`.

---

## 2026-11-15 — Guardar un comando conversando

**Commits:** `26f0b63` (el diálogo) y `d67fcd6` (la guía del modelo).

**Qué cambia.** Basta pedirlo en el chat («agrégame un comando para ver mi IP
pública») y se abre un diálogo de preguntas fijas:

1. Si no se da el comando, el chat pregunta qué dato se quiere y el modelo
   propone uno. Lo propuesto pasa por las mismas reglas que lo tecleado; si no
   las pasa, se le dice por qué y se le dan dos intentos más.
2. Se enseña el comando, el veredicto de las reglas, a qué servidor sale y la
   explicación del modelo, y se pregunta si vale o qué cambiarle.
3. Se piden el nombre y para qué sirve, con una sugerencia que se acepta con
   Enter.
4. Las preguntas se cierran con un resumen y **una** confirmación.
5. Se prueba el comando y se enseña el resultado. Solo se guarda si la prueba
   funciona y devuelve algo.

«cancelar» corta el diálogo en cualquier momento.

**Decisiones.**
- **Las preguntas son fijas**, no las redacta el modelo, para que el diálogo
  no dependa de que el modelo se acuerde de pedir confirmación.
- **Una prueba que no devuelve nada cuenta como fallo.** Antes se guardaba un
  comando que no servía para nada.
- **Lo abren las frases que empiezan por «agrega», «añade», «guarda» o
  «registra» y nombran un comando.** «Crea un comando de git para...» no lo
  abre, porque pide que se escriba uno, no que se guarde.
- **El nombre que propone el modelo se limpia** de verbos y relleno y se deja
  en dos palabras, porque es lo que dispara el atajo. Con `ip-publica-obtener`,
  «¿cuál es mi IP pública?» no lo habría disparado.
- **La guía del modelo pide el dato por su propiedad, no buscando un texto.**
  Para «cuánto lleva encendido el equipo», Gemma 4 E4B proponía
  `systeminfo | Select-String "Fecha de último arranque"`, que en un Windows
  en inglés no devuelve nada (3 de 3). La guía dice ahora que ese texto cambia
  con el idioma y trae ejemplos con `Get-CimInstance`. Con eso propone
  `Get-CimInstance Win32_OperatingSystem | Select-Object -ExpandProperty LastBootUpTime`
  (3 de 3).

**Cómo se probó.** Once conversaciones con el modelo de verdad y las
respuestas del usuario ya escritas: dato sin comando, cambios, comando y
nombre dados, petición dañina, comando dañino pegado, «no» final, cancelar a
mitad, prueba que falla, prueba vacía y nombre repetido. Además, 23 frases
para comprobar qué abre el diálogo y qué no. Todas terminaron como debían.
El dueño lo probó después tecleando en la consola y funcionó.

---

## 2026-11-15 — Comandos de solo lectura guardados

**Commit:** `a7b4b1b`

**El problema.** «¿Cuál es mi IP pública?» no tenía respuesta. No está en el
equipo: hay que preguntársela a un servidor de fuera (por ejemplo
`Invoke-RestMethod -Uri https://api.ipify.org`).

**Qué cambia.** El usuario guarda comandos de PowerShell de solo lectura
(`/comando agregar <nombre> <comando>`, y desde `26f0b63` también
conversando) y el modelo los pide por su nombre con la herramienta
`comando_guardado`.

**La decisión principal: las reglas deciden, el modelo solo explica.** El
dueño pidió que «el chat verifique» si un comando es peligroso. Se acordó que
el veredicto no lo dé el modelo, porque un modelo de 4B se puede equivocar o
dejarse convencer, sino unas reglas fijas en `lib/comandos.ps1`:

- **El texto se analiza con el analizador de PowerShell**
  (`Parser::ParseInput`). Tiene que ser una sola canalización con argumentos
  constantes, y la lista de nodos permitidos es cerrada: fuera variables,
  sustituciones, paréntesis, bloques, métodos, tipos, redirecciones,
  comentarios, `;`, `&` y `.`.
- **Cada cmdlet sale de una lista cerrada** (`$AI_CMD_CMDLETS`), con su nombre
  completo y desde un módulo de la carpeta de Windows. Los programas
  (`$AI_CMD_EXES`) tienen que estar en System32, firmados por Microsoft y con
  formas de argumentos permitidas.
- **Cada parámetro sale de la lista de su comando.** Las abreviaturas y los
  posicionales los resuelve `StaticParameterBinder` antes de comparar.
- **Lo que sale a internet:** https, dirección fija, servidor público, GET,
  sin redirecciones y solo como primer comando.
- **Fuera a propósito:** leer ficheros, el registro, el portapapeles y los
  sucesos, y `ForEach-Object` (llamaría a métodos).

**El texto no se ejecuta nunca.** De la validación sale un plan, y lo que se
ejecuta es el plan, pieza a pieza (`AddCommand` / `AddParameter`), en un
espacio de ejecución aparte, con plazo de 15 s y un tope de 4.000 caracteres
de salida. Cada ejecución vuelve a pasar las reglas, así que un
`comandos.json` cambiado a mano no cuela nada. Al arrancar, los comandos se
cargan sin validar (costaba 0,8 s); se validan al usarlos.

**Otros detalles.**
- Tras la salida de un comando guardado no se ofrecen más herramientas en ese
  turno.
- El atajo se dispara cuando todas las palabras del nombre aparecen en la
  pregunta, en cualquier orden.
- La salida va al modelo con la indicación de no añadirle unidades: con los
  segundos de procesador, el modelo les ponía «%».

**Cómo se probó.** 158 comandos contra las reglas (29 pasan y 129 se
rechazan; 239 comprobaciones contando la red), la ejecución, el guardado y un
`comandos.json` manipulado. En vivo, con Gemma 4 E4B, Gemma 3 4B y Qwen3 8B.

**Para ampliar lo permitido** se añaden entradas a `$AI_CMD_CMDLETS` o a
`$AI_CMD_EXES`. Nada más.

---

## 2026-11-15 — Lo que el equipo ya sabe

**Commit:** `8aa6224`

**El problema.** El dueño preguntó en la terminal por su IP y el modelo le
contestó que no podía saberla. La misma función ya existía en la interfaz web
de Gemma Portable, pero **las dos aplicaciones tienen código separado**: lo
hecho en una no llega a la otra.

**Qué cambia.** `lib/equipo.ps1`, con tres piezas:

1. **El reloj** va en la instrucción de sistema de cada petición: hora, fecha
   y zona horaria del equipo.
2. **El atajo:** si la pregunta pide a las claras un dato de este equipo, se
   lee antes de preguntar al modelo y viaja pegado a la pregunta, solo en esa
   petición.
3. **La herramienta `datos_equipo`**, para lo que el atajo no reconoce.

Son ocho lecturas fijas y de solo lectura: batería, red, equipo, sistema,
procesador, memoria, disco y gráfica. Del modelo llega el nombre de una
lectura, nunca una orden, y ninguna lectura sale a internet. Lo que Windows
no da se dice que no se pudo leer.

**Errores encontrados y corregidos.**
- **El atajo dio un dato falso.** «¿Qué procesador trae la Lenovo Legion 5?»
  se contestó con el procesador de esta laptop. Ahora el atajo exige el tema
  **y** una marca de «este equipo» («mi», «tengo», «esta laptop»), y se
  anula si el mensaje nombra otro aparato, una marca, a otra persona o una
  computadora cualquiera, o si pide una explicación, un cómo se hace, código o
  una compra.
- **Con la herramienta a la vista, E4B dejó de buscar** «¿cuánta batería
  tiene el iPhone 15?» (3 de 3). Si se nombra otro aparato no se lee nada ni
  se ofrece la herramienta.
- **E4B volvía a pedir la herramienta** después del atajo. Ya no se le
  ofrece si el atajo ya leyó.
- **El modelo repetía la nota del reloj** («No hace falta internet.»). Se
  reescribió la nota.
- **La IP pública:** la línea dice que no está en el equipo, porque la
  asigna el proveedor de internet, y que la de arriba es la local.

**Gemma 3 4B se queda sin herramientas** (`Tools = $false` en
`lib/providers.ps1`). No sabe pedirlas: con `buscar_web` a la vista no
buscaba y contestaba «Según búsqueda web, el dólar está a 37 córdobas» sin
haber buscado (3 de 3), y con `datos_equipo` inventaba una IP y un porcentaje
de batería. Sin herramientas dice que no puede buscar, y `/buscar` y el atajo
le siguen sirviendo.

**Cómo se probó.** En vivo, con Gemma 4 E4B (34 preguntas, con y sin
internet), Gemma 3 4B (18) y Qwen3 8B (3). Además, 60 frases para el
reconocimiento del atajo.

---

## 2026-11-14 — Búsqueda en internet

**Commit:** `5ceef78`

El modelo puede llamar a `buscar_web` (DuckDuckGo HTML y las dos primeras
páginas legibles), pero solo si en ese momento hay salida a internet. Si no
la hay, contesta sin buscar y lo avisa. Las fuentes se enseñan al final.
Nuevos: `/buscar`, `/web on|off`, `-NoWeb`, `"web": false` y la línea
Internet en `-Check`.

---

## 2026-11-14 — `gemma` pasa a ser Gemma 4 E4B

**Commit:** `3f6ca2b`

La evaluación de Gemma Portable comparó los modelos sobre 181 preguntas con
respuesta libre. Gemma 4 E4B acertó el 96,7 % con 1 dato falso, y Gemma 3 4B
el 63,5 % con 57, a cambio de unos 7,6 s por turno en vez de 4–5. El
proveedor `gemma` pide desde entonces `gemma-4-e4b` (alias `gemma4`, `e4b`,
`llama`, `llamacpp`), y Gemma 3 4B queda como la entrada `gemma3`.

---

## 2026-10-08 — Modelos locales sobre llama-server

**Commit:** `d496be4`

Entradas `gemma` y `qwen` contra un mismo llama-server en modo router
(`127.0.0.1:8080`), con plazo de espera por proveedor (`Timeout`) y un texto
de ayuda cuando el servidor está parado (`Hint`). Un flujo que se corta sin
terminar es un error, no una respuesta válida. El `model` de `settings.json`
solo se aplica a su proveedor: `grok-4.3` no existe en un servidor local.

---

## 2026-09-03 — PRC AI 2.0

**Commits:** `72d4517`, `3da8c4b` y `373b2fc`

Reescritura completa sobre PowerShell 5.1, con un núcleo HTTP propio y
streaming SSE, una tabla de proveedores (OpenAI, xAI, Ollama), README, claves
en `HKCU\Environment` con `Set-AIKey` y licencia MIT.

---

## Reglas de trabajo que salieron de todo esto

- **Ningún dato falso.** Ante la duda, el programa dice que no lo sabe o que
  no lo pudo leer. Un atajo que pega datos a la pregunta tiene que exigir una
  marca de «este equipo».
- **Lo que decide la seguridad es código fijo, no el modelo.** El modelo
  explica y propone; las reglas aceptan o rechazan.
- **Cada `.ps1` necesita BOM.** Después de editar hay que pasar
  `tools/build.ps1`. Los comentarios y las expresiones regulares van en ASCII;
  las frases para el usuario pueden llevar acentos en minúscula.
- **Las dos aplicaciones (la web y esta terminal) no comparten código.** Una
  función nueva de cara al usuario hay que pensarla para las dos.
- **Para probar el modo una-respuesta desde Bash** hay que pasar `</dev/null`;
  si no, se queda esperando la entrada estándar.

## Lo que sigue sin probar

- OpenAI, xAI y Ollama con las herramientas nuevas (búsqueda, datos del
  equipo y comandos guardados).
- PowerShell fuera de Windows.
