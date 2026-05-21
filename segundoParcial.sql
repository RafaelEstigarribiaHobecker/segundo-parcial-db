--
-- PostgreSQL database dump
--

\restrict 07hDQDpUfdpgI1rDXz7BMAZwKYXGZAboU6XobrD7dOdrdeOhLmt2wE3pGRs8sip

-- Dumped from database version 16.12
-- Dumped by pg_dump version 16.12

-- Started on 2026-05-20 21:17:26

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 243 (class 1255 OID 32950)
-- Name: fn_auditoria(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_auditoria() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_usuario TEXT;
BEGIN
    v_usuario := COALESCE(NULLIF(current_setting('role', true), 'none'), SESSION_USER);

    IF TG_OP = 'INSERT' THEN
        INSERT INTO public.Auditoria (
            tabla_afectada,
            operacion,
            usuario_bd,
            datos_nuevos
        )
        VALUES (
            TG_TABLE_NAME,
            TG_OP,
            v_usuario,
            to_jsonb(NEW)
        );

        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO public.Auditoria (
            tabla_afectada,
            operacion,
            usuario_bd,
            datos_anteriores,
            datos_nuevos
        )
        VALUES (
            TG_TABLE_NAME,
            TG_OP,
            v_usuario,
            to_jsonb(OLD),
            to_jsonb(NEW)
        );

        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO public.Auditoria (
            tabla_afectada,
            operacion,
            usuario_bd,
            datos_anteriores
        )
        VALUES (
            TG_TABLE_NAME,
            TG_OP,
            v_usuario,
            to_jsonb(OLD)
        );

        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$$;


ALTER FUNCTION public.fn_auditoria() OWNER TO postgres;

--
-- TOC entry 244 (class 1255 OID 32951)
-- Name: pa_generar_cuotas(date, numeric, numeric); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pa_generar_cuotas(IN p_fecha_vencimiento date, IN p_monto_base numeric, IN p_monto_mora numeric DEFAULT 0)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_asociado RECORD;
    v_id_operacion INTEGER;
    v_cantidad_generada INTEGER := 0;
BEGIN
    -- Validación básica
    IF p_monto_base <= 0 THEN
        RAISE EXCEPTION 'El monto base debe ser mayor a 0';
    END IF;

    IF p_monto_mora < 0 THEN
        RAISE EXCEPTION 'El monto de mora no puede ser negativo';
    END IF;

    -- Obtener el próximo id_operacion disponible
    SELECT COALESCE(MAX(id_operacion), 0) + 1
    INTO v_id_operacion
    FROM Operacion;

    -- Recorrer todos los asociados
    FOR v_asociado IN
        SELECT ci
        FROM Asociado
    LOOP
        -- Evitar generar dos cuotas sociales para el mismo asociado
        -- con la misma fecha de vencimiento
        IF NOT EXISTS (
            SELECT 1
            FROM Operacion o
            JOIN CuotaSocial cs
                ON o.id_operacion = cs.id_operacion
            WHERE o.ci = v_asociado.ci
              AND cs.fecha_vencimiento = p_fecha_vencimiento
        ) THEN

            -- Crear operación
            INSERT INTO Operacion (
                id_operacion,
                ci
            )
            VALUES (
                v_id_operacion,
                v_asociado.ci
            );

            -- Crear cuota social
            INSERT INTO CuotaSocial (
                id_operacion,
                fecha_vencimiento,
                monto_mora,
                monto_base,
                estado
            )
            VALUES (
                v_id_operacion,
                p_fecha_vencimiento,
                p_monto_mora,
                p_monto_base,
                'pendiente'
            );

            v_cantidad_generada := v_cantidad_generada + 1;
            v_id_operacion := v_id_operacion + 1;
        END IF;
    END LOOP;

    RAISE NOTICE 'Cuotas sociales generadas: %', v_cantidad_generada;
END;
$$;


ALTER PROCEDURE public.pa_generar_cuotas(IN p_fecha_vencimiento date, IN p_monto_base numeric, IN p_monto_mora numeric) OWNER TO postgres;

--
-- TOC entry 245 (class 1255 OID 32952)
-- Name: pa_generar_planpago(numeric, numeric, integer); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pa_generar_planpago(IN p_monto_credito numeric, IN p_interes_anual numeric, IN p_plazo_meses integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_interes_total NUMERIC(12,2);
    v_monto_final NUMERIC(12,2);
    v_monto_cuota NUMERIC(12,2);
    v_saldo_restante NUMERIC(12,2);
    v_nro_cuota INTEGER;
BEGIN
    -- Validaciones
    IF p_monto_credito <= 0 THEN
        RAISE EXCEPTION 'El monto del crédito debe ser mayor a 0';
    END IF;

    IF p_interes_anual < 0 THEN
        RAISE EXCEPTION 'El interés anual no puede ser negativo';
    END IF;

    IF p_plazo_meses <= 0 THEN
        RAISE EXCEPTION 'El plazo en meses debe ser mayor a 0';
    END IF;

    -- Cálculo lineal
    v_interes_total := ROUND(
        p_monto_credito * (p_interes_anual / 100) * (p_plazo_meses::NUMERIC / 12),
        2
    );

    v_monto_final := ROUND(p_monto_credito + v_interes_total, 2);

    v_monto_cuota := ROUND(v_monto_final / p_plazo_meses, 2);

    -- Crear tabla temporal para mostrar el plan de pago
    DROP TABLE IF EXISTS tmp_plan_pago;

    CREATE TEMP TABLE tmp_plan_pago (
        nro_cuota INTEGER,
        fecha_vencimiento DATE,
        monto_credito NUMERIC(12,2),
        interes_anual NUMERIC(5,2),
        interes_total NUMERIC(12,2),
        monto_final NUMERIC(12,2),
        monto_cuota NUMERIC(12,2),
        saldo_restante NUMERIC(12,2)
    );

    -- Generar cuotas
    FOR v_nro_cuota IN 1..p_plazo_meses LOOP

        v_saldo_restante := ROUND(v_monto_final - (v_monto_cuota * v_nro_cuota), 2);

        IF v_saldo_restante < 0 THEN
            v_saldo_restante := 0;
        END IF;

        INSERT INTO tmp_plan_pago (
            nro_cuota,
            fecha_vencimiento,
            monto_credito,
            interes_anual,
            interes_total,
            monto_final,
            monto_cuota,
            saldo_restante
        )
        VALUES (
            v_nro_cuota,
            CURRENT_DATE + (v_nro_cuota || ' month')::INTERVAL,
            p_monto_credito,
            p_interes_anual,
            v_interes_total,
            v_monto_final,
            v_monto_cuota,
            v_saldo_restante
        );

    END LOOP;

    RAISE NOTICE 'Plan de pago generado correctamente';
    RAISE NOTICE 'Monto crédito: %', p_monto_credito;
    RAISE NOTICE 'Interés total: %', v_interes_total;
    RAISE NOTICE 'Monto final: %', v_monto_final;
    RAISE NOTICE 'Monto por cuota: %', v_monto_cuota;
END;
$$;


ALTER PROCEDURE public.pa_generar_planpago(IN p_monto_credito numeric, IN p_interes_anual numeric, IN p_plazo_meses integer) OWNER TO postgres;

--
-- TOC entry 246 (class 1255 OID 32953)
-- Name: pa_rpt_op_gral(date, date); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date)
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- Validaciones
    IF p_fecha_desde IS NULL OR p_fecha_hasta IS NULL THEN
        RAISE EXCEPTION 'Las fechas no pueden ser nulas';
    END IF;

    IF p_fecha_desde > p_fecha_hasta THEN
        RAISE EXCEPTION 'La fecha desde no puede ser mayor que la fecha hasta';
    END IF;

    -- Crear reporte temporal
    DROP TABLE IF EXISTS tmp_rpt_op_gral;

    CREATE TEMP TABLE tmp_rpt_op_gral AS
    SELECT
        cr.id_operacion,
        a.ci,
        a.nombre,
        a.apellido,
        cr.monto_aprobado,
        cr.tasa_interes,
        cr.cantidad_cuotas,
        cr.destino_credito,
        cr.fecha_desembolso,
        cr.estado AS estado_credito,
        COALESCE(SUM(comp.monto), 0) AS total_pagado
    FROM Credito cr
    JOIN Operacion o
        ON cr.id_operacion = o.id_operacion
    JOIN Asociado a
        ON o.ci = a.ci
    LEFT JOIN Pago p
        ON cr.id_operacion = p.id_operacion
    LEFT JOIN Comprobante comp
        ON p.id_pago = comp.id_pago
    WHERE cr.fecha_desembolso BETWEEN p_fecha_desde AND p_fecha_hasta
    GROUP BY
        cr.id_operacion,
        a.ci,
        a.nombre,
        a.apellido,
        cr.monto_aprobado,
        cr.tasa_interes,
        cr.cantidad_cuotas,
        cr.destino_credito,
        cr.fecha_desembolso,
        cr.estado
    ORDER BY cr.fecha_desembolso;

    RAISE NOTICE 'Reporte general de operaciones de crédito generado correctamente';
END;
$$;


ALTER PROCEDURE public.pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date) OWNER TO postgres;

