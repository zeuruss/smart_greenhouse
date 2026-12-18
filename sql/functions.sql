CREATE OR REPLACE FUNCTION greenhouse.fn_calc_zone_yield_per_sqm(p_zone_id INTEGER)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_area NUMERIC(10, 2);
    v_avg_yield NUMERIC;
BEGIN
    SELECT z.area
    INTO v_area
    FROM greenhouse.zone z
    WHERE z.zone_id = p_zone_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Зона с id % не найдена', p_zone_id;
    END IF;

    SELECT AVG(p.yield_kg)
    INTO v_avg_yield
    FROM greenhouse.planting p
    WHERE p.zone_id = p_zone_id
      AND p.harvested_at IS NOT NULL
      AND p.yield_kg IS NOT NULL;

    RETURN ROUND(COALESCE(v_avg_yield, 0) / v_area, 3);
END;
$$;

CREATE OR REPLACE FUNCTION greenhouse.fn_get_zone_climate_report(
    p_zone_id INTEGER,
    p_from TIMESTAMPTZ,
    p_to TIMESTAMPTZ
)
RETURNS TABLE (
    sensor_type_name VARCHAR(100),
    unit VARCHAR(20),
    readings_count BIGINT,
    min_value NUMERIC,
    avg_value NUMERIC,
    max_value NUMERIC,
    alerts_count BIGINT
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_from IS NULL OR p_to IS NULL THEN
        RAISE EXCEPTION 'Границы периода должны быть указаны';
    END IF;

    IF p_from > p_to THEN
        RAISE EXCEPTION 'Начало периода (%) не может быть позже окончания (%)', p_from, p_to;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM greenhouse.zone z
        WHERE z.zone_id = p_zone_id
    ) THEN
        RAISE EXCEPTION 'Зона с id % не найдена', p_zone_id;
    END IF;

    RETURN QUERY
    SELECT
        st.name AS sensor_type_name,
        st.unit AS unit,
        COUNT(r.reading_id) AS readings_count,
        MIN(r.value) AS min_value,
        ROUND(AVG(r.value), 2) AS avg_value,
        MAX(r.value) AS max_value,
        COUNT(a.alert_id) AS alerts_count
    FROM greenhouse.sensor s
    INNER JOIN greenhouse.sensor_type st ON st.sensor_type_id = s.sensor_type_id
    LEFT JOIN greenhouse.reading r
        ON r.sensor_id = s.sensor_id
       AND r.measured_at BETWEEN p_from AND p_to
    LEFT JOIN greenhouse.alert a ON a.reading_id = r.reading_id
    WHERE s.zone_id = p_zone_id
    GROUP BY st.sensor_type_id, st.name, st.unit
    ORDER BY st.sensor_type_id;
END;
$$;

CREATE OR REPLACE PROCEDURE greenhouse.sp_take_alert_in_progress(
    p_alert_id BIGINT,
    p_employee_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR(20);
    v_is_active BOOLEAN;
BEGIN
    SELECT a.status
    INTO v_status
    FROM greenhouse.alert a
    WHERE a.alert_id = p_alert_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Оповещение с id % не найдено', p_alert_id;
    END IF;

    IF v_status <> 'new' THEN
        RAISE EXCEPTION 'Взять в работу можно только оповещение в статусе new (текущий статус: %)', v_status;
    END IF;

    SELECT e.is_active
    INTO v_is_active
    FROM greenhouse.employee e
    WHERE e.employee_id = p_employee_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Сотрудник с id % не найден', p_employee_id;
    END IF;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'Нельзя назначить неактивного сотрудника (id %)', p_employee_id;
    END IF;

    UPDATE greenhouse.alert
    SET status = 'in_progress',
        employee_id = p_employee_id
    WHERE alert_id = p_alert_id;
END;
$$;

CREATE OR REPLACE PROCEDURE greenhouse.sp_resolve_alert(
    p_alert_id BIGINT,
    p_employee_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR(20);
    v_assigned_emp INTEGER;
    v_created_at TIMESTAMPTZ;
    v_is_active BOOLEAN;
    v_resolved_at TIMESTAMPTZ;
BEGIN
    SELECT a.status, a.employee_id, a.created_at
    INTO v_status, v_assigned_emp, v_created_at
    FROM greenhouse.alert a
    WHERE a.alert_id = p_alert_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Оповещение с id % не найдено', p_alert_id;
    END IF;

    IF v_status <> 'in_progress' THEN
        RAISE EXCEPTION 'Закрыть можно только оповещение в статусе in_progress (текущий статус: %)', v_status;
    END IF;

    IF v_assigned_emp IS DISTINCT FROM p_employee_id THEN
        RAISE EXCEPTION 'Закрыть оповещение % может только ответственный сотрудник (id %)', p_alert_id, v_assigned_emp;
    END IF;

    SELECT e.is_active
    INTO v_is_active
    FROM greenhouse.employee e
    WHERE e.employee_id = p_employee_id;

    IF NOT FOUND OR NOT v_is_active THEN
        RAISE EXCEPTION 'Неактивный или несуществующий сотрудник (id %) не может закрыть оповещение', p_employee_id;
    END IF;

    v_resolved_at := CURRENT_TIMESTAMP;

    IF v_resolved_at < v_created_at THEN
        RAISE EXCEPTION 'Время закрытия (%) не может быть раньше времени создания оповещения (%)', v_resolved_at, v_created_at;
    END IF;

    UPDATE greenhouse.alert
    SET status = 'resolved',
        resolved_at = v_resolved_at
    WHERE alert_id = p_alert_id;
END;
$$;

CREATE OR REPLACE PROCEDURE greenhouse.sp_harvest_planting(
    p_planting_id INTEGER,
    p_harvested_at DATE,
    p_yield_kg NUMERIC DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_zone_id INTEGER;
    v_planted_at DATE;
    v_harvested_at DATE;
BEGIN
    IF p_harvested_at IS NULL THEN
        RAISE EXCEPTION 'Дата сбора урожая должна быть указана';
    END IF;

    IF p_yield_kg IS NOT NULL AND p_yield_kg < 0 THEN
        RAISE EXCEPTION 'Урожайность не может быть отрицательной (%)', p_yield_kg;
    END IF;

    SELECT p.zone_id, p.planted_at, p.harvested_at
    INTO v_zone_id, v_planted_at, v_harvested_at
    FROM greenhouse.planting p
    WHERE p.planting_id = p_planting_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Посадка с id % не найдена', p_planting_id;
    END IF;

    IF v_harvested_at IS NOT NULL THEN
        RAISE EXCEPTION 'Посадка с id % уже завершена (%)', p_planting_id, v_harvested_at;
    END IF;

    IF p_harvested_at < v_planted_at THEN
        RAISE EXCEPTION 'Дата сбора (%) не может быть раньше даты посадки (%)', p_harvested_at, v_planted_at;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM greenhouse.planting p
        WHERE p.zone_id = v_zone_id
          AND p.planting_id <> p_planting_id
          AND p.planted_at <= p_harvested_at
          AND COALESCE(p.harvested_at, DATE '9999-12-31') >= v_planted_at
    ) THEN
        RAISE EXCEPTION 'Период посадки пересекается с другой посадкой в зоне %', v_zone_id;
    END IF;

    UPDATE greenhouse.planting
    SET harvested_at = p_harvested_at,
        yield_kg = p_yield_kg
    WHERE planting_id = p_planting_id;
END;
$$;
