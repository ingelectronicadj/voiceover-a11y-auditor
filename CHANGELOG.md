# Changelog - VoiceOver Audit

Todas las mejoras relevantes de la herramienta de auditoría lineal de accesibilidad con iOS VoiceOver y Xcode se registran en este archivo siguiendo [Keep a Changelog](https://keepachangelog.com/es-ES/1.0.0/) y [Semantic Versioning](https://semver.org/lang/es/).

## [0.13.3] - 2026-12-11

### Corregido
- **Recorte exacto de la franja inferior del Panel de subtitulos real de iOS 26 (`0..6.8%`) y preservacion de `live_walk.mp4` en `--rebuild` (`vo_usb_capture.swift`, `vo_audit/vision.py`, `vo_audit/report.py`)**:
  - Acota el recorte OCR en iPhone fisico estrictamente al `6.8%` inferior (`y >= 0.932`), eliminando por completo la contaminacion de tarjetas blancas situadas justo encima de la barra negra de VoiceOver (`Buy cryptocurrencies, Button`, `seleccionado, My wallet, Tab`).

## [0.13.2] - 2026-12-11

### Añadido
- **Grabacion de audio digital AAC de la voz real de iOS VoiceOver en `vo_usb_capture watch` (`vo_usb_capture.swift`)**:
  - Aprovecha el stream `.muxed` USB del iPhone fisico (`AVCaptureAudioDataOutput` + `AVAssetWriterInput` AAC 48 kHz estereo) para que `video/live_walk.mp4` en modo `--real-device --manual` incluya tanto la pantalla Retina `1170x2532` como el audio digital limpio de la voz real de VoiceOver.

## [0.13.1] - 2026-12-11

### Añadido
- **Barrido 100% automatico sin manos en iPhone fisico por USB (`vo_bridge.swift`, `voiceover_audit.py`, `vo_audit/rules.py`)**:
  - `PersistentUSBScreenGrabber`: mantiene una unica `AVCaptureSession` persistente en memoria durante todo el barrido sobre iPhone fisico (`~0.02 s` por captura Retina `1170x2532` sin interrumpir ni reiniciar el cursor DTX), habilita `setAutoDrillIntoElements: true` + `allowMovingToContainers: true` + `setTargetPid: frontPid` para entrar automaticamente a cualquier `WKWebView`, limpia a nivel de pixel cualquier tinte verde menta del Inspector y dibuja el cursor fino negro/blanco y el panel inferior de VoiceOver (dejando `--manual` disponible cuando se desee deslizar con el dedo).
  - Refina `VO-FOCUS-001` exigiendo solape vertical real (`v_overlap >= 12`) para no marcar falsos positivos entre un enlace `"View all"` a la derecha de una cabecera de seccion y el `H3` de la tarjeta inferior.

## [0.13.0] - 2026-12-11

### Cambiado
- **`--real-device` usa ahora 100% VoiceOver nativo real del iPhone sin Inspector verde de Xcode (`vo_usb_capture.swift`, `vo_audit/ios_client.py`, `voiceover_audit.py`)**:
  - Elimina por completo el uso de `XDMDeviceEmbedded` (que pintaba el contorno verde del Accessibility Inspector de Xcode en la pantalla del iPhone) durante `--real-device`.
  - Nuevo comando `vo_usb_capture watch`: abre una unica `AVCaptureSession` continua por USB que graba simultaneamente en tiempo real el video H.264 `1170x2532` nativo del iPhone (`video/live_walk.mp4`, incluyendo el cursor negro/blanco real y el Panel de subtitulos real de iOS VoiceOver) y detecta en memoria (`Vision.framework`) cada cambio del Panel de subtitulos para extraer automaticamente cada `step_NNN.png` y ejecutar las 16 reglas WCAG 2.2 (`VO-*`).

## [0.12.4] - 2026-12-11

### Corregido
- **Activacion de navegacion multi-paso en `XDMDeviceEmbedded` para iPhone fisico (`vo_bridge.swift`)**:
  - Invoca `didGetTargeted` al conectar y configura `setInspectorMonitoredEventType: 2` en `setInspectorOverlay`, habilitando el recorrido lineal completo con `inspectorMoveInDirection` sobre aplicaciones abiertas en el iPhone fisico por USB.

## [0.12.3] - 2026-12-11

### Corregido
- **Enlace `XDMDevice` y captura Retina sin contencion de camara USB en iPhone fisico (`vo_bridge.swift`, `vo_usb_capture.swift`, `voiceover_audit.py`)**:
  - En iOS 17+/26+, `XDMDevice` expone el `CoreDevice Identifier` en lugar del `UDID` de hardware; `connectSimulatorDevice(..., isPhysical: true)` resuelve automaticamente el `XDMDevice` fisico conectado excluyendo simuladores y el host local.
  - Evita abrir dos `AVCaptureSession` simultaneas sobre el feed de video USB del iPhone durante `--real-device --record`, capturando cada fotograma Retina (`1170x2532`) limpio por paso con el cursor y subtitulo de VoiceOver y sintetizando `video/live_walk.mp4`.

## [0.12.2] - 2026-12-11

### Añadido
- **Modo interactivo `--manual` sobre iPhone fisico por USB sin requerir Modo Desarrollador (`vo_usb_capture.swift`, `vo_audit/vision.py`, `vo_audit/ios_client.py`, `voiceover_audit.py`)**:
  - Permite recorrer cualquier pantalla deslizando con el dedo y VoiceOver nativo real en el iPhone (con *Panel de subtitulos* activo), grabando video H.264 `1170x2532` en vivo por USB (`vo_usb_capture record`), extrayendo cada locucion real del panel inferior por OCR (`Vision.framework`) y generando `report.html`, `findings.json` y clips MP4 sin reiniciar el telefono ni habilitar `DeveloperDiskImage`.
  - Corrige `findIOSCaptureDevices` en `vo_usb_capture.swift` (`mediaType: nil` + solicitud de permiso `AVCaptureDevice.requestAccess(for: .video)`).

## [0.12.1] - 2026-12-11

### Mejorado
- **Instalacion e inventario de apps en iPhone fisico sin requerir Modo Desarrollador (`vo_audit/ios_client.py`)**:
  - Incorpora fallback directo sobre `MobileDevice.framework` (`AMDeviceLookupApplications`, `AMDeviceSecureTransferPath` y `AMDeviceSecureInstallApplication`) y auto-emparejamiento (`devicectl manage pair`), permitiendo listar e instalar paquetes `.ipa` corporativos por USB incluso cuando el `DeveloperDiskImage` de Xcode no esta montado, además de corregir la deteccion de dispositivos fisicos cuando `reality` viene vacio en `devicectl`.

## [0.12.0] - 2026-12-11

### Añadido
- **Soporte nativo completo para iPhones fisicos reales por USB/Wi-Fi (`vo_usb_capture.swift`, `vo_bridge.swift`, `vo_audit/ios_client.py`, `vo_audit/doctor.py`, `voiceover_audit.py`)**:
  - Nuevos flags `--real-device` y `--list-devices`: descubre iPhones fisicos emparejados/conectados mediante `xcrun devicectl list devices --json-output`, instala `.ipa` firmados directamente en el dispositivo fisico (`xcrun devicectl device install app`) sin alterar Mach-O ni firmas, y lanza procesos con `xcrun devicectl device process launch`.
  - Nuevo binario nativo `vo_usb_capture.swift` basado en `CoreMediaIO` (`kCMIOHardwarePropertyAllowScreenCaptureDevices`) + `AVFoundation` para capturar pantallas `.png` y grabar video H.264 `.mp4` en tiempo real directamente desde el iPhone fisico conectado por USB (conservando el cursor y el panel de subtitulos nativos de iOS VoiceOver).
  - Enlace `XDMDeviceManager` + Safari Remote Web Inspector (`RWIManager`) compatible tanto con objetivos fisicos (`!isSimulator`) como con Xcode Simulator.

### Mejorado
- **Contorno de foco mas fino y fiel a iOS VoiceOver estandar (`vo_bridge.swift`)**:
  - Reduce el grosor del anillo negro (`lineWidth` de `9.0` a `4.5` px ~ `1.5 pt` a `@3x`) y de los ribetes blancos (`2.0` / `1.5` px), igualando la proporcion visual del cursor estandar de iOS VoiceOver.

## [0.11.1] - 2026-12-11

### Corregido
- **Cursor visual y panel de subtitulos fieles a iOS VoiceOver real (`vo_bridge.swift`, `vo_audit/video.py`, `voiceover_audit.py`)**:
  - Elimina el relleno verde menta del `Accessibility Inspector` de Xcode en las capturas y videos finales (usandolo unicamente en un buffer temporal para extraer la geometria `box`) y renderiza sobre el fotograma limpio el **cursor autentico de iOS VoiceOver** (doble anillo redondeado negro intenso con ribete blanco exterior/interior de alto contraste y centro 100% transparente) junto al **panel de subtitulos inferior oscuro translucido** de iOS VoiceOver.
  - `--record` sintetiza `video/live_walk.mp4` directamente a partir de los fotogramas con el cursor y subtitulo estilo iOS VoiceOver, y `--test-modals` omite botones deshabilitados (`Not Enabled` / `Desactivado`).

## [0.11.0] - 2026-12-11

### Corregido
- **Calibracion de fidelidad de Xcode iOS Simulator frente a VoiceOver real en dispositivo fisico (`vo_bridge.swift`, `vo_audit/ios_client.py`)**:
  - **Sincronizacion de foco WebKit previa a `AXPress` (`syncWebKitFocusBeforeActivate`)**: en un iPhone fisico con `VoiceOverTouch`, activar un `<button>` o control interactivo dentro de `WKWebView` sincroniza primero el foco sobre ese elemento antes del clic, mientras que el `Accessibility Inspector` del Simulador invocaba `AXAction-2010` dejando `document.activeElement` en `BODY` (generando falsos positivos de perdida de retorno de foco al cerrar modales/drawers montados). Ahora `activateFocusedElement` y `--test-modals` enfocan previamente el control objetivo en `WKWebView` igualando el ciclo de foco de un iPhone fisico.
  - **Traduccion de `AXValue` booleano `0/1` en radios/toggles (`fetchFocusDetails`)**: convierte las tuplas crudas de `UIAccessibility` del Inspector (`", 0, Toggle"` / `", 0, Activar/desactivar"`) a la locucion equivalente de iOS VoiceOver (`"unchecked, radio button"` / `"no seleccionado, boton de opcion"` y `"checked"` / `"seleccionado"`), evitando falsos positivos sobre controles `<input type="radio">` nativos.
  - **Identificacion explicita del entorno en reportes (`preflight_check`)**: rotula siempre el dispositivo con `(Xcode Simulator)` en la cabecera y metadatos cuando la corrida proviene del Simulador de Xcode.

## [0.10.0] - 2026-12-09

### Añadido
- **Sincronizacion directa de bundles hibridos locales (`--sync-bundle-dir` en `voiceover_audit.py` y `vo_audit/ios_client.py`)**:
  - Permite inyectar una carpeta local de bundle hibrido fresco dentro del contenedor `.app` del simulador iOS (por ejemplo `GSCryptoHost.app/crypto`), re-firmar ad-hoc (`codesign --force --sign -`) y relanzar la app automaticamente antes del barrido VoiceOver para garantizar paridad exacta de version frente a QA/Android.
- **Resolucion DNS sobre VPN corporativa (`vo_audit/doctor.py`, `vo_audit/sso.py`)**:
  - Cuando `socket.getaddrinfo` de macOS no propaga el resolver interno en dominios corporativos (`.hrz.corp`, `.ok-cloud.net`), resuelve via `dig` contra el DNS corporativo y ejecuta `curl --resolve` tanto en `--doctor` como en `sso.py`.
- **Unificacion de CLI (`voiceover_audit.py`, `vo_web.py`)**: alias corto `-c` para `--config` y soporte de multiples vistas en una misma ejecucion (`--view v1,v2` o `--view v1 --view v2`).
- **Ampliacion de autodeteccion de selectores/modales en `vo_bridge.swift`**: incluye selectores en espanol (`elegir criptomoneda`) durante la navegacion automatica de modales.

### Corregido
- **Eliminacion de falsos positivos en `VO-MERGE-001`, `VO-TARGET-001` y `VO-NAME-001` (`vo_audit/rules.py`, `vo_audit/rwi.py`, `vo_audit/report.py`)**:
  - `VO-MERGE-001`: excluye parrafos y avisos legales estaticos (`Texto estatico` / `Static Text` sin trait interactivo ni multiples importes fusionados) mediante `is_prose_context`.
  - `VO-TARGET-001`: alinea el umbral normativo de WCAG 2.2 AA (2.5.8) a `< 24x24 CSS px` (`23.5 px`), respeta enlaces inline dentro de prosa y excluye el boton nativo `Back` de la barra superior del contenedor host.
  - `VO-NAME-001` (`nestedSpanAria`): descarta `span[aria-label]` internos redundantes cuando el enlace o boton ya posee nombre accesible completo por texto propio o `aria-labelledby`, evitando imputaciones espurias al ultimo paso.

## [0.9.0] - 2026-11-19

### Añadido
- **Veredicto estructurado `findings.json` y limpieza automática de artefactos (`vo_audit/report.py`, `voiceover_audit.py`, `vo_web.py`)**:
  - Cada corrida y `--rebuild` generan `findings.json` junto a `steps.json` y `report.html` (incluido en `--pack`) con `verdict` (`OK`/`KO` sobre hallazgos nuevos bloqueantes), `strict_verdict`, `raw_verdict`, `active_rules` (`unmapped_steps` frente a `mapped_jira_keys`) y `jira_regression`.
  - Limpieza automática de `img/*.png` y `video/*.mp4` residuales antes de cada ejecución y al regenerar clips de reglas.
- **Sonda declarativa `focus_restore_probe` en macOS Web CDP e iOS RWI (`vo_audit/web_client.py`, `vo_audit/rwi.py`, `vo_audit/report.py`)**:
  - Valida la restauración del foco (WCAG 2.4.3, `VO-FOCUS-001`) al abrir y cerrar modales/drawers (`open_text`/`open_selector` -> `close_text`/`close_selector`/`Escape`), generando capturas con anillo visual de foco, clip `.mp4` automático y tarjeta en `sec-probes`.
- **Paridad de `otp_web`, `disable_web_security` y log de `eval` en `vo_audit/web_client.py`** con `nvda_audit`, permitiendo reutilizar los mismos perfiles multi-paso en `vo_web.py`.
- **Ampliación de heurísticas en `vo_audit/rules.py`**: detección bidireccional de paradas duplicadas en `checkbox`/`switch` y etiquetas de acción en español filtradas en vistas `en-*`.

### Corregido
- **Propagación de `dom_snapshot["probes"]` a `build_report` en `voiceover_audit.py`** para que las sondas RWI de iOS (`loading_probe`, `probe_control`, `focus_restore_probe`) se rendericen y evalúen en `report.html` y `findings.json`.
- **Resolución del diálogo activo real (`findActiveDialog`) y reintento activo (`retry_sec`) en `click_text` / `click_selector` (`vo_audit/web_client.py`, `vo_audit/rwi.py`)**: ignora popovers vacíos, subárboles `aria-hidden`/`inert` y paneles `DevTools`.

## [0.8.0] - 2026-11-17

### Añadido
- **Evidencias cortas en video `.mp4` listas para Jira (`vo_video_avf.swift`, `vo_audit/video.py`, `vo_audit/report.py`)**:
  - Por cada regla `VO-*` con hallazgos (y sondas dinamicas con capturas), genera automaticamente un clip H.264 `.mp4` corto (4 a 11 s) en `video/<rule_id>_steps_<A>_<B>.mp4` usando `AVAssetWriter` nativo de macOS sin requerir `ffmpeg` externo, incrustado en cada tarjeta ejecutiva de `report.html` tanto en `voiceover_audit.py` (iOS) como en `vo_web.py` (macOS Web), desactivable con `--no-clips`.
  - Nueva opcion `--record` en iOS Simulator (`vo_audit/ios_client.py`): graba video en vivo con `xcrun simctl io <udid> recordVideo --codec=h264` durante el barrido y guarda `video/live_walk.mp4` (incluido automaticamente en `--pack`).
  - Nuevo modo `--diff BEFORE_DIR AFTER_DIR`: compara dos corridas VoiceOver (reglas resueltas, persistentes y nuevas) y genera `diff_report.html` junto con el clip comparativo lado a lado `video/before_after_comparison.mp4`.
- **Boton "Copiar borrador Jira (6 secciones)" en cada hallazgo de `report.html` (`vo_audit/report.py`)**: genera al portapapeles el texto estructurado con las 6 secciones corporativas (`Description` con snippet DOM limpio, `Current result`, `Expected result`, `How to reproduce`, `Impact` y `WCAG criteria applicable`).
- **Nuevas detecciones A11Y en WebView y secuencia bilingue (`vo_audit/rwi.py`, `vo_audit/rules.py`, `vo_audit/report.py`)**:
  - Deteccion de regiones con scroll `role="region" tabindex="0"` sin `aria-label` ni `aria-labelledby`, dialogos `role="dialog"` con `aria-labelledby` roto o dentro de subarbol `inert`/`aria-hidden`, contenedores `#selectorRowNContent` / `#selectorCardContentNContent` sin `aria-hidden="true"` y deteccion bilingue de paradas duplicadas/triplicadas en pildoras y tarjetas selectoras.

## [0.7.5] - 2026-11-16

### Corregido
- **Eliminación de falso positivo de traits `Tab` y `Text field` en el simulador de Xcode (`vo_audit/report.py`)**: el `AccessibilityAuditDeviceManager` del *Accessibility Inspector* de Xcode Simulator omite los sufijos `Tab` y `Text field` en `spokenDescription` dentro de `WKWebView`, mientras que VoiceOver real en dispositivo físico iOS sí los anuncia cuando el DOM expone `<button role="tab">` o `<input>` nativo.

## [0.7.4] - 2026-11-10

### Corregido
- **Exclusión de descendientes `aria-hidden="true"` al calcular el nombre accesible en `DOM_EXTRACT_JS` (`vo_audit/rwi.py`) y refinamiento de `VO-CURR-001` (`vo_audit/rules.py`)**: cumple W3C ACCNAME 1.2 ignorando nodos hijos con `aria-hidden="true"` y no reporta `$` ambiguo cuando la etiqueta ya incluye `"pesos"` o `"dólares"`.

## [0.7.3] - 2026-11-06

### Añadido
- **`network_overrides` con `mock_delay_ms` en iOS RWI y macOS Web (`vo_audit/rwi.py`, `vo_audit/web_client.py`, `voiceover_audit.py`)**:
  - Inyecta en `WKWebView` un interceptor de `window.fetch` a partir de `cfg["network_overrides"]` y aplica `mock_delay_ms` (`3200 ms` por defecto) mientras `loading_probe` está activo, permitiendo auditar skeletons de pasos intermedios (ej. Step 2 Order Simulation) tanto en iOS como en macOS Web.
- **Selección del buffer `[aria-live]` no vacío, `clip-path: none !important`, restauración de `data-orig-style` al finalizar `loading_probe` y resolución de `<label for="...">` en inputs** (`vo_audit/rwi.py`, `vo_audit/web_client.py`).

## [0.7.2] - 2026-11-04

### Añadido
- **Barrido VoiceOver macOS 100% autónomo vía Chrome CDP sin permisos TCC de administrador (`vo_audit/web_client.py`, `vo_web.py`, `vo_audit/doctor.py`)**:
  - Cuando el Mac corporativo bloquea la concesión de permisos TCC (`Accesibilidad` y `Grabación de Pantalla`), `vo_web.py` ejecuta automáticamente el barrido lineal (`COLLECT_VO_ITEMS_JS`) dentro de Chrome vía CDP con la sintaxis real de VoiceOver macOS (`heading level N, ...`, `..., pop up button`, `..., dimmed, button`, `..., selected, radio button, M of N`, `status`), renderizando el anillo de foco blanco/negro de VoiceOver (`__vo_focus_ring__`) y el panel de caption (`__vo_caption_panel__`) y capturando cada parada con `page.screenshot()` sin requerir permisos de administrador del sistema.

## [0.7.1] - 2026-11-04

### Añadido
- **Integración completa de DOM, `probes` y `--doctor` en `vo_web.py` (`vo_audit/web_client.py`, `vo_audit/report.py`, `vo_audit/doctor.py`)**:
  - `vo_audit/web_client.py` evalúa `DOM_EXTRACT_JS` tras los `cdp_steps` y verifica `spaFocusIssue` (WCAG 2.4.3), habilitando en `vo_web.py` la correlación de pasos con el DOM (`match_dom_element`), el mapa de encabezados (`sec-headings`), la tabla de elementos omitidos (`VO-UNREACH-001`) y la auditoría de diccionario `IndexedDB` (`sec-i18n`).
  - `vo_audit/report.py` renderiza la sección `sec-probes` con capturas, anuncios DOM con codepoints y la tabla de **captions reales verbalizados por VoiceOver macOS** (`vo_captions` / `vo_spoken`), e inyecta automáticamente hallazgos `VO-STATUS-001` (WCAG 4.1.3) y `VO-NAME-001` (WCAG 4.1.2) cuando una sonda detecta un defecto.
  - `vo_web.py --doctor` verifica macOS, Python, permisos TCC (`Accesibilidad` y `Grabación de Pantalla`), Node.js, `puppeteer`, Chrome y conectividad de red.
- **Paridad de `cdp_steps` / `rwi_steps` en iOS (`vo_audit/rwi.py`)**: añade soporte de `spa_path`, `click_selector`, `type_selector`, `wait_for_text`, `wait_for_selector`, `wait_for_skeleton`, `loading_probe`, `probe_control` y resolución `<label>` -> `[role="combobox"]` via `htmlFor`/`aria-labelledby`.
- **Reintentos con backoff en SSO (`vo_audit/sso.py`)**: `_post()` reintenta hasta 2 veces con espera progresiva (3s/6s) ante microcortes de VPN.
- **Soporte de `macOS VoiceOver` en `--compare` (`vo_audit/compare.py`)** y copia de todas las imágenes `.png` de `img/` al empaquetar con `--pack` (`vo_audit/report.py`).

## [0.7.0] - 2026-11-04

### Añadido
- **Modo Web para macOS: `vo_web.py` + `vo_audit/web_client.py` + `vo_audit/vo_mac.py` (ver `docs/vo-web-macos.md`)**:
  - Auditoria lineal de accesibilidad Web con **VoiceOver de macOS + Google Chrome** (equivalente a `nvda_audit` para NVDA): Chrome visible via CDP (puppeteer), login con reintento ante pantallas de error del servicio (`auth.login_retry`), navegacion declarativa `cdp_steps` (`spa_path`, `click_text`, `click_selector`, `type_selector`, `eval`, `goto_url`, `wait_for_text`, `wait_for_selector`, `wait_for_skeleton`) y sondeo del panel de caption de VoiceOver durante la carga (anuncios de live regions).
  - Barrido lineal con el cursor real de VoiceOver (`VO+flecha` via System Events), caption del panel leido por AX UI scripting (sin OCR) y captura de ventana con `screencapture` (incluye el recuadro de foco del SO).
  - Sondas dinamicas heredadas: `loading_probe` (red emulada + registro de anuncios con codepoints + capturas skeleton/announcer) y `probe_control` (expansion de combobox/pickers + dump ARIA, con resolucion de combobox etiquetados via `htmlFor`/`aria-labelledby`).
  - VoiceOver se activa solo (`open VoiceOver.app`) y se restaura su estado al final (`--keep-vo` lo conserva); `--no-sweep` ejecuta solo navegacion + sondas DOM.
  - Preflight de permisos TCC (`tcc_preflight`): detecta falta de Accesibilidad y Grabacion de Pantalla con instrucciones antes de tocar VoiceOver.
  - Salida: `steps.json` + `announcements.json` (anuncios VO + probes) + `report.html` (mismo generador que iOS).
- **`demo/loading_page.html`**: pagina local que simula un LiveAnnouncer (`role="status"` con `Loading ...` -> reset `U+200B`) y un skeleton temporizado, para validar el pipeline sin backend (`?announce=0` desactiva el anuncio como caso negativo).

## [0.6.0] - 2026-11-03

### Añadido
- **`--doctor` y diagnóstico de red accionable (`vo_audit/doctor.py`, `voiceover_audit.py`, `vo_audit/sso.py`)**:
  - `--doctor` verifica el entorno completo: macOS, Python >= 3.9, `swiftc` (Xcode CLT), binarios `vo_bridge`/`vo_ocr` compilados o compilables, `xcrun simctl`, simulador booteado, app instalada (`get_app_container`) y conectividad TCP a `login_url`/`sso_url`/`hybrid_cdn_url`.
  - Cada fallo imprime la acción correctiva (p. ej. "requiere VPN corporativa activa" en dominios internos); sale con código distinto de 0 si hay fallos.
  - `--login` y `--refresh` ejecutan un preflight de red antes de arrancar el simulador y abortan con la causa probable en lugar de colgar en timeouts.
  - Errores de red traducidos a mensajes útiles en `refresh_session` (DNS -> VPN, timeout -> VPN, refused -> servicio caído, HTTP -> credenciales).

## [0.5.0] - 2026-10-29

### Añadido
- **Verificador y sincronizador automático de paquetes híbridos `--check-bundle` (`voiceover_audit.py`, `vo_audit/ios_client.py`)**:
  - Consulta el manifiesto remoto `versions.json` (`hybrid_cdn_url`) y actualiza automáticamente `Documents/hybrid/packages/<feature>/<version>/` en el simulador iOS cuando se detecta una nueva versión publicada.
- **Extracción unificada de versión de bundle (`packages/<feature>/<version>`) y generador de plantilla de bug A11Y de 6 secciones (`vo_audit/rwi.py`, `vo_audit/report.py`)**.

## [0.4.1] - 2026-10-28

### Añadido
- **Detección de `<input>` huérfanos que exponen únicamente su `placeholder` (`inputPlaceholderOnly` - WCAG 1.3.1 / 3.3.2)**.
- **Detección de selectores `role="combobox"` cuyo `aria-labelledby` omite el valor seleccionado (`comboboxMissingValue` - WCAG 4.1.2)**.
- **Detección de ilustraciones decorativas con `alt` genérico y `aria-hidden="false"` en banners informativos o de error (WCAG 1.1.1)**.

## [0.4.0] - 2026-10-28

### Añadido
- **Reglas W3C ACCNAME 1.2 para `aria-label` anidado en `<span>` sin `role` y detección de sufijos duplicados (`vo_audit/rwi.py`, `vo_audit/rules.py`, `vo_audit/report.py`)**:
  - Detecta controles `<button>` / `<a>` sin nombre accesible cuyo `aria-label` fue colocado en un `<span>` o `<div>` hijo sin `role`.
  - Detecta etiquetas `aria-label` que repiten al final un importe o unidad ya anunciado al inicio de la etiqueta.
- **Clasificador agnóstico de capa de origen en snippets DOM (`vo_audit/rwi.py`)**:
  - Distingue automáticamente entre `Origen: Diccionario i18n`, `Origen: Componente de Librería UI (Design System)` y `Origen: Código Front-End de la Vista`.
- **Comparador Tripartito Multiplataforma (`vo_audit/compare.py`)**:
  - Soporta comparar 2 o 3 plataformas simultáneamente (`Web Desktop NVDA` vs `Android TalkBack` vs `iOS VoiceOver`).

## [0.3.0] - 2026-10-27

### Añadido
- **Comparador multiplataforma iOS VoiceOver vs Android TalkBack (`--compare`, `vo_audit/compare.py`)**:
  - Genera reportes HTML lado a lado (`comparison_ios_vs_android.html` y `comparison_index.html`) cruzando cada paso y selector DOM entre `WKWebView` (WebKit) y `Android WebView` (Chromium).
  - Clasifica automáticamente diferencias exclusivas de iOS (fragmentación 5x de enlaces compuestos `<a>`, pérdida de traits interactivos `Tab`/`Button`/`Text Field`, exposición de valor crudo `0, Toggle`), diferencias exclusivas de Android (`Unlabelled. Image`, nodo vacío `status`, truncamiento de tickers) y defectos compartidos.
- **Detección de pérdida de traits interactivos en WebKit (`vo_audit/report.py`, `vo_audit/rwi.py`)**:
  - Cruza cada paso de VoiceOver con su nodo en `dom_snapshot` (por texto y por geometría `getBoundingClientRect`): si el elemento DOM es `<button>`, `<input>` o tiene `role="tab"`, pero VoiceOver no verbaliza ningún trait interactivo (`Button`, `Tab`, `Text Field`, `Toggle`), registra automáticamente un hallazgo `VO-NAME-001` (WCAG 4.1.2).
- **Auto-recuperación pre-barrido ante estados de error o skeletons transitorios (`vo_audit/rwi.py`)**:
  - Antes de iniciar el recorrido de VoiceOver, verifica si el `WKWebView` cayó en una pantalla de error (`Retry`) o sigue en carga inicial y reintenta automáticamente en la misma sesión `RWIChannel`.
- **Preflight e instalación automática en matrices multi-dispositivo (`vo_audit/ios_client.py`)**:
  - Verifica que la aplicación bajo prueba esté instalada en todos los simuladores de `--devices` / `device_matrix`, clonando automáticamente el paquete `.app` desde el simulador principal si falta en alguno de los simuladores secundarios.

## [0.2.0] - 2026-10-26

### Añadido
- **Resolución asíncrona de promesas en Safari Remote Web Inspector (`vo_bridge.swift`, `vo_audit/rwi.py`)**:
  - Soporte completo para evaluación de funciones `async` e inspección de `IndexedDB` en `WebInspector.framework` mediante resolución por canal `RWIChannel` unificado (`_build_steps_js` + `DOM_EXTRACT_JS` en una sola sesión).
  - Carga aislada de `WebInspector.framework` en modo `rwi-eval` para eliminar avisos de clases duplicadas y acelerar las consultas DOM.
- **Salto inteligente no destructivo en `WKWebView` para gráficas y listas extensas (`vo_bridge.swift`)**:
  - Mantiene visible en el árbol accesible el nodo actualmente enfocado (`.slice(5)` en puntos de gráficas SVG y `.slice(3)` en listas largas de enlaces repetidos), evitando que WebKit reinicie el foco de VoiceOver al inicio de la vista al ocultar los elementos restantes.
- **Nuevas heurísticas de accesibilidad para iOS VoiceOver y `WKWebView` (`vo_audit/rules.py`)**:
  - Detección de fragmentación de enlaces compuestos `<a>` en `WKWebView` (`VO-MERGE-001` - cuando una fila clicable se parte en 5 paradas `Link` separadas).
  - Detección de duplicación de paradas en píldoras interactivas que exponen el estado crudo `0, Toggle` (`VO-NAME-001`).
  - Detección de inversión geométrica del orden de foco horizontal (`VO-FOCUS-001` - cuando en una misma barra de acciones se enfoca primero el botón de la derecha y después el de la izquierda).
  - Detección de campos de texto nativos sin trait de edición (`VO-NAME-001`) y logotipos gráficos con trait `Header` (`VO-HEAD-002`).
- **Inspector de código `AXAudit iOS` en pasos nativos (`vo_audit/report.py`)**:
  - Renderiza el bloque `.dombox` con los atributos `UIAccessibility` (`accessibilityIdentifier`, `accessibilityLabel`, `accessibilityValue`, `accessibilityTraits`, `accessibilityHint`) y botón `Copiar AXNode` en vistas nativas `UIKit` / `SwiftUI`.

## [0.1.0] - 2026-10-26

### Añadido
- **Puente nativo Xcode para iOS VoiceOver (`vo_bridge.swift`, `vo_audit/ios_client.py`)**:
  - Conexión directa a simuladores iOS mediante `CoreSimulator.framework`, `AccessibilityAuditDeviceManager.framework` (`XDMDeviceManager`) y `AccessibilityAudit.framework` (`AXAuditInspectorFocus`).
  - Posicionamiento determinista en el primer elemento accesible (`dir=5`) y recorrido lineal paso a paso (`dir=4` / `dir=3`) capturando `captionText`, `spokenDescription`, `Label`, `Value`, `TraitsHumanReadable`, `Identifier`, `Hint`, `ElementClassName` y el recuadro verde de foco.
- **Adaptación e instalación automática de paquetes `.ipa` en iOS Simulator (`--ipa`)**:
  - Desempaquetado automático de archivos `.ipa` compilados para dispositivos físicos (`PLATFORM_IOS` arm64), conversión de cabeceras Mach-O `LC_BUILD_VERSION` a `IOSSIMULATOR` con `vtool`, eliminación de `embedded.mobileprovision`, re-firma ad-hoc (`codesign`) e instalación vía `xcrun simctl install`.
- **Soporte multi-dispositivo y multi-viewport (`--devices`)**:
  - Ejecución secuencial sobre múltiples modelos y versiones de iOS (por ejemplo `iPhone 18 Pro` con iOS 27.0 e `iPhone XR` con iOS 18.6) generando reportes comparativos enlazados desde una portada maestra `index.html`.
- **Inspector técnico de `WKWebView` vía Safari Remote Web Inspector (`vo_audit/rwi.py`, `vo_bridge.swift`)**:
  - Conexión nativa mediante `WebInspector.framework` (`RWIManager` + `RWIChannel` + `Target.sendMessageToTarget`) para evaluar `DOM_EXTRACT_JS` en `WKWebView`, extrayendo selectores DOM, atributos ARIA, puntos `<circle>` de gráficas SVG y diccionarios de internacionalización en `IndexedDB`.
- **Catálogo taxonómico completo WCAG 2.2 (86 criterios) y 16 reglas `VO-*` (`vo_audit/wcag_catalog.py`, `vo_audit/rules.py`, `vo_audit/report.py`)**:
  - Evaluación automática de `VO-I18N-001` a `VO-UNREACH-001` con opciones de remediación A / B para `UIKit`, `SwiftUI` y `WKWebView` / React.
