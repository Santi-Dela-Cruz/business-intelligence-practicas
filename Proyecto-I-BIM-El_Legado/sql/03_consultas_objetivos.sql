-- =====================================================================
-- Consultas de negocio — Panadería "El Legado"
-- Cada bloque responde uno de los tres objetivos del proyecto.
-- Probadas sobre PostgreSQL 16 con los datos cargados por el ETL.
-- =====================================================================


-- #####################################################################
-- OBJETIVO 1 — Ajustar la hornada diaria de cada pan a la demanda real
-- #####################################################################

-- 1.1 Diagnóstico: ¿qué pan sobra y qué pan se agota?
--     Es el hallazgo central del proyecto.
SELECT producto,
       SUM(horneado)                                   AS horneado,
       SUM(vendido)                                    AS vendido,
       SUM(merma_unid)                                 AS merma_unid,
       ROUND(SUM(merma_usd), 2)                        AS merma_usd,
       ROUND(100.0 * SUM(merma_unid) / NULLIF(SUM(horneado),0), 1) AS pct_merma,
       COUNT(*) FILTER (WHERE se_agoto)                AS dias_agotado,
       COUNT(*)                                        AS dias,
       ROUND(100.0 * COUNT(*) FILTER (WHERE se_agoto) / COUNT(*), 0) AS pct_dias_agotado,
       -- la acción cruza las dos señales: no basta la merma
       CASE WHEN 100.0*SUM(merma_unid)/NULLIF(SUM(horneado),0) > 22
             AND 100.0*COUNT(*) FILTER (WHERE se_agoto)/COUNT(*) > 50
                 THEN 'ERRÁTICO: revisar receta/demanda'
            WHEN 100.0*SUM(merma_unid)/NULLIF(SUM(horneado),0) > 22
                 THEN 'BAJA la hornada'
            WHEN 100.0*COUNT(*) FILTER (WHERE se_agoto)/COUNT(*) > 50
                 THEN 'SUBE la hornada'
            ELSE 'Mantener' END                        AS accion
FROM dw.v_produccion_vs_ventas
WHERE entra_en_produccion AND categoria = 'Pan' AND horneado > 0
GROUP BY producto
ORDER BY pct_merma;


-- 1.2 La recomendación concreta: cuánto hornear de cada pan, por día de semana.
--     PROBLEMA DE DEMANDA CENSURADA: cuando un pan se agota, la venta observada
--     es igual a la hornada; la demanda real fue mayor pero no se registró.
--     Por eso la regla depende del perfil del producto:
--       * Si se agota más de la mitad de los días -> la venta no informa la
--         demanda real: se sugiere subir 10 % y volver a medir.
--       * Si no -> la venta sí refleja la demanda: se hornea el percentil 75
--         de lo vendido (cubre 3 de cada 4 días sin inflar la merma).
--     ajuste > 0: hornear más | ajuste < 0: hornear menos
WITH d AS (
    SELECT producto, nombre_dia, num_dia_semana,
           AVG(horneado)                                              AS hornea_prom,
           AVG(vendido)                                               AS vende_prom,
           PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY vendido)      AS p75,
           AVG(CASE WHEN se_agoto THEN 1.0 ELSE 0 END)                AS pct_agotado,
           COUNT(*)                                                   AS dias
    FROM dw.v_produccion_vs_ventas
    WHERE entra_en_produccion AND categoria = 'Pan' AND horneado > 0
    GROUP BY producto, nombre_dia, num_dia_semana
    HAVING COUNT(*) >= 4
)
SELECT producto, nombre_dia,
       ROUND(hornea_prom)                                   AS hornea_hoy,
       ROUND(vende_prom)                                    AS vende_promedio,
       ROUND(100 * pct_agotado)                             AS pct_dias_agotado,
       ROUND(CASE WHEN pct_agotado > 0.5 THEN hornea_prom * 1.10
                  ELSE p75 END::NUMERIC)                    AS hornada_sugerida,
       ROUND(CASE WHEN pct_agotado > 0.5 THEN hornea_prom * 1.10
                  ELSE p75 END::NUMERIC) - ROUND(hornea_prom) AS ajuste
