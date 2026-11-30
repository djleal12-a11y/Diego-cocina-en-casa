-- Preserve unit consistency for existing recipe and production history.
create or replace function private.prevent_ingredient_base_unit_change()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if new.base_unit is distinct from old.base_unit and (
    exists(select 1 from public.recipe_items where ingredient_id=new.id)
    or exists(select 1 from public.production_batch_items where ingredient_id=new.id)
  ) then
    raise exception 'No se puede cambiar la unidad base de un ingrediente que ya forma parte de recetas o producciones. Crea un ingrediente nuevo.';
  end if;
  return new;
end;
$$;

drop trigger if exists ingredients_preserve_base_unit on public.ingredients;
create trigger ingredients_preserve_base_unit
before update of base_unit on public.ingredients
for each row execute function private.prevent_ingredient_base_unit_change();

revoke all on function private.prevent_ingredient_base_unit_change() from public, anon, authenticated;