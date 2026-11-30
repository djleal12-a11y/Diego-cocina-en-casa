-- Capture ingredient purchase prices only after the ingredient row exists.
create or replace function private.capture_ingredient_price()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if tg_op = 'INSERT'
     or new.purchase_quantity is distinct from old.purchase_quantity
     or new.base_quantity is distinct from old.base_quantity
     or new.purchase_price is distinct from old.purchase_price then
    insert into public.ingredient_price_history
      (ingredient_id,purchase_quantity,base_quantity,purchase_price,unit_cost,recorded_by)
    values
      (new.id,new.purchase_quantity,new.base_quantity,new.purchase_price,
       new.purchase_price / nullif(new.base_quantity,0),auth.uid());
  end if;
  return new;
end;
$$;

create or replace function private.touch_ingredient_updated_at()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists ingredients_capture_price on public.ingredients;
drop trigger if exists ingredients_touch_updated_at on public.ingredients;

create trigger ingredients_touch_updated_at
before update on public.ingredients
for each row execute function private.touch_ingredient_updated_at();

create trigger ingredients_capture_price
after insert or update on public.ingredients
for each row execute function private.capture_ingredient_price();

revoke all on function private.capture_ingredient_price() from public, anon, authenticated;
revoke all on function private.touch_ingredient_updated_at() from public, anon, authenticated;