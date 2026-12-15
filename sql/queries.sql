SELECT
    r.reading_id,
    s.serial_number,
    r.value,
    r.measured_at
FROM greenhouse.reading r
JOIN greenhouse.sensor s ON s.sensor_id = r.sensor_id
WHERE s.sensor_type_id = 1
  AND r.measured_at >= TIMESTAMPTZ '2026-11-01 00:00:00+03'
ORDER BY r.measured_at DESC, r.reading_id DESC
LIMIT 10;

SELECT
    g.name AS greenhouse_name,
    z.name AS zone_name,
    c.name AS crop_name,
    c.variety,
    p.planted_at,
    CURRENT_DATE - p.planted_at AS days_growing
FROM greenhouse.planting p
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
INNER JOIN greenhouse.greenhouse g ON g.greenhouse_id = z.greenhouse_id
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
WHERE p.harvested_at IS NULL
ORDER BY g.greenhouse_id, z.zone_id;

SELECT
    a.alert_id,
    a.status,
    z.name AS zone_name,
    c.name || ' (' || c.variety || ')' AS crop_full,
    st.name AS parameter_name,
    r.value AS measured_value,
    cn.min_norm,
    cn.max_norm,
    st.unit,
    a.created_at
FROM greenhouse.alert a
INNER JOIN greenhouse.reading r ON r.reading_id = a.reading_id
INNER JOIN greenhouse.sensor s ON s.sensor_id = r.sensor_id
INNER JOIN greenhouse.sensor_type st ON st.sensor_type_id = s.sensor_type_id
INNER JOIN greenhouse.planting p ON p.planting_id = a.planting_id
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
INNER JOIN greenhouse.crop_norm cn
    ON cn.crop_id = p.crop_id
   AND cn.sensor_type_id = s.sensor_type_id
WHERE a.status IN ('new', 'in_progress')
ORDER BY a.created_at DESC;

SELECT
    s.sensor_id,
    s.serial_number,
    s.model,
    s.status,
    st.name AS sensor_type,
    z.name AS zone_name
FROM greenhouse.sensor s
INNER JOIN greenhouse.sensor_type st ON st.sensor_type_id = s.sensor_type_id
LEFT JOIN greenhouse.zone z ON z.zone_id = s.zone_id
LEFT JOIN greenhouse.reading r ON r.sensor_id = s.sensor_id
WHERE r.reading_id IS NULL
ORDER BY s.sensor_id;

SELECT
    c.name AS crop_name,
    c.variety,
    COUNT(p.planting_id) AS completed_plantings,
    SUM(p.yield_kg) AS total_yield_kg,
    ROUND(AVG(p.yield_kg), 2) AS avg_yield_kg
FROM greenhouse.crop c
INNER JOIN greenhouse.planting p ON p.crop_id = c.crop_id
WHERE p.harvested_at IS NOT NULL
  AND p.yield_kg IS NOT NULL
GROUP BY c.crop_id, c.name, c.variety
HAVING SUM(p.yield_kg) > 300
ORDER BY total_yield_kg DESC;

SELECT
    e.employee_id,
    CONCAT_WS(' ', e.last_name, e.first_name, e.middle_name) AS full_name,
    COUNT(a.alert_id) AS total_alerts,
    COUNT(*) FILTER (WHERE a.status = 'resolved') AS resolved_alerts,
    ROUND(AVG(EXTRACT(EPOCH FROM (a.resolved_at - a.created_at)) / 60.0), 1) AS avg_resolve_minutes
FROM greenhouse.employee e
INNER JOIN greenhouse.alert a ON a.employee_id = e.employee_id
GROUP BY e.employee_id, e.last_name, e.first_name, e.middle_name
HAVING COUNT(a.alert_id) > 8
ORDER BY total_alerts DESC, e.employee_id;

SELECT
    g.name AS greenhouse_name,
    z.name AS zone_name,
    z.area
FROM greenhouse.zone z
INNER JOIN greenhouse.greenhouse g ON g.greenhouse_id = z.greenhouse_id
WHERE z.area > (
    SELECT AVG(area)
    FROM greenhouse.zone
)
ORDER BY z.area DESC;

SELECT
    p.planting_id,
    z.name AS zone_name,
    c.name AS crop_name,
    c.variety,
    p.planted_at,
    p.harvested_at,
    p.yield_kg
FROM greenhouse.planting p
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
WHERE p.yield_kg IS NOT NULL
  AND p.yield_kg > (
      SELECT AVG(p2.yield_kg)
      FROM greenhouse.planting p2
      WHERE p2.crop_id = p.crop_id
        AND p2.yield_kg IS NOT NULL
  )
ORDER BY c.name, p.yield_kg DESC;

WITH active_by_gh AS (
    SELECT
        z.greenhouse_id,
        COUNT(p.planting_id) AS active_plantings
    FROM greenhouse.zone z
    LEFT JOIN greenhouse.planting p
        ON p.zone_id = z.zone_id
       AND p.harvested_at IS NULL
    GROUP BY z.greenhouse_id
),
alerts_by_gh AS (
    SELECT
        z.greenhouse_id,
        COUNT(a.alert_id) AS total_alerts,
        COUNT(*) FILTER (WHERE a.status <> 'resolved') AS open_alerts
    FROM greenhouse.zone z
    LEFT JOIN greenhouse.planting p ON p.zone_id = z.zone_id
    LEFT JOIN greenhouse.alert a ON a.planting_id = p.planting_id
    GROUP BY z.greenhouse_id
)
SELECT
    g.greenhouse_id,
    g.name AS greenhouse_name,
    COALESCE(ap.active_plantings, 0) AS active_plantings,
    COALESCE(al.total_alerts, 0) AS total_alerts,
    COALESCE(al.open_alerts, 0) AS open_alerts
