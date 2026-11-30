-- Keep privileged finance implementations outside the exposed API schema.
begin;

do $$
begin
  if to_regprocedure('private.set_product_cost_impl(uuid,text,numeric,uuid)') is null then
    execute 'alter function public.set_product_cost(uuid,text,numeric,uuid) set schema private';
    execute 'alter function private.set_product_cost(uuid,text,numeric,uuid) rename to set_product_cost_impl';
  end if;
  if to_regprocedure('private.save_product_recipe_impl(uuid,text,numeric,text,jsonb)') is null then
    execute 'alter function public.save_product_recipe(uuid,text,numeric,text,jsonb) set schema private';
    execute 'alter function private.save_product_recipe(uuid,text,numeric,text,jsonb) rename to save_product_recipe_impl';
  end if;
  if to_regprocedure('private.complete_production_batch_impl(uuid,numeric,numeric,text)') is null then
    execute 'alter function public.complete_production_batch(uuid,numeric,numeric,text) set schema private';
    execute 'alter function private.complete_production_batch(uuid,numeric,numeric,text) rename to complete_production_batch_impl';
  end if;
end;
$$;

revoke all on function private.set_product_cost_impl(uuid,text,numeric,uuid) from public, anon;
revoke all on function private.save_product_recipe_impl(uuid,text,numeric,text,jsonb) from public, anon;
revoke all on function private.complete_production_batch_impl(uuid,numeric,numeric,text) from public, anon;
grant execute on function private.set_product_cost_impl(uuid,text,numeric,uuid) to authenticated;
grant execute on function private.save_product_recipe_impl(uuid,text,numeric,text,jsonb) to authenticated;
grant execute on function private.complete_production_batch_impl(uuid,numeric,numeric,text) to authenticated;

create or replace function public.set_product_cost(
  p_product_id uuid,p_method text,p_unit_cost numeric,p_source_recipe_id uuid default null
)
returns table(cost_id uuid,product_id uuid,method text,unit_cost numeric)
language plpgsql
security invoker
set search_path = public, private
as $$
begin
  return query select * from private.set_product_cost_impl(p_product_id,p_method,p_unit_cost,p_source_recipe_id);
end;
$$;

create or replace function public.save_product_recipe(
  p_product_id uuid,p_name text,p_expected_yield numeric,p_notes text,p_items jsonb
)
returns table(recipe_id uuid,recipe_version integer)
language plpgsql
security invoker
set search_path = public, private
as $$
begin
  return query select * from private.save_product_recipe_impl(p_product_id,p_name,p_expected_yield,p_notes,p_items);
end;
$$;

create or replace function public.complete_production_batch(
  p_recipe_id uuid,p_actual_yield numeric,p_additional_direct_cost numeric default 0,p_notes text default null
)
returns table(batch_id uuid,product_id uuid,actual_yield numeric,total_cost numeric,unit_cost numeric,stock_after integer)
language plpgsql
security invoker
set search_path = public, private
as $$
begin
  return query select * from private.complete_production_batch_impl(p_recipe_id,p_actual_yield,p_additional_direct_cost,p_notes);
end;
$$;

revoke all on function public.set_product_cost(uuid,text,numeric,uuid) from public, anon;
revoke all on function public.save_product_recipe(uuid,text,numeric,text,jsonb) from public, anon;
revoke all on function public.complete_production_batch(uuid,numeric,numeric,text) from public, anon;
grant execute on function public.set_product_cost(uuid,text,numeric,uuid) to authenticated;
grant execute on function public.save_product_recipe(uuid,text,numeric,text,jsonb) to authenticated;
grant execute on function public.complete_production_batch(uuid,numeric,numeric,text) to authenticated;

commit;