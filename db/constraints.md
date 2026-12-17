# FOOD-101. Обоснование ограничений

Схема `galanov_food`, PostgreSQL 15+. Состав таблиц соответствует ERD. Суммы хранятся с точностью до копеек, количество — до тысячных, рейтинг — до сотых. Типы даты и времени не содержат часовой пояс (BR-11.2, BR-11.6). Расширение `uuid-ossp` в схеме `exts` используется готовым (BR-13.3).

## Enum-типы

| Тип | Значения | BR |
|---|---|---|
| `restaurant_status` | активен, неактивен | 4.3 |
| `product_status` | доступно, нет_в_наличии, архив | 5.5 |
| `courier_status` | свободен, занят, на_доставке, уволен | 6.2 |
| `order_status` | создан, готовится, в_доставке, доставлен, отменён | 7.7 |
| `order_pay_status` | ожидает, оплачен, ошибка | 7.9 |
| `payment_status` | успех, ошибка, в_обработке | 8.2 |
| `payment_type` | карта, наличные, безнал | 8.2 |
| `review_entity_type` | блюдо, ресторан, заказ | 9.1 |

## Решения по ERD

1. В `payment` добавлены `payment_type`, `amount`, `transaction_reference`, `payment_timestamp`, `status`. Эти атрибуты относятся к отдельной попытке, поскольку их может быть несколько у одного заказа (BR-8.1–8.7). Статус оплаты заказа поддерживается триггером `payment_status_change`.
2. В `order` составной внешний ключ `(client_id, address_id)` ссылается на `client_address`. Он обеспечивает BR-7.4 при INSERT и UPDATE.
3. Триггер `order_structure_check` сравнивает ресторан блюда с рестораном заказа (BR-7.3). Ресторан уже хранится в обеих родительских таблицах, поэтому позиция содержит только свои ключи и количество. Триггеры на родительских таблицах защищают существующие связи при смене ресторана.
4. `review.entity_type` и `entity_id` реализуют полиморфную ссылку по контракту ERD. Обычный FK не может ссылаться на таблицу, зависящую от значения типа. Триггер `review_check` проверяет принадлежность заказа клиенту и соответствие объекта заказа (BR-9.1–9.2). Для блюда существование строки `order_structure` подтверждает, что блюдо заказано. Триггер `review_links_check` запрещает нарушить уже существующую ссылку при удалении или изменении позиции.
5. Отложенные триггеры `order_products_check` и `order_products_remove_check` проверяют наличие хотя бы одной позиции к завершению транзакции (BR-7.14). Поэтому заказ и его первые позиции добавляются в одной транзакции.

## CHECK-ограничения