--
-- TOC entry 247 (class 1255 OID 32954)
-- Name: pa_rpt_op_socio(date, date, integer); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer)
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- Validaciones
    IF p_fecha_desde IS NULL OR p_fecha_hasta IS NULL THEN
        RAISE EXCEPTION 'Las fechas no pueden ser nulas';
    END IF;

    IF p_fecha_desde > p_fecha_hasta THEN
        RAISE EXCEPTION 'La fecha desde no puede ser mayor que la fecha hasta';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM Asociado
        WHERE ci = p_ci
    ) THEN
        RAISE EXCEPTION 'No existe un asociado con CI %', p_ci;
    END IF;

    -- Crear reporte temporal
    DROP TABLE IF EXISTS tmp_rpt_op_socio;

    CREATE TEMP TABLE tmp_rpt_op_socio AS
    SELECT
        cr.id_operacion,
        a.ci,
        a.nombre,
        a.apellido,
        cr.monto_aprobado,
        cr.tasa_interes,
        cr.cantidad_cuotas,
        cr.destino_credito,
        cr.fecha_desembolso,
        cr.estado AS estado_credito,
        COALESCE(SUM(comp.monto), 0) AS total_pagado
    FROM Credito cr
    JOIN Operacion o
        ON cr.id_operacion = o.id_operacion
    JOIN Asociado a
        ON o.ci = a.ci
    LEFT JOIN Pago p
        ON cr.id_operacion = p.id_operacion
    LEFT JOIN Comprobante comp
        ON p.id_pago = comp.id_pago
    WHERE cr.fecha_desembolso BETWEEN p_fecha_desde AND p_fecha_hasta
      AND a.ci = p_ci
    GROUP BY
        cr.id_operacion,
        a.ci,
        a.nombre,
        a.apellido,
        cr.monto_aprobado,
        cr.tasa_interes,
        cr.cantidad_cuotas,
        cr.destino_credito,
        cr.fecha_desembolso,
        cr.estado
    ORDER BY cr.fecha_desembolso;

    RAISE NOTICE 'Reporte de operaciones de crédito por socio generado correctamente';
END;
$$;


ALTER PROCEDURE public.pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer) OWNER TO postgres;

