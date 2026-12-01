-- Allow administrators to correct the payment method without changing payment amounts.
begin;

create or replace function private.update_payment_method_impl(
  p_payment_id uuid,
  p_payment_method text
)
returns table(payment_id uuid, payment_method text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_method text;
begin
  if auth.uid() is null or not private.is_admin() then
    raise exception 'Solo el administrador puede modificar métodos de pago.';
  end if;

  if p_payment_method not in ('Efectivo','Transferencia con llaves','Nequi','Otros medios de pago') then
    raise exception 'Método de pago inválido.';
  end if;

  update public.payments as p
     set payment_method = p_payment_method
   where p.id = p_payment_id
     and p.reversed_at is null
  returning p.payment_method into v_method;

  if not found then
    raise exception 'Pago no encontrado o reversado.';
  end if;

  return query select p_payment_id, v_method;
end;
$$;

revoke all on function private.update_payment_method_impl(uuid,text) from public, anon;
grant execute on function private.update_payment_method_impl(uuid,text) to authenticated;

create or replace function public.update_payment_method(
  p_payment_id uuid,
  p_payment_method text
)
returns table(payment_id uuid, payment_method text)
language plpgsql
security invoker
set search_path = ''
as $$
begin
  return query
  select * from private.update_payment_method_impl(p_payment_id,p_payment_method);
end;
$$;

revoke all on function public.update_payment_method(uuid,text) from public, anon;
grant execute on function public.update_payment_method(uuid,text) to authenticated;

commit;
