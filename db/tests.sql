\set ON_ERROR_STOP on
\timing on
BEGIN;
SET LOCAL search_path TO galanov_food, exts;
SELECT current_user, version();

DO $$
BEGIN
    ASSERT current_user = 'inspector';
    ASSERT (SELECT count(*) FROM information_schema.tables WHERE table_schema = 'galanov_food' AND table_type = 'BASE TABLE') = 12;
    ASSERT (SELECT count(*) FROM pg_catalog.pg_tables WHERE schemaname = 'galanov_food') = 12;
    ASSERT (SELECT count(*) FROM pg_type WHERE typnamespace = 'galanov_food'::regnamespace AND typtype = 'e') = 8;
    ASSERT (SELECT count(*) FROM pg_constraint WHERE connamespace = 'galanov_food'::regnamespace AND contype = 'f') = 16;
    ASSERT (SELECT extnamespace::regnamespace::text FROM pg_extension WHERE extname = 'uuid-ossp') = 'exts';
    ASSERT NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'galanov_food' AND column_name LIKE '%_id' AND data_type <> 'uuid');
    ASSERT has_schema_privilege(current_user, 'galanov_food', 'USAGE');
    ASSERT has_schema_privilege(current_user, 'galanov_food', 'CREATE');
    ASSERT has_schema_privilege(current_user, 'exts', 'USAGE');
    ASSERT has_schema_privilege(current_user, 'information_schema', 'USAGE');
    ASSERT has_schema_privilege(current_user, 'pg_catalog', 'USAGE');
    ASSERT NOT EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'galanov_food'
        AND NOT has_table_privilege(current_user, format('%I.%I', schemaname, tablename), 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'));
    RAISE NOTICE 'A, B, G: schema, privileges, 12 tables, 8 enums, 16 FK OK';
END;
$$;

CALL erase_test_data();
CALL insert_test_data(10);
SELECT 'client' AS tbl, count(*) FROM client UNION ALL SELECT 'courier', count(*) FROM courier
UNION ALL SELECT 'product_category', count(*) FROM product_category UNION ALL SELECT 'restaurant', count(*) FROM restaurant
UNION ALL SELECT 'address', count(*) FROM address UNION ALL SELECT 'product', count(*) FROM product
UNION ALL SELECT 'order', count(*) FROM "order" UNION ALL SELECT 'review', count(*) FROM review
UNION ALL SELECT 'payment', count(*) FROM payment UNION ALL SELECT 'client_address', count(*) FROM client_address
UNION ALL SELECT 'order_structure', count(*) FROM order_structure UNION ALL SELECT 'courier_pay', count(*) FROM courier_pay;

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM client) = 10;
    ASSERT (SELECT count(*) FROM courier) = 10;
    ASSERT (SELECT count(*) FROM product_category) = 10;
    ASSERT (SELECT count(*) FROM restaurant) = 10;
    ASSERT (SELECT count(*) FROM address) = 50;
    ASSERT (SELECT count(*) FROM product) = 50;
    ASSERT (SELECT count(*) FROM "order") = 50;
    ASSERT (SELECT count(*) FROM review) = 50;
    ASSERT (SELECT count(*) FROM payment) = 50;
    ASSERT (SELECT count(*) FROM client_address) = 40;
    ASSERT (SELECT count(*) FROM courier_pay) = 60;
    ASSERT NOT EXISTS (SELECT 1 FROM client WHERE password !~ '^[0-9a-f]{32}$' OR login = '' OR phone_number = '');
    ASSERT EXISTS (SELECT 1 FROM courier WHERE status <> 'уволен');
    ASSERT NOT EXISTS (SELECT 1 FROM "order" WHERE total_amount < 1000 OR commission <> round(order_amount * .1, 2)
        OR total_amount <> order_amount + commission OR delivery_timestamp < order_timestamp);
    ASSERT NOT EXISTS (SELECT 1 FROM "order" o LEFT JOIN client_address ca USING (client_id, address_id) WHERE ca.client_id IS NULL);
    ASSERT NOT EXISTS (SELECT 1 FROM order_structure s JOIN "order" o USING (order_id)
        JOIN product p USING (product_id) WHERE o.restaurant_id <> p.restaurant_id);
    ASSERT NOT EXISTS (SELECT 1 FROM "order" o LEFT JOIN payment p ON o.order_id = p.order_id AND p.status = 'успех'
        GROUP BY o.order_id HAVING count(p.payment_id) <> 1);
    ASSERT NOT EXISTS (SELECT 1 FROM payment p JOIN "order" o USING(order_id) WHERE p.amount <> o.total_amount OR o.pay_status <> 'оплачен');
    ASSERT NOT EXISTS (SELECT 1 FROM client_address GROUP BY client_id, address_id HAVING count(*) > 1);
    ASSERT NOT EXISTS (SELECT 1 FROM order_structure GROUP BY order_id, product_id HAVING count(*) > 1);
    ASSERT NOT EXISTS (SELECT 1 FROM restaurant WHERE work_end <= work_start);
    ASSERT NOT EXISTS (SELECT 1 FROM courier WHERE dismissal_date < hire_date);
    ASSERT NOT EXISTS (SELECT 1 FROM review r JOIN "order" o USING (order_id) WHERE r.client_id <> o.client_id
        OR CASE r.entity_type WHEN 'заказ' THEN r.entity_id <> o.order_id WHEN 'ресторан' THEN r.entity_id <> o.restaurant_id
             WHEN 'блюдо' THEN NOT EXISTS (SELECT 1 FROM order_structure s WHERE s.order_id = r.order_id AND s.product_id = r.entity_id) END);
    ASSERT NOT EXISTS (SELECT 1 FROM product p WHERE p.rating IS DISTINCT FROM
        (SELECT round(avg(rating), 2) FROM review WHERE entity_type = 'блюдо' AND entity_id = p.product_id));
    ASSERT NOT EXISTS (SELECT 1 FROM restaurant r WHERE r.rating IS DISTINCT FROM
        (SELECT round(avg(rating), 2) FROM review WHERE entity_type = 'ресторан' AND entity_id = r.restaurant_id));
    ASSERT NOT EXISTS (SELECT 1 FROM courier_pay cp WHERE cp.amount IS DISTINCT FROM round(cp.coefficient_used * coalesce(
        (SELECT sum(o.commission) FROM "order" o WHERE o.courier_id = cp.courier_id AND o.status = 'доставлен'
             AND extract(year FROM o.order_timestamp) = cp.year AND extract(month FROM o.order_timestamp) = cp.month), 0), 2));
    ASSERT NOT EXISTS (SELECT 1 FROM "order" WHERE order_timestamp < current_date - 180 OR order_timestamp > localtimestamp);
    RAISE NOTICE 'C.1-C.8, D.1-D.14: distribution and generated data OK';
    FOR i IN 1..10 LOOP CALL insert_test_data(10); END LOOP;
    ASSERT (SELECT count(*) FROM client) = 110;
    ASSERT (SELECT count(*) FROM "order") = 550;
    ASSERT (SELECT count(*) FROM payment) = 550;
    ASSERT (SELECT count(*) FROM courier_pay) = 660;
    RAISE NOTICE 'C.9: 10 repeated calls, 550 orders and 660 payments to couriers OK';