--
-- TOC entry 242 (class 1255 OID 32955)
-- Name: pa_rpt_pagos_socio(integer); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pa_rpt_pagos_socio(IN p_id_operacion integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_cantidad_pagos INTEGER;
BEGIN
    -- Validar que la operación exista como crédito
    IF NOT EXISTS (
        SELECT 1
        FROM Credito
        WHERE id_operacion = p_id_operacion
    ) THEN
        RAISE EXCEPTION 'La operación % no corresponde a una operación de crédito existente', p_id_operacion;
    END IF;

    -- Crear reporte temporal
    DROP TABLE IF EXISTS tmp_rpt_pagos_socio;

    CREATE TEMP TABLE tmp_rpt_pagos_socio AS
    SELECT
        cr.id_operacion,
        a.ci,
        a.nombre,
        a.apellido,

        cr.monto_aprobado,
        cr.tasa_interes,
        cr.cantidad_cuotas,
        cr.destino_credito,
        cr.fecha_desembolso,
        cr.estado AS estado_credito,

        p.id_pago,
        p.estado AS estado_pago,
        p.metodo_pago,

        comp.id_comprobante,
        comp.fecha_emision,
        comp.monto AS monto_pagado,

        CASE
            WHEN fe.id_comprobante IS NOT NULL THEN 'Factura Electronica'
            WHEN re.id_comprobante IS NOT NULL THEN 'Recibo Electronico'
            ELSE 'Sin tipo de comprobante'
        END AS tipo_comprobante,

        COALESCE(fe.nro_factura, re.nro_recibo, 'Sin numero') AS nro_comprobante

    FROM Credito cr
    JOIN Operacion o
        ON cr.id_operacion = o.id_operacion
    JOIN Asociado a
        ON o.ci = a.ci
    JOIN Pago p
        ON cr.id_operacion = p.id_operacion
    LEFT JOIN Comprobante comp
        ON p.id_pago = comp.id_pago
    LEFT JOIN FacturaElectronica fe
        ON comp.id_comprobante = fe.id_comprobante
    LEFT JOIN ReciboElectronico re
        ON comp.id_comprobante = re.id_comprobante
    WHERE cr.id_operacion = p_id_operacion
    ORDER BY comp.fecha_emision, p.id_pago;

    SELECT COUNT(*)
    INTO v_cantidad_pagos
    FROM tmp_rpt_pagos_socio;

    RAISE NOTICE 'Reporte de pagos generado correctamente. Pagos encontrados: %', v_cantidad_pagos;
END;
$$;


ALTER PROCEDURE public.pa_rpt_pagos_socio(IN p_id_operacion integer) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 215 (class 1259 OID 32956)
-- Name: aporte; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.aporte (
    id_operacion integer NOT NULL,
    monto_aporte numeric(15,2) NOT NULL,
    tipo_aporte character varying(50) NOT NULL,
    fecha_aporte timestamp without time zone NOT NULL,
    estado character varying(30) NOT NULL
);


ALTER TABLE public.aporte OWNER TO postgres;

--
-- TOC entry 216 (class 1259 OID 32959)
-- Name: asociado; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.asociado (
    ci integer NOT NULL,
    apellido character varying(40) NOT NULL,
    nombre character varying(40) NOT NULL,
    ruc character varying(40),
    email character varying(100),
    direccion character varying(100) NOT NULL,
    fecha_nacimiento date NOT NULL
);


ALTER TABLE public.asociado OWNER TO postgres;

--
-- TOC entry 217 (class 1259 OID 32962)
-- Name: auditoria; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.auditoria (
    id_auditoria integer NOT NULL,
    tabla_afectada character varying(100) NOT NULL,
    operacion character varying(20) NOT NULL,
    fecha_hora timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    usuario_bd character varying(100) NOT NULL,
    datos_anteriores jsonb,
    datos_nuevos jsonb
);


ALTER TABLE public.auditoria OWNER TO postgres;

--
-- TOC entry 218 (class 1259 OID 32968)
-- Name: auditoria_id_auditoria_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.auditoria_id_auditoria_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.auditoria_id_auditoria_seq OWNER TO postgres;

--
-- TOC entry 5012 (class 0 OID 0)
-- Dependencies: 218
-- Name: auditoria_id_auditoria_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.auditoria_id_auditoria_seq OWNED BY public.auditoria.id_auditoria;


--
-- TOC entry 219 (class 1259 OID 32969)
-- Name: comprobante; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.comprobante (
    id_comprobante integer NOT NULL,
    fecha_emision date NOT NULL,
    monto numeric(12,2) NOT NULL,
    id_pago integer NOT NULL
);


ALTER TABLE public.comprobante OWNER TO postgres;

--
-- TOC entry 220 (class 1259 OID 32972)
-- Name: credito; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.credito (
    id_operacion integer NOT NULL,
    cantidad_cuotas integer NOT NULL,
    monto_aprobado numeric(12,2) NOT NULL,
    tasa_interes numeric(5,2) NOT NULL,
    destino_credito character varying(100) NOT NULL,
    fecha_desembolso date NOT NULL,
    estado character varying(30) NOT NULL
);


ALTER TABLE public.credito OWNER TO postgres;

--
-- TOC entry 221 (class 1259 OID 32975)
-- Name: cuotasocial; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.cuotasocial (
    id_operacion integer NOT NULL,
    fecha_vencimiento date NOT NULL,
    monto_mora numeric(12,2) NOT NULL,
    monto_base numeric(12,2) NOT NULL,
    estado character varying(30) NOT NULL
);


ALTER TABLE public.cuotasocial OWNER TO postgres;

--
-- TOC entry 222 (class 1259 OID 32978)
-- Name: empresa; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.empresa (
    id_empresa integer NOT NULL,
    nombre_empresa character varying(100) NOT NULL,
    ruc_empresa character varying(100) NOT NULL
);


ALTER TABLE public.empresa OWNER TO postgres;

--
-- TOC entry 223 (class 1259 OID 32981)
-- Name: facturaelectronica; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.facturaelectronica (
    id_comprobante integer NOT NULL,
    nro_factura character varying(30) NOT NULL,
    timbrado character varying(100) NOT NULL,
    iva_5 numeric(5,2) NOT NULL,
    iva_10 numeric(5,2) NOT NULL
);


ALTER TABLE public.facturaelectronica OWNER TO postgres;

--
-- TOC entry 224 (class 1259 OID 32984)
-- Name: operacion; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.operacion (
    id_operacion integer NOT NULL,
    ci integer NOT NULL
);


ALTER TABLE public.operacion OWNER TO postgres;

--
-- TOC entry 225 (class 1259 OID 32987)
-- Name: pago; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pago (
    id_pago integer NOT NULL,
    estado character varying(30) NOT NULL,
    metodo_pago character varying(50) NOT NULL,
    id_servicio_asociado integer NOT NULL,
    id_operacion integer NOT NULL
);


ALTER TABLE public.pago OWNER TO postgres;

--
-- TOC entry 226 (class 1259 OID 32990)
-- Name: pago_id_pago_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.pago_id_pago_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.pago_id_pago_seq OWNER TO postgres;

--
-- TOC entry 5021 (class 0 OID 0)
-- Dependencies: 226
-- Name: pago_id_pago_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.pago_id_pago_seq OWNED BY public.pago.id_pago;


--
-- TOC entry 227 (class 1259 OID 32991)
-- Name: reciboelectronico; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reciboelectronico (
    id_comprobante integer NOT NULL,
    nro_recibo character varying(30) NOT NULL,
    concepto character varying(100) NOT NULL
);


ALTER TABLE public.reciboelectronico OWNER TO postgres;

--
-- TOC entry 228 (class 1259 OID 32994)
-- Name: servicios; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.servicios (
    id_servicio_asociado integer NOT NULL,
    monto_mora numeric(12,2) NOT NULL,
    monto_base numeric(12,2) NOT NULL,
    fecha_vencimiento date NOT NULL,
    estado character varying(30) NOT NULL,
    ci integer NOT NULL,
    id_empresa integer NOT NULL
);


ALTER TABLE public.servicios OWNER TO postgres;

--
-- TOC entry 229 (class 1259 OID 32997)
-- Name: servicios_id_servicio_asociado_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.servicios_id_servicio_asociado_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.servicios_id_servicio_asociado_seq OWNER TO postgres;

--
-- TOC entry 5025 (class 0 OID 0)
-- Dependencies: 229
-- Name: servicios_id_servicio_asociado_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.servicios_id_servicio_asociado_seq OWNED BY public.servicios.id_servicio_asociado;


--
-- TOC entry 230 (class 1259 OID 32998)
-- Name: telefono; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.telefono (
    ci integer NOT NULL,
    numero character varying(100) NOT NULL
);


ALTER TABLE public.telefono OWNER TO postgres;

--
-- TOC entry 4791 (class 2604 OID 33001)
-- Name: auditoria id_auditoria; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria ALTER COLUMN id_auditoria SET DEFAULT nextval('public.auditoria_id_auditoria_seq'::regclass);


--
-- TOC entry 4793 (class 2604 OID 33002)
-- Name: pago id_pago; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago ALTER COLUMN id_pago SET DEFAULT nextval('public.pago_id_pago_seq'::regclass);


--
-- TOC entry 4794 (class 2604 OID 33003)
-- Name: servicios id_servicio_asociado; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.servicios ALTER COLUMN id_servicio_asociado SET DEFAULT nextval('public.servicios_id_servicio_asociado_seq'::regclass);


--
-- TOC entry 4981 (class 0 OID 32956)
-- Dependencies: 215
-- Data for Name: aporte; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.aporte (id_operacion, monto_aporte, tipo_aporte, fecha_aporte, estado) FROM stdin;
7	300000.00	extraordinario	2026-05-18 10:30:00	confirmado
\.


--
-- TOC entry 4982 (class 0 OID 32959)
-- Dependencies: 216
-- Data for Name: asociado; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.asociado (ci, apellido, nombre, ruc, email, direccion, fecha_nacimiento) FROM stdin;
1234567	Gonzalez	Carlos	1234567-8	carlos.gonzalez@email.com	Av. España 123	1990-05-12
2345678	Martinez	Lucia	2345678-9	lucia.martinez@email.com	Mcal. Lopez 456	1988-09-20
3456789	Benitez	Jose	3456789-0	jose.benitez@email.com	San Martin 789	1995-01-15
4567890	Fernandez	Ana	4567890-1	ana.fernandez@email.com	Eusebio Ayala 321	1992-11-03
\.


--
-- TOC entry 4983 (class 0 OID 32962)
-- Dependencies: 217
-- Data for Name: auditoria; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.auditoria (id_auditoria, tabla_afectada, operacion, fecha_hora, usuario_bd, datos_anteriores, datos_nuevos) FROM stdin;
1	credito	INSERT	2026-05-18 16:43:35.674948	postgres	\N	{"estado": "activo", "id_operacion": 16, "tasa_interes": 11.50, "monto_aprobado": 3500000.00, "cantidad_cuotas": 10, "destino_credito": "Compra de motocicleta", "fecha_desembolso": "2026-05-18"}
2	credito	UPDATE	2026-05-18 16:44:42.418011	postgres	{"estado": "activo", "id_operacion": 16, "tasa_interes": 11.50, "monto_aprobado": 3500000.00, "cantidad_cuotas": 10, "destino_credito": "Compra de motocicleta", "fecha_desembolso": "2026-05-18"}	{"estado": "cancelado", "id_operacion": 16, "tasa_interes": 11.50, "monto_aprobado": 4000000.00, "cantidad_cuotas": 10, "destino_credito": "Compra de motocicleta", "fecha_desembolso": "2026-05-18"}
3	cuotasocial	INSERT	2026-05-18 19:34:57.583396	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 17, "fecha_vencimiento": "2026-08-30"}
4	cuotasocial	INSERT	2026-05-18 19:34:57.583396	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 18, "fecha_vencimiento": "2026-08-30"}
5	cuotasocial	INSERT	2026-05-18 19:34:57.583396	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 19, "fecha_vencimiento": "2026-08-30"}
6	cuotasocial	INSERT	2026-05-18 19:34:57.583396	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 20, "fecha_vencimiento": "2026-08-30"}
7	cuotasocial	INSERT	2026-05-18 19:46:43.192869	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 21, "fecha_vencimiento": "2026-11-30"}
8	cuotasocial	INSERT	2026-05-18 19:46:43.192869	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 22, "fecha_vencimiento": "2026-11-30"}
9	cuotasocial	INSERT	2026-05-18 19:46:43.192869	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 23, "fecha_vencimiento": "2026-11-30"}
10	cuotasocial	INSERT	2026-05-18 19:46:43.192869	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 24, "fecha_vencimiento": "2026-11-30"}
11	pago	INSERT	2026-05-18 20:19:08.584164	postgres	\N	{"estado": "REALIZADO", "id_pago": 6, "metodo_pago": "EFECTIVO", "id_operacion": 14, "id_servicio_asociado": 1}
12	pago	INSERT	2026-05-18 20:19:08.584164	postgres	\N	{"estado": "REALIZADO", "id_pago": 7, "metodo_pago": "TRANSFERENCIA", "id_operacion": 15, "id_servicio_asociado": 2}
13	cuotasocial	INSERT	2026-05-18 20:29:06.126527	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 25, "fecha_vencimiento": "2026-09-30"}
14	cuotasocial	INSERT	2026-05-18 20:29:06.126527	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 26, "fecha_vencimiento": "2026-09-30"}
15	cuotasocial	INSERT	2026-05-18 20:29:06.126527	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 27, "fecha_vencimiento": "2026-09-30"}
16	cuotasocial	INSERT	2026-05-18 20:29:06.126527	postgres	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 28, "fecha_vencimiento": "2026-09-30"}
17	cuotasocial	INSERT	2026-05-18 20:31:09.240442	rol_admin_sistema	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 29, "fecha_vencimiento": "2026-10-30"}
18	cuotasocial	INSERT	2026-05-18 20:31:09.240442	rol_admin_sistema	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 30, "fecha_vencimiento": "2026-10-30"}
19	cuotasocial	INSERT	2026-05-18 20:31:09.240442	rol_admin_sistema	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 31, "fecha_vencimiento": "2026-10-30"}
20	cuotasocial	INSERT	2026-05-18 20:31:09.240442	rol_admin_sistema	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 32, "fecha_vencimiento": "2026-10-30"}
21	cuotasocial	INSERT	2026-05-18 20:33:22.861273	rol_cuotas_sociales	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 33, "fecha_vencimiento": "2026-10-31"}
22	cuotasocial	INSERT	2026-05-18 20:33:22.861273	rol_cuotas_sociales	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 34, "fecha_vencimiento": "2026-10-31"}
23	cuotasocial	INSERT	2026-05-18 20:33:22.861273	rol_cuotas_sociales	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 35, "fecha_vencimiento": "2026-10-31"}
24	cuotasocial	INSERT	2026-05-18 20:33:22.861273	rol_cuotas_sociales	\N	{"estado": "pendiente", "monto_base": 50000.00, "monto_mora": 0.00, "id_operacion": 36, "fecha_vencimiento": "2026-10-31"}
\.


