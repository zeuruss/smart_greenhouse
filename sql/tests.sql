BEGIN;

DO $$
DECLARE
    v_new_planting_id INTEGER;
    v_reading_ok_id BIGINT;
    v_reading_res_id BIGINT;
    v_reading_bad_id BIGINT;
    v_alert_id BIGINT;
    v_log_count_before INTEGER;
    v_log_count_after INTEGER;
    v_yield NUMERIC;
    v_report_rows INTEGER;
BEGIN
    BEGIN
        INSERT INTO greenhouse.reading (sensor_id, value, measured_at)
        VALUES (1, 150.00, TIMESTAMPTZ '2026-12-05 10:00:00+03');
        RAISE EXCEPTION 'Ошибка теста: принято показание вне физического диапазона';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%физический диапазон%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [1/16]: показание вне физического диапазона отклонено (%)' , SQLERRM;
    END;

    BEGIN
        UPDATE greenhouse.reading
        SET value = -50.00
        WHERE reading_id = 1;
        RAISE EXCEPTION 'Ошибка теста: разрешено обновление показания вне физического диапазона';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%физический диапазон%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [2/16]: обновление показания вне физического диапазона отклонено';
    END;

    BEGIN
        INSERT INTO greenhouse.planting (zone_id, crop_id, planted_at)
        VALUES (1, 3, DATE '2026-11-01');
        RAISE EXCEPTION 'Ошибка теста: разрешена пересекающаяся посадка в зоне 1';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%пересекающаяся%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [3/16]: пересечение посадок в одной зоне отклонено';
    END;

    INSERT INTO greenhouse.planting (zone_id, crop_id, planted_at)
    VALUES (16, 10, DATE '2026-11-01')
    RETURNING planting_id INTO v_new_planting_id;
    RAISE NOTICE 'OK [4/16]: новая посадка №% в свободной зоне 16 создана', v_new_planting_id;

    INSERT INTO greenhouse.reading (sensor_id, value, measured_at)
    VALUES (1, 23.00, TIMESTAMPTZ '2026-12-05 11:00:00+03')
    RETURNING reading_id INTO v_reading_ok_id;

    IF EXISTS (SELECT 1 FROM greenhouse.alert WHERE reading_id = v_reading_ok_id) THEN
        RAISE EXCEPTION 'Ошибка теста: создано оповещение для показания в норме';
    END IF;
    RAISE NOTICE 'OK [5/16]: для показания в норме оповещение не создано';

    INSERT INTO greenhouse.reading (sensor_id, value, measured_at)
    VALUES (34, 50.00, TIMESTAMPTZ '2026-12-05 11:05:00+03')
    RETURNING reading_id INTO v_reading_res_id;

    IF EXISTS (SELECT 1 FROM greenhouse.alert WHERE reading_id = v_reading_res_id) THEN
        RAISE EXCEPTION 'Ошибка теста: создано оповещение для резервного датчика без зоны';
    END IF;
    RAISE NOTICE 'OK [6/16]: для датчика в резерве оповещение не создано';

    INSERT INTO greenhouse.reading (sensor_id, value, measured_at)
    VALUES (1, 30.00, TIMESTAMPTZ '2026-12-05 11:10:00+03')
    RETURNING reading_id INTO v_reading_bad_id;

    SELECT alert_id
    INTO v_alert_id
    FROM greenhouse.alert
    WHERE reading_id = v_reading_bad_id
      AND planting_id = 3
      AND status = 'new'
      AND employee_id IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ошибка теста: триггер не создал оповещение для показания вне нормы';
    END IF;
    RAISE NOTICE 'OK [7/16]: триггер автоматически создал оповещение №% со статусом new', v_alert_id;

    UPDATE greenhouse.crop_norm
    SET max_norm = 27.00
    WHERE crop_id = 1 AND sensor_type_id = 1;

    IF NOT EXISTS (
        SELECT 1
        FROM audit.crop_norm_log
        WHERE crop_id = 1
          AND sensor_type_id = 1
          AND old_max = 26.00
          AND new_max = 27.00
    ) THEN
        RAISE EXCEPTION 'Ошибка теста: изменение норматива не записано в журнал аудита';
    END IF;

    SELECT COUNT(*) INTO v_log_count_before FROM audit.crop_norm_log;
    UPDATE greenhouse.crop_norm
    SET max_norm = 27.00
    WHERE crop_id = 1 AND sensor_type_id = 1;
    SELECT COUNT(*) INTO v_log_count_after FROM audit.crop_norm_log;

    IF v_log_count_after <> v_log_count_before THEN
        RAISE EXCEPTION 'Ошибка теста: повторный UPDATE без изменения значений записался в аудит';
    END IF;
    RAISE NOTICE 'OK [8/16]: аудит crop_norm фиксирует реальные правки и игнорирует пустые UPDATE';

    v_yield := greenhouse.fn_calc_zone_yield_per_sqm(1);
    IF v_yield <> 1.293 THEN
        RAISE EXCEPTION 'Ошибка теста: неверная урожайность зоны 1 (получено %, ожидалось 1.293)', v_yield;
    END IF;

    IF greenhouse.fn_calc_zone_yield_per_sqm(13) <> 0 THEN
        RAISE EXCEPTION 'Ошибка теста: для зоны без завершённых посадок ожидался 0';
    END IF;
    RAISE NOTICE 'OK [9/16]: функция fn_calc_zone_yield_per_sqm возвращает корректные значения';

    SELECT COUNT(*)
    INTO v_report_rows
    FROM greenhouse.fn_get_zone_climate_report(
        1,
        TIMESTAMPTZ '2026-11-01 00:00:00+03',
        TIMESTAMPTZ '2026-12-31 23:59:59+03'
    );

    IF v_report_rows <> 4 THEN
        RAISE EXCEPTION 'Ошибка теста: ожидалось 4 строки в отчёте зоны 1, получено %', v_report_rows;
    END IF;

    BEGIN
        PERFORM *
        FROM greenhouse.fn_get_zone_climate_report(
            1,
            TIMESTAMPTZ '2026-12-31 00:00:00+03',
            TIMESTAMPTZ '2026-11-01 00:00:00+03'
        );
        RAISE EXCEPTION 'Ошибка теста: принят некорректный период дат';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%не может быть позже окончания%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [10/16]: табличная функция fn_get_zone_climate_report работает и валидирует период';
    END;

    BEGIN
        CALL greenhouse.sp_take_alert_in_progress(v_alert_id, 10);
        RAISE EXCEPTION 'Ошибка теста: на оповещение назначен неактивный сотрудник';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%неактивного сотрудника%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [11/16]: назначение неактивного сотрудника на оповещение отклонено';
    END;

    CALL greenhouse.sp_take_alert_in_progress(v_alert_id, 9);

    IF NOT EXISTS (
        SELECT 1
        FROM greenhouse.alert
        WHERE alert_id = v_alert_id
          AND status = 'in_progress'
          AND employee_id = 9
    ) THEN
        RAISE EXCEPTION 'Ошибка теста: оповещение не переведено в статус in_progress';
    END IF;
    RAISE NOTICE 'OK [12/16]: оповещение №% взято в работу сотрудником 9', v_alert_id;

    BEGIN
        CALL greenhouse.sp_resolve_alert(v_alert_id, 4);
        RAISE EXCEPTION 'Ошибка теста: чужой сотрудник смог закрыть оповещение';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%только ответственный сотрудник%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'OK [13/16]: закрытие оповещения чужим сотрудником отклонено';
    END;

    CALL greenhouse.sp_resolve_alert(v_alert_id, 9);

    IF NOT EXISTS (
        SELECT 1
        FROM greenhouse.alert
        WHERE alert_id = v_alert_id
          AND status = 'resolved'
          AND resolved_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Ошибка теста: оповещение не переведено в статус resolved';
    END IF;
    RAISE NOTICE 'OK [14/16]: оповещение №% успешно закрыто ответственным сотрудником', v_alert_id;

    BEGIN
        CALL greenhouse.sp_harvest_planting(v_new_planting_id, DATE '2026-10-01', 100.00);
        RAISE EXCEPTION 'Ошибка теста: принята дата сбора раньше даты посадки';
    EXCEPTION WHEN RAISE_EXCEPTION THEN
        IF SQLERRM NOT LIKE '%не может быть раньше даты посадки%' THEN
            RAISE;
        END IF;
    END;

    CALL greenhouse.sp_harvest_planting(v_new_planting_id, DATE '2026-12-15', 145.50);

    IF NOT EXISTS (
        SELECT 1
        FROM greenhouse.planting
        WHERE planting_id = v_new_planting_id
          AND harvested_at = DATE '2026-12-15'
          AND yield_kg = 145.50
    ) THEN
        RAISE EXCEPTION 'Ошибка теста: завершение посадки не сохранилось';
    END IF;
    RAISE NOTICE 'OK [15/16]: процедура sp_harvest_planting валидирует даты и фиксирует урожай';

    BEGIN
        DELETE FROM greenhouse.greenhouse WHERE greenhouse_id = 1;
        RAISE EXCEPTION 'Ошибка теста: удалена теплица с существующими зонами';
    EXCEPTION WHEN RESTRICT_VIOLATION THEN
        NULL;
    END;

    DELETE FROM greenhouse.zone WHERE zone_id = 13;

    IF NOT EXISTS (
        SELECT 1
        FROM greenhouse.sensor
        WHERE sensor_id = 30
          AND zone_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Ошибка теста: датчик 30 не переведён в резерв при удалении зоны 13';
    END IF;
    RAISE NOTICE 'OK [16/16]: политики ON DELETE RESTRICT и ON DELETE SET NULL работают корректно';
END;
$$;

SELECT alert_id, reading_id, planting_id, employee_id, status, created_at, resolved_at
FROM greenhouse.alert
ORDER BY alert_id DESC
LIMIT 2;

SELECT log_id, crop_id, sensor_type_id, old_min, old_max, new_min, new_max, changed_at, changed_by
FROM audit.crop_norm_log
ORDER BY log_id DESC
LIMIT 2;

ROLLBACK;