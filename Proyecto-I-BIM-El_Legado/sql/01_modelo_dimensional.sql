-- =====================================================================
-- Panadería "El Legado" — Modelo dimensional (esquema CONSTELACIÓN)
-- Proyecto Business Intelligence · EPN
-- PostgreSQL 14+
--
-- Dos tablas de hechos (ventas y producción) que comparten dim_tiempo,
-- dim_producto y dim_sabor. No se unen entre sí: se comparan a través de
-- sus dimensiones conformadas.
--
-- Ejecutar ANTES de correr el Job de Pentaho.
-- =====================================================================

DROP SCHEMA IF EXISTS stg CASCADE;
DROP SCHEMA IF EXISTS dw  CASCADE;
CREATE SCHEMA stg;   -- staging: todo texto, tal como viene del CSV
CREATE SCHEMA dw;    -- modelo dimensional limpio

-- =====================================================================
-- STAGING — Pentaho escribe aquí sin transformar nada
-- =====================================================================
CREATE TABLE stg.ventas (
    id_venta      TEXT, linea       TEXT, fecha    TEXT, bloque     TEXT,
    cantidad      TEXT, producto    TEXT, observacion TEXT, promocion TEXT,
    valor         TEXT, forma_pago  TEXT
);

CREATE TABLE stg.produccion (
    id_produccion TEXT, fecha TEXT, producto TEXT, sabor TEXT, cantidad TEXT
);

CREATE TABLE stg.catalogo (
    producto_canonico TEXT, categoria TEXT, precio_unitario TEXT,
    entra_en_produccion TEXT, variantes_en_cuaderno TEXT
);

-- Tabla puente: cada grafía del cuaderno -> producto canónico.
-- Se llena partiendo variantes_en_cuaderno por " | ".
CREATE TABLE stg.map_producto (
    variante          TEXT PRIMARY KEY,   -- en minúsculas y sin espacios
    producto_canonico TEXT NOT NULL
);

-- =====================================================================
-- RECHAZOS — filas que el ETL no pudo cargar. No se descartan en silencio.
-- =====================================================================
CREATE TABLE stg.rechazos (
    id_rechazo  BIGSERIAL PRIMARY KEY,
    origen      TEXT NOT NULL,      -- 'ventas' | 'produccion'
    motivo      TEXT NOT NULL,      -- por qué se rechazó
    id_registro TEXT,
    fila        TEXT,               -- la fila original, para auditoría
    cargado_en  TIMESTAMP DEFAULT now()
);

-- =====================================================================
-- DIMENSIONES
-- =====================================================================
CREATE TABLE dw.dim_tiempo (
    id_tiempo             INT  PRIMARY KEY,      -- AAAAMMDD
    fecha                 DATE NOT NULL UNIQUE,
    anio                  INT  NOT NULL,
    mes                   INT  NOT NULL,
    nombre_mes            TEXT NOT NULL,
    dia                   INT  NOT NULL,
    num_semana            INT  NOT NULL,
    num_dia_semana        INT  NOT NULL,         -- 1=lunes … 7=domingo
    nombre_dia            TEXT NOT NULL,
    es_fin_semana         BOOLEAN NOT NULL,
    es_feriado            BOOLEAN NOT NULL DEFAULT FALSE,
    nombre_feriado        TEXT,
    es_temporada_difuntos BOOLEAN NOT NULL DEFAULT FALSE,
    abre_panaderia        BOOLEAN NOT NULL DEFAULT TRUE
);
COMMENT ON COLUMN dw.dim_tiempo.es_temporada_difuntos IS
  'TRUE del 20-oct al 08-nov: ventana comercial de guaguas y colada morada';

CREATE TABLE dw.dim_producto (
    id_producto         SERIAL PRIMARY KEY,
    producto            TEXT NOT NULL UNIQUE,
    categoria           TEXT NOT NULL,
    precio_lista        NUMERIC(8,4) NOT NULL,
    entra_en_produccion BOOLEAN NOT NULL,       -- ¿aparece en el cuaderno de hornada?
    es_pan              BOOLEAN NOT NULL,
    es_temporada        BOOLEAN NOT NULL
);

CREATE TABLE dw.dim_jornada (
    id_jornada SERIAL PRIMARY KEY,
    jornada    TEXT NOT NULL UNIQUE,
    orden      INT  NOT NULL
);