--
-- TOC entry 4985 (class 0 OID 32969)
-- Dependencies: 219
-- Data for Name: comprobante; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.comprobante (id_comprobante, fecha_emision, monto, id_pago) FROM stdin;
1	2026-05-18	155000.00	1
2	2026-05-18	88000.00	2
3	2026-05-18	120000.00	3
4	2026-05-18	207000.00	4
5	2026-05-18	468750.00	5
\.


--
-- TOC entry 4986 (class 0 OID 32972)
-- Dependencies: 220
-- Data for Name: credito; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.credito (id_operacion, cantidad_cuotas, monto_aprobado, tasa_interes, destino_credito, fecha_desembolso, estado) FROM stdin;
8	12	5000000.00	12.50	Compra de electrodomesticos	2026-05-15	activo
13	6	2500000.00	10.00	Compra de materiales	2026-04-10	activo
14	18	8000000.00	13.50	Refacción de vivienda	2026-06-20	activo
15	12	3500000.00	11.00	Compra de motocicleta	2025-12-15	cancelado
16	10	4000000.00	11.50	Compra de motocicleta	2026-05-18	cancelado
\.


--
-- TOC entry 4987 (class 0 OID 32975)
-- Dependencies: 221
-- Data for Name: cuotasocial; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.cuotasocial (id_operacion, fecha_vencimiento, monto_mora, monto_base, estado) FROM stdin;
5	2026-06-05	0.00	50000.00	pendiente
6	2026-06-05	2500.00	50000.00	vencido
9	2026-06-30	0.00	50000.00	pendiente
10	2026-06-30	0.00	50000.00	pendiente
11	2026-06-30	0.00	50000.00	pendiente
12	2026-06-30	0.00	50000.00	pendiente
17	2026-08-30	0.00	50000.00	pendiente
18	2026-08-30	0.00	50000.00	pendiente
19	2026-08-30	0.00	50000.00	pendiente
20	2026-08-30	0.00	50000.00	pendiente
21	2026-11-30	0.00	50000.00	pendiente
22	2026-11-30	0.00	50000.00	pendiente
23	2026-11-30	0.00	50000.00	pendiente
24	2026-11-30	0.00	50000.00	pendiente
25	2026-09-30	0.00	50000.00	pendiente
26	2026-09-30	0.00	50000.00	pendiente
27	2026-09-30	0.00	50000.00	pendiente
28	2026-09-30	0.00	50000.00	pendiente
29	2026-10-30	0.00	50000.00	pendiente
30	2026-10-30	0.00	50000.00	pendiente
31	2026-10-30	0.00	50000.00	pendiente
32	2026-10-30	0.00	50000.00	pendiente
33	2026-10-31	0.00	50000.00	pendiente
34	2026-10-31	0.00	50000.00	pendiente
35	2026-10-31	0.00	50000.00	pendiente
36	2026-10-31	0.00	50000.00	pendiente
\.


