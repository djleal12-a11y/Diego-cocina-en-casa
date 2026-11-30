-- Financial foundation for Diego Cocina en Casa.
-- Adds admin-only costing, recipes, actual-yield production and separated expenses.
begin;

create table if not exists public.ingredients (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  purchase_unit text not null,
  base_unit text not null,
  purchase_quantity numeric(14,4) not null check (purchase_quantity > 0),
  base_quantity numeric(14,4) not null check (base_quantity > 0),
  purchase_price numeric(14,2) not null check (purchase_price >= 0),
  unit_cost numeric(16,6) generated always as (purchase_price / base_quantity) stored,
  notes text,
  is_active boolean not null default true,
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists ingredients_name_ci_uidx
  on public.ingredients (lower(name));

create table if not exists public.ingredient_price_history (
  id uuid primary key default gen_random_uuid(),
  ingredient_id uuid not null references public.ingredients(id),
  purchase_quantity numeric(14,4) not null,
  base_quantity numeric(14,4) not null,
  purchase_price numeric(14,2) not null,
  unit_cost numeric(16,6) not null,
  recorded_by uuid default auth.uid() references public.profiles(id),
  recorded_at timestamptz not null default now()
);

create or replace function private.capture_ingredient_price()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if tg_op = 'INSERT' or
     new.purchase_quantity is distinct from old.purchase_quantity or
     new.base_quantity is distinct from old.base_quantity or
     new.purchase_price is distinct from old.purchase_price then
    insert into public.ingredient_price_history
      (ingredient_id, purchase_quantity, base_quantity, purchase_price, unit_cost, recorded_by)
    values
      (new.id, new.purchase_quantity, new.base_quantity, new.purchase_price,
       new.purchase_price / new.base_quantity, auth.uid());
  end if;
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists ingredients_capture_price on public.ingredients;
create trigger ingredients_capture_price
before insert or update on public.ingredients
for each row execute function private.capture_ingredient_price();

create table if not exists public.product_recipes (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  name text not null,
  version integer not null default 1 check (version > 0),
  expected_yield numeric(14,3),
  notes text,
  is_active boolean not null default true,
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now(),
  unique(product_id, version)
);

create unique index if not exists product_recipes_one_active_uidx
  on public.product_recipes(product_id) where is_active;

create table if not exists public.recipe_items (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null references public.product_recipes(id) on delete cascade,
  ingredient_id uuid not null references public.ingredients(id),
  quantity_base numeric(14,4) not null check (quantity_base > 0),
  notes text,
  unique(recipe_id, ingredient_id)
);

create table if not exists public.product_costs (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  method text not null check (method in ('manual','recipe')),
  unit_cost numeric(14,4) not null check (unit_cost >= 0),
  source_recipe_id uuid references public.product_recipes(id),
  effective_at timestamptz not null default now(),
  is_active boolean not null default true,
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now()
);

create unique index if not exists product_costs_one_active_uidx
  on public.product_costs(product_id) where is_active;

create table if not exists public.production_batches (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null references public.product_recipes(id),
  product_id uuid not null references public.products(id),
  produced_at timestamptz not null default now(),
  expected_yield numeric(14,3),
  actual_yield numeric(14,3) not null check (actual_yield > 0),
  ingredient_cost numeric(14,2) not null check (ingredient_cost >= 0),
  additional_direct_cost numeric(14,2) not null default 0 check (additional_direct_cost >= 0),
  total_cost numeric(14,2) not null check (total_cost >= 0),
  unit_cost numeric(14,4) not null check (unit_cost >= 0),
  notes text,
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now()
);

create table if not exists public.production_batch_items (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.production_batches(id) on delete cascade,
  ingredient_id uuid not null references public.ingredients(id),
  ingredient_name text not null,
  quantity_base numeric(14,4) not null,
  unit_cost numeric(16,6) not null,
  line_cost numeric(14,2) not null
);

create table if not exists public.general_expenses (
  id uuid primary key default gen_random_uuid(),
  expense_date date not null default current_date,
  category text not null,
  description text not null,
  amount numeric(14,2) not null check (amount > 0),
  payment_method text,
  notes text,
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now()
);

alter table public.sale_items
  add column if not exists unit_cost_snapshot numeric(14,4),
  add column if not exists total_cost_snapshot numeric(14,2),
  add column if not exists cost_method_snapshot text
    check (cost_method_snapshot is null or cost_method_snapshot in ('manual','recipe'));

-- All financial source tables are admin-only. RLS remains the enforcement layer.
do $$
declare t text;
begin
  foreach t in array array[
    'ingredients','ingredient_price_history','product_recipes','recipe_items',
    'product_costs','production_batches','production_batch_items','general_expenses'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon', t);
    execute format('grant select, insert, update, delete on table public.%I to authenticated', t);
    execute format('drop policy if exists "Admin full access" on public.%I', t);
    execute format(
      'create policy "Admin full access" on public.%I for all to authenticated using (private.is_admin()) with check (private.is_admin())',
      t
    );
  end loop;
end $$;

revoke all on function private.capture_ingredient_price() from public, anon, authenticated;

-- Admin-controlled active costing method and immutable cost history.
create or replace function public.set_product_cost(
  p_product_id uuid,
  p_method text,
  p_unit_cost numeric,
  p_source_recipe_id uuid default null
)
returns table(cost_id uuid, product_id uuid, method text, unit_cost numeric)
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_uid uuid := auth.uid();
  v_recipe_product uuid;
  v_id uuid;
begin
  if v_uid is null or not private.is_admin() then
    raise exception 'Solo el administrador puede modificar los costos.';
  end if;
  if p_method not in ('manual','recipe') then raise exception 'Método de costeo inválido.'; end if;
  if p_unit_cost is null or p_unit_cost < 0 then raise exception 'El costo debe ser cero o mayor.'; end if;
  if not exists(select 1 from public.products where id=p_product_id) then
    raise exception 'Producto no encontrado.';
  end if;
  if p_method='manual' and p_source_recipe_id is not null then
    raise exception 'El costo manual no debe tener receta asociada.';
  end if;
  if p_method='recipe' then
    select product_id into v_recipe_product
      from public.product_recipes
     where id=p_source_recipe_id and is_active;
    if v_recipe_product is distinct from p_product_id then
      raise exception 'Selecciona una receta activa del producto elegido.';
    end if;
    if p_unit_cost=0 and exists(select 1 from public.products where id=p_product_id and stock>0) then
      raise exception 'Define un costo inicial para las existencias actuales.';
    end if;
  end if;

  update public.product_costs set is_active=false
   where product_id=p_product_id and is_active;
  insert into public.product_costs(product_id,method,unit_cost,source_recipe_id,is_active,created_by)
  values(p_product_id,p_method,p_unit_cost,p_source_recipe_id,true,v_uid)
  returning id into v_id;

  return query select pc.id,pc.product_id,pc.method,pc.unit_cost
    from public.product_costs pc where pc.id=v_id;
end;
$$;

revoke all on function public.set_product_cost(uuid,text,numeric,uuid) from public, anon;
grant execute on function public.set_product_cost(uuid,text,numeric,uuid) to authenticated;

create or replace function public.save_product_recipe(
  p_product_id uuid,
  p_name text,
  p_expected_yield numeric,
  p_notes text,
  p_items jsonb
)
returns table(recipe_id uuid, recipe_version integer)
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_uid uuid := auth.uid();
  v_version integer;
  v_recipe_id uuid;
begin
  if v_uid is null or not private.is_admin() then
    raise exception 'Solo el administrador puede administrar recetas.';
  end if;
  if not exists(select 1 from public.products where id=p_product_id) then
    raise exception 'Producto no encontrado.';
  end if;
  if nullif(trim(p_name),'') is null then raise exception 'Escribe el nombre de la receta.'; end if;
  if p_expected_yield is not null and p_expected_yield<=0 then raise exception 'El rendimiento esperado debe ser mayor que cero.'; end if;
  if p_items is null or jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items)=0 then
    raise exception 'Agrega al menos un ingrediente.';
  end if;
  if exists (
    select 1 from jsonb_to_recordset(p_items) as x(ingredient_id text, quantity_base numeric)
     where x.ingredient_id is null or x.quantity_base is null or x.quantity_base<=0
  ) then raise exception 'Revisa los ingredientes y sus cantidades.'; end if;
  if exists (
    select x.ingredient_id from jsonb_to_recordset(p_items) as x(ingredient_id text, quantity_base numeric)
     group by x.ingredient_id having count(*)>1
  ) then raise exception 'No repitas un ingrediente en la misma receta.'; end if;
  if exists (
    select 1 from jsonb_to_recordset(p_items) as x(ingredient_id text, quantity_base numeric)
     left join public.ingredients i on i.id=(x.ingredient_id)::uuid
     where i.id is null or not i.is_active
  ) then raise exception 'Uno de los ingredientes no existe o está inactivo.'; end if;

  select coalesce(max(version),0)+1 into v_version
    from public.product_recipes where product_id=p_product_id;
  update public.product_recipes set is_active=false
   where product_id=p_product_id and is_active;

  insert into public.product_recipes(product_id,name,version,expected_yield,notes,is_active,created_by)
  values(p_product_id,trim(p_name),v_version,p_expected_yield,nullif(trim(p_notes),''),true,v_uid)
  returning id into v_recipe_id;

  insert into public.recipe_items(recipe_id,ingredient_id,quantity_base,notes)
  select v_recipe_id,(x.ingredient_id)::uuid,x.quantity_base,nullif(trim(x.notes),'')
    from jsonb_to_recordset(p_items) as x(ingredient_id text, quantity_base numeric, notes text);

  recipe_id:=v_recipe_id;
  recipe_version:=v_version;
  return next;
end;
$$;

revoke all on function public.save_product_recipe(uuid,text,numeric,text,jsonb) from public, anon;
grant execute on function public.save_product_recipe(uuid,text,numeric,text,jsonb) to authenticated;

-- Record production using actual yield. Ingredient costs are snapshotted at completion.
create or replace function public.complete_production_batch(
  p_recipe_id uuid,
  p_actual_yield numeric,
  p_additional_direct_cost numeric default 0,
  p_notes text default null
)
returns table(batch_id uuid, product_id uuid, actual_yield numeric, total_cost numeric, unit_cost numeric, stock_after integer)
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_uid uuid := auth.uid();
  v_recipe public.product_recipes%rowtype;
  v_product public.products%rowtype;
  v_batch_id uuid;
  v_ingredient_cost numeric(14,2) := 0;
  v_total numeric(14,2) := 0;
  v_unit_cost numeric(14,4) := 0;
  v_stock_after integer;
  v_current_cost numeric(14,4) := 0;
  v_active_method text;
  r record;
begin
  if v_uid is null or not private.is_admin() then
    raise exception 'Solo el administrador puede registrar producciones.';
  end if;
  if p_actual_yield is null or p_actual_yield <= 0 or p_actual_yield <> trunc(p_actual_yield) then
    raise exception 'El rendimiento real debe ser un número entero mayor que cero.';
  end if;
  if coalesce(p_additional_direct_cost,0) < 0 then
    raise exception 'El costo directo adicional no puede ser negativo.';
  end if;

  select * into v_recipe
    from public.product_recipes
   where id = p_recipe_id and is_active
   for update;
  if not found then raise exception 'La receta no existe o está inactiva.'; end if;

  select * into v_product from public.products where id = v_recipe.product_id for update;
  if not found then raise exception 'Producto asociado no encontrado.'; end if;

  if not exists(select 1 from public.recipe_items where recipe_id = p_recipe_id) then
    raise exception 'La receta no tiene ingredientes.';
  end if;

  for r in
    select ri.ingredient_id, ri.quantity_base, i.name, i.unit_cost
      from public.recipe_items ri
      join public.ingredients i on i.id = ri.ingredient_id
     where ri.recipe_id = p_recipe_id and i.is_active
     order by ri.ingredient_id
     for share of i
  loop
    v_ingredient_cost := v_ingredient_cost + round(r.quantity_base * r.unit_cost, 2);
  end loop;

  v_total := v_ingredient_cost + coalesce(p_additional_direct_cost,0);
  v_unit_cost := round(v_total / p_actual_yield, 4);

  insert into public.production_batches(
    recipe_id, product_id, expected_yield, actual_yield, ingredient_cost,
    additional_direct_cost, total_cost, unit_cost, notes, created_by
  ) values (
    v_recipe.id, v_product.id, v_recipe.expected_yield, p_actual_yield,
    v_ingredient_cost, coalesce(p_additional_direct_cost,0), v_total,
    v_unit_cost, nullif(trim(p_notes),''), v_uid
  ) returning id into v_batch_id;

  insert into public.production_batch_items(batch_id,ingredient_id,ingredient_name,quantity_base,unit_cost,line_cost)
  select v_batch_id, ri.ingredient_id, i.name, ri.quantity_base, i.unit_cost,
         round(ri.quantity_base * i.unit_cost,2)
    from public.recipe_items ri
    join public.ingredients i on i.id=ri.ingredient_id
   where ri.recipe_id=p_recipe_id and i.is_active;

  select pc.method, pc.unit_cost into v_active_method, v_current_cost
    from public.product_costs pc
   where pc.product_id=v_product.id and pc.is_active
   limit 1;

  update public.products
     set stock = stock + p_actual_yield::integer,
         status = 'Disponible'
   where id=v_product.id
   returning stock into v_stock_after;

  insert into public.stock_movements(product_id,user_id,quantity,movement_type,notes)
  values(v_product.id,v_uid,p_actual_yield::integer,'Producción',
         'Lote '||v_batch_id::text||' · rendimiento real');

  -- When recipe costing is active, update the unit cost using weighted average stock cost.
  if v_active_method = 'recipe' then
    v_unit_cost := round(
      ((coalesce(v_product.stock,0) * coalesce(v_current_cost,0)) + v_total)
      / greatest(coalesce(v_product.stock,0) + p_actual_yield, 1), 4
    );
    update public.product_costs set is_active=false
     where product_id=v_product.id and is_active;
    insert into public.product_costs(product_id,method,unit_cost,source_recipe_id,is_active,created_by)
    values(v_product.id,'recipe',v_unit_cost,v_recipe.id,true,v_uid);
  end if;

  batch_id := v_batch_id;
  product_id := v_product.id;
  actual_yield := p_actual_yield;
  total_cost := v_total;
  unit_cost := round(v_total / p_actual_yield,4);
  stock_after := v_stock_after;
  return next;
end;
$$;

revoke all on function public.complete_production_batch(uuid,numeric,numeric,text) from public, anon;
grant execute on function public.complete_production_batch(uuid,numeric,numeric,text) to authenticated;

-- Ensure multi-product sales capture the active product cost at the exact time of sale.
create or replace function public.create_sale_with_items(
  p_client_request_id uuid,
  p_items jsonb,
  p_sale_date date,
  p_customer_name text default null
)
returns table(sale_id uuid, sale_total numeric)
language plpgsql
security definer
set search_path to public, private
as $function$
declare
  v_uid uuid := auth.uid();
  v_sale_id uuid;
  v_total numeric(14,2) := 0;
  v_item record;
  v_product public.products%rowtype;
  v_unit_cost numeric(14,4);
  v_cost_method text;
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
    select (x.product_id)::uuid as product_id, sum(x.quantity)::integer as quantity
      from jsonb_to_recordset(p_items) as x(
        product_id text, product_name text, quantity integer, unit_price numeric
      )
     group by (x.product_id)::uuid
     order by (x.product_id)::uuid
  loop
    select * into v_product from public.products as p where p.id = v_item.product_id;
    select pc.unit_cost, pc.method into v_unit_cost, v_cost_method
      from public.product_costs pc
     where pc.product_id = v_item.product_id and pc.is_active
     limit 1;
    insert into public.sale_items(
      sale_id,product_id,product_name,quantity,unit_price,subtotal,
      unit_cost_snapshot,total_cost_snapshot,cost_method_snapshot
    ) values (
      v_sale_id,v_item.product_id,v_product.name,v_item.quantity,v_product.price,
      v_item.quantity*v_product.price,v_unit_cost,
      case when v_unit_cost is null then null else v_item.quantity*v_unit_cost end,
      v_cost_method
    );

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

revoke all on function public.create_sale_with_items(uuid,jsonb,date,text) from public, anon;
grant execute on function public.create_sale_with_items(uuid,jsonb,date,text) to authenticated;

commit;
