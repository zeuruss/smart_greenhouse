CREATE OR REPLACE FUNCTION greenhouse.trg_fn_check_reading_phys_range()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_phys_min NUMERIC(10, 2);
    v_phys_max NUMERIC(10, 2);
    v_type_name VARCHAR(100);
    v_unit VARCHAR(20);
BEGIN
    SELECT st.phys_min, st.phys_max, st.name, st.unit
    INTO v_phys_min, v_phys_max, v_type_name, v_unit
    FROM greenhouse.sensor s
    INNER JOIN greenhouse.sensor_type st ON st.sensor_type_id = s.sensor_type_id
    WHERE s.sensor_id = NEW.sensor_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Датчик с id % не найден', NEW.sensor_id;
    END IF;

    IF NEW.value < v_phys_min OR NEW.value > v_phys_max THEN
        RAISE EXCEPTION 'Показание % % выходит за физический диапазон типа датчика «%» ([%; %])',
            NEW.value, v_unit, v_type_name, v_phys_min, v_phys_max;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_reading_check_phys_range ON greenhouse.reading;
CREATE TRIGGER trg_reading_check_phys_range
BEFORE INSERT OR UPDATE OF sensor_id, value ON greenhouse.reading
FOR EACH ROW
EXECUTE FUNCTION greenhouse.trg_fn_check_reading_phys_range();

CREATE OR REPLACE FUNCTION greenhouse.trg_fn_check_planting_overlap()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM 1
    FROM greenhouse.zone z
    WHERE z.zone_id = NEW.zone_id
    FOR UPDATE;

    IF EXISTS (
        SELECT 1
        FROM greenhouse.planting p
        WHERE p.zone_id = NEW.zone_id
          AND (TG_OP = 'INSERT' OR p.planting_id <> NEW.planting_id)
          AND p.planted_at <= COALESCE(NEW.harvested_at, DATE '9999-12-31')
          AND COALESCE(p.harvested_at, DATE '9999-12-31') >= NEW.planted_at
    ) THEN
        RAISE EXCEPTION 'В зоне % уже существует посадка, пересекающаяся с периодом [% .. %]',
            NEW.zone_id, NEW.planted_at, COALESCE(NEW.harvested_at::TEXT, 'н.в.');
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_planting_check_overlap ON greenhouse.planting;
CREATE TRIGGER trg_planting_check_overlap
BEFORE INSERT OR UPDATE OF zone_id, planted_at, harvested_at ON greenhouse.planting
FOR EACH ROW
EXECUTE FUNCTION greenhouse.trg_fn_check_planting_overlap();

CREATE OR REPLACE FUNCTION greenhouse.trg_fn_create_alert_on_reading()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_zone_id INTEGER;
    v_sensor_type_id INTEGER;
    v_planting_id INTEGER;
    v_crop_id INTEGER;
    v_min_norm NUMERIC(10, 2);
    v_max_norm NUMERIC(10, 2);
BEGIN
    SELECT s.zone_id, s.sensor_type_id
    INTO v_zone_id, v_sensor_type_id
    FROM greenhouse.sensor s
    WHERE s.sensor_id = NEW.sensor_id;

    IF v_zone_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT p.planting_id, p.crop_id
    INTO v_planting_id, v_crop_id
    FROM greenhouse.planting p
    WHERE p.zone_id = v_zone_id
      AND NEW.measured_at::DATE >= p.planted_at
      AND (p.harvested_at IS NULL OR NEW.measured_at::DATE <= p.harvested_at)
    LIMIT 1;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    SELECT cn.min_norm, cn.max_norm
    INTO v_min_norm, v_max_norm
    FROM greenhouse.crop_norm cn
    WHERE cn.crop_id = v_crop_id
      AND cn.sensor_type_id = v_sensor_type_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF NEW.value < v_min_norm OR NEW.value > v_max_norm THEN
        INSERT INTO greenhouse.alert (reading_id, planting_id, employee_id, status, created_at, resolved_at)
        VALUES (NEW.reading_id, v_planting_id, NULL, 'new', CURRENT_TIMESTAMP, NULL);
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_reading_auto_alert ON greenhouse.reading;
CREATE TRIGGER trg_reading_auto_alert
AFTER INSERT ON greenhouse.reading
FOR EACH ROW
EXECUTE FUNCTION greenhouse.trg_fn_create_alert_on_reading();

CREATE OR REPLACE FUNCTION greenhouse.trg_fn_log_crop_norm_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.min_norm IS DISTINCT FROM NEW.min_norm
       OR OLD.max_norm IS DISTINCT FROM NEW.max_norm THEN
        INSERT INTO audit.crop_norm_log (
            crop_id,
            sensor_type_id,
            old_min,
            old_max,
            new_min,
            new_max,
            changed_at,
            changed_by
        )
        VALUES (
            NEW.crop_id,
            NEW.sensor_type_id,
            OLD.min_norm,
            OLD.max_norm,
            NEW.min_norm,
            NEW.max_norm,
            CURRENT_TIMESTAMP,
            CURRENT_USER
        );
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_crop_norm_audit ON greenhouse.crop_norm;
CREATE TRIGGER trg_crop_norm_audit
AFTER UPDATE ON greenhouse.crop_norm
FOR EACH ROW
EXECUTE FUNCTION greenhouse.trg_fn_log_crop_norm_change();
