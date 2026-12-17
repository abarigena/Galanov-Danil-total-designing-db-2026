BEGIN;
SET LOCAL search_path TO galanov_food, exts;

CREATE PROCEDURE insert_test_data(value int)
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE
    i int; j int; k int; n int; idx int; restaurant_idx int;
    new_id uuid; cid uuid; rid uuid; oid uuid; aid uuid; courier_id_value uuid;
    categories uuid[] := ARRAY[]::uuid[];
    couriers uuid[] := ARRAY[]::uuid[];
    restaurants uuid[] := ARRAY[]::uuid[];
    clients uuid[] := ARRAY[]::uuid[];
    customer_addresses uuid[];
    product_ids uuid[] := ARRAY[]::uuid[];
    prices numeric[] := ARRAY[]::numeric[];
    selected_products uuid[]; quantities numeric[];
    product_price numeric; order_sum numeric; fee numeric;
    created_at timestamp; delivered_at timestamp;
    ord_status order_status; cour_status courier_status; review_type review_entity_type;
    target_id uuid; token text;
    first_month date := date_trunc('month', current_date - interval '5 months')::date;
    last_month date := date_trunc('month', current_date)::date;
BEGIN
    IF value IS NULL OR value < 0 THEN RAISE EXCEPTION 'value должно быть неотрицательным'; END IF;
    IF value = 0 THEN RETURN; END IF;

    FOR i IN 1..value LOOP
        token := replace(exts.uuid_generate_v4()::text, '-', '');
        INSERT INTO product_category(product_category_name) VALUES ('Категория ' || left(token, 10))
        RETURNING product_category_id INTO new_id;
        categories := array_append(categories, new_id);

        cour_status := (enum_range(NULL::courier_status))[1 + floor(random() * 4)::int];
        IF i = 1 THEN cour_status := 'свободен'; END IF;
        INSERT INTO courier(fio, phone_number, status, hire_date, dismissal_date)
        VALUES ('Курьер ' || left(token, 10), '7' || lpad(floor(random() * 10000000000)::bigint::text, 10, '0'),
                cour_status, greatest(first_month, current_date - 180),
                CASE WHEN cour_status = 'уволен' THEN current_date END)
        RETURNING courier_id INTO new_id;
        couriers := array_append(couriers, new_id);

        -- Each batch has new clients, so retries only need to resolve a rare number collision.
        LOOP
            INSERT INTO client(login, password, phone_number)
            VALUES ('client_' || token, md5(random()::text), '7' || lpad(floor(random() * 10000000000)::bigint::text, 10, '0'))
            ON CONFLICT DO NOTHING RETURNING client_id INTO cid;
            EXIT WHEN FOUND;
            token := replace(exts.uuid_generate_v4()::text, '-', '');
        END LOOP;
        clients := array_append(clients, cid);

        INSERT INTO address(street, house_number) VALUES ('Ресторанная ' || token, '1')
        RETURNING address_id INTO aid;
        INSERT INTO restaurant(restaurant_name, address_id, description, work_start, work_end, company_details, status)
        VALUES ('Ресторан ' || left(token, 10), aid, 'Кухня и доставка', '09:00', '23:00',
                'Реквизиты ' || token, (enum_range(NULL::restaurant_status))[1 + floor(random() * 2)::int])
        RETURNING restaurant_id INTO rid;
        restaurants := array_append(restaurants, rid);

        FOR j IN 1..4 LOOP
            INSERT INTO address(street, house_number, apartment_office)
            VALUES ('Улица ' || token, j::text, CASE WHEN j <> 1 THEN (10 + j)::text END)
            RETURNING address_id INTO aid;
            INSERT INTO client_address VALUES (cid, aid);
        END LOOP;
    END LOOP;

    FOR i IN 1..value LOOP
        rid := restaurants[i];
        FOR j IN 1..5 LOOP
            INSERT INTO product(product_name, product_category_id, price, restaurant_id, photo_url, status, description)
            VALUES ('Блюдо ' || i || '-' || j, categories[1 + floor(random() * value)::int],
                    round((1000 + random() * 900)::numeric, 2), rid,
                    CASE WHEN random() < 0.5 THEN 'https://example.com/menu/' || exts.uuid_generate_v4() || '.jpg' END,
                    (enum_range(NULL::product_status))[1 + floor(random() * 3)::int], 'Описание блюда')
            RETURNING product_id, price INTO new_id, product_price;
            product_ids := array_append(product_ids, new_id);
            prices := array_append(prices, product_price);
        END LOOP;
    END LOOP;

    FOR i IN 1..value LOOP
        cid := clients[i];
        SELECT array_agg(address_id ORDER BY address_id) INTO customer_addresses FROM client_address WHERE client_id = cid;
        FOR j IN 1..5 LOOP
            restaurant_idx := 1 + ((i + j - 2) % value);
            rid := restaurants[restaurant_idx];
            n := 1 + floor(random() * 5)::int;
            selected_products := ARRAY[]::uuid[];
            quantities := ARRAY[]::numeric[];
            order_sum := 0;
            FOR k IN 1..n LOOP
                idx := (restaurant_idx - 1) * 5 + 1 + ((j + k - 2) % 5);
                selected_products := array_append(selected_products, product_ids[idx]);
                quantities := array_append(quantities, 1 + floor(random() * 3)::int);
                order_sum := order_sum + prices[idx] * quantities[k];
            END LOOP;
            fee := round(order_sum * 0.10, 2);

            -- Distribute across six calendar months; no future or pre-hire orders.
            created_at := greatest(first_month::timestamp + ((i + j - 2) % 6) * interval '1 month',
                                   (current_date - 180)::timestamp);
            created_at := created_at + random() * least(interval '27 days', greatest(localtimestamp - created_at, interval '0'));
            ord_status := (enum_range(NULL::order_status))[1 + floor(random() * 5)::int];
            IF j = 1 OR (i = 1 AND j = 2) THEN ord_status := 'доставлен'; END IF;
            delivered_at := CASE WHEN ord_status = 'доставлен' THEN least(localtimestamp, created_at + interval '1 hour') END;
            courier_id_value := couriers[1 + floor(random() * value)::int];
            INSERT INTO "order"(courier_id, client_id, address_id, restaurant_id, order_timestamp, delivery_timestamp,
                                 order_amount, commission, total_amount, status, pay_status, description)
            VALUES (courier_id_value, cid, customer_addresses[1 + floor(random() * 4)::int], rid,
                    created_at, delivered_at, order_sum, fee, order_sum + fee, ord_status, 'ожидает', 'Тестовый заказ')
            RETURNING order_id INTO oid;

            FOR k IN 1..n LOOP
                INSERT INTO order_structure VALUES (oid, selected_products[k], quantities[k]);
            END LOOP;
            INSERT INTO payment(order_id, payment_type, amount, transaction_reference, payment_timestamp, status)
            VALUES (oid, (enum_range(NULL::payment_type))[1 + floor(random() * 3)::int], order_sum + fee,
                    exts.uuid_generate_v4()::text, created_at, (enum_range(NULL::payment_status))[1]);

            review_type := (enum_range(NULL::review_entity_type))[
                CASE WHEN i = 1 AND j <= 3 THEN j ELSE 1 + floor(random() * 3)::int END];
            target_id := CASE review_type WHEN 'блюдо' THEN selected_products[1 + floor(random() * n)::int]
                         WHEN 'ресторан' THEN rid ELSE oid END;
            INSERT INTO review(client_id, review_timestamp, entity_id, entity_type, order_id, description, photo_url, rating)
            VALUES (cid, coalesce(delivered_at, created_at), target_id, review_type, oid, 'Отзыв о заказе',
                    CASE WHEN random() < 0.3 THEN 'https://example.com/reviews/' || exts.uuid_generate_v4() || '.jpg' END,
                    1 + floor(random() * 5)::int);
        END LOOP;
    END LOOP;

    -- The next month's rate depends on the previous month's deliveries.
    WITH delivery_totals AS (
        SELECT courier_id, date_trunc('month', order_timestamp)::date AS month_start,
               count(*) AS cnt, sum(commission) AS commissions
        FROM "order" WHERE courier_id = ANY(couriers) AND status = 'доставлен'
        GROUP BY 1, 2
    ), history AS (
        SELECT c.courier_id, m.month_start::date AS month_start, coalesce(d.commissions, 0) AS commissions,
               CASE WHEN d.cnt > 500 THEN 0.5 WHEN d.cnt > 250 THEN 0.3
                    WHEN d.cnt > 150 THEN 0.2 ELSE 0.1 END AS next_rate
        FROM unnest(couriers) AS c(courier_id)
        CROSS JOIN generate_series(first_month, last_month, interval '1 month') AS m(month_start)
        LEFT JOIN delivery_totals d ON d.courier_id = c.courier_id AND d.month_start = m.month_start::date
    ), rates AS (
        SELECT *, lag(next_rate, 1, 0.1) OVER (PARTITION BY courier_id ORDER BY month_start) AS applied
        FROM history
    ), saved AS (
        INSERT INTO courier_pay(year, month, courier_id, amount, coefficient_used)
        SELECT extract(year FROM month_start), extract(month FROM month_start), courier_id,
               round(applied * commissions, 2), applied FROM rates RETURNING courier_id
    )
    UPDATE courier c SET coefficient = r.next_rate FROM rates r
    WHERE c.courier_id = r.courier_id AND r.month_start = last_month AND c.status <> 'уволен';
END;
$$;

CREATE PROCEDURE erase_test_data()
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    SET CONSTRAINTS order_products_check, order_products_remove_check, order_pay_status_check IMMEDIATE;
    TRUNCATE TABLE review, payment, order_structure, courier_pay, "order", product,
                   restaurant, client_address, address, client, courier, product_category;
    SET CONSTRAINTS order_products_check, order_products_remove_check, order_pay_status_check DEFERRED;
END;
$$;
COMMIT;