--
-- TOC entry 4988 (class 0 OID 32978)
-- Dependencies: 222
-- Data for Name: empresa; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.empresa (id_empresa, nombre_empresa, ruc_empresa) FROM stdin;
1	ANDE	80009735-4
2	ESSAP	80012345-6
3	Tigo Paraguay	80045678-9
\.


--
-- TOC entry 4989 (class 0 OID 32981)
-- Dependencies: 223
-- Data for Name: facturaelectronica; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.facturaelectronica (id_comprobante, nro_factura, timbrado, iva_5, iva_10) FROM stdin;
3	FAC-001	TIMB-2026-001	0.00	909.09
4	FAC-002	TIMB-2026-002	0.00	818.18
\.


--
-- TOC entry 4990 (class 0 OID 32984)
-- Dependencies: 224
-- Data for Name: operacion; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.operacion (id_operacion, ci) FROM stdin;
1	1234567
2	2345678
3	3456789
4	4567890
5	1234567
6	2345678
7	3456789
8	4567890
9	1234567
10	2345678
11	3456789
12	4567890
13	1234567
14	2345678
15	3456789
16	1234567
17	1234567
18	2345678
19	3456789
20	4567890
21	1234567
22	2345678
23	3456789
24	4567890
25	1234567
26	2345678
27	3456789
28	4567890
29	1234567
30	2345678
31	3456789
32	4567890
33	1234567
34	2345678
35	3456789
36	4567890
\.


