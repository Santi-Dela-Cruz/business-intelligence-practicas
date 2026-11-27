# Panadería "El Legado" — Business Intelligence para la hornada, la temporada y el turno de la tarde

**Proyecto de Business Intelligence · Escuela Politécnica Nacional · Ingeniería en Sistemas · Primer Bimestre**

Período analizado: **16 de septiembre al 15 de noviembre de 2026** (60 días de atención)
Herramientas: **PostgreSQL 16 · Pentaho Data Integration 10.2 · Power BI Desktop**

![Resumen del dashboard](docs/img/01_resumen.png)

---

## Contenido

1. [El negocio y el problema](#1-el-negocio-y-el-problema)
2. [Fuentes de datos](#2-fuentes-de-datos)
3. [Preguntas de negocio](#3-preguntas-de-negocio)
4. [Modelo dimensional](#4-modelo-dimensional)
5. [Proceso ETL en Pentaho](#5-proceso-etl-en-pentaho)
6. [Implementación en PostgreSQL](#6-implementación-en-postgresql)
7. [Resultados y consultas](#7-resultados-y-consultas)
8. [Dashboard en Power BI](#8-dashboard-en-power-bi)
9. [Análisis OLAP](#9-análisis-olap)
10. [Insights y recomendaciones](#10-insights-y-recomendaciones)
11. [Estructura del repositorio y cómo reproducirlo](#11-estructura-del-repositorio-y-cómo-reproducirlo)

---

## 1. El negocio y el problema

**Panadería El Legado** es una panadería de barrio en Quito. Atiende en dos jornadas, **mañana y tarde**, y vende cinco líneas de producto:

| Categoría | Productos | Precio | Se hornea en la madrugada |
|---|---|---|---|
| Pan | 15 (Cachito, Enrollado, Molde, Empanada de queso, Yema…) | $0,07 – $1,50 | 14 de 15 |
| Desayunos | 10 (Continental, Bolón mixto, Sánduche de pollo…) | $2,00 – $3,25 | No |
| Pastelería | 4 (Torta completa, Torta de chocolate, Tres leches, Cheesecake) | $1,75 – $12,00 | No |
| Bebidas | 6 (Café americano, Jugo de naranja…) | $1,00 – $1,50 | No |
| Temporada | 3 (Guagua de pan y colada morada en vaso y en litro) | $1,00 – $5,50 | Solo la guagua |

Todo el negocio se registra a mano en **dos cuadernos**. En el de ventas, la cajera anota cada producto vendido. En el de producción, el panadero anota cuánto hornea de cada pan en la madrugada.

**El problema.** El panadero decide la hornada **por costumbre**, sin conocer la demanda de cada día. El resultado tiene dos caras:

- **Pan que sobra.** Hay panes que se hornean de más todos los días y terminan como merma.
- **Pan que se agota.** Otros panes se acaban antes del mediodía y el cliente de la tarde se va sin comprar.

Además, el dueño no tiene números para dos decisiones del trimestre: **cuánto preparar para la temporada de Difuntos** (guaguas de pan y colada morada) y **si vale la pena mantener abierta la tarde**.

Los cuadernos tienen la información para responder las tres preguntas, pero está desordenada. Hay grafías distintas para el mismo producto, fechas en cuatro formatos, cuadres de caja mezclados con las ventas y cantidades ilegibles. Este proyecto la limpia, la organiza en un modelo dimensional y la convierte en decisiones.

---

## 2. Fuentes de datos

| Archivo | Filas | Origen | Grano |
|---|---|---|---|
| `ventas_el_legado.csv` | 7.450 | Cuaderno de ventas del mostrador | Un producto dentro de una venta |
| `produccion_el_legado.csv` | 1.032 | Cuaderno de producción de la madrugada | Un producto horneado en un día |
| `catalogo_productos.csv` | 38 | Menú y lista de precios del local | Un producto, con las grafías con que aparece en los cuadernos |

**Columnas de ventas:** `id_venta; linea; fecha; bloque; cantidad; producto; observacion; promocion; valor; forma_pago`.
`id_venta` identifica el ticket y se repite en todas sus líneas. `promocion` registra las rebajas del local:
- yapa (una unidad de regalo)
- guaguas a $0,90 en compras de 5 o más
- pan 5 centavos más barato en compras de 6 o más
- cortesías

**Columnas de producción:** `id_produccion; fecha; producto; sabor; cantidad`. El cuaderno de producción **solo registra los 14 panes y las guaguas**. Desayunos, bebidas y pastelería no pasan por la hornada de la madrugada.

### Problemas de calidad encontrados

| Problema | Dónde | Magnitud |
|---|---|---|
| Cuadres de caja anotados como si fueran ventas (`Inicia caja`, `Transferencia`, `Total caja`…) | Ventas | 431 filas |
| Varias grafías para un mismo producto (`cachito`, `Cachitos`, `cachto`…) | Ambos | 120 variantes para 38 productos |
| Fechas en cuatro formatos (`16/09/26`, `Miercoles 16/09/26`, `16-sep-26`, `Jueves-17-09-26`) | Ambos | Todas las filas |
| Día de la semana que no coincide con la fecha | Producción | 24 filas |
| Coma o punto como separador decimal | Ventas | ~1.300 filas |
| Valor vacío | Ventas | 29 filas |
| Cantidad ilegible (`[Revisar]`) o vacía | Producción | 7 filas |
| Notas personales dentro del cuaderno (comprar manteca, cuadrar con Don Carlos) | Producción | 2 filas |
| Sabores abreviados (`manja`, `guaya`, `choco`) | Producción | ~90 filas |
| Líneas duplicadas | Ambos | 34 en ventas y 9 en producción |

---

## 3. Preguntas de negocio

El proyecto responde tres objetivos de análisis, cada uno ligado a una decisión concreta del dueño.

| # | Objetivo | Preguntas | Decisión que habilita |
|---|---|---|---|
| **1** | **Ajustar la hornada diaria de cada pan a la demanda real** | ¿Qué panes sobran y cuáles se agotan? ¿Cuánto cuesta la merma? ¿Cambia la demanda según el día de la semana? | Cuántas unidades hornear de cada pan cada día |
| **2** | **Dimensionar la temporada de Difuntos** | ¿Cuándo arranca y cuándo termina la demanda de guaguas? ¿Cuánto pesa la temporada en la facturación? ¿Qué sabores se venden? ¿Qué le pasa al pan regular cuando el horno se dedica a las guaguas? | Fecha de arranque, volumen por sabor y capacidad de horno a reservar |
| **3** | **Evaluar si se justifica el turno de la tarde** | ¿Cuánto factura la tarde? ¿El cliente de la tarde gasta menos? ¿Qué se vende en cada turno? ¿Queda pan para la tarde? | Mantener, recortar o reorganizar la jornada de la tarde |

---

## 4. Modelo dimensional

### Esquema en constelación

El modelo tiene **dos tablas de hechos que comparten dimensiones**. Una registra lo que se **vendió** y la otra lo que se **horneó**. La merma y el agotamiento, base del objetivo 1, solo se pueden medir **comparando las dos**. Por eso un esquema en estrella con una sola tabla de hechos no alcanza.

```mermaid
erDiagram
    dim_tiempo     ||--o{ hecho_ventas     : "id_tiempo"
    dim_producto   ||--o{ hecho_ventas     : "id_producto"
    dim_jornada    ||--o{ hecho_ventas     : "id_jornada"
    dim_forma_pago ||--o{ hecho_ventas     : "id_forma_pago"
    dim_promocion  ||--o{ hecho_ventas     : "id_promocion"
    dim_sabor      ||--o{ hecho_ventas     : "id_sabor"
    dim_tiempo     ||--o{ hecho_produccion : "id_tiempo"
    dim_producto   ||--o{ hecho_produccion : "id_producto"
    dim_sabor      ||--o{ hecho_produccion : "id_sabor"

    hecho_ventas {
        bigint id_hecho_venta PK
        text   id_venta "dimensión degenerada"
        int    linea
        int    cantidad
        numeric valor
        numeric valor_lista
        numeric descuento
        boolean es_pedido
    }
    hecho_produccion {
        bigint id_hecho_produccion PK
        text   id_produccion
        int    cantidad_producida
    }
    dim_tiempo {
        int  id_tiempo PK "AAAAMMDD"
        date fecha
        text nombre_mes
        int  num_semana
        text nombre_dia
        bool es_feriado
        bool es_temporada_difuntos
    }
    dim_producto {
        int     id_producto PK
        text    producto
        text    categoria
        numeric precio_lista
        bool    entra_en_produccion
    }
    dim_jornada {
        int  id_jornada PK
        text jornada
    }
    dim_forma_pago {
        int  id_forma_pago PK
        text forma_pago
    }
    dim_promocion {
        int  id_promocion PK
        text promocion
        text tipo
    }
    dim_sabor {
        int  id_sabor PK
        text sabor
    }
```

### Granularidad

| Tabla de hechos | Grano | Filas | Por qué este grano |
|---|---|---|---|
| `hecho_ventas` | **Una línea de producto dentro de una venta** | 6.956 | Es el nivel más fino que registra el cuaderno. Permite sumar unidades e ingresos por cualquier dimensión y contar tickets con `id_venta`. Con un grano más grueso (por día) se perderían la jornada, la forma de pago y la promoción de cada venta. |
| `hecho_produccion` | **Un producto horneado en un día** (y sabor, en las guaguas) | 1.014 | El panadero hornea una vez en la madrugada. No existe un nivel más fino que tenga sentido. |

Las dos tablas **nunca se unen directamente**. Se comparan a través de las dimensiones que comparten, `dim_tiempo` y `dim_producto`, que son el nivel común de los dos granos (producto-día).

### Justificación de cada dimensión

| Dimensión | Filas | Por qué existe |
|---|---|---|
| `dim_tiempo` | 61 | Clave `AAAAMMDD`. Trae día de la semana (objetivo 1), semana y mes (jerarquía OLAP), feriado y el indicador `es_temporada_difuntos` (20/10 al 08/11) para el objetivo 2. |
| `dim_producto` | 38 | Producto canónico, categoría y precio de lista. `entra_en_produccion` marca los 15 productos que pasan por la hornada. Es el filtro que hace **comparables** ventas y producción: el Bizcocho es pan, pero no se registra en el cuaderno de producción y no debe contar como merma. |
| `dim_jornada` | 2 | Mañana y tarde. Es el eje del objetivo 3. |
| `dim_forma_pago` | 2 | Efectivo y transferencia. Sirve para *slice* y *dice* en el cubo. |
| `dim_promocion` | 5 | Agrupa las rebajas en `tipo` (Ninguna, Descuento, Regalo) para medir su costo. |
| `dim_sabor` | 5 | Sabores de guagua (chocolate, manjar, guayaba, mora) y `N/A` para el resto. La comparten las dos tablas de hechos, para analizar horneado contra vendido por sabor. |

`id_venta` se queda en la tabla de hechos como **dimensión degenerada**: identifica el ticket, pero no tiene atributos propios que justifiquen una tabla.

---

## 5. Proceso ETL en Pentaho

El ETL está en Pentaho Data Integration y sigue dos capas: **staging** (`stg`), con el dato crudo como texto, y **data warehouse** (`dw`), con el dato limpio. Si algo falla en la limpieza, el dato original sigue disponible en staging para auditarlo.

```
CSV ──► 01_carga_staging ──► 02_dimensiones ──► 03_hecho_ventas ──► 04_hecho_produccion ──► validación
          (stg.*)              (dim_producto,       (dw.hecho_ventas)    (dw.hecho_produccion)
                                map_producto)                 └──────── stg.rechazos ◄────────┘
```

### Transformaciones

| Archivo | Qué hace | Pasos principales |
|---|---|---|
| `01_carga_staging.ktr` | Carga los tres CSV a staging sin transformar nada | `CSV file input` → `Table output` (×3) |
| `02_dimensiones.ktr` | Construye la **tabla puente** de grafías y `dim_producto` | `Split field to rows` sobre las variantes del catálogo, `String operations` (minúsculas y trim), `Unique rows (HashSet)` → `stg.map_producto` (120 variantes) y `dw.dim_producto` (38 productos) |
| `03_hecho_ventas.ktr` | Limpia las ventas y carga la tabla de hechos | Ver detalle abajo |
| `04_hecho_produccion.ktr` | Limpia la producción y carga la segunda tabla de hechos | Validación de cantidad por regex, la misma normalización de fechas, `Value mapper` de sabores, `Stream lookup` contra la tabla puente, descarte de duplicados, `Database lookup` de claves |
| `job_el_legado.kjb` | Orquesta todo | `SQL` (limpiar destino) → las 4 transformaciones → `SQL` (validar la carga), y `Abort job` si un paso falla |

### Detalle de `03_hecho_ventas.ktr`

| # | Paso | Problema que resuelve |
|---|---|---|
| 1 | `Table input` | Lee `stg.ventas` |
| 2 | `String operations` | Espacios sobrantes en producto, bloque, valor y promoción |
| 3–4 | `Regex Evaluation` + `Filter rows` | Separa los **431 cuadres de caja** y los envía a rechazos |
| 5 | `Modified JavaScript Value` | Interpreta los **cuatro formatos de fecha**. Descarta el nombre del día, porque la fecha manda. |
| 6–7 | `Replace in string` + `Select values` | Coma decimal y conversión de tipos (`valor` a BigNumber, `cantidad` a Integer) |
| 8 | `Modified JavaScript Value` | Normaliza la jornada (`mañana`, `Manana`, `MAÑANA`…) y extrae el sabor de la observación |
| 9 | `Stream lookup` | Traduce la grafía del cuaderno al producto canónico con `stg.map_producto` |
| 10 | `Filter rows` | Producto desconocido, fecha inválida o **valor vacío (29)** → rechazos |
| 11 | `Database lookup` ×6 | Obtiene las claves subrogadas de las seis dimensiones |
| 12 | `Calculator` | `valor_lista = precio_lista × cantidad` y `descuento = valor_lista − valor` |
| 13 | `Table output` | Carga `dw.hecho_ventas` |

### Rechazos auditables

Ninguna fila se descarta en silencio. Todo lo que no entra al modelo se guarda en `stg.rechazos` con su **origen**, el **motivo**, el **id del registro** y la **fila original completa**.

| Origen | Motivo | Filas |
|---|---|---|
| Ventas | Fila de cuadre de caja, no es una venta | 431 |
| Ventas | Valor vacío | 29 |
| Producción | Cantidad ilegible o vacía | 7 |
| Producción | No es un producto: nota del cuaderno | 2 |
| **Total** | | **469** |

**Conciliación de la carga:**
- Ventas: 7.450 filas = **6.956 cargadas** + 460 rechazadas + 34 duplicadas descartadas por la restricción `UNIQUE (id_venta, linea, id_producto)`.
- Producción: 1.032 filas = **1.014 cargadas** + 9 rechazadas + 9 duplicadas.

El último paso del Job ejecuta un bloque `DO` en PostgreSQL. Verifica los conteos esperados y que no existan claves foráneas huérfanas, y **aborta el Job** si algo no cuadra.

---

## 6. Implementación en PostgreSQL

Base de datos `el_legado` con **dos esquemas y 14 tablas**:

| Esquema | Tablas | Propósito |
|---|---|---|
| `stg` | `ventas`, `produccion`, `catalogo`, `map_producto`, `rechazos` | Dato crudo, todo como texto, más la tabla puente de grafías y la tabla de rechazos |
| `dw` | `dim_tiempo`, `dim_producto`, `dim_jornada`, `dim_forma_pago`, `dim_promocion`, `dim_sabor`, `hecho_ventas`, `hecho_produccion` | Modelo dimensional limpio |

Decisiones de implementación:

- **Integridad.** Todas las claves foráneas de los hechos referencian sus dimensiones. Hay restricciones `CHECK` (`cantidad > 0`, `valor >= 0`, `cantidad_producida >= 0`) y claves únicas naturales para impedir duplicados: `(id_venta, linea, id_producto)` en ventas y `(id_tiempo, id_producto, id_sabor)` en producción.
- **Índices** sobre `id_tiempo` e `id_producto` en las dos tablas de hechos, que son las columnas por las que se cruzan.
- **`dim_tiempo` precargada** con `generate_series`. Incluye el viernes 9 de octubre (feriado de Independencia de Guayaquil, local cerrado). La panadería sí atiende el 2 y 3 de noviembre: son sus días de mayor venta.
- **Vista `dw.v_produccion_vs_ventas`**: une las dos tablas de hechos a nivel producto-día con un `FULL JOIN`. Calcula horneado, vendido, merma en unidades y en dólares, y el indicador `se_agoto`. Es la base de las consultas del objetivo 1.

| Script | Contenido |
|---|---|
| `sql/01_modelo_dimensional.sql` | Esquemas, tablas, restricciones, índices, carga de dimensiones fijas y vista |
| `sql/02_carga_staging_a_dw.sql` | Carga alternativa en SQL puro, para verificar los resultados de Pentaho |
| `sql/03_consultas_objetivos.sql` | 11 consultas de negocio y 4 consultas OLAP |
| `sql/04_scripts_del_job.sql` | Limpieza de destino y validación de la carga que ejecuta el Job |

---

## 7. Resultados y consultas

### Cifras generales del período

| Indicador | Valor |
|---|---|
| Ingreso total | **$11.468,46** |
| Tickets | **4.412** |
| Ticket medio | **$2,60** |
| Unidades vendidas | **16.975** |
| Ingreso mediano por día | **$177,92** |
| Día pico | **lunes 2 de noviembre: $688,73** (casi 4 veces un día normal) |
| Costo de promociones y cortesías | **$161,85** |

### Objetivo 1 — Hornada vs. demanda

Consulta 1.1: diagnóstico por pan. La acción cruza dos señales: **% de merma** y **% de días en que el pan se agotó**.

| Pan | Horneado | Vendido | % merma | % días agotado | Acción |
|---|---:|---:|---:|---:|---|
| Cachito | 1.157 | 1.086 | 6,1 % | 75 % | **Subir hornada** |
| Empanada de queso | 911 | 852 | 6,5 % | 75 % | **Subir hornada** |
| Enrollado | 1.641 | 1.473 | 10,2 % | 60 % | Subir hornada |
| Ambato | 1.216 | 1.077 | 11,4 % | 60 % | Subir hornada |
| Pan de chocolate | 175 | 150 | 14,3 % | 75 % | Subir hornada |
| Gusanito | 981 | 826 | 15,8 % | 55 % | Subir hornada |
| Molde | 324 | 260 | 19,8 % | 58 % | Subir hornada |
| Reventado | 1.558 | 1.351 | 13,3 % | 47 % | Mantener |
| Bohemio | 59 | 45 | 23,7 % | 76 % | Demanda errática |
| Integral | 897 | 680 | 24,2 % | 42 % | **Bajar hornada** |
| Yema | 793 | 557 | 29,8 % | 35 % | **Bajar hornada** |
| Injerto | 721 | 505 | 30,0 % | 35 % | **Bajar hornada** |
| Dulce | 873 | 594 | 32,0 % | 27 % | **Bajar hornada** |
| Ajonjolí | 243 | 147 | 39,5 % | 48 % | **Bajar hornada** |

```sql
-- 1.1 Diagnóstico: ¿qué pan sobra y qué pan se agota?
SELECT producto,
       SUM(horneado) AS horneado, SUM(vendido) AS vendido,
       ROUND(100.0 * SUM(merma_unid) / NULLIF(SUM(horneado),0), 1)        AS pct_merma,
       ROUND(100.0 * COUNT(*) FILTER (WHERE se_agoto) / COUNT(*), 0)      AS pct_dias_agotado
FROM dw.v_produccion_vs_ventas
WHERE entra_en_produccion AND categoria = 'Pan' AND horneado > 0
GROUP BY producto
ORDER BY pct_merma;
```

- **Costo de la merma (consulta 1.3):** el pan no vendido suma **$455,82** en dos meses, el **18,5 %** de lo que factura la categoría Pan. La merma de guaguas agrega $207,00.
- **Venta perdida por quiebre de stock (consulta 1.4):** cuando un pan se agota, la demanda real queda oculta. Si se estima la demanda faltante con el percentil 75 de lo vendido en los días sin quiebre (una cota inferior), el **Cachito** deja de vender unas **278 unidades** ($61,16) y el **Enrollado**, 102 ($22,44).
- **Por día de la semana (consulta 1.2):** el jueves tiene la peor merma (18,1 %) y el lunes la menor (9,7 %). La consulta entrega una **hornada sugerida por pan y por día**: percentil 75 de lo vendido si el pan no se agota seguido, y +10 % si se agota más de la mitad de los días. Ejemplos: Dulce, de 15 a 9 unidades los jueves y de 20 a 14 los sábados; Cachito, de 24 a 26 los sábados.

### Objetivo 2 — Temporada de Difuntos

| Indicador | Valor |
|---|---|
| Ingreso de productos de temporada | **$3.110,00** (27,1 % del período) |
| Guaguas horneadas / vendidas | 2.248 / 2.041 (merma 9,2 %) |
| Ingreso diario del 20/10 al 08/11 | **$262,87**, frente a $155,28 el resto del período (+69 %) |
| Peso de la temporada dentro de esa ventana | 46 % del ingreso |
| Día pico de guaguas | 2 de noviembre: 445 guaguas y 54 coladas |

| Sabor | Horneado | Vendido | Sobrante | % del horneado |
|---|---:|---:|---:|---:|
| Chocolate | 654 | 601 | 53 | 8,1 % |
| Manjar | 585 | 531 | 54 | 9,2 % |
| **Guayaba** | 586 | 510 | **76** | **13,0 %** |
| Mora | 423 | 399 | 24 | 5,7 % |

**Efecto sobre el horno (consulta 2.4).** Del 1 al 3 de noviembre el horno se dedica a las guaguas. La hornada de pan regular cae de ~190 unidades a **96–146**, y **12 de los 14 panes se agotan** cada uno de esos tres días.

### Objetivo 3 — Turno de la tarde

| Jornada | Tickets | Ingreso | Ticket medio | Ingreso por día | % del ingreso |
|---|---:|---:|---:|---:|---:|
| Mañana | 3.160 | $8.200,23 | $2,60 | $136,67 | 71,5 % |
| Tarde | 1.252 | $3.268,23 | $2,61 | $62,85 | 28,5 % |

- **El cliente de la tarde gasta lo mismo** que el de la mañana: el ticket medio es prácticamente igual. La tarde vende menos porque **llegan menos clientes**, no porque compren menos.
- **La tarde tiene otro mix.** La pastelería factura más en la tarde ($842,85) que en la mañana ($692,45), y la temporada pesa el 32 % de la tarde.
- **La tarde se queda sin pan.** Entre el **66 % y el 80 %** de cada pan se vende antes del mediodía. La Empanada de queso, por ejemplo, vende el 80 % en la mañana.

---

## 8. Dashboard en Power BI

El dashboard (`powerbi/el_legado.pbip`) se conecta a PostgreSQL en modo *Import*. Lee el esquema `dw` y `stg.rechazos`, y replica la constelación con relaciones de una sola dirección. Las medidas DAX están agrupadas en la tabla `_Medidas` (27 medidas, organizadas en carpetas).

Las medidas de producción usan una **protección de constelación**. La jornada, la forma de pago y la promoción existen solo en las ventas, así que si alguna de esas dimensiones está filtrada, las medidas de producción devuelven vacío en lugar de un total engañoso.

```dax
Unidades horneadas =
VAR FiltroNoAplicable =
    ISFILTERED ( dim_jornada[jornada] )
        || ISFILTERED ( dim_forma_pago[forma_pago] )
        || ISFILTERED ( dim_promocion[promocion] )
        || ISFILTERED ( dim_promocion[tipo] )
RETURN
    IF ( FiltroNoAplicable, BLANK (), SUM ( hecho_produccion[cantidad_producida] ) )

% Merma = DIVIDE ( [Horneado comparable] - [Vendido comparable], [Horneado comparable] )
```

El informe tiene seis páginas, con navegación por botones y un filtro de período que se aplica a todas:

| Página | Responde | Visuales clave |
|---|---|---|
| **Resumen** | Visión general | 6 KPI, ingreso diario, mix por categoría, ingreso promedio por día de la semana |
| **1 · Hornada** | Objetivo 1 | Dispersión merma vs. agotamiento por pan, tabla de diagnóstico con formato condicional, mapa de calor pan × día |
| **2 · Difuntos** | Objetivo 2 | Curva de guaguas horneadas y vendidas, pan horneado vs. panes agotados en temporada, mix de sabores |
| **3 · Tarde** | Objetivo 3 | Tabla por jornada, mix de categorías por turno, % de cada pan vendido en la mañana |
| **Cubo OLAP** | Exploración | Matriz con jerarquías y árbol de descomposición |
| **Calidad** | Confianza en el dato | Filas rechazadas por motivo y detalle auditable |

### Objetivo 1 — Hornada vs. demanda
![Hornada vs demanda](docs/img/02_hornada.png)

### Objetivo 2 — Temporada de Difuntos
![Temporada de Difuntos](docs/img/03_difuntos.png)

### Objetivo 3 — Turno de la tarde
![Turno de la tarde](docs/img/04_turno_tarde.png)

### Calidad de datos
![Calidad de datos](docs/img/06_calidad.png)

---

## 9. Análisis OLAP

El modelo se explora como un cubo con dos jerarquías:

- **Calendario:** Mes → Semana → Fecha (`dim_tiempo`)
- **Catálogo:** Categoría → Producto (`dim_producto`)

![Cubo OLAP](docs/img/05_cubo_olap.png)

| Operación | Cómo se hace en el dashboard | Ejemplo |
|---|---|---|
| **Drill-down** | Expandir la matriz de Categoría a Producto, o de Mes a Semana y Fecha | Pan ($2.599,91) → Molde ($385,45), Empanada de queso ($339,50)… |
| **Roll-up** | Contraer los niveles de la jerarquía | De fechas a semanas: la semana 45 (2–8 nov) factura $1.955,60 |
| **Slice** | Filtrar una sola jornada | Solo Tarde: $3.268,23 |
| **Dice** | Combinar varios filtros | Tarde + Efectivo: $1.664,32 |
| **Pivot** | Árbol de descomposición, que reordena las dimensiones a voluntad | Ingreso por tipo de promoción → producto → jornada |

Las mismas operaciones se replican en SQL con `GROUP BY ROLLUP` y `GROUPING SETS` (consultas OLAP de `sql/03_consultas_objetivos.sql`):

```sql
-- Roll-up Categoría → Producto con subtotales
SELECT COALESCE(pr.categoria, '** TOTAL **') AS categoria,
       COALESCE(pr.producto,  '  subtotal')  AS producto,
       SUM(v.cantidad) AS unidades, SUM(v.valor) AS ingreso
FROM dw.hecho_ventas v JOIN dw.dim_producto pr USING (id_producto)
GROUP BY ROLLUP (pr.categoria, pr.producto)
ORDER BY pr.categoria NULLS LAST, ingreso DESC;

-- Dice jornada × forma de pago con todos los subtotales
SELECT COALESCE(j.jornada, 'TODAS') AS jornada,
       COALESCE(f.forma_pago, 'TODAS') AS forma_pago,
       SUM(v.valor) AS ingreso
FROM dw.hecho_ventas v
JOIN dw.dim_jornada j USING (id_jornada)
JOIN dw.dim_forma_pago f USING (id_forma_pago)
GROUP BY CUBE (j.jornada, f.forma_pago);
```

| Jornada \ Pago | Efectivo | Transferencia | Total |
|---|---:|---:|---:|
| Mañana | $4.760,78 | $3.439,45 | $8.200,23 |
| Tarde | $1.664,32 | $1.603,91 | $3.268,23 |
| **Total** | **$6.425,10** | **$5.043,36** | **$11.468,46** |

---

## 10. Insights y recomendaciones

### Insights

1. **El pan mueve volumen, pero no es lo que más factura.** Representa el 70 % de las unidades vendidas y solo el 22,7 % del ingreso. Los desayunos (29,1 %) y la temporada (27,1 %) facturan más.
2. **La hornada está desbalanceada en las dos direcciones.** Cinco panes sobran sistemáticamente (merma de 24 a 40 %), mientras otros siete se agotan en más de la mitad de los días con merma baja. La misma capacidad de horno está mal repartida.
3. **La merma cuesta casi una quinta parte de lo que factura el pan:** $455,82 en dos meses, el 18,5 % de la venta de la categoría.
4. **Lo que se agota también cuesta.** El Cachito se agota 3 de cada 4 días y deja de vender unas 278 unidades.
5. **Difuntos es la temporada más importante del período.** Del 20 de octubre al 8 de noviembre el ingreso diario sube un 69 % y los productos de temporada aportan el 46 % de lo facturado. Solo el 2 de noviembre se venden 445 guaguas.
6. **En plena temporada el horno no alcanza.** Del 1 al 3 de noviembre la hornada de pan regular cae casi a la mitad y 12 panes se agotan cada día.
7. **El problema de la tarde es de surtido, no de clientes que gasten poco.** El ticket medio es igual en los dos turnos, pero hasta el 80 % del pan ya se vendió al mediodía.

### Recomendaciones

| # | Recomendación | Basada en | Impacto esperado |
|---|---|---|---|
| 1 | **Reasignar horno**: bajar la hornada de Ajonjolí, Dulce, Injerto, Yema e Integral, y subir Cachito, Empanada de queso, Enrollado, Ambato, Gusanito, Molde y Pan de chocolate. Usar la tabla de **hornada sugerida por día** (consulta 1.2). | Objetivo 1 | Menos merma (hasta $455 cada dos meses) y menos ventas perdidas |
| 2 | **Hornear según el día**: recortar sobre todo los jueves (18,1 % de merma) y domingos (16,8 %); el lunes es el día mejor ajustado (9,7 %). | Objetivo 1 | Ajustar la oferta a la demanda real de cada día |
| 3 | **Revisar el Bohemio**: se agota el 76 % de los días y aun así sobra el 24 %. Su demanda es errática; conviene hornearlo solo bajo pedido. | Objetivo 1 | Eliminar una merma impredecible |
| 4 | **Arrancar la producción de guaguas el 20 de octubre** y escalarla desde el 29 de octubre, cuando la venta diaria supera las 100 unidades. | Objetivo 2 | Llegar al pico con producto, sin sobrestock temprano |
| 5 | **Reducir la guayaba** (sobra el 13 %) y mantener el chocolate como sabor principal. | Objetivo 2 | Menos sobrante de guaguas |
| 6 | **Reservar capacidad de horno para el pan regular** del 31 de octubre al 3 de noviembre: un turno de horneado adicional o una hornada temprana de pan antes de las guaguas. | Objetivo 2 | Evitar que 12 panes se agoten en los días de más clientes |
| 7 | **Mantener la tarde y agregar una segunda hornada corta al mediodía** de los panes que se agotan. Reforzar la oferta de pastelería, que ya vende más en la tarde. | Objetivo 3 | Vender pan a los clientes de la tarde, que hoy se van sin él |
| 8 | **Digitalizar el registro** (una planilla o un punto de venta simple) para eliminar los cuadres de caja mezclados, las grafías distintas y las cantidades ilegibles. | Calidad | Datos confiables sin limpieza manual |

---

## 11. Estructura del repositorio y cómo reproducirlo

```
proyecto_bi/
├── README.md
├── datos/
│   ├── ventas_el_legado.csv
│   ├── produccion_el_legado.csv
│   └── catalogo_productos.csv
├── sql/
│   ├── 01_modelo_dimensional.sql
│   ├── 02_carga_staging_a_dw.sql
│   ├── 03_consultas_objetivos.sql
│   └── 04_scripts_del_job.sql
├── etl/
│   ├── 01_carga_staging.ktr
│   ├── 02_dimensiones.ktr
│   ├── 03_hecho_ventas.ktr
│   ├── 04_hecho_produccion.ktr
│   └── job_el_legado.kjb
├── powerbi/
│   ├── el_legado.pbip
│   ├── el_legado.Report/
│   └── el_legado.SemanticModel/
└── docs/img/            capturas del dashboard
```

### Pasos para reproducir

1. **PostgreSQL:** crear la base `el_legado` y ejecutar `sql/01_modelo_dimensional.sql`.
2. **Pentaho:** abrir `etl/job_el_legado.kjb` en Spoon. Ajustar la conexión `el_legado` (localhost:5432) y la ruta de los CSV en los pasos *CSV file input*, y ejecutar el Job (F9). Debe terminar en `Job finished successfully`.
3. **Verificar:** `hecho_ventas` = 6.956, `hecho_produccion` = 1.014, `stg.rechazos` = 469.
4. **Power BI:** abrir `powerbi/el_legado.pbip`, ingresar las credenciales de PostgreSQL y pulsar **Actualizar**. El proyecto no guarda datos en el repositorio: se cargan desde la base.
5. **Consultas:** ejecutar `sql/03_consultas_objetivos.sql` para obtener las tablas de la sección 7.
