# CRESCE — estado de trabajo y siguiente paso

**Última actualización:** 05-12-2026. **El estado local, Git y producción deben verificarse antes de cada tarea.**

## Estado de activación de Compra Ágil (PR #4)
- PR #4 sigue en borrador, sin fusionar. El commit `2193a3a` añade una migración correctiva de mínimos privilegios; GitHub Actions PostgreSQL pasó y Vercel Preview quedó `READY`.
- Producción: aplicada `20261205014727_compra_agil_sync_recent_lane` y su corrección `20261205022248_restrict_compra_agil_sync_recent_state_privileges`. `compra-agil-sync` v17 (`verify_jwt=false`, autorización interna por UUID), `cresce-dashboard` v12 y `compra-agil-seguimiento` v10 desplegadas. Cron sigue desactivado; no existe esquema `cron`.
- Conteos sin cambios por el despliegue: 2.730 oportunidades, 16 checkpoints históricos y 2 prioritarios. Se crearon 2 checkpoints recientes vacíos; el carril nuevo aún no consultó la API. Los checkpoints anteriores permanecen con `strict_utc`.
- La copia validada de `%LOCALAPPDATA%\CRESCE\backups` es del 25-11-2026 y tiene 1.414 oportunidades: está íntegra, pero no es respaldo actualizado del conjunto actual. Antes de ejecutar sincronización con escrituras, generar un respaldo nuevo.
- No se ejecutó consulta reciente real: no había sesión de navegador autenticada disponible en esta ejecución. La interfaz del Preview requiere una prueba manual iniciando sesión; el botón inicial consulta una página de Araucanía.
- No hay cotización rentable verificable todavía: los 517 productos activos siguen pendientes, hay 0 precios confirmados y 0 stocks confirmados; la única oportunidad publicada con cierre futuro no tiene detalle cargado ni coincidencia de extintores en el catálogo.

## Cambios verificados y publicados
- `desarrollo-comercial` incorporó la Memoria Técnica (`AGENTS.md`, `docs/`) en `75198d4`.
- Corrección de navegación del Radar publicada en `0341b0f`: el usuario confirmó visualmente que conserva filtros, página y posición al abrir y cerrar oportunidades, y que abrir otra ficha funciona.
- Correcciones visuales específicas publicadas en `248049a`: se elimina la duplicación del código de oportunidad en la tabla (`app.js`) y se hace opaco el fondo de los encabezados sticky (`styles.css`). Se comprobó sintaxis JavaScript estática; el usuario confirmó visualmente que el código ya no aparece duplicado; los fondos opacos se comprobaron en código.
- Panel no bloqueante «Oportunidades para revisar» publicado en `40059ae`: clasifica señales por título general («varios», «diversos», «según anexo») y por cantidad global (GL) cuando ya se consultó el detalle. **Muestra solo registros de la página actual** y nunca elimina oportunidades. También actualiza etiquetas de cierre localmente cada minuto sin volver a consultar la API.
- Ajuste de navegación entre módulos publicado en `205991c`: invalida cachés ligados al DOM al reconstruir Compra Ágil. Pruebas estáticas y seis casos de clasificación/hora correctos; **pendiente prueba en navegador de estos cambios nuevos**.
- La función de Supabase `trovo-catalogos-revision` fue desplegada previamente, según captura del terminal del usuario. No confundirla con despliegue frontend.
- Respaldo local `stash@{0}` mostrado por usuario contiene **solo eliminación de cuatro archivos antiguos de documentación** (movidos a respaldo de escritorio), no la corrección de `app.js`. No restaurar automáticamente; conservar hasta revisión voluntaria. Otros archivos comerciales siguen untracked.

## Próximos pendientes priorizados
1. **Probar manualmente en Preview** el login, el Radar, filtros, apertura de detalle y la primera consulta de una página Araucanía. La ejecución debe conservar la cuota de una solicitud y devolver el checkpoint.
2. **Generar un respaldo actual** antes de la primera sincronización que escriba datos; el respaldo íntegro del 25-11 no incluye el crecimiento posterior.
3. **Distinguir ítems globales con anexo**: una oportunidad `2751-50-COT26` mostraba `Lápices de colores`, cantidad `1 GL`, pero descripción `MATERIALES E INSUMOS VARIOS SEGUN ARCHIVO ADJUNTO`. Requiere analizar anexo oficial antes de considerar cobertura o costo total. No tratar 1 GL como un lápiz.
4. Mejorar ficha si carece de detalle: indicador de carga, reintento manual y búsqueda oficial, sin consultar masivamente detalles ni consumir cuota.
5. Vincular candidatos de proveedores/catálogos (Pronobel/Rhein y Mashini) a requisitos y productos, con confirmación de equivalencias, precio, IVA, stock y condiciones.
6. Completar rentabilidad, borradores de cotización, flujo humano de aprobación y luego PWA y rediseño profundo.

## Problemas o restricciones conocidos
- Algunas fechas de cierre de la API no tienen zona horaria verificable. Mantener advertencia y no afirmar vigencia confirmada basándose solo en `publicada`.
- Los enlaces actuales de «Abrir en Mercado Público» llevan a la búsqueda general, no a una ficha individual validada. No fabricar URLs; comprobar una ruta directa oficial antes de implementarla.
- Candidatos staging no son proveedores ni precios confirmados. Los anexos pueden cambiar lo efectivamente solicitado.
- No presentar cotizaciones automáticamente en Mercado Público ni alterar datos de terceros.
- La prueba de CONAF `1091-42-COT26` fue ejemplo: el usuario decidió no postular.
- Trovofarma figuraba HÁBIL y acreditada hasta 18-11-2027 en capturas del usuario; revisar condición vigente antes de ofertas.

## Regla de trabajo
Trabajar sobre una tarea acotada, pruebas dirigidas, `git status` primero y commit/push solamente de archivos revisados. No guardar secretos ni catálogos privados en Git. Mantener este documento breve y actualizado cuando cambie el estado.