--
-- TOC entry 4991 (class 0 OID 32987)
-- Dependencies: 225
-- Data for Name: pago; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.pago (id_pago, estado, metodo_pago, id_servicio_asociado, id_operacion) FROM stdin;
1	confirmado	efectivo	1	1
2	pendiente	transferencia	2	2
3	confirmado	tarjeta	3	3
4	rechazado	billetera	4	4
5	confirmado	transferencia	4	8
6	REALIZADO	EFECTIVO	1	14
7	REALIZADO	TRANSFERENCIA	2	15
\.


--
-- TOC entry 4993 (class 0 OID 32991)
-- Dependencies: 227
-- Data for Name: reciboelectronico; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.reciboelectronico (id_comprobante, nro_recibo, concepto) FROM stdin;
1	REC-001	Pago de servicio ANDE
2	REC-002	Pago de servicio ESSAP
5	REC-CRED-001	Pago de cuota de credito
\.


--
-- TOC entry 4994 (class 0 OID 32994)
-- Dependencies: 228
-- Data for Name: servicios; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.servicios (id_servicio_asociado, monto_mora, monto_base, fecha_vencimiento, estado, ci, id_empresa) FROM stdin;
1	5000.00	150000.00	2026-05-30	pendiente	1234567	1
2	3000.00	85000.00	2026-05-28	pendiente	2345678	2
3	0.00	120000.00	2026-06-10	pagado	3456789	3
4	7000.00	200000.00	2026-05-20	vencido	4567890	1
\.


--
-- TOC entry 4996 (class 0 OID 32998)
-- Dependencies: 230
-- Data for Name: telefono; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.telefono (ci, numero) FROM stdin;
1234567	0981123456
1234567	021555111
2345678	0982222333
3456789	0971444555
4567890	0985666777
\.


--
-- TOC entry 5028 (class 0 OID 0)
-- Dependencies: 218
-- Name: auditoria_id_auditoria_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.auditoria_id_auditoria_seq', 24, true);


--
-- TOC entry 5029 (class 0 OID 0)
-- Dependencies: 226
-- Name: pago_id_pago_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.pago_id_pago_seq', 7, true);


--
-- TOC entry 5030 (class 0 OID 0)
-- Dependencies: 229
-- Name: servicios_id_servicio_asociado_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.servicios_id_servicio_asociado_seq', 4, true);


--
-- TOC entry 4796 (class 2606 OID 33005)
-- Name: aporte aporte_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.aporte
    ADD CONSTRAINT aporte_pk PRIMARY KEY (id_operacion);


--
-- TOC entry 4798 (class 2606 OID 33007)
-- Name: asociado asociado_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.asociado
    ADD CONSTRAINT asociado_pk PRIMARY KEY (ci);


--
-- TOC entry 4800 (class 2606 OID 33009)
-- Name: auditoria auditoria_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria
    ADD CONSTRAINT auditoria_pkey PRIMARY KEY (id_auditoria);


--
-- TOC entry 4804 (class 2606 OID 33011)
-- Name: credito credito_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.credito
    ADD CONSTRAINT credito_pk PRIMARY KEY (id_operacion);


--
-- TOC entry 4806 (class 2606 OID 33013)
-- Name: cuotasocial cuotasocial_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.cuotasocial
    ADD CONSTRAINT cuotasocial_pk PRIMARY KEY (id_operacion);


--
-- TOC entry 4810 (class 2606 OID 33015)
-- Name: facturaelectronica facturaelectronica_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.facturaelectronica
    ADD CONSTRAINT facturaelectronica_pk PRIMARY KEY (id_comprobante);


--
-- TOC entry 4802 (class 2606 OID 33017)
-- Name: comprobante id_comprobante; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.comprobante
    ADD CONSTRAINT id_comprobante PRIMARY KEY (id_comprobante);


--
-- TOC entry 4808 (class 2606 OID 33019)
-- Name: empresa id_empresa; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.empresa
    ADD CONSTRAINT id_empresa PRIMARY KEY (id_empresa);


--
-- TOC entry 4812 (class 2606 OID 33021)
-- Name: operacion id_operacion; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.operacion
    ADD CONSTRAINT id_operacion PRIMARY KEY (id_operacion);


--
-- TOC entry 4820 (class 2606 OID 33023)
-- Name: telefono id_telefono; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.telefono
    ADD CONSTRAINT id_telefono PRIMARY KEY (ci, numero);


--
-- TOC entry 4814 (class 2606 OID 33025)
-- Name: pago pago_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago
    ADD CONSTRAINT pago_pk PRIMARY KEY (id_pago);


--
-- TOC entry 4816 (class 2606 OID 33027)
-- Name: reciboelectronico reciboelectronico_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reciboelectronico
    ADD CONSTRAINT reciboelectronico_pk PRIMARY KEY (id_comprobante);


--
-- TOC entry 4818 (class 2606 OID 33029)
-- Name: servicios servicios_pk; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.servicios
    ADD CONSTRAINT servicios_pk PRIMARY KEY (id_servicio_asociado);


--
-- TOC entry 4833 (class 2620 OID 33030)
-- Name: aporte trg_auditoria_aporte; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditoria_aporte AFTER INSERT OR DELETE OR UPDATE ON public.aporte FOR EACH ROW EXECUTE FUNCTION public.fn_auditoria();


--
-- TOC entry 4834 (class 2620 OID 33031)
-- Name: credito trg_auditoria_credito; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditoria_credito AFTER INSERT OR DELETE OR UPDATE ON public.credito FOR EACH ROW EXECUTE FUNCTION public.fn_auditoria();


--
-- TOC entry 4835 (class 2620 OID 33032)
-- Name: cuotasocial trg_auditoria_cuotasocial; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditoria_cuotasocial AFTER INSERT OR DELETE OR UPDATE ON public.cuotasocial FOR EACH ROW EXECUTE FUNCTION public.fn_auditoria();


--
-- TOC entry 4836 (class 2620 OID 33033)
-- Name: pago trg_auditoria_pago; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditoria_pago AFTER INSERT OR DELETE OR UPDATE ON public.pago FOR EACH ROW EXECUTE FUNCTION public.fn_auditoria();


--
-- TOC entry 4837 (class 2620 OID 33034)
-- Name: servicios trg_auditoria_servicios; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditoria_servicios AFTER INSERT OR DELETE OR UPDATE ON public.servicios FOR EACH ROW EXECUTE FUNCTION public.fn_auditoria();


