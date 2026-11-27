-- =====================================================================
-- Transformación staging -> modelo dimensional
--
-- Este script es la ESPECIFICACIÓN de lo que debe hacer el ETL en Pentaho.
-- Cada bloque corresponde a uno o varios pasos de la transformación.
-- Sirve además como validación: si Pentaho carga bien, los conteos deben
-- coincidir con los de aquí.
-- =====================================================================

-- ---------------------------------------------------------------------
-- A. Función de fecha — resuelve los 4 formatos del cuaderno
--    En Pentaho equivale a: Replace in string + Regex Evaluation
--                           (o un Modified Java Script Value)
--    OJO: el día de semana escrito se DESCARTA siempre. En el cuaderno
--    de producción a veces no corresponde a la fecha, y la fecha manda.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION stg.parse_fecha(txt TEXT) RETURNS DATE AS $$
DECLARE
    s TEXT; m TEXT[]; mes INT;
BEGIN
    s := btrim(txt);
    s := regexp_replace(s, '^[A-Za-zÁÉÍÓÚáéíóúÑñ]+[ -]', '');   -- quita el día de semana

    m := regexp_match(s, '^([0-9]{1,2})[/-]([0-9]{1,2})[/-]([0-9]{4})$');
    IF m IS NOT NULL THEN
        RETURN make_date(m[3]::INT, m[2]::INT, m[1]::INT);
    END IF;

    m := regexp_match(s, '^([0-9]{1,2})[/-]([0-9]{1,2})[/-]([0-9]{2})$');
    IF m IS NOT NULL THEN
        RETURN make_date(2000 + m[3]::INT, m[2]::INT, m[1]::INT);
    END IF;

    m := regexp_match(lower(s), '^([0-9]{1,2})-([a-z]+)-([0-9]{2})$');
    IF m IS NOT NULL THEN
        mes := CASE m[2] WHEN 'ene' THEN 1 WHEN 'feb' THEN 2  WHEN 'mar'  THEN 3
                         WHEN 'abr' THEN 4 WHEN 'may' THEN 5  WHEN 'jun'  THEN 6
                         WHEN 'jul' THEN 7 WHEN 'ago' THEN 8  WHEN 'sept' THEN 9
                         WHEN 'sep' THEN 9 WHEN 'oct' THEN 10 WHEN 'nov'  THEN 11
                         WHEN 'dic' THEN 12 END;
        IF mes IS NOT NULL THEN
            RETURN make_date(2000 + m[3]::INT, mes, m[1]::INT);
        END IF;
    END IF;
    RETURN NULL;           -- no se pudo interpretar -> va a rechazos
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Normaliza texto para comparar: minúsculas, sin tildes, sin espacios sobrantes
CREATE OR REPLACE FUNCTION stg.norm(txt TEXT) RETURNS TEXT AS $$
    SELECT btrim(lower(translate(COALESCE(txt,''),
           'ÁÉÍÓÚÜÑáéíóúüñ', 'AEIOUUNaeiouun')));
$$ LANGUAGE sql IMMUTABLE;

-- ---------------------------------------------------------------------
-- B. Tabla puente de productos
--    Pentaho: CSV input -> Split field to rows (" | ") -> Table output
-- ---------------------------------------------------------------------
TRUNCATE stg.map_producto;
INSERT INTO stg.map_producto (variante, producto_canonico)
SELECT DISTINCT ON (stg.norm(v)) stg.norm(v), c.producto_canonico
FROM stg.catalogo c,
     LATERAL unnest(string_to_array(c.variantes_en_cuaderno, ' | ')) v
ORDER BY stg.norm(v), c.producto_canonico;

-- ---------------------------------------------------------------------
-- C. dim_producto
--    Pentaho: CSV input -> Select values -> Table output
-- ---------------------------------------------------------------------
INSERT INTO dw.dim_producto (producto, categoria, precio_lista,
                             entra_en_produccion, es_pan, es_temporada)
