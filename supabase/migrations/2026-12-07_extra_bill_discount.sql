-- 1) Extra % discount the cashier can give on the whole bill (after the coupon). 2) "Room rent" expense option.
-- Run once in the Supabase SQL editor. Safe to run again.

alter table public.sales
  add column if not exists extra_discount_pct numeric(5,2) not null default 0
    check (extra_discount_pct between 0 and 100),
  add column if not exists extra_discount numeric(12,2) not null default 0;

create or replace function public.save_sale(p jsonb)
returns jsonb
language plpgsql
security definer set search_path = ''
as $$
declare
  v_location uuid := (p->>'location_id')::uuid;
  v_sale_id uuid := nullif(p->>'sale_id', '')::uuid;
  v_status text := p->>'status';
  v_mode text := nullif(p->>'payment_mode', '');
  v_phone text := nullif(trim(p->>'phone'), '');
  v_customer uuid;
  v_loc public.locations%rowtype;
  v_line jsonb;
  v_item record;
  v_qty numeric;
  v_price numeric;
  v_gross numeric;
  v_disc_amt numeric;
  v_total_qty numeric := 0;
  v_total_mrp numeric := 0;
  v_total_disc numeric := 0;
  v_sort integer := 0;
  v_now timestamp := now() at time zone 'Asia/Kolkata';
  v_fy integer;
  v_period text;
  v_next integer;
  v_invoice text;
  v_token uuid;
  v_coupon_code text := public.clean_coupon_code(p->>'coupon_code');
  v_coupon public.coupons%rowtype;
  v_coupon_disc numeric := 0;
  v_extra_pct numeric := coalesce(nullif(p->>'extra_pct', '')::numeric, 0);
  v_extra_disc numeric := 0;
  v_amount numeric;
  v_payable numeric;
  v_new_coupon text;