--
-- TOC entry 4826 (class 2606 OID 33035)
-- Name: operacion asociado_operacion_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.operacion
    ADD CONSTRAINT asociado_operacion_fk FOREIGN KEY (ci) REFERENCES public.asociado(ci);


--
-- TOC entry 4830 (class 2606 OID 33040)
-- Name: servicios asociado_servicios_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.servicios
    ADD CONSTRAINT asociado_servicios_fk FOREIGN KEY (ci) REFERENCES public.asociado(ci);


--
-- TOC entry 4832 (class 2606 OID 33045)
-- Name: telefono asociado_telefono_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.telefono
    ADD CONSTRAINT asociado_telefono_fk FOREIGN KEY (ci) REFERENCES public.asociado(ci);


--
-- TOC entry 4825 (class 2606 OID 33050)
-- Name: facturaelectronica compronte_facturaelectronica_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.facturaelectronica
    ADD CONSTRAINT compronte_facturaelectronica_fk FOREIGN KEY (id_comprobante) REFERENCES public.comprobante(id_comprobante);


--
-- TOC entry 4829 (class 2606 OID 33055)
-- Name: reciboelectronico compronte_reciboelectronico_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reciboelectronico
    ADD CONSTRAINT compronte_reciboelectronico_fk FOREIGN KEY (id_comprobante) REFERENCES public.comprobante(id_comprobante);


--
-- TOC entry 4831 (class 2606 OID 33060)
-- Name: servicios empresa_servicios_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.servicios
    ADD CONSTRAINT empresa_servicios_fk FOREIGN KEY (id_empresa) REFERENCES public.empresa(id_empresa);


--
-- TOC entry 4821 (class 2606 OID 33065)
-- Name: aporte operacion_aporte_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.aporte
    ADD CONSTRAINT operacion_aporte_fk FOREIGN KEY (id_operacion) REFERENCES public.operacion(id_operacion);


--
-- TOC entry 4823 (class 2606 OID 33070)
-- Name: credito operacion_credito_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.credito
    ADD CONSTRAINT operacion_credito_fk FOREIGN KEY (id_operacion) REFERENCES public.operacion(id_operacion);


--
-- TOC entry 4824 (class 2606 OID 33075)
-- Name: cuotasocial operacion_cuotasocial_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.cuotasocial
    ADD CONSTRAINT operacion_cuotasocial_fk FOREIGN KEY (id_operacion) REFERENCES public.operacion(id_operacion);


--
-- TOC entry 4827 (class 2606 OID 33080)
-- Name: pago operacion_pago_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago
    ADD CONSTRAINT operacion_pago_fk FOREIGN KEY (id_operacion) REFERENCES public.operacion(id_operacion);


--
-- TOC entry 4822 (class 2606 OID 33085)
-- Name: comprobante pago_compronte_fk; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.comprobante
    ADD CONSTRAINT pago_compronte_fk FOREIGN KEY (id_pago) REFERENCES public.pago(id_pago);


--
-- TOC entry 4828 (class 2606 OID 33090)
-- Name: pago realiza; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago
    ADD CONSTRAINT realiza FOREIGN KEY (id_servicio_asociado) REFERENCES public.servicios(id_servicio_asociado);


--
-- TOC entry 5002 (class 0 OID 0)
-- Dependencies: 5
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

GRANT USAGE ON SCHEMA public TO rol_admin_sistema;
GRANT USAGE ON SCHEMA public TO rol_cuotas_sociales;
GRANT USAGE ON SCHEMA public TO rol_creditos;
GRANT USAGE ON SCHEMA public TO rol_pagos;
GRANT USAGE ON SCHEMA public TO rol_servicios;
GRANT USAGE ON SCHEMA public TO rol_reportes;
GRANT USAGE ON SCHEMA public TO rol_auditoria;


--
-- TOC entry 5003 (class 0 OID 0)
-- Dependencies: 243
-- Name: FUNCTION fn_auditoria(); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON FUNCTION public.fn_auditoria() TO rol_admin_sistema;


--
-- TOC entry 5004 (class 0 OID 0)
-- Dependencies: 244
-- Name: PROCEDURE pa_generar_cuotas(IN p_fecha_vencimiento date, IN p_monto_base numeric, IN p_monto_mora numeric); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON PROCEDURE public.pa_generar_cuotas(IN p_fecha_vencimiento date, IN p_monto_base numeric, IN p_monto_mora numeric) TO rol_admin_sistema;
GRANT ALL ON PROCEDURE public.pa_generar_cuotas(IN p_fecha_vencimiento date, IN p_monto_base numeric, IN p_monto_mora numeric) TO rol_cuotas_sociales;


--
-- TOC entry 5005 (class 0 OID 0)
-- Dependencies: 245
-- Name: PROCEDURE pa_generar_planpago(IN p_monto_credito numeric, IN p_interes_anual numeric, IN p_plazo_meses integer); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON PROCEDURE public.pa_generar_planpago(IN p_monto_credito numeric, IN p_interes_anual numeric, IN p_plazo_meses integer) TO rol_admin_sistema;
GRANT ALL ON PROCEDURE public.pa_generar_planpago(IN p_monto_credito numeric, IN p_interes_anual numeric, IN p_plazo_meses integer) TO rol_creditos;


--
-- TOC entry 5006 (class 0 OID 0)
-- Dependencies: 246
-- Name: PROCEDURE pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON PROCEDURE public.pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date) TO rol_admin_sistema;
GRANT ALL ON PROCEDURE public.pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date) TO rol_creditos;
GRANT ALL ON PROCEDURE public.pa_rpt_op_gral(IN p_fecha_desde date, IN p_fecha_hasta date) TO rol_reportes;


--
-- TOC entry 5007 (class 0 OID 0)
-- Dependencies: 247
-- Name: PROCEDURE pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON PROCEDURE public.pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer) TO rol_admin_sistema;
GRANT ALL ON PROCEDURE public.pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer) TO rol_creditos;
GRANT ALL ON PROCEDURE public.pa_rpt_op_socio(IN p_fecha_desde date, IN p_fecha_hasta date, IN p_ci integer) TO rol_reportes;