FROM d
ORDER BY producto, num_dia_semana;


-- 1.3 ¿Cuánto cuesta el desajuste? Merma en dólares contra el ingreso.
SELECT ROUND(SUM(merma_usd), 2)                  AS merma_usd,
       ROUND(SUM(ingreso), 2)                    AS ingreso,
       ROUND(100.0*SUM(merma_usd)/SUM(ingreso),1) AS merma_pct_del_ingreso
FROM dw.v_produccion_vs_ventas
WHERE entra_en_produccion AND categoria = 'Pan';   -- el Bizcocho no se hornea en el cuaderno


-- 1.4 Ventas perdidas por quiebre de stock.
--     Cuando un producto se agota, la demanda real queda CENSURADA: solo se
--     sabe que fue >= a lo horneado. Se estima el faltante contra el objetivo
--     de hornada (percentil 75 de la demanda en los días que NO se agotó),
--     que es la misma regla de la consulta 1.2. Es una cota inferior.
WITH objetivo AS (
    SELECT producto,
           PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY vendido) AS meta
    FROM dw.v_produccion_vs_ventas
    WHERE entra_en_produccion AND categoria='Pan' AND horneado > 0 AND NOT se_agoto
    GROUP BY producto
)
SELECT v.producto,
       COUNT(*)                                                  AS dias_agotado,
       ROUND(AVG(o.meta - v.horneado)::NUMERIC, 1)                        AS unid_faltantes_por_dia,
       ROUND(SUM(GREATEST(o.meta - v.horneado, 0))::NUMERIC)              AS unid_perdidas,
       ROUND(SUM(GREATEST(o.meta - v.horneado, 0) * v.precio_lista)::NUMERIC, 2) AS venta_perdida_usd
FROM dw.v_produccion_vs_ventas v
JOIN objetivo o USING (producto)
WHERE v.entra_en_produccion AND v.categoria='Pan' AND v.se_agoto AND v.horneado < o.meta
GROUP BY v.producto
ORDER BY venta_perdida_usd DESC;


-- #####################################################################
-- OBJETIVO 2 — Dimensionar la temporada de Difuntos
-- #####################################################################

-- 2.1 La curva: guaguas y colada día a día. Dice cuándo arrancar.
SELECT t.fecha, t.nombre_dia,
       SUM(hv.cantidad) FILTER (WHERE p.producto='Guagua de pan')         AS guaguas,
       SUM(hv.cantidad) FILTER (WHERE p.producto LIKE 'Colada%')          AS colada,
       ROUND(SUM(hv.valor), 2)                                            AS ingreso_temporada
FROM dw.hecho_ventas hv
JOIN dw.dim_producto p USING (id_producto)
JOIN dw.dim_tiempo   t USING (id_tiempo)
WHERE p.categoria = 'Temporada'
GROUP BY t.fecha, t.nombre_dia
ORDER BY t.fecha;


-- 2.2 Peso de la temporada en el negocio: dentro vs fuera de la ventana.
SELECT CASE WHEN t.es_temporada_difuntos THEN '20-oct a 08-nov' ELSE 'Resto' END AS periodo,
       COUNT(DISTINCT t.fecha)                                  AS dias,
       ROUND(SUM(hv.valor), 2)                                  AS ingreso,
       ROUND(SUM(hv.valor) / COUNT(DISTINCT t.fecha), 2)        AS ingreso_dia,
       ROUND(100.0 * SUM(hv.valor) FILTER (WHERE p.categoria='Temporada')
             / SUM(hv.valor), 1)                                AS pct_temporada
FROM dw.hecho_ventas hv
JOIN dw.dim_tiempo   t USING (id_tiempo)
JOIN dw.dim_producto p USING (id_producto)
GROUP BY 1;


