-- Publish admin finance tables to Supabase Realtime for multi-device refresh.
do $$
declare
  t text;
begin
  foreach t in array array[
    'ingredients','ingredient_price_history','product_recipes','recipe_items',
    'product_costs','production_batches','production_batch_items','general_expenses'
  ] loop
    if not exists (
      select 1 from pg_publication_tables
       where pubname='supabase_realtime' and schemaname='public' and tablename=t
    ) then
      execute format('alter publication supabase_realtime add table public.%I',t);
    end if;
  end loop;
end;
$$;