FROM greenhouse.greenhouse g
LEFT JOIN active_by_gh ap ON ap.greenhouse_id = g.greenhouse_id
LEFT JOIN alerts_by_gh al ON al.greenhouse_id = g.greenhouse_id
ORDER BY open_alerts DESC, g.greenhouse_id;

SELECT
    c.name AS crop_name,
    c.variety,
    z.name AS zone_name,
    p.yield_kg,
    z.area AS zone_area,
    ROUND(p.yield_kg / z.area, 3) AS yield_per_sqm,
    ROUND(AVG(p.yield_kg / z.area) OVER (PARTITION BY c.name), 3) AS avg_crop_yield_per_sqm,
    RANK() OVER (PARTITION BY c.name ORDER BY p.yield_kg / z.area DESC) AS rank_in_crop
FROM greenhouse.planting p
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
WHERE p.yield_kg IS NOT NULL
ORDER BY c.name, rank_in_crop;

SELECT
    c.crop_id,
    c.name,
    c.variety
FROM greenhouse.crop c
INNER JOIN greenhouse.crop_norm cn ON cn.crop_id = c.crop_id
EXCEPT
SELECT
    c.crop_id,
    c.name,
    c.variety
FROM greenhouse.crop c
INNER JOIN greenhouse.planting p ON p.crop_id = c.crop_id
ORDER BY crop_id;

SELECT
    employee_id,
    CONCAT_WS(' ', last_name, first_name, middle_name) AS full_name,
    position,
    phone,
    CASE
        WHEN NOT is_active THEN 'Уволен / неактивен'
        WHEN middle_name IS NULL THEN 'Активен (без отчества)'
        ELSE 'Активен'
    END AS account_state
FROM greenhouse.employee
ORDER BY is_active DESC, last_name, first_name;

SELECT
    p.planting_id,
    z.name AS zone_name,
    c.name AS crop_name,
    p.planted_at,
    p.harvested_at,
    (p.harvested_at - p.planted_at) AS actual_days,
    c.ripening_days AS expected_days,
    CASE
        WHEN (p.harvested_at - p.planted_at) < c.ripening_days THEN 'Раньше срока'
        WHEN (p.harvested_at - p.planted_at) <= c.ripening_days + 15 THEN 'В пределах нормы'
        ELSE 'Дольше паспортного срока'
    END AS ripening_status
FROM greenhouse.planting p
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
WHERE p.harvested_at IS NOT NULL
ORDER BY p.planted_at;

SELECT
    DATE_TRUNC('month', r.measured_at)::DATE AS measure_month,
    COUNT(*) AS readings_count,
    ROUND(MIN(r.value), 2) AS min_temp,
    ROUND(AVG(r.value), 2) AS avg_temp,
    ROUND(MAX(r.value), 2) AS max_temp
FROM greenhouse.reading r
INNER JOIN greenhouse.sensor s ON s.sensor_id = r.sensor_id
WHERE s.sensor_type_id = 1
GROUP BY DATE_TRUNC('month', r.measured_at)
ORDER BY measure_month;

SELECT
    l.log_id,
    c.name AS crop_name,
    c.variety,
    st.name AS sensor_type,
    l.old_min,
    l.new_min,
    (l.new_min - l.old_min) AS min_diff,
    l.old_max,
    l.new_max,
    (l.new_max - l.old_max) AS max_diff,
    l.changed_at,
    l.changed_by
FROM audit.crop_norm_log l
INNER JOIN greenhouse.crop c ON c.crop_id = l.crop_id
INNER JOIN greenhouse.sensor_type st ON st.sensor_type_id = l.sensor_type_id
ORDER BY l.changed_at DESC;

CREATE OR REPLACE VIEW greenhouse.v_active_plantings_overview AS
SELECT
    p.planting_id,
    g.name AS greenhouse_name,
    z.name AS zone_name,
    z.area AS zone_area,
    c.name AS crop_name,
    c.variety,
    p.planted_at,
    (CURRENT_DATE - p.planted_at) AS days_growing,
    COUNT(DISTINCT s.sensor_id) AS active_sensors_count,
    COUNT(DISTINCT a.alert_id) FILTER (WHERE a.status <> 'resolved') AS open_alerts_count
FROM greenhouse.planting p
INNER JOIN greenhouse.zone z ON z.zone_id = p.zone_id
INNER JOIN greenhouse.greenhouse g ON g.greenhouse_id = z.greenhouse_id
INNER JOIN greenhouse.crop c ON c.crop_id = p.crop_id
LEFT JOIN greenhouse.sensor s
    ON s.zone_id = z.zone_id
   AND s.status = 'active'
LEFT JOIN greenhouse.alert a ON a.planting_id = p.planting_id
WHERE p.harvested_at IS NULL
GROUP BY p.planting_id, g.name, z.name, z.area, c.name, c.variety, p.planted_at;

SELECT * FROM greenhouse.v_active_plantings_overview
ORDER BY open_alerts_count DESC, planting_id;