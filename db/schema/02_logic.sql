BEGIN;
SET LOCAL search_path TO galanov_food, exts;

CREATE FUNCTION check_order_structure() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM "order" o JOIN product p ON p.restaurant_id = o.restaurant_id
        WHERE o.order_id = NEW.order_id AND p.product_id = NEW.product_id
        FOR SHARE OF o, p
    ) THEN
        RAISE EXCEPTION 'Блюдо должно принадлежать ресторану заказа' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER order_structure_check BEFORE INSERT OR UPDATE ON order_structure
FOR EACH ROW EXECUTE FUNCTION check_order_structure();

CREATE FUNCTION check_order_has_products() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE affected_order uuid;
BEGIN
    IF TG_TABLE_NAME = 'order' THEN
        affected_order := NEW.order_id;
    ELSE
        affected_order := OLD.order_id;
    END IF;
    PERFORM 1 FROM "order" WHERE order_id = affected_order FOR UPDATE;
    IF FOUND AND NOT EXISTS (SELECT 1 FROM order_structure WHERE order_id = affected_order) THEN
        RAISE EXCEPTION 'В заказе должна быть хотя бы одна позиция' USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER order_products_check AFTER INSERT ON "order"
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_order_has_products();
CREATE CONSTRAINT TRIGGER order_products_remove_check AFTER DELETE OR UPDATE OF order_id ON order_structure
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_order_has_products();

CREATE FUNCTION check_review() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM "order" o
        WHERE o.order_id = NEW.order_id AND o.client_id = NEW.client_id
          AND CASE NEW.entity_type
              WHEN 'заказ' THEN NEW.entity_id = o.order_id
              WHEN 'ресторан' THEN NEW.entity_id = o.restaurant_id
              WHEN 'блюдо' THEN EXISTS (
                  SELECT 1 FROM order_structure s
                  WHERE s.order_id = o.order_id AND s.product_id = NEW.entity_id FOR KEY SHARE)
          END
        FOR SHARE OF o
    ) THEN
        RAISE EXCEPTION 'Отзыв допустим только на объект собственного заказа' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER review_check BEFORE INSERT OR UPDATE ON review
FOR EACH ROW EXECUTE FUNCTION check_review();

CREATE FUNCTION check_payment() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE expected_amount numeric;
BEGIN
    SELECT total_amount INTO expected_amount FROM "order" WHERE order_id = NEW.order_id FOR UPDATE;
    IF NEW.amount IS DISTINCT FROM expected_amount THEN
        RAISE EXCEPTION 'Сумма платежа должна совпадать с суммой заказа' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER payment_check BEFORE INSERT OR UPDATE ON payment
FOR EACH ROW EXECUTE FUNCTION check_payment();

CREATE FUNCTION get_order_pay_status(p_order_id uuid) RETURNS order_pay_status
LANGUAGE sql SET search_path TO galanov_food, exts AS $$
    SELECT CASE WHEN bool_or(status = 'успех') THEN 'оплачен'::order_pay_status
                WHEN count(*) = 0 OR bool_or(status = 'в_обработке') THEN 'ожидает'::order_pay_status
                ELSE 'ошибка'::order_pay_status END
    FROM payment WHERE order_id = p_order_id;
$$;

CREATE FUNCTION update_pay_status() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE affected uuid[] := ARRAY[]::uuid[];
        id uuid;
BEGIN
    IF TG_OP <> 'INSERT' THEN affected := array_append(affected, OLD.order_id); END IF;
    IF TG_OP <> 'DELETE' THEN affected := array_append(affected, NEW.order_id); END IF;
    FOR id IN SELECT DISTINCT unnest(affected) ORDER BY 1 LOOP
        PERFORM 1 FROM "order" WHERE order_id = id FOR UPDATE;
        UPDATE "order" SET pay_status = get_order_pay_status(id) WHERE order_id = id;
    END LOOP;
    RETURN NULL;
END;
$$;
CREATE TRIGGER payment_status_change AFTER INSERT OR UPDATE OR DELETE ON payment
FOR EACH ROW EXECUTE FUNCTION update_pay_status();

CREATE FUNCTION check_order_pay_status() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE actual order_pay_status;
BEGIN
    SELECT pay_status INTO actual FROM "order" WHERE order_id = NEW.order_id;
    IF FOUND AND actual <> get_order_pay_status(NEW.order_id) THEN
        RAISE EXCEPTION 'Статус оплаты заказа должен соответствовать попыткам оплаты' USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER order_pay_status_check AFTER INSERT OR UPDATE OF pay_status ON "order"
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_order_pay_status();