begin
  if not public.can_use_location(v_location) then
    raise exception 'You cannot bill for this location';
  end if;
  if v_status is null or v_status not in ('HELD', 'PAID') then
    raise exception 'Invalid bill status';
  end if;
  if v_status = 'PAID' and (v_mode is null or v_mode not in ('CASH', 'UPI', 'CARD')) then
    raise exception 'Choose a payment mode';
  end if;
  if jsonb_array_length(coalesce(p->'items', '[]'::jsonb)) = 0 then
    raise exception 'Add at least one book';
  end if;
  if v_extra_pct < 0 or v_extra_pct > 100 then
    raise exception 'Extra discount must be between 0 and 100%%';
  end if;
  -- Every paid bill needs a mobile; 0000000000 when the customer won't give one
  if v_status = 'PAID' and v_phone is null then
    raise exception 'Enter the customer mobile number (0000000000 if they won''t give one)';
  end if;

  select * into v_loc from public.locations where id = v_location and is_active;
  if not found then
    raise exception 'Location not found or closed';
  end if;

  if v_phone is not null and v_phone <> '0000000000' then
    if v_phone !~ '^[6-9][0-9]{9}$' then
      raise exception 'Invalid mobile number';
    end if;
    insert into public.pos_customers (phone) values (v_phone)
    on conflict (phone) do update set phone = excluded.phone
    returning id into v_customer;
  end if;

  if v_sale_id is not null then
    perform 1 from public.sales
    where id = v_sale_id and status = 'HELD' and location_id = v_location
    for update;
    if not found then
      raise exception 'Held bill not found';
    end if;
    delete from public.sale_items where sale_id = v_sale_id;
  else
    insert into public.sales (location_id, status) values (v_location, 'HELD')
    returning id into v_sale_id;
  end if;

  for v_line in select * from jsonb_array_elements(p->'items') loop
    v_qty := (v_line->>'qty')::numeric;
    v_price := (v_line->>'price')::numeric;
    if v_qty is null or v_qty <= 0 then
      raise exception 'Quantity must be more than 0';
    end if;
    if v_price is null or v_price < 0 then
      raise exception 'Invalid price';
    end if;

    select i.id, i.name, coalesce(c.sell_by, 'PIECE') as sell_by, coalesce(cd.discount, 0) as discount
    into v_item
    from public.items i
    left join public.categories c on c.id = i.category_id
    left join public.category_discounts cd on cd.category_id = i.category_id and cd.location_id = v_location
    where i.id = (v_line->>'item_id')::uuid;
    if not found then
      raise exception 'Book not found';
    end if;
    if v_item.sell_by = 'PIECE' and v_qty <> trunc(v_qty) then
      raise exception '% is sold per piece', v_item.name;
    end if;

    v_gross := round(v_qty * v_price, 2);
    v_disc_amt := round(v_gross * v_item.discount / 100, 2);

    insert into public.sale_items (sale_id, item_id, name, qty, price, discount, discount_amt, amount, sort_order)
    values (v_sale_id, v_item.id, v_item.name, v_qty, v_price, v_item.discount, v_disc_amt, v_gross - v_disc_amt, v_sort);

    v_sort := v_sort + 1;
    v_total_qty := v_total_qty + v_qty;
    v_total_mrp := v_total_mrp + v_gross;
    v_total_disc := v_total_disc + v_disc_amt;
  end loop;

  v_amount := v_total_mrp - v_total_disc;

  -- Coupon discount on the bill after category discounts. Row lock keeps each code single use.
  if v_coupon_code is not null then
    select * into v_coupon from public.coupons where code = v_coupon_code for update;
    if not found or v_coupon.status <> 'ACTIVE' then
      raise exception 'Coupon % is not valid or already used', v_coupon_code;
    end if;
    if v_coupon.phone is not null and v_coupon.phone is distinct from v_phone then
      raise exception 'Coupon % belongs to another mobile number', v_coupon_code;
    end if;
    v_coupon_disc := round(v_amount * v_coupon.discount_pct / 100, 2);
  end if;
  -- Extra % the cashier gives on the whole bill, taken off after the coupon
  v_extra_disc := round((v_amount - v_coupon_disc) * v_extra_pct / 100, 2);
  v_payable := round(v_amount - v_coupon_disc - v_extra_disc);

  if v_status = 'PAID' then
    -- Financial year Apr-Mar, e.g. Oct 2026 -> period "102627"
    v_fy := extract(year from v_now)::integer - case when extract(month from v_now) < 4 then 1 else 0 end;
    v_period := to_char(v_now, 'MM') || lpad((v_fy % 100)::text, 2, '0') || lpad(((v_fy + 1) % 100)::text, 2, '0');

    insert into public.invoice_counters (location_id, period, last_no)
    values (v_location, v_period, 1)
    on conflict (location_id, period) do update set last_no = public.invoice_counters.last_no + 1
    returning last_no into v_next;

    v_invoice := v_loc.code || v_period || '-' || lpad(v_next::text, 4, '0');

    insert into public.stock_movements (location_id, item_id, qty, reason, ref_id)
    select v_location, item_id, -qty, 'SALE', v_sale_id
    from public.sale_items where sale_id = v_sale_id;

    if v_coupon_code is not null then
      update public.coupons
      set status = 'REDEEMED', redeemed_sale_id = v_sale_id, redeemed_at = now()
      where id = v_coupon.id;
    end if;

    -- Coupon for the next order, sent on WhatsApp with the bill (real numbers only)
    if v_customer is not null then
      insert into public.coupons (code, phone, issued_sale_id)
      values (public.new_coupon_code(), v_phone, v_sale_id)
      returning code into v_new_coupon;
    end if;
  end if;

  update public.sales set
    customer_id = v_customer,
    phone = v_phone,
    status = v_status,
    payment_mode = case when v_status = 'PAID' then v_mode end,
    hold_ref = nullif(trim(p->>'hold_ref'), ''),
    total_qty = v_total_qty,
    total_mrp = v_total_mrp,
    total_discount = v_total_disc,
    total_amount = v_amount - v_coupon_disc - v_extra_disc,
    payable = v_payable,
    coupon_code = v_coupon_code,
    coupon_discount = v_coupon_disc,
    extra_discount_pct = v_extra_pct,
    extra_discount = v_extra_disc,
    invoice_no = v_invoice,
    paid_at = case when v_status = 'PAID' then now() end,
    created_by = auth.uid()
  where id = v_sale_id
  returning public_token into v_token;

  return jsonb_build_object(
    'id', v_sale_id,
    'invoice_no', v_invoice,
    'payable', v_payable,
    'token', v_token,
    'coupon', v_new_coupon
  );
end;
$$;