SELECT producto_canonico, categoria, precio_unitario::NUMERIC,
       entra_en_produccion = 'SI',
       categoria = 'Pan',
       categoria = 'Temporada'
FROM stg.catalogo
ON CONFLICT (producto) DO NOTHING;

-- ---------------------------------------------------------------------
-- D. hecho_ventas
--    Pentaho:
--      1  CSV file input
--      2  Filter rows   -> descarta filas de cuadre de caja  -> rechazos
--      3  Modified JS / Regex -> fecha
--      4  Replace in string   -> coma decimal por punto
--      5  Value mapper        -> bloque normalizado
--      6  Stream lookup       -> map_producto -> producto canónico
--      7  Regex evaluation    -> sabor desde observacion
--      8  Database lookup     -> dim_tiempo, dim_producto, dim_*
--      9  Table output        -> dw.hecho_ventas
-- ---------------------------------------------------------------------
WITH base AS (
    SELECT
        v.id_venta,
        v.linea::INT                                       AS linea,
        stg.parse_fecha(v.fecha)                           AS fecha,
        CASE WHEN stg.norm(v.bloque) = 'manana' THEN 'Mañana' ELSE 'Tarde' END AS jornada,
        v.cantidad::INT                                    AS cantidad,
        mp.producto_canonico                               AS producto,
        -- el valor viene con coma o punto decimal
        replace(btrim(v.valor), ',', '.')::NUMERIC         AS valor,
        v.forma_pago,
        CASE WHEN btrim(v.promocion) = '' THEN '-' ELSE btrim(v.promocion) END AS promocion,
        COALESCE((regexp_match(stg.norm(v.observacion),
                  '(guayaba|manjar|chocolate|mora)'))[1], 'N/A') AS sabor,
        stg.norm(v.observacion) LIKE 'pedido%'             AS es_pedido
    FROM stg.ventas v
    LEFT JOIN stg.map_producto mp ON mp.variante = stg.norm(v.producto)
    WHERE stg.norm(v.producto) NOT IN          -- filas de cuadre de caja
          ('transferencia','recibido','inicia caja','paga','total caja','transferencias')
      AND btrim(COALESCE(v.valor,'')) <> ''     -- valor vacío -> rechazo
      AND mp.producto_canonico IS NOT NULL      -- no mapea -> rechazo
      AND stg.parse_fecha(v.fecha) IS NOT NULL
)
INSERT INTO dw.hecho_ventas (
    id_tiempo, id_producto, id_jornada, id_forma_pago, id_promocion, id_sabor,
    id_venta, linea, cantidad, valor, valor_lista, descuento, es_pedido)
SELECT DISTINCT ON (b.id_venta, b.linea, p.id_producto)
       t.id_tiempo, p.id_producto, j.id_jornada, fp.id_forma_pago,
       pm.id_promocion, s.id_sabor,
       b.id_venta, b.linea, b.cantidad, b.valor,
       ROUND(b.cantidad * p.precio_lista, 2),
       ROUND(b.cantidad * p.precio_lista - b.valor, 2),
       b.es_pedido
FROM base b
JOIN dw.dim_tiempo     t  ON t.fecha      = b.fecha
JOIN dw.dim_producto   p  ON p.producto   = b.producto
JOIN dw.dim_jornada    j  ON j.jornada    = b.jornada
JOIN dw.dim_forma_pago fp ON fp.forma_pago= b.forma_pago
JOIN dw.dim_promocion  pm ON pm.promocion = b.promocion
JOIN dw.dim_sabor      s  ON s.sabor      = b.sabor
ORDER BY b.id_venta, b.linea, p.id_producto;