END;
$$;

DO $$
DECLARE rid uuid; category uuid; pid uuid; count_before int; sample_order record;
        score int := 3; review_ids uuid[] := ARRAY[]::uuid[]; new_review_id uuid; first_review uuid;
BEGIN
    SELECT restaurant_id INTO rid FROM restaurant LIMIT 1;
    SELECT product_category_id INTO category FROM product_category LIMIT 1;
    SELECT count(*) INTO count_before FROM product;
    CALL add_product(rid, category, 'Тестовое блюдо', 250, 4.5, 'доступно', 'Описание');
    ASSERT (SELECT count(*) FROM product) = count_before + 1;
    SELECT product_id INTO pid FROM product WHERE product_name = 'Тестовое блюдо' AND restaurant_id = rid;
    BEGIN
        CALL add_product('00000000-0000-0000-0000-000000000000', category, 'Ошибка', 250, NULL, 'доступно', 'Описание');
        RAISE EXCEPTION 'Expected missing restaurant error';
    EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'E.2: %', SQLERRM; END;
    BEGIN
        CALL add_product(rid, '00000000-0000-0000-0000-000000000000', 'Ошибка', 250, NULL, 'доступно', 'Описание');
        RAISE EXCEPTION 'Expected missing category error';
    EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'E.2: %', SQLERRM; END;
    BEGIN
        CALL add_product(rid, category, 'Ошибка', -1, NULL, 'доступно', 'Описание');
        RAISE EXCEPTION 'Expected negative price error';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'E.2: %', SQLERRM; END;

    FOR sample_order IN SELECT order_id, client_id FROM "order" WHERE restaurant_id = rid LIMIT 3 LOOP
        INSERT INTO order_structure VALUES (sample_order.order_id, pid, 1);
        INSERT INTO review(client_id, entity_id, entity_type, order_id, description, rating)
        VALUES (sample_order.client_id, pid, 'блюдо', sample_order.order_id, 'Тестовый отзыв', score)
        RETURNING review_id INTO new_review_id;
        review_ids := array_append(review_ids, new_review_id);
        score := score + 1;
    END LOOP;
    ASSERT (SELECT rating FROM product WHERE product_id = pid) = 4;
    first_review := review_ids[1];
    DELETE FROM review WHERE review_id = first_review;
    ASSERT (SELECT rating FROM product WHERE product_id = pid) = 4.5;
    UPDATE review SET rating = 3 WHERE review_id = review_ids[2];
    ASSERT (SELECT rating FROM product WHERE product_id = pid) = 4;
    -- Move a review from a product to its own order and check the old aggregate.
    DELETE FROM review r WHERE entity_type = 'заказ' AND r.order_id = (SELECT order_id FROM review WHERE review_id = review_ids[2]);
    UPDATE review SET entity_type = 'заказ', entity_id = order_id WHERE review_id = review_ids[2];
    ASSERT (SELECT rating FROM product WHERE product_id = pid) = 5;
    DELETE FROM review WHERE review_id = ANY(review_ids);
    ASSERT (SELECT rating FROM product WHERE product_id = pid) IS NULL;
    RAISE NOTICE 'E.1-E.4: add_product and rating 4 -> 4.5 -> 4 -> 5 -> NULL OK';