CREATE FUNCTION protect_order_links() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF NEW.restaurant_id <> OLD.restaurant_id AND (
        EXISTS (SELECT 1 FROM order_structure WHERE order_id = OLD.order_id)
        OR EXISTS (SELECT 1 FROM review WHERE order_id = OLD.order_id)
    ) THEN RAISE EXCEPTION 'Нельзя менять ресторан оформленного заказа' USING ERRCODE = '23514'; END IF;
    IF NEW.client_id <> OLD.client_id AND EXISTS (SELECT 1 FROM review WHERE order_id = OLD.order_id) THEN
        RAISE EXCEPTION 'Нельзя менять клиента заказа с отзывами' USING ERRCODE = '23514';
    END IF;
    IF NEW.total_amount <> OLD.total_amount AND EXISTS (SELECT 1 FROM payment WHERE order_id = OLD.order_id) THEN
        RAISE EXCEPTION 'Нельзя менять сумму заказа с платежами' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER order_links_check BEFORE UPDATE OF restaurant_id, client_id, total_amount ON "order"
FOR EACH ROW EXECUTE FUNCTION protect_order_links();

CREATE FUNCTION protect_product_links() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF NEW.restaurant_id <> OLD.restaurant_id AND EXISTS (
        SELECT 1 FROM order_structure WHERE product_id = OLD.product_id
    ) THEN RAISE EXCEPTION 'Нельзя менять ресторан заказанного блюда' USING ERRCODE = '23514'; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER product_links_check BEFORE UPDATE OF restaurant_id ON product
FOR EACH ROW EXECUTE FUNCTION protect_product_links();

CREATE FUNCTION protect_review_links() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.order_id = OLD.order_id AND NEW.product_id = OLD.product_id THEN RETURN NEW; END IF;
    IF EXISTS (SELECT 1 FROM review WHERE order_id = OLD.order_id AND entity_type = 'блюдо' AND entity_id = OLD.product_id) THEN
        RAISE EXCEPTION 'Нельзя удалять позицию заказа с отзывом' USING ERRCODE = '23514';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER review_links_check BEFORE UPDATE OR DELETE ON order_structure
FOR EACH ROW EXECUTE FUNCTION protect_review_links();

CREATE FUNCTION rating_change() RETURNS trigger
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE old_id uuid; new_id uuid;
        old_type review_entity_type; new_type review_entity_type;
        target record;
BEGIN
    IF TG_OP <> 'INSERT' THEN old_id := OLD.entity_id; old_type := OLD.entity_type; END IF;
    IF TG_OP <> 'DELETE' THEN new_id := NEW.entity_id; new_type := NEW.entity_type; END IF;
    FOR target IN SELECT DISTINCT id, kind FROM (VALUES (old_id, old_type), (new_id, new_type)) v(id, kind)
                  WHERE id IS NOT NULL ORDER BY kind, id LOOP
        IF target.kind = 'блюдо' THEN
            PERFORM 1 FROM product WHERE product_id = target.id FOR UPDATE;
            UPDATE product SET rating = (SELECT round(avg(rating), 2) FROM review
                WHERE entity_type = 'блюдо' AND entity_id = target.id) WHERE product_id = target.id;
        ELSIF target.kind = 'ресторан' THEN
            PERFORM 1 FROM restaurant WHERE restaurant_id = target.id FOR UPDATE;
            UPDATE restaurant SET rating = (SELECT round(avg(rating), 2) FROM review
                WHERE entity_type = 'ресторан' AND entity_id = target.id) WHERE restaurant_id = target.id;
        END IF;
    END LOOP;
    RETURN NULL;
END;
$$;
CREATE TRIGGER review_rating_change AFTER INSERT OR UPDATE OR DELETE ON review
FOR EACH ROW EXECUTE FUNCTION rating_change();

CREATE PROCEDURE add_product(p_restaurant_id uuid, p_product_category_id uuid,
    p_name varchar, p_price numeric, p_rating numeric, p_status product_status,
    p_description text, p_photo_url text DEFAULT NULL)
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM restaurant WHERE restaurant_id = p_restaurant_id) THEN
        RAISE EXCEPTION 'Ресторан % не найден', p_restaurant_id USING ERRCODE = '23503';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM product_category WHERE product_category_id = p_product_category_id) THEN
        RAISE EXCEPTION 'Категория % не найдена', p_product_category_id USING ERRCODE = '23503';
    END IF;
    IF p_price < 0 THEN RAISE EXCEPTION 'Цена должна быть неотрицательной' USING ERRCODE = '23514'; END IF;
    IF p_rating NOT BETWEEN 0 AND 5 THEN RAISE EXCEPTION 'Рейтинг должен быть от 0 до 5' USING ERRCODE = '23514'; END IF;
    INSERT INTO product(restaurant_id, product_category_id, product_name, price, rating, status, description, photo_url)
    VALUES (p_restaurant_id, p_product_category_id, p_name, p_price, NULL, p_status, p_description, p_photo_url);
END;
$$;

CREATE FUNCTION get_statistic() RETURNS TABLE(restaurant_name varchar, best_product_name varchar,
    total_amount numeric, avg_amount numeric, best_user varchar)
