-- =====================================================================
-- Scripts que van DENTRO del Job de Pentaho (job_el_legado.kjb)
-- No se ejecutan sueltos: cada bloque se pega en una entrada "SQL".
-- =====================================================================


-- ---------------------------------------------------------------------
-- ENTRADA 1 — "limpiar_destino"
-- Va justo después de START. Deja la base lista para una carga limpia,
-- de modo que el Job se pueda volver a ejecutar las veces que haga falta.
--
-- En la entrada SQL de Pentaho:  Send SQL as single statement?  = DESMARCADO
--   (son dos sentencias y Pentaho debe separarlas por el ';')
-- ---------------------------------------------------------------------
TRUNCATE stg.ventas, stg.produccion, stg.catalogo, stg.map_producto, stg.rechazos RESTART IDENTITY;
TRUNCATE dw.hecho_ventas, dw.hecho_produccion, dw.dim_producto RESTART IDENTITY CASCADE;


-- ---------------------------------------------------------------------
-- ENTRADA 2 — "validar_carga"
-- Va al final, antes de SUCCESS. Si algún conteo no cuadra, lanza una
-- excepción y el Job termina en error en vez de dar un falso OK.
--
-- En la entrada SQL de Pentaho:  Send SQL as single statement?  = MARCADO
--   (el bloque DO lleva ';' internos; si no se marca, Pentaho lo parte
--    por la mitad y falla con un error de sintaxis engañoso)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_ventas     INT;
    v_produccion INT;
    v_rechazos   INT;
    v_unidades   INT;
    v_huerfanas  INT;
BEGIN
    SELECT count(*) INTO v_ventas     FROM dw.hecho_ventas;
    SELECT count(*) INTO v_produccion FROM dw.hecho_produccion;
    SELECT count(*) INTO v_rechazos   FROM stg.rechazos;
    SELECT COALESCE(sum(cantidad_producida),0) INTO v_unidades FROM dw.hecho_produccion;

    -- ninguna clave foránea puede quedar colgada
    SELECT count(*) INTO v_huerfanas
    FROM dw.hecho_ventas hv
    LEFT JOIN dw.dim_tiempo   t USING (id_tiempo)
    LEFT JOIN dw.dim_producto p USING (id_producto)
    WHERE t.id_tiempo IS NULL OR p.id_producto IS NULL;

    IF v_ventas <> 6956 THEN
        RAISE EXCEPTION 'hecho_ventas tiene % filas, se esperaban 6956', v_ventas;
    END IF;
    IF v_produccion <> 1014 THEN
        RAISE EXCEPTION 'hecho_produccion tiene % filas, se esperaban 1014', v_produccion;
    END IF;
    IF v_rechazos <> 469 THEN
        RAISE EXCEPTION 'rechazos tiene % filas, se esperaban 469', v_rechazos;
    END IF;
    IF v_unidades <> 13797 THEN
        RAISE EXCEPTION 'unidades horneadas = %, se esperaban 13797 (¿el Unique rows no dedupe?)', v_unidades;
    END IF;
    IF v_huerfanas > 0 THEN
        RAISE EXCEPTION '% hechos de venta con clave foránea huérfana', v_huerfanas;
    END IF;

    RAISE NOTICE 'Carga validada: % ventas, % produccion, % rechazos, % unidades horneadas',
                 v_ventas, v_produccion, v_rechazos, v_unidades;
END $$;


-- ---------------------------------------------------------------------
-- COMPROBACIÓN MANUAL (para correr en pgAdmin después del Job)
-- ---------------------------------------------------------------------
-- SELECT 'hecho_ventas' tabla, count(*) FROM dw.hecho_ventas
-- UNION ALL SELECT 'hecho_produccion', count(*) FROM dw.hecho_produccion
-- UNION ALL SELECT 'dim_producto',     count(*) FROM dw.dim_producto
-- UNION ALL SELECT 'map_producto',     count(*) FROM stg.map_producto
-- UNION ALL SELECT 'rechazos',         count(*) FROM stg.rechazos;
--
-- Esperado: 6956 / 1014 / 38 / 120 / 469
--
-- SELECT origen, motivo, count(*) FROM stg.rechazos GROUP BY 1,2 ORDER BY 3 DESC;
-- Esperado: 431 cuadre de caja, 29 valor vacío, 7 cantidad ilegible, 2 notas