--
-- TOC entry 5008 (class 0 OID 0)
-- Dependencies: 242
-- Name: PROCEDURE pa_rpt_pagos_socio(IN p_id_operacion integer); Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON PROCEDURE public.pa_rpt_pagos_socio(IN p_id_operacion integer) TO rol_admin_sistema;
GRANT ALL ON PROCEDURE public.pa_rpt_pagos_socio(IN p_id_operacion integer) TO rol_pagos;
GRANT ALL ON PROCEDURE public.pa_rpt_pagos_socio(IN p_id_operacion integer) TO rol_reportes;


--
-- TOC entry 5009 (class 0 OID 0)
-- Dependencies: 215
-- Name: TABLE aporte; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.aporte TO rol_admin_sistema;
GRANT SELECT ON TABLE public.aporte TO rol_reportes;


--
-- TOC entry 5010 (class 0 OID 0)
-- Dependencies: 216
-- Name: TABLE asociado; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.asociado TO rol_admin_sistema;
GRANT SELECT ON TABLE public.asociado TO rol_cuotas_sociales;
GRANT SELECT ON TABLE public.asociado TO rol_creditos;
GRANT SELECT ON TABLE public.asociado TO rol_pagos;
GRANT SELECT ON TABLE public.asociado TO rol_servicios;
GRANT SELECT ON TABLE public.asociado TO rol_reportes;


--
-- TOC entry 5011 (class 0 OID 0)
-- Dependencies: 217
-- Name: TABLE auditoria; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.auditoria TO rol_admin_sistema;
GRANT SELECT ON TABLE public.auditoria TO rol_auditoria;


--
-- TOC entry 5013 (class 0 OID 0)
-- Dependencies: 218
-- Name: SEQUENCE auditoria_id_auditoria_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.auditoria_id_auditoria_seq TO rol_admin_sistema;


--
-- TOC entry 5014 (class 0 OID 0)
-- Dependencies: 219
-- Name: TABLE comprobante; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.comprobante TO rol_admin_sistema;
GRANT SELECT ON TABLE public.comprobante TO rol_creditos;
GRANT SELECT,INSERT,UPDATE ON TABLE public.comprobante TO rol_pagos;
GRANT SELECT ON TABLE public.comprobante TO rol_reportes;


--
-- TOC entry 5015 (class 0 OID 0)
-- Dependencies: 220
-- Name: TABLE credito; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.credito TO rol_admin_sistema;
GRANT SELECT,INSERT,UPDATE ON TABLE public.credito TO rol_creditos;
GRANT SELECT ON TABLE public.credito TO rol_pagos;
GRANT SELECT ON TABLE public.credito TO rol_reportes;


--
-- TOC entry 5016 (class 0 OID 0)
-- Dependencies: 221
-- Name: TABLE cuotasocial; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.cuotasocial TO rol_admin_sistema;
GRANT SELECT,INSERT,UPDATE ON TABLE public.cuotasocial TO rol_cuotas_sociales;
GRANT SELECT ON TABLE public.cuotasocial TO rol_reportes;


--
-- TOC entry 5017 (class 0 OID 0)
-- Dependencies: 222
-- Name: TABLE empresa; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.empresa TO rol_admin_sistema;
GRANT SELECT ON TABLE public.empresa TO rol_servicios;
GRANT SELECT ON TABLE public.empresa TO rol_reportes;


--
-- TOC entry 5018 (class 0 OID 0)
-- Dependencies: 223
-- Name: TABLE facturaelectronica; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.facturaelectronica TO rol_admin_sistema;
GRANT SELECT,INSERT,UPDATE ON TABLE public.facturaelectronica TO rol_pagos;


--
-- TOC entry 5019 (class 0 OID 0)
-- Dependencies: 224
-- Name: TABLE operacion; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.operacion TO rol_admin_sistema;
GRANT SELECT,INSERT,UPDATE ON TABLE public.operacion TO rol_cuotas_sociales;
GRANT SELECT,INSERT,UPDATE ON TABLE public.operacion TO rol_creditos;
GRANT SELECT ON TABLE public.operacion TO rol_pagos;
GRANT SELECT ON TABLE public.operacion TO rol_reportes;


--
-- TOC entry 5020 (class 0 OID 0)
-- Dependencies: 225
-- Name: TABLE pago; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.pago TO rol_admin_sistema;
GRANT SELECT ON TABLE public.pago TO rol_creditos;
GRANT SELECT,INSERT,UPDATE ON TABLE public.pago TO rol_pagos;
GRANT SELECT ON TABLE public.pago TO rol_reportes;


--
-- TOC entry 5022 (class 0 OID 0)
-- Dependencies: 226
-- Name: SEQUENCE pago_id_pago_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.pago_id_pago_seq TO rol_admin_sistema;
GRANT SELECT,USAGE ON SEQUENCE public.pago_id_pago_seq TO rol_pagos;


--
-- TOC entry 5023 (class 0 OID 0)
-- Dependencies: 227
-- Name: TABLE reciboelectronico; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.reciboelectronico TO rol_admin_sistema;
GRANT SELECT,INSERT,UPDATE ON TABLE public.reciboelectronico TO rol_pagos;


--
-- TOC entry 5024 (class 0 OID 0)
-- Dependencies: 228
-- Name: TABLE servicios; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.servicios TO rol_admin_sistema;
GRANT SELECT ON TABLE public.servicios TO rol_pagos;
GRANT SELECT,INSERT,UPDATE ON TABLE public.servicios TO rol_servicios;
GRANT SELECT ON TABLE public.servicios TO rol_reportes;


--
-- TOC entry 5026 (class 0 OID 0)
-- Dependencies: 229
-- Name: SEQUENCE servicios_id_servicio_asociado_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.servicios_id_servicio_asociado_seq TO rol_admin_sistema;
GRANT SELECT,USAGE ON SEQUENCE public.servicios_id_servicio_asociado_seq TO rol_servicios;


--
-- TOC entry 5027 (class 0 OID 0)
-- Dependencies: 230
-- Name: TABLE telefono; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.telefono TO rol_admin_sistema;


-- Completed on 2026-05-20 21:17:27

--
-- PostgreSQL database dump complete
--

\unrestrict 07hDQDpUfdpgI1rDXz7BMAZwKYXGZAboU6XobrD7dOdrdeOhLmt2wE3pGRs8sip