END;
$$;

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM get_statistic()) = (SELECT count(*) FROM restaurant);
    ASSERT NOT EXISTS (SELECT 1 FROM get_statistic() WHERE total_amount > 0 AND (best_user IS NULL OR best_product_name IS NULL OR total_amount < avg_amount));
    ASSERT NOT EXISTS (SELECT 1 FROM get_statistic() s WHERE best_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM client WHERE login = s.best_user));
    RAISE NOTICE 'E.5: statistics for all restaurants OK';
END;
$$;

CREATE TEMP TABLE before_salary ON COMMIT DROP AS SELECT courier_id, coefficient FROM courier;
CALL courier_salary();
CREATE TEMP TABLE first_salary ON COMMIT DROP AS SELECT * FROM courier_pay;
CALL courier_salary();
DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT 1 FROM courier c JOIN before_salary b USING(courier_id)
        WHERE c.status = 'уволен' AND c.coefficient <> b.coefficient);
    ASSERT NOT EXISTS (SELECT * FROM courier_pay EXCEPT SELECT * FROM first_salary);
    ASSERT (SELECT count(*) FROM courier_pay) = 660;
    ASSERT NOT EXISTS (SELECT 1 FROM courier c WHERE c.status <> 'уволен' AND c.coefficient <> (
        SELECT CASE WHEN count(*) > 500 THEN 0.5 WHEN count(*) > 250 THEN 0.3 WHEN count(*) > 150 THEN 0.2 ELSE 0.1 END
        FROM "order" o WHERE o.courier_id = c.courier_id AND o.status = 'доставлен'
            AND date_trunc('month', o.order_timestamp) = date_trunc('month', current_date)));
    ASSERT NOT EXISTS (SELECT 1 FROM how_much_money WHERE commission <> sum_with_commission - sum_no_commission
        OR commission_diff IS DISTINCT FROM commission - prev_commission OR net_profit <> commission - courier_pay);
    ASSERT (SELECT array_agg(column_name::text ORDER BY ordinal_position) FROM information_schema.columns
        WHERE table_schema = 'galanov_food' AND table_name = 'how_much_money') = ARRAY['year_month','sum_no_commission',
            'sum_with_commission','commission','prev_commission','commission_diff','courier_pay','net_profit'];
    RAISE NOTICE 'E.6-E.7, F: salary idempotency, dismissed couriers, report formulas OK';
