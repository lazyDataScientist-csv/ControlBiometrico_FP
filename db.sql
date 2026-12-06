-- ============================================================================
-- SISTEMA DE CONTROL DE ACCESO BIOMÉTRICO Y GESTIÓN DE MEMBRESÍAS (v2.1)
-- Base de Datos: PostgreSQL (Local + Sincronización Supabase)
-- ============================================================================

-- 1. USUARIOS DEL SISTEMA (Administrador y Recepcionistas)
CREATE TABLE IF NOT EXISTS usuarios_sistema (
    id SERIAL PRIMARY KEY,
    nombre VARCHAR(100) NOT NULL,
    username VARCHAR(50) NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    rol VARCHAR(20) NOT NULL CHECK (rol IN ('ADMIN', 'RECEPCIONISTA')),
    activo BOOLEAN NOT NULL DEFAULT TRUE,
    creado_en TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 2. SOCIOS (Sin DUI; el ID numérico es el employeeNo en Hikvision)
CREATE TABLE IF NOT EXISTS socios (
    id SERIAL PRIMARY KEY,
    nombre_completo VARCHAR(150) NOT NULL,
    telefono VARCHAR(25),
    correo_electronico VARCHAR(150),
    foto_path TEXT,
    estado_manual VARCHAR(20) NOT NULL DEFAULT 'HABILITADO'
        CHECK (estado_manual IN ('HABILITADO', 'SUSPENDIDO')),
    sincronizado_terminal BOOLEAN NOT NULL DEFAULT FALSE,
    creado_en TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    actualizado_en TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    -- Evita duplicar exactamente la misma persona con el mismo teléfono
    CONSTRAINT uq_socio_nombre_tel UNIQUE (nombre_completo, telefono)
);

-- 3. PLANES DE MEMBRESÍA (Soporta días exactos, meses calendario y años)
CREATE TABLE IF NOT EXISTS planes (
    id SERIAL PRIMARY KEY,
    nombre VARCHAR(60) NOT NULL UNIQUE,
    duracion_valor INTEGER NOT NULL CHECK (duracion_valor > 0),
    unidad_duracion VARCHAR(10) NOT NULL DEFAULT 'MESES'
        CHECK (unidad_duracion IN ('DIAS', 'MESES', 'ANIOS')),
    precio NUMERIC(10, 2) NOT NULL CHECK (precio >= 0),
    activo BOOLEAN NOT NULL DEFAULT TRUE
);

-- 4. MEMBRESÍAS (Vigencia actual e histórica)
CREATE TABLE IF NOT EXISTS membresias (
    id SERIAL PRIMARY KEY,
    socio_id INTEGER NOT NULL REFERENCES socios(id) ON DELETE RESTRICT,
    plan_id INTEGER NOT NULL REFERENCES planes(id) ON DELETE RESTRICT,
    fecha_inicio DATE NOT NULL,
    fecha_vencimiento DATE NOT NULL,
    aviso_5dias_enviado BOOLEAN NOT NULL DEFAULT FALSE,
    creado_en TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT chk_fechas_membresia CHECK (fecha_vencimiento >= fecha_inicio)
);

-- 5. PAGOS (Historial financiero inmutable)
CREATE TABLE IF NOT EXISTS pagos (
    id SERIAL PRIMARY KEY,
    membresia_id INTEGER NOT NULL REFERENCES membresias(id) ON DELETE RESTRICT,
    socio_id INTEGER NOT NULL REFERENCES socios(id) ON DELETE RESTRICT,
    monto NUMERIC(10, 2) NOT NULL CHECK (monto >= 0),
    metodo_pago VARCHAR(30) NOT NULL DEFAULT 'EFECTIVO'
        CHECK (metodo_pago IN ('EFECTIVO', 'TRANSFERENCIA', 'TARJETA', 'OTRO')),
    fecha_pago TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    usuario_id INTEGER REFERENCES usuarios_sistema(id) ON DELETE SET NULL,
    notas TEXT
);

-- 6. REGISTROS DE ACCESO (Bitácora blindada contra duplicados de Hikvision)
CREATE TABLE IF NOT EXISTS registros_acceso (
    id BIGSERIAL PRIMARY KEY,
    socio_id INTEGER REFERENCES socios(id) ON DELETE SET NULL,
    fecha_hora TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    resultado VARCHAR(25) NOT NULL
        CHECK (resultado IN ('CONCEDIDO', 'CONCEDIDO_POR_VENCER', 'DENEGADO_VENCIDO', 'DENEGADO_SUSPENDIDO', 'NO_IDENTIFICADO', 'APERTURA_MANUAL')),
    motivo TEXT,
    dias_restantes_al_entrar INTEGER,
    es_apertura_manual BOOLEAN NOT NULL DEFAULT FALSE,
    usuario_manual_id INTEGER REFERENCES usuarios_sistema(id) ON DELETE SET NULL,
    -- Llave única del evento de Hikvision para evitar duplicar al reconectar
    evento_externo_id VARCHAR(100) UNIQUE
);

-- 7. AUDITORÍA DE ACCIONES SENSIBLES
CREATE TABLE IF NOT EXISTS auditoria (
    id BIGSERIAL PRIMARY KEY,
    usuario_id INTEGER REFERENCES usuarios_sistema(id) ON DELETE SET NULL,
    accion VARCHAR(80) NOT NULL,
    detalle TEXT,
    fecha_hora TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 8. COLA DE SINCRONIZACIÓN (Offline-First hacia Supabase)
CREATE TABLE IF NOT EXISTS cola_sincronizacion (
    id BIGSERIAL PRIMARY KEY,
    tabla_origen VARCHAR(50) NOT NULL,
    registro_id BIGINT NOT NULL,
    operacion VARCHAR(10) NOT NULL CHECK (operacion IN ('INSERT', 'UPDATE', 'DELETE')),
    sincronizado BOOLEAN NOT NULL DEFAULT FALSE,
    fecha_evento TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    -- Evita acumular cientos de eventos repetidos sobre el mismo registro sin sincronizar
    CONSTRAINT uq_cola_pendiente UNIQUE (tabla_origen, registro_id, operacion, sincronizado)
);

-- ============================================================================
-- ÍNDICES PARA BÚSQUEDAS EN < 1 SEGUNDO
-- ============================================================================
CREATE INDEX IF NOT EXISTS idx_socios_nombre ON socios (LOWER(nombre_completo));
CREATE INDEX IF NOT EXISTS idx_membresias_socio_venc ON membresias (socio_id, fecha_vencimiento DESC);
CREATE INDEX IF NOT EXISTS idx_accesos_fecha ON registros_acceso (fecha_hora DESC);
CREATE INDEX IF NOT EXISTS idx_accesos_socio_fecha ON registros_acceso (socio_id, fecha_hora DESC);
CREATE INDEX IF NOT EXISTS idx_cola_pendientes ON cola_sincronizacion (sincronizado) WHERE sincronizado = FALSE;

-- ============================================================================
-- VISTAS DINÁMICAS (Estado real y ventana de alerta de 5 días)
-- ============================================================================

-- Vista maestra: calcula en tiempo real los días restantes y el estado de cada socio
CREATE OR REPLACE VIEW v_estado_socios AS
WITH ultima_membresia AS (
    SELECT DISTINCT ON (socio_id)
        id AS membresia_id,
        socio_id,
        plan_id,
        fecha_inicio,
        fecha_vencimiento,
        aviso_5dias_enviado
    FROM membresias
    ORDER BY socio_id, fecha_vencimiento DESC, id DESC
)
SELECT
    s.id AS socio_id,
    LPAD(s.id::TEXT, 6, '0') AS hikvision_employee_no,
    s.nombre_completo,
    s.telefono,
    s.correo_electronico,
    s.foto_path,
    s.estado_manual,
    s.sincronizado_terminal,
    um.membresia_id,
    p.nombre AS plan_actual,
    um.fecha_inicio,
    um.fecha_vencimiento,
    um.aviso_5dias_enviado,
    (um.fecha_vencimiento - CURRENT_DATE) AS dias_restantes,
    CASE
        WHEN s.estado_manual = 'SUSPENDIDO' THEN 'SUSPENDIDO'
        WHEN um.fecha_vencimiento IS NULL THEN 'SIN_MEMBRESIA'
        WHEN (um.fecha_vencimiento - CURRENT_DATE) < 0 THEN 'VENCIDO'
        WHEN (um.fecha_vencimiento - CURRENT_DATE) BETWEEN 0 AND 5 THEN 'POR_VENCER'
        ELSE 'ACTIVO'
    END AS estado_calculado
FROM socios s
LEFT JOIN ultima_membresia um ON um.socio_id = s.id
LEFT JOIN planes p ON p.id = um.plan_id;

-- Vista lista para el panel de recepción y el envío automático de correos (5 días)
CREATE OR REPLACE VIEW v_alertas_5_dias AS
SELECT
    socio_id,
    hikvision_employee_no,
    nombre_completo,
    telefono,
    correo_electronico,
    plan_actual,
    fecha_vencimiento,
    dias_restantes,
    aviso_5dias_enviado
FROM v_estado_socios
WHERE estado_calculado = 'POR_VENCER'
ORDER BY dias_restantes ASC, nombre_completo ASC;

-- ============================================================================
-- FUNCIÓN ANTI-REBOTE (Evita duplicar accesos si pasan la cara 2 veces en 15s)
-- ============================================================================
CREATE OR REPLACE FUNCTION registrar_acceso_seguro(
    p_socio_id INTEGER,
    p_resultado VARCHAR(25),
    p_motivo TEXT DEFAULT NULL,
    p_dias_restantes INTEGER DEFAULT NULL,
    p_es_manual BOOLEAN DEFAULT FALSE,
    p_usuario_manual_id INTEGER DEFAULT NULL,
    p_evento_externo_id VARCHAR(100) DEFAULT NULL
) RETURNS BIGINT AS $$
DECLARE
    v_nuevo_id BIGINT;
    v_existe_reciente BOOLEAN;
BEGIN
    -- Si no es apertura manual y hay socio, verificar rebote en los últimos 15 segundos
    IF p_socio_id IS NOT NULL AND p_es_manual = FALSE THEN
        SELECT EXISTS (
            SELECT 1
            FROM registros_acceso
            WHERE socio_id = p_socio_id
              AND fecha_hora >= (CURRENT_TIMESTAMP - INTERVAL '15 seconds')
        ) INTO v_existe_reciente;

        IF v_existe_reciente THEN
            RETURN NULL; -- Ignora el duplicado por rebote
        END IF;
    END IF;

    -- Inserta ignorando si el evento_externo_id ya fue registrado antes
    INSERT INTO registros_acceso (
        socio_id, resultado, motivo, dias_restantes_al_entrar,
        es_apertura_manual, usuario_manual_id, evento_externo_id
    )
    VALUES (
        p_socio_id, p_resultado, p_motivo, p_dias_restantes,
        p_es_manual, p_usuario_manual_id, p_evento_externo_id
    )
    ON CONFLICT (evento_externo_id) DO NOTHING
    RETURNING id INTO v_nuevo_id;

    RETURN v_nuevo_id;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- DATOS INICIALES DE PRUEBA (Planes base, editables luego desde el sistema)
-- ============================================================================
INSERT INTO planes (nombre, duracion_valor, unidad_duracion, precio) VALUES
    ('Quincenal', 15, 'DIAS', 0.00),
    ('Mensual', 1, 'MESES', 0.00),
    ('Trimestral', 3, 'MESES', 0.00),
    ('Anual', 1, 'ANIOS', 0.00)
ON CONFLICT (nombre) DO NOTHING;



SELECT * FROM planes;	