create or replace function public.edit_sale(p jsonb)
returns jsonb
language plpgsql
security definer set search_path = ''
as $$
declare
  v_sale public.sales%rowtype;
  v_sale_id uuid := (p->>'sale_id')::uuid;
  v_mode text := nullif(p->>'payment_mode', '');
  v_phone text := nullif(trim(p->>'phone'), '');
  v_customer uuid;
  v_line jsonb;
  v_item record;
  v_qty numeric;
  v_price numeric;
  v_gross numeric;
  v_disc_amt numeric;
  v_total_qty numeric := 0;
  v_total_mrp numeric := 0;
  v_total_disc numeric := 0;
  v_sort integer := 0;
  v_coupon_pct numeric := 0;
  v_coupon_disc numeric := 0;
  v_extra_pct numeric;
  v_extra_disc numeric := 0;
  v_amount numeric;
  v_payable numeric;
  v_old_discounts jsonb;
begin
  if not public.is_admin() then
    raise exception 'Only an admin can edit bills';
  end if;
  select * into v_sale from public.sales where id = v_sale_id and status = 'PAID' for update;
  if not found then
    raise exception 'Bill not found or not paid';
  end if;
  -- Extra discount: as sent, or the one the bill already has
  v_extra_pct := coalesce(nullif(p->>'extra_pct', '')::numeric, v_sale.extra_discount_pct);
  if v_extra_pct < 0 or v_extra_pct > 100 then
    raise exception 'Extra discount must be between 0 and 100%%';
  end if;
  if v_mode is null or v_mode not in ('CASH', 'UPI', 'CARD') then
    raise exception 'Choose a payment mode';
  end if;
  if jsonb_array_length(coalesce(p->'items', '[]'::jsonb)) = 0 then
    raise exception 'A bill needs at least one book. Cancel the bill instead';
  end if;
  if v_phone is null then
    raise exception 'Enter the customer mobile number (0000000000 if they won''t give one)';
  end if;
  if v_phone <> '0000000000' then
    if v_phone !~ '^[6-9][0-9]{9}$' then
      raise exception 'Invalid mobile number';
    end if;
    insert into public.pos_customers (phone) values (v_phone)
    on conflict (phone) do update set phone = excluded.phone
    returning id into v_customer;
  end if;

  -- Put the old lines back in stock
  select coalesce(jsonb_object_agg(item_id, discount), '{}'::jsonb) into v_old_discounts
  from public.sale_items where sale_id = v_sale_id;
  insert into public.stock_movements (location_id, item_id, qty, reason, ref_id)
  select v_sale.location_id, item_id, qty, 'SALE_EDIT', v_sale_id
  from public.sale_items where sale_id = v_sale_id;
  delete from public.sale_items where sale_id = v_sale_id;

  for v_line in select * from jsonb_array_elements(p->'items') loop
    v_qty := (v_line->>'qty')::numeric;
    v_price := (v_line->>'price')::numeric;
    if v_qty is null or v_qty <= 0 then
      raise exception 'Quantity must be more than 0';
    end if;
    if v_price is null or v_price < 0 then
      raise exception 'Invalid price';
    end if;

    select i.id, i.name, coalesce(c.sell_by, 'PIECE') as sell_by,
           coalesce((v_old_discounts->>i.id::text)::numeric, cd.discount, 0) as discount
    into v_item
    from public.items i
    left join public.categories c on c.id = i.category_id
    left join public.category_discounts cd on cd.category_id = i.category_id and cd.location_id = v_sale.location_id
    where i.id = (v_line->>'item_id')::uuid;
    if not found then
      raise exception 'Book not found';
    end if;
    if v_item.sell_by = 'PIECE' and v_qty <> trunc(v_qty) then
      raise exception '% is sold per piece', v_item.name;
    end if;

    v_gross := round(v_qty * v_price, 2);
    v_disc_amt := round(v_gross * v_item.discount / 100, 2);

    insert into public.sale_items (sale_id, item_id, name, qty, price, discount, discount_amt, amount, sort_order)
    values (v_sale_id, v_item.id, v_item.name, v_qty, v_price, v_item.discount, v_disc_amt, v_gross - v_disc_amt, v_sort);

    v_sort := v_sort + 1;
    v_total_qty := v_total_qty + v_qty;
    v_total_mrp := v_total_mrp + v_gross;
    v_total_disc := v_total_disc + v_disc_amt;
  end loop;

  -- Take the new lines out of stock
  insert into public.stock_movements (location_id, item_id, qty, reason, ref_id)
  select v_sale.location_id, item_id, -qty, 'SALE_EDIT', v_sale_id
  from public.sale_items where sale_id = v_sale_id;

  v_amount := v_total_mrp - v_total_disc;
  if v_sale.coupon_code is not null then
    select discount_pct into v_coupon_pct from public.coupons where code = v_sale.coupon_code;
    v_coupon_disc := round(v_amount * coalesce(v_coupon_pct, 0) / 100, 2);
  end if;
  v_extra_disc := round((v_amount - v_coupon_disc) * v_extra_pct / 100, 2);
  v_payable := round(v_amount - v_coupon_disc - v_extra_disc);

  update public.sales set
    customer_id = v_customer,
    phone = v_phone,
    payment_mode = v_mode,
    total_qty = v_total_qty,
    total_mrp = v_total_mrp,
    total_discount = v_total_disc,
    total_amount = v_amount - v_coupon_disc - v_extra_disc,
    payable = v_payable,
    coupon_discount = v_coupon_disc,
    extra_discount_pct = v_extra_pct,
    extra_discount = v_extra_disc,
    edited_at = now(),
    edited_by = auth.uid()
  where id = v_sale_id;

  return jsonb_build_object('id', v_sale_id, 'invoice_no', v_sale.invoice_no, 'payable', v_payable);