END;
$$;
SELECT * FROM how_much_money;

-- Create a missing delivery month between two nonempty months.
SAVEPOINT gap_test;
UPDATE "order" SET status = 'отменён', delivery_timestamp = NULL
WHERE date_trunc('month', order_timestamp) = date_trunc('month', current_date - interval '2 months');
UPDATE courier_pay SET amount = 0 WHERE year = extract(year FROM current_date - interval '2 months')
AND month = extract(month FROM current_date - interval '2 months');
DO $$
BEGIN
    ASSERT EXISTS (SELECT 1 FROM how_much_money WHERE year_month = to_char(current_date - interval '2 months', 'YYYY-MM')
        AND sum_no_commission = 0 AND sum_with_commission = 0 AND commission = 0 AND courier_pay = 0 AND net_profit = 0);
    ASSERT (SELECT count(*) FROM how_much_money) = 6;
    RAISE NOTICE 'F.3: missing month present with zero sums OK';
END;
$$;
ROLLBACK TO SAVEPOINT gap_test;

-- Check that a rate from the preceding month is used even after recalculation.
SAVEPOINT salary_test;
DO $$
DECLARE c_id uuid; applied numeric; amount_before numeric; count_today bigint;
BEGIN
    SELECT courier_id INTO c_id FROM courier WHERE status <> 'уволен' LIMIT 1;
    UPDATE courier_pay SET coefficient_used = 0.3 WHERE courier_id = c_id
        AND year = extract(year FROM current_date) AND month = extract(month FROM current_date);
    SELECT count(*) INTO count_today FROM "order" WHERE courier_id = c_id AND status = 'доставлен'
        AND date_trunc('month', order_timestamp) = date_trunc('month', current_date);
    INSERT INTO "order"(courier_id, client_id, address_id, restaurant_id, order_timestamp, delivery_timestamp,
        order_amount, commission, total_amount, status, description)
    SELECT c_id, o.client_id, o.address_id, o.restaurant_id, localtimestamp, localtimestamp,
        1000, 100, 1100, 'доставлен', 'Проверка коэффициента'
    FROM (SELECT * FROM "order" LIMIT 1) o CROSS JOIN generate_series(1, 151 - count_today);
    CALL courier_salary();
    ASSERT (SELECT coefficient FROM courier WHERE courier_id = c_id) = 0.2;
    SELECT coefficient_used, amount INTO applied, amount_before FROM courier_pay WHERE courier_id = c_id
        AND year = extract(year FROM current_date) AND month = extract(month FROM current_date);
    ASSERT applied = 0.3;
    CALL courier_salary();
    ASSERT (SELECT amount FROM courier_pay WHERE courier_id = c_id AND year = extract(year FROM current_date)
        AND month = extract(month FROM current_date)) = amount_before;
    RAISE NOTICE 'E.6-E.7: 151 deliveries, applied rate 0.3, next rate 0.2, repeat OK';
END;
$$;
ROLLBACK TO SAVEPOINT salary_test;

EXPLAIN ANALYZE SELECT c.courier_id,
    (SELECT count(*) FROM "order" o WHERE o.courier_id = c.courier_id AND o.status = 'доставлен'),
    (SELECT coalesce(sum(commission), 0) FROM "order" o WHERE o.courier_id = c.courier_id AND o.status = 'доставлен') FROM courier c;
EXPLAIN ANALYZE SELECT c.courier_id, count(o.order_id), coalesce(sum(o.commission), 0)
    FROM courier c LEFT JOIN "order" o ON o.courier_id = c.courier_id AND o.status = 'доставлен' GROUP BY c.courier_id;
EXPLAIN ANALYZE SELECT * FROM get_statistic();

CALL erase_test_data();
DO $$
DECLARE t record; n bigint;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'galanov_food' LOOP
        EXECUTE format('SELECT count(*) FROM %I', t.tablename) INTO n;
        ASSERT n = 0;
    END LOOP;
    RAISE NOTICE 'I.1: all 12 tables empty OK';
END;
$$;
CALL erase_test_data();
CALL insert_test_data(10);
DO $$ BEGIN ASSERT (SELECT count(*) FROM "order") = 50; RAISE NOTICE 'I.2-I.3: regeneration OK'; END $$;
ROLLBACK;
