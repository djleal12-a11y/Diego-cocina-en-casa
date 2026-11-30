-- Atomic multi-product sale creation.
-- A single sales row is created with multiple sale_items rows and stock movements.
create or replace function public.create_sale_with_items(
  p_client_request_id uuid,
  p_items jsonb,
  p_sale_date date,
  p_customer_name text default null
)
returns table(sale_id uuid, sale_total numeric)
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_sale_id uuid;
  v_total numeric(14,2) := 0;
  v_item record;
  v_product public.products%rowtype;
begin
  if v_uid is null then raise exception 'Debes iniciar sesión.'; end if;
  if p_client_request_id is null then raise exception 'Falta identificador de solicitud.'; end if;
  if p_items is null or jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Agrega al menos un producto al pedido.';
  end if;
  if jsonb_array_length(p_items) > 100 then raise exception 'El pedido supera el máximo de 100 líneas.'; end if;

  select s.id, s.total into v_sale_id, sale_total
    from public.sales as s
   where s.seller_id = v_uid and s.client_request_id = p_client_request_id;
  if v_sale_id is not null then
    sale_id := v_sale_id;
    return next;
    return;
  end if;

  for v_item in
    select (x.product_id)::uuid as product_id,
           sum(x.quantity)::integer as quantity,
           min(x.unit_price)::numeric(14,2) as unit_price,
           count(distinct x.unit_price) as price_versions
      from jsonb_to_recordset(p_items) as x(
        product_id text, product_name text, quantity integer, unit_price numeric
      )
     group by (x.product_id)::uuid
     order by (x.product_id)::uuid
  loop
    if v_item.product_id is null or v_item.quantity is null or v_item.quantity < 1
       or v_item.unit_price is null or v_item.unit_price < 0
       or v_item.price_versions <> 1 then
      raise exception 'Hay un producto con datos o cantidades inválidas.';
    end if;
    select * into v_product from public.products as p where p.id = v_item.product_id for update;
    if not found then raise exception 'Producto no encontrado.'; end if;
    if v_product.status <> 'Disponible' then raise exception 'El producto % no está disponible.', v_product.name; end if;
    if v_product.stock < v_item.quantity then
      raise exception 'Existencias insuficientes de %. Disponibles: %', v_product.name, v_product.stock;
    end if;
    if v_item.unit_price <> v_product.price then
      raise exception 'El precio de % cambió. Actualiza el catálogo antes de vender.', v_product.name;
    end if;
    v_total := v_total + (v_item.quantity * v_product.price);
  end loop;

  insert into public.sales(seller_id,total,payment_status,sale_date,customer_name,client_request_id,paid_amount,balance)
  values(v_uid,v_total,'Pendiente',coalesce(p_sale_date,current_date),nullif(trim(p_customer_name),''),p_client_request_id,0,v_total)
  returning id into v_sale_id;

  for v_item in
    select (x.product_id)::uuid as product_id,
           sum(x.quantity)::integer as quantity
      from jsonb_to_recordset(p_items) as x(
        product_id text, product_name text, quantity integer, unit_price numeric
      )
     group by (x.product_id)::uuid
     order by (x.product_id)::uuid
  loop
    select * into v_product from public.products as p where p.id = v_item.product_id;
    insert into public.sale_items(sale_id,product_id,product_name,quantity,unit_price,subtotal)
    values(v_sale_id,v_item.product_id,v_product.name,v_item.quantity,v_product.price,v_item.quantity*v_product.price);

    update public.products as p
       set stock = p.stock - v_item.quantity,
           status = case when p.stock - v_item.quantity <= 0 then 'Agotado' else 'Disponible' end
     where p.id = v_item.product_id;

    insert into public.stock_movements(product_id,user_id,quantity,movement_type,notes)
    values(v_item.product_id,v_uid,-v_item.quantity,'Venta','Venta '||v_sale_id::text);
  end loop;

  sale_id := v_sale_id;
  sale_total := v_total;
  return next;
end;
$function$;

revoke all on function public.create_sale_with_items(uuid,jsonb,date,text) from public;
revoke all on function public.create_sale_with_items(uuid,jsonb,date,text) from anon;
grant execute on function public.create_sale_with_items(uuid,jsonb,date,text) to authenticated;