end;
$$;

create or replace function public.get_public_bill(p_token uuid)
returns jsonb
language sql stable
security definer set search_path = ''
as $$
  select jsonb_build_object(
    'invoice_no', s.invoice_no,
    'paid_at', s.paid_at,
    'payment_mode', s.payment_mode,
    'total_qty', s.total_qty,
    'total_mrp', s.total_mrp,
    'total_discount', s.total_discount,
    'payable', s.payable,
    'coupon_code', s.coupon_code,
    'coupon_discount', s.coupon_discount,
    'extra_discount', s.extra_discount,
    'extra_discount_pct', s.extra_discount_pct,
    'next_coupon', (
      select jsonb_build_object('code', c.code, 'discount_pct', c.discount_pct)
      from public.coupons c where c.issued_sale_id = s.id and c.status = 'ACTIVE'
    ),
    'location_name', l.name,
    'location_address', l.address,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'name', si.name, 'qty', si.qty, 'price', si.price,
        'discount_amt', si.discount_amt, 'amount', si.amount
      ) order by si.sort_order)
      from public.sale_items si where si.sale_id = s.id
    ), '[]'::jsonb)
  )
  from public.sales s
  join public.locations l on l.id = s.location_id
  where s.public_token = p_token and s.status = 'PAID';
$$;

-- Paid sales per category. A bill's coupon, extra discount and round-off are shared across its
-- lines by amount, so the categories add up to the bills' total.
create or replace function public.category_sales(p_from timestamptz, p_to timestamptz, p_location uuid default null)
returns table (category text, bills bigint, qty numeric, mrp numeric, discount numeric, amount numeric)
language sql stable
set search_path = ''
as $$
  select category, bills, qty, mrp, mrp - amount, amount
  from (
    select coalesce(c.name, 'No category') as category,
           count(distinct s.id) as bills,
           sum(si.qty) as qty,
           round(sum(si.qty * si.price), 2) as mrp,
           -- total_amount + coupon + extra = the lines' amount before the bill-level discounts
           round(sum(si.amount * case when s.total_amount + s.coupon_discount + s.extra_discount > 0
             then s.payable / (s.total_amount + s.coupon_discount + s.extra_discount) else 0 end), 2) as amount
    from public.sales s
    join public.sale_items si on si.sale_id = s.id
    join public.items i on i.id = si.item_id
    left join public.categories c on c.id = i.category_id
    where s.status = 'PAID' and s.paid_at >= p_from and s.paid_at < p_to
      and (p_location is null or s.location_id = p_location)
    group by c.name
  ) t
  order by amount desc;
$$;

-- Expenses: "Room rent" (staff stay) as its own option, next to stall / hall rent.
-- Replaces the allowed-categories check; existing expenses are not touched.
do $$
declare
  v_name text;
begin
  for v_name in
    select conname from pg_constraint
    where conrelid = 'public.expenses'::regclass and contype = 'c'
      and pg_get_constraintdef(oid) like '%TEA_FOOD%'
  loop
    execute format('alter table public.expenses drop constraint %I', v_name);
  end loop;
end;
$$;

alter table public.expenses add constraint expenses_category_check check (category in (
  'TEA_FOOD', 'TRANSPORT', 'LABOUR', 'SALARY', 'RENT', 'ROOM_RENT', 'ELECTRICITY',
  'PRINTING', 'STATIONERY', 'REPAIRS', 'INFLUENCER', 'ADS', 'OTHER'
));