CREATE TABLE dw.dim_forma_pago (
    id_forma_pago SERIAL PRIMARY KEY,
    forma_pago    TEXT NOT NULL UNIQUE
);

CREATE TABLE dw.dim_promocion (
    id_promocion SERIAL PRIMARY KEY,
    promocion    TEXT NOT NULL UNIQUE,   -- valor crudo del CSV
    tipo         TEXT NOT NULL,          -- Ninguna | Descuento | Regalo
    descripcion  TEXT NOT NULL
);

CREATE TABLE dw.dim_sabor (
    id_sabor SERIAL PRIMARY KEY,
    sabor    TEXT NOT NULL UNIQUE
);

-- =====================================================================
-- HECHOS
-- =====================================================================

-- Grano: UNA LÍNEA DE PRODUCTO dentro de una venta.
CREATE TABLE dw.hecho_ventas (
    id_hecho_venta BIGSERIAL PRIMARY KEY,
    id_tiempo      INT NOT NULL REFERENCES dw.dim_tiempo(id_tiempo),
    id_producto    INT NOT NULL REFERENCES dw.dim_producto(id_producto),
    id_jornada     INT NOT NULL REFERENCES dw.dim_jornada(id_jornada),
    id_forma_pago  INT NOT NULL REFERENCES dw.dim_forma_pago(id_forma_pago),
    id_promocion   INT NOT NULL REFERENCES dw.dim_promocion(id_promocion),
    id_sabor       INT NOT NULL REFERENCES dw.dim_sabor(id_sabor),
    id_venta       TEXT NOT NULL,          -- dimensión degenerada (el ticket)
    linea          INT  NOT NULL,
    cantidad       INT  NOT NULL CHECK (cantidad > 0),
    valor          NUMERIC(10,2) NOT NULL CHECK (valor >= 0),
    valor_lista    NUMERIC(10,2) NOT NULL, -- cantidad * precio_lista
    descuento      NUMERIC(10,2) NOT NULL, -- valor_lista - valor
    es_pedido      BOOLEAN NOT NULL DEFAULT FALSE,
    UNIQUE (id_venta, linea, id_producto)
);

-- Grano: UN PRODUCTO HORNEADO EN UN DÍA.
CREATE TABLE dw.hecho_produccion (
    id_hecho_produccion BIGSERIAL PRIMARY KEY,
    id_tiempo           INT NOT NULL REFERENCES dw.dim_tiempo(id_tiempo),
    id_producto         INT NOT NULL REFERENCES dw.dim_producto(id_producto),
    id_sabor            INT NOT NULL REFERENCES dw.dim_sabor(id_sabor),
    id_produccion       TEXT NOT NULL,
    cantidad_producida  INT NOT NULL CHECK (cantidad_producida >= 0),
    UNIQUE (id_tiempo, id_producto, id_sabor)
);

CREATE INDEX ix_hv_tiempo   ON dw.hecho_ventas(id_tiempo);
CREATE INDEX ix_hv_producto ON dw.hecho_ventas(id_producto);
CREATE INDEX ix_hp_tiempo   ON dw.hecho_produccion(id_tiempo);
CREATE INDEX ix_hp_producto ON dw.hecho_produccion(id_producto);

-- =====================================================================
-- CARGA DE DIMENSIONES FIJAS
-- (Pentaho puede hacerlo con Data Grid, pero dejarlo en SQL es más
--  reproducible y se versiona en GitHub)
-- =====================================================================

-- dim_tiempo: todo el período del proyecto
INSERT INTO dw.dim_tiempo (
    id_tiempo, fecha, anio, mes, nombre_mes, dia, num_semana,
    num_dia_semana, nombre_dia, es_fin_semana,
    es_feriado, nombre_feriado, es_temporada_difuntos, abre_panaderia)