-- 2.3 Mix de sabores: ¿se hornea en la proporción en que se vende?
WITH v AS (SELECT s.sabor, SUM(hv.cantidad) vendido
           FROM dw.hecho_ventas hv JOIN dw.dim_sabor s USING (id_sabor)
           JOIN dw.dim_producto p USING (id_producto)
           WHERE p.producto='Guagua de pan' GROUP BY 1),
     h AS (SELECT s.sabor, SUM(hp.cantidad_producida) horneado
           FROM dw.hecho_produccion hp JOIN dw.dim_sabor s USING (id_sabor)
           JOIN dw.dim_producto p USING (id_producto)
           WHERE p.producto='Guagua de pan' GROUP BY 1)
SELECT COALESCE(v.sabor,h.sabor) AS sabor, h.horneado, v.vendido,
       h.horneado - v.vendido                                    AS merma,
       ROUND(100.0*h.horneado/SUM(h.horneado) OVER (),1)         AS pct_del_horneo,
       ROUND(100.0*v.vendido /SUM(v.vendido)  OVER (),1)         AS pct_de_la_venta
FROM h FULL JOIN v USING (sabor)
ORDER BY v.vendido DESC NULLS LAST;


-- 2.4 Costo de oportunidad: en los días pico el horno va a las guaguas.
--     ¿Cuánto pan regular se dejó de hornear y cuánto se agotó?
SELECT t.fecha, t.nombre_dia,
       SUM(v.horneado) FILTER (WHERE v.entra_en_produccion AND v.categoria='Pan') AS pan_horneado,
       SUM(v.vendido)  FILTER (WHERE v.entra_en_produccion AND v.categoria='Pan') AS pan_vendido,
       COUNT(*) FILTER (WHERE v.entra_en_produccion AND v.categoria='Pan'
                          AND v.se_agoto)                      AS panes_agotados,
       SUM(v.vendido)  FILTER (WHERE v.categoria='Temporada')  AS unid_temporada
FROM dw.v_produccion_vs_ventas v
JOIN dw.dim_tiempo t USING (fecha)
WHERE t.fecha BETWEEN DATE '2026-10-26' AND DATE '2026-11-06'
GROUP BY t.fecha, t.nombre_dia
ORDER BY t.fecha;


-- 2.5 ¿Con cuánta anticipación entran los encargos? Define la fecha de arranque.
SELECT t.fecha, COUNT(DISTINCT hv.id_venta) AS encargos,
       SUM(hv.cantidad)                     AS unidades,
       ROUND(SUM(hv.valor), 2)              AS usd
FROM dw.hecho_ventas hv
JOIN dw.dim_tiempo   t USING (id_tiempo)
JOIN dw.dim_producto p USING (id_producto)
WHERE hv.es_pedido AND p.categoria = 'Temporada'
GROUP BY t.fecha ORDER BY t.fecha;


-- #####################################################################
-- OBJETIVO 3 — ¿Justifica el turno de la tarde?
-- #####################################################################

-- 3.1 Comparación directa entre jornadas.
SELECT j.jornada,
       COUNT(DISTINCT hv.id_venta)                              AS tickets,
       SUM(hv.cantidad)                                         AS unidades,
       ROUND(SUM(hv.valor), 2)                                  AS ingreso,
       ROUND(SUM(hv.valor)/COUNT(DISTINCT hv.id_venta), 2)      AS ticket_medio,
       ROUND(SUM(hv.valor)/COUNT(DISTINCT hv.id_tiempo), 2)     AS ingreso_por_dia,
       ROUND(100.0*SUM(hv.valor)/SUM(SUM(hv.valor)) OVER (), 1) AS pct_ingreso
FROM dw.hecho_ventas hv JOIN dw.dim_jornada j USING (id_jornada)
GROUP BY j.jornada, j.orden ORDER BY j.orden;