| Таблица | Столбцы | Условие | BR | Обоснование |
|---|---|---|---|---|
| client | login | `btrim(login) <> ''` | 2.1, 11.4 | Логин необходим для регистрации |
| client | password | `~ '^[0-9a-f]{32}$'` | 2.3 | Формат MD5 |
| client, courier | phone_number | `~ '^\+?[0-9]{11}$'` | 2.1, 6.1, 11.6 | Поддержка номера из 11 цифр с необязательным плюсом |
| address | street, house_number, apartment_office | `btrim(...) <> ''` | 3.1–3.2, 11.4 | Адресные части при наличии должны быть заполнены |
| restaurant | restaurant_name, description, company_details | `btrim(...) <> ''` | 4.1, 4.5, 11.4 | Обязательные сведения ресторана |
| restaurant | work_start, work_end | `work_end > work_start` | 4.4 | Закрытие позже открытия |
| restaurant, product | rating | `BETWEEN 0 AND 5` | 4.2, 5.4 | Диапазон агрегированного рейтинга |
| courier | fio | `btrim(fio) <> ''` | 6.1, 11.4 | ФИО сотрудника |
| courier | hire_date, dismissal_date | `dismissal_date >= hire_date` | 6.3 | Увольнение после найма или в день найма |
| courier | status, dismissal_date | `status <> 'уволен' OR dismissal_date IS NOT NULL` | 6.3 | У уволенного дата обязательна |
| courier | coefficient | `BETWEEN 0.1 AND 0.5` | 6.4 | Допустимый коэффициент |
| courier_pay | year, month | `year BETWEEN 1 AND 9999`, `month BETWEEN 1 AND 12` | 10.1, 10.3 | Календарный месяц выплаты |
| courier_pay | amount | `amount >= 0` | 10.4 | Неотрицательная выплата |
| courier_pay | coefficient_used | `BETWEEN 0.1 AND 0.5` | 6.4, 10.2 | Применённый коэффициент |
| product_category | product_category_name | `btrim(...) <> ''` | 5.7, 11.4 | Заполненное название категории |
| product | product_name, description, photo_url | `btrim(...) <> ''` | 5.2, 5.6, 11.4 | При наличии строки содержат данные |
| product | price | `price >= 0` | 5.3 | Неотрицательная цена |
| order | description | `btrim(...) <> ''` | 11.3–11.4 | Обязательное поле ERD |
| order | order_amount | `order_amount >= 0` | 1.4, 7.10 | Стоимость блюд |
| order | commission, order_amount | `commission = round(order_amount * 0.10, 2)` | 1.4, 7.10 | Фиксированная комиссия с округлением до копеек |
| order | total_amount, order_amount, commission | `total_amount = order_amount + commission AND total_amount >= 1000` | 7.10–7.11 | Состав и минимальная сумма заказа |
| order | delivery_timestamp, order_timestamp | `delivery_timestamp >= order_timestamp` | 7.13 | Доставка не раньше оформления |
| order | status, delivery_timestamp | `status <> 'доставлен' OR delivery_timestamp IS NOT NULL` | 7.12 | У доставленного заказа есть время доставки |
| payment | amount | `amount >= 0` | 8.4, 7.11 | Денежная сумма попытки оплаты |
| payment | transaction_reference | `btrim(...) <> ''` | 8.3 | Идентификатор провайдера заполнен |
| order_structure | quantity | `quantity > 0` | 7.15 | Положительное количество, в том числе дробное |
| review | description, photo_url | `btrim(...) <> ''` | 9.3, 11.4 | Заполненный текст и ссылка при наличии |
| review | rating | `BETWEEN 1 AND 5` | 9.4 | Диапазон оценки клиента |

Триггер `payment_check` контролирует равенство суммы попытки общей сумме заказа (BR-8.4). Изменение суммы заказа с уже существующими платежами блокируется. После изменения попыток статус заказа пересчитывается по BR-8.7, при отсутствии попыток он ожидается. Отложенный `order_pay_status_check` сверяет статус заказа с фактическими попытками перед фиксацией транзакции.

## UNIQUE и составные первичные ключи

| Таблица | Столбцы | BR | Обоснование |
|---|---|---|---|
| client | login, phone_number (два ограничения) | 2.2 | Уникальные реквизиты клиента |
| address | street, house_number, apartment_office (`NULLS NOT DISTINCT`) | 3.1, 3.3–3.4 | Один физический адрес представлен одной записью, в том числе без квартиры |
| restaurant | address_id | 3.3 | Один ресторан на адрес |
| client_address | client_id, address_id (PK) | 2.5 | Уникальная привязка клиента к адресу |
| order_structure | order_id, product_id (PK) | 7.16 | Блюдо не дублируется в заказе |
| payment | transaction_reference | 8.3 | Уникальный внешний идентификатор |
| payment | order_id, частичный UNIQUE при `status = 'успех'` | 8.1, 8.7 | Допускается одна успешная попытка, пока оплата ожидает или завершилась ошибкой успешных попыток может не быть. Генератор создаёт ровно одну успешную оплату на заказ |
| courier_pay | year, month, courier_id (PK) | 10.3 | Одна выплата на курьера в месяц |
| review | order_id, entity_type, entity_id | 9.5 | Один отзыв на объект в рамках каждого заказа |