LANGUAGE sql SET search_path TO galanov_food, exts AS $$
    WITH delivered AS MATERIALIZED (
        SELECT order_id, restaurant_id, client_id, total_amount FROM "order" WHERE status = 'доставлен'
    ), totals AS (
        SELECT restaurant_id, sum(total_amount) AS total, avg(total_amount) AS average FROM delivered GROUP BY restaurant_id
    ), product_counts AS (
        SELECT d.restaurant_id, s.product_id, sum(s.quantity) AS quantity
        FROM delivered d JOIN order_structure s USING (order_id) GROUP BY d.restaurant_id, s.product_id
    ), best_products AS (
        SELECT DISTINCT ON (restaurant_id) restaurant_id, product_id
        FROM product_counts ORDER BY restaurant_id, quantity DESC, random()
    ), client_counts AS (
        SELECT restaurant_id, client_id, count(*) AS purchases FROM delivered GROUP BY restaurant_id, client_id
    ), best_clients AS (
        SELECT DISTINCT ON (restaurant_id) restaurant_id, client_id
        FROM client_counts ORDER BY restaurant_id, purchases DESC, random()
    )
    SELECT r.restaurant_name, p.product_name, coalesce(t.total, 0), t.average, c.login
    FROM restaurant r LEFT JOIN totals t USING (restaurant_id)
    LEFT JOIN best_products bp USING (restaurant_id) LEFT JOIN product p USING (product_id)
    LEFT JOIN best_clients bc ON bc.restaurant_id = r.restaurant_id LEFT JOIN client c ON c.client_id = bc.client_id;
$$;

CREATE PROCEDURE courier_salary()
LANGUAGE plpgsql SET search_path TO galanov_food, exts AS $$
DECLARE month_start date := date_trunc('month', current_date)::date;
BEGIN
    -- Lock couriers so two salary calculations cannot overwrite the applied coefficient.
    PERFORM courier_id FROM courier ORDER BY courier_id FOR UPDATE;
    WITH deliveries AS (
        SELECT courier_id, count(*) AS cnt, sum(commission) AS commissions FROM "order"
        WHERE status = 'доставлен' AND order_timestamp >= month_start
          AND order_timestamp < month_start + interval '1 month' GROUP BY courier_id
    ), calculated AS (
        SELECT c.courier_id, coalesce(cp.coefficient_used, c.coefficient) AS applied,
               coalesce(d.commissions, 0) AS commissions,
               CASE WHEN d.cnt > 500 THEN 0.5 WHEN d.cnt > 250 THEN 0.3
                    WHEN d.cnt > 150 THEN 0.2 ELSE 0.1 END AS next_coefficient
        FROM courier c LEFT JOIN deliveries d USING (courier_id)
        LEFT JOIN courier_pay cp ON cp.courier_id = c.courier_id
            AND cp.year = extract(year FROM month_start) AND cp.month = extract(month FROM month_start)
    ), saved AS (
        INSERT INTO courier_pay(year, month, courier_id, amount, coefficient_used)
        SELECT extract(year FROM month_start), extract(month FROM month_start), courier_id,
               round(applied * commissions, 2), applied FROM calculated
        ON CONFLICT (year, month, courier_id) DO UPDATE SET amount = excluded.amount,
            coefficient_used = excluded.coefficient_used RETURNING courier_id
    )
    UPDATE courier c SET coefficient = x.next_coefficient FROM calculated x JOIN saved s USING (courier_id)
    WHERE c.courier_id = x.courier_id AND c.status <> 'уволен';
END;
$$;

CREATE VIEW how_much_money AS
WITH RECURSIVE monthly AS (
    SELECT date_trunc('month', order_timestamp)::date AS month_start,
           sum(order_amount) AS without_fee, sum(total_amount) AS with_fee
    FROM "order" WHERE status = 'доставлен' GROUP BY 1
), bounds AS (
    SELECT min(month_start) AS first_month, max(month_start) AS last_month FROM monthly
), months(month_start) AS (
    SELECT first_month FROM bounds WHERE first_month IS NOT NULL
    UNION ALL
    SELECT (m.month_start + interval '1 month')::date FROM months m, bounds b WHERE m.month_start < b.last_month
), wages AS (
    SELECT make_date(year, month, 1) AS month_start, sum(amount) AS amount FROM courier_pay GROUP BY 1
), amounts AS (
    SELECT m.month_start, coalesce(x.without_fee, 0) AS sum_no_commission,
           coalesce(x.with_fee, 0) AS sum_with_commission,
           coalesce(x.with_fee - x.without_fee, 0) AS commission,
           coalesce(w.amount, 0) AS courier_pay
    FROM months m LEFT JOIN monthly x USING (month_start) LEFT JOIN wages w USING (month_start)
), compared AS (
    SELECT *, lag(commission) OVER (ORDER BY month_start) AS prev_commission FROM amounts
)
SELECT to_char(month_start, 'YYYY-MM') AS year_month, sum_no_commission, sum_with_commission,
       commission, prev_commission, commission - prev_commission AS commission_diff,
       courier_pay, commission - courier_pay AS net_profit FROM compared ORDER BY month_start;
COMMIT;