-- Rechazos de ventas (auditoría)
INSERT INTO stg.rechazos (origen, motivo, id_registro, fila)
SELECT 'ventas',
       CASE WHEN stg.norm(v.producto) IN ('transferencia','recibido','inicia caja',
                                          'paga','total caja','transferencias')
                 THEN 'Fila de cuadre de caja, no es una venta'
            WHEN btrim(COALESCE(v.valor,'')) = ''   THEN 'Valor vacío'
            WHEN stg.parse_fecha(v.fecha) IS NULL   THEN 'Fecha ilegible'
            ELSE 'Producto no mapea al catálogo' END,
       v.id_venta,
       concat_ws(';', v.id_venta, v.fecha, v.producto, v.cantidad, v.valor)
FROM stg.ventas v
LEFT JOIN stg.map_producto mp ON mp.variante = stg.norm(v.producto)
WHERE stg.norm(v.producto) IN ('transferencia','recibido','inicia caja',
                               'paga','total caja','transferencias')
   OR btrim(COALESCE(v.valor,'')) = ''
   OR mp.producto_canonico IS NULL
   OR stg.parse_fecha(v.fecha) IS NULL;

-- ---------------------------------------------------------------------
-- E. hecho_produccion
--    Pentaho: igual que ventas, más
--      - Filter rows: cantidad debe ser numérica  ([Revisar] -> rechazos)
--      - Value mapper del sabor abreviado (manja->manjar, guaya->guayaba…)
-- ---------------------------------------------------------------------
WITH base AS (
    -- DISTINCT, no SUM: las filas repetidas traen el MISMO id_produccion, son la
    -- misma línea del cuaderno transcrita dos veces. Sumarlas inflaría la hornada.
    SELECT DISTINCT
        pr.id_produccion,
        stg.parse_fecha(pr.fecha) AS fecha,
        mp.producto_canonico      AS producto,
        CASE WHEN stg.norm(pr.sabor) LIKE 'guaya%' THEN 'guayaba'
             WHEN stg.norm(pr.sabor) LIKE 'manja%' THEN 'manjar'
             WHEN stg.norm(pr.sabor) LIKE 'choco%' THEN 'chocolate'
             WHEN stg.norm(pr.sabor) LIKE 'mora%'  THEN 'mora'
             ELSE 'N/A' END       AS sabor,
        pr.cantidad::INT          AS cantidad
    FROM stg.produccion pr
    LEFT JOIN stg.map_producto mp ON mp.variante = stg.norm(pr.producto)
    WHERE pr.cantidad ~ '^[0-9]+$'              -- descarta [Revisar] y vacíos
      AND mp.producto_canonico IS NOT NULL      -- descarta notas del cuaderno
      AND stg.parse_fecha(pr.fecha) IS NOT NULL
)
INSERT INTO dw.hecho_produccion (id_tiempo, id_producto, id_sabor,
                                 id_produccion, cantidad_producida)
SELECT t.id_tiempo, p.id_producto, s.id_sabor, b.id_produccion, b.cantidad
FROM base b
JOIN dw.dim_tiempo   t ON t.fecha    = b.fecha
JOIN dw.dim_producto p ON p.producto = b.producto
JOIN dw.dim_sabor    s ON s.sabor    = b.sabor;

INSERT INTO stg.rechazos (origen, motivo, id_registro, fila)
SELECT 'produccion',
       CASE WHEN NOT (pr.cantidad ~ '^[0-9]+$')
                 THEN 'Cantidad ilegible o vacía'
            WHEN stg.parse_fecha(pr.fecha) IS NULL THEN 'Fecha ilegible'
            ELSE 'No es un producto: nota del cuaderno' END,
       pr.id_produccion,
       concat_ws(';', pr.id_produccion, pr.fecha, pr.producto, pr.sabor, pr.cantidad)
FROM stg.produccion pr
LEFT JOIN stg.map_producto mp ON mp.variante = stg.norm(pr.producto)
WHERE NOT (pr.cantidad ~ '^[0-9]+$')
   OR mp.producto_canonico IS NULL
   OR stg.parse_fecha(pr.fecha) IS NULL;