SELECT
    EXTRACT(YEAR FROM d)::INT * 10000 + EXTRACT(MONTH FROM d)::INT * 100 + EXTRACT(DAY FROM d)::INT,
    d::DATE,
    EXTRACT(YEAR  FROM d)::INT,
    EXTRACT(MONTH FROM d)::INT,
    CASE EXTRACT(MONTH FROM d)::INT
         WHEN 9 THEN 'Septiembre' WHEN 10 THEN 'Octubre' WHEN 11 THEN 'Noviembre'
         ELSE to_char(d,'TMMonth') END,
    EXTRACT(DAY  FROM d)::INT,
    EXTRACT(WEEK FROM d)::INT,
    EXTRACT(ISODOW FROM d)::INT,
    CASE EXTRACT(ISODOW FROM d)::INT
         WHEN 1 THEN 'Lunes'   WHEN 2 THEN 'Martes' WHEN 3 THEN 'Miércoles'
         WHEN 4 THEN 'Jueves'  WHEN 5 THEN 'Viernes' WHEN 6 THEN 'Sábado'
         ELSE 'Domingo' END,
    EXTRACT(ISODOW FROM d)::INT >= 6,
    d::DATE IN (DATE '2026-10-09', DATE '2026-11-02', DATE '2026-11-03'),
    CASE d::DATE WHEN DATE '2026-10-09' THEN 'Independencia de Guayaquil'
                 WHEN DATE '2026-11-02' THEN 'Día de los Difuntos'
                 WHEN DATE '2026-11-03' THEN 'Independencia de Cuenca' END,
    d::DATE BETWEEN DATE '2026-10-20' AND DATE '2026-11-08',
    d::DATE <> DATE '2026-10-09'          -- único día que la panadería cierra
FROM generate_series(DATE '2026-09-16', DATE '2026-11-15', INTERVAL '1 day') d;

INSERT INTO dw.dim_jornada (jornada, orden) VALUES ('Mañana', 1), ('Tarde', 2);

INSERT INTO dw.dim_forma_pago (forma_pago) VALUES ('Efectivo'), ('Transferencia');

INSERT INTO dw.dim_promocion (promocion, tipo, descripcion) VALUES
  ('-',           'Ninguna',   'Precio de lista'),
  ('yapa',        'Regalo',    'Se cobra una unidad menos'),
  ('guagua 0.90', 'Descuento', 'Guagua a $0,90 desde 5 unidades'),
  ('pan -0.05',   'Descuento', 'Pan con 5 ctvs menos desde 6 unidades'),
  ('cortesia',    'Regalo',    'Entregado sin cobro');

INSERT INTO dw.dim_sabor (sabor) VALUES
  ('N/A'), ('guayaba'), ('manjar'), ('chocolate'), ('mora');

-- =====================================================================
-- VISTA DE ANÁLISIS: cruza las dos tablas de hechos por sus dimensiones
-- compartidas. Es la base de los objetivos 1 y 2 y de Power BI.
-- =====================================================================
CREATE OR REPLACE VIEW dw.v_produccion_vs_ventas AS
WITH v AS (
    SELECT id_tiempo, id_producto, SUM(cantidad) AS vendido, SUM(valor) AS ingreso
    FROM dw.hecho_ventas GROUP BY 1, 2
),
p AS (
    SELECT id_tiempo, id_producto, SUM(cantidad_producida) AS horneado
    FROM dw.hecho_produccion GROUP BY 1, 2
)
SELECT t.fecha, t.nombre_dia, t.num_dia_semana, t.es_temporada_difuntos,
       pr.producto, pr.categoria, pr.precio_lista, pr.entra_en_produccion,
       COALESCE(p.horneado, 0)                   AS horneado,
       COALESCE(v.vendido, 0)                    AS vendido,
       COALESCE(p.horneado, 0) - COALESCE(v.vendido, 0) AS merma_unid,
       ROUND((COALESCE(p.horneado,0) - COALESCE(v.vendido,0)) * pr.precio_lista, 2) AS merma_usd,
       CASE WHEN COALESCE(p.horneado,0) = 0 THEN NULL
            ELSE ROUND(COALESCE(v.vendido,0)::NUMERIC / p.horneado * 100, 1) END AS pct_vendido,
       CASE WHEN COALESCE(p.horneado,0) > 0
             AND COALESCE(v.vendido,0) >= p.horneado THEN TRUE ELSE FALSE END AS se_agoto,
       COALESCE(v.ingreso, 0)                    AS ingreso
FROM p
FULL JOIN v USING (id_tiempo, id_producto)
JOIN dw.dim_tiempo   t  USING (id_tiempo)
JOIN dw.dim_producto pr USING (id_producto);