Остальные таблицы имеют UUID в качестве первичного ключа (BR-11.1).

## Внешние ключи

| Таблица | Столбцы | Родитель | BR | Обоснование |
|---|---|---|---|---|
| client_address | client_id | client | 2.4 | Привязка реального клиента |
| client_address | address_id | address | 2.4, 3.4 | Привязка существующего адреса |
| restaurant | address_id | address | 3.3 | Адрес ресторана |
| courier_pay | courier_id | courier | 10.2 | Зарплата курьера |
| product | product_category_id | product_category | 5.1 | Категория блюда |
| product | restaurant_id | restaurant | 5.1 | Ресторан блюда |
| order | courier_id | courier | 7.5 | Исполнитель доставки |
| order | client_id | client | 7.1–7.2 | Владелец заказа |
| order | address_id | address | 7.4 | Существующий адрес доставки |
| order | restaurant_id | restaurant | 7.2–7.3 | Ресторан заказа |
| order | client_id, address_id | client_address | 7.4 | Принадлежность адреса клиенту |
| payment | order_id | order | 8.1 | Заказ оплачивается конкретной транзакцией |
| order_structure | order_id | order | 7.14 | Заказ позиции |
| order_structure | product_id | product | 7.14 | Блюдо позиции |
| review | client_id | client | 9.2 | Автор отзыва |
| review | order_id | order | 9.2 | Отзыв относится к заказу |

Для внешних ключей используется стандартный `NO ACTION`, в частности удаление клиента или ресторана не удаляет сам адрес (BR-3.5).

## NULL и обязательность

| Таблица | Поле | BR | Почему разрешено NULL |
|---|---|---|---|
| address | apartment_office | 3.2 | Частный дом или отдельный вход |
| courier | dismissal_date | 6.3 | Работающий курьер |
| restaurant, product | rating | 9.6–9.7 | Пока отзывов нет |
| product, review | photo_url | 5.6, 9.3 | Фото необязательно |
| order | delivery_timestamp | 7.12 | Заказ ещё не доставлен |

Остальные поля обязательны согласно BR-11.3. Для статусов применяются enum и NOT NULL (BR-11.5); пароль обязателен по BR-2.1–2.3, финансовые поля — по BR-7.10 и BR-8.2.

## DEFAULT и вычисляемые значения

- UUID по умолчанию генерируются `exts.uuid_generate_v4()` (BR-11.1).
- `courier.coefficient` по умолчанию 0.1 (BR-6.5).
- `order.order_timestamp`, `review.review_timestamp` — `localtimestamp` (BR-7.1, 9.3, 11.2).
- `order.pay_status` по умолчанию «ожидает» до получения попытки оплаты (BR-8.7).
- `add_product` принимает и проверяет параметр рейтинга по контракту. Начальный рейтинг нового блюда равен `NULL` до первого отзыва (BR-9.7).
- Комиссия и общая сумма сохраняются отдельными полями с CHECK, поскольку их наличие предусмотрено ERD и они передаются в составе заказа. Проверка формул исключает расхождение этих производных значений (BR-7.10).

## Нормализация

В таблицах сущностей атрибуты относятся к одному идентификатору. `client_address` и `order_structure` используют составные PK, количество зависит от всей пары заказа и блюда. В `courier_pay` сумма и применённый коэффициент относятся к паре периода и курьера. Категории вынесены в справочник, адреса хранятся отдельно, оплаты отделены от заказов.

Производные `commission`, `total_amount`, `pay_status` и рейтинги — предусмотренные контрактом ERD исключения из строгой нормализации. Первые два контролируются CHECK, статус оплаты и рейтинг обновляют триггеры. `review.entity_id` проверяется по типу объекта, поэтому дополнительные дублирующие поля объекта в таблице отсутствуют. Месяц для финансовых расчётов определяется по `order_timestamp` согласно проверке C.8. Повторный расчёт `courier_salary` использует сохранённый `coefficient_used`, поскольку `courier.coefficient` после первого расчёта уже относится к следующему месяцу.