-- 3.2 Qué sostiene cada jornada: el pan rota, los desayunos facturan.
SELECT p.categoria,
       ROUND(SUM(hv.valor) FILTER (WHERE j.jornada='Mañana'), 2) AS manana_usd,
       ROUND(SUM(hv.valor) FILTER (WHERE j.jornada='Tarde'), 2)  AS tarde_usd,
       SUM(hv.cantidad) FILTER (WHERE j.jornada='Mañana')        AS manana_unid,
       SUM(hv.cantidad) FILTER (WHERE j.jornada='Tarde')         AS tarde_unid
FROM dw.hecho_ventas hv
JOIN dw.dim_jornada  j USING (id_jornada)
JOIN dw.dim_producto p USING (id_producto)
GROUP BY p.categoria ORDER BY 2 DESC NULLS LAST;


-- 3.3 El argumento en contra de la tarde: ¿queda producto para vender?
--     % de la venta diaria de cada pan que ya ocurrió en la mañana.
SELECT p.producto,
       ROUND(100.0 * SUM(hv.cantidad) FILTER (WHERE j.jornada='Mañana')
             / SUM(hv.cantidad), 1) AS pct_vendido_en_manana
FROM dw.hecho_ventas hv
JOIN dw.dim_jornada  j USING (id_jornada)
JOIN dw.dim_producto p USING (id_producto)
WHERE p.categoria='Pan'
GROUP BY p.producto ORDER BY 2 DESC;


-- #####################################################################
-- ANÁLISIS OLAP — exigido por el enunciado
-- #####################################################################

-- OLAP-1  ROLLUP: jerarquía categoría -> producto, con subtotales y total.
SELECT COALESCE(p.categoria,'** TOTAL **') AS categoria,
       COALESCE(p.producto,'  subtotal')   AS producto,
       SUM(hv.cantidad)        AS unidades,
       ROUND(SUM(hv.valor), 2) AS ingreso,
       GROUPING(p.categoria, p.producto) AS nivel
FROM dw.hecho_ventas hv JOIN dw.dim_producto p USING (id_producto)
GROUP BY ROLLUP (p.categoria, p.producto)
ORDER BY p.categoria NULLS LAST, SUM(hv.valor) DESC NULLS LAST;

-- OLAP-2  CUBE: ingreso cruzando jornada x forma de pago, con todos los márgenes.
SELECT COALESCE(j.jornada,'TODAS')      AS jornada,
       COALESCE(f.forma_pago,'TODAS')   AS forma_pago,
       ROUND(SUM(hv.valor), 2)          AS ingreso
FROM dw.hecho_ventas hv
JOIN dw.dim_jornada    j USING (id_jornada)
JOIN dw.dim_forma_pago f USING (id_forma_pago)
GROUP BY CUBE (j.jornada, f.forma_pago)
ORDER BY 1, 2;

-- OLAP-3  Drill-down temporal: mes -> semana -> día de semana.
SELECT COALESCE(t.nombre_mes,'TOTAL') AS mes,
       COALESCE(t.num_semana::TEXT,'todas') AS semana,
       COALESCE(t.nombre_dia,'todos')  AS dia,
       ROUND(SUM(hv.valor), 2)         AS ingreso
FROM dw.hecho_ventas hv JOIN dw.dim_tiempo t USING (id_tiempo)
GROUP BY GROUPING SETS ((t.nombre_mes), (t.nombre_mes, t.num_semana),
                        (t.nombre_dia), ())
ORDER BY 1, 2, 4 DESC;

-- OLAP-4  Ventana: ranking de productos y participación acumulada (Pareto).
SELECT producto, categoria, ingreso,
       ROUND(100.0*ingreso/SUM(ingreso) OVER (), 1) AS pct,
       ROUND(100.0*SUM(ingreso) OVER (ORDER BY ingreso DESC)/SUM(ingreso) OVER (), 1) AS pct_acum,
       RANK() OVER (ORDER BY ingreso DESC) AS puesto
FROM (SELECT p.producto, p.categoria, ROUND(SUM(hv.valor),2) AS ingreso
      FROM dw.hecho_ventas hv JOIN dw.dim_producto p USING (id_producto)
      GROUP BY 1,2) s
ORDER BY ingreso DESC;
