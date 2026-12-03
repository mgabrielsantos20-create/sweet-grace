-- Sweet Grace: atualização 5 (dezembro/2026).
-- Pedido do site chega com WhatsApp, retirada ou entrega, endereço e horário,
-- e um freio contra enxurrada de pedidos falsos.
-- Rode ANTES de publicar o site novo. O site antigo continua funcionando depois dela.
-- Pode rodar de novo sem perder dados.

-- 1. Horário da festa ou da retirada (texto livre curto, ex.: "15h" ou "14:30").
alter table pedidos add column if not exists horario text;

-- 2. Pedido do site com os dados novos. Os parâmetros novos são opcionais,
-- então o site antigo (que manda só os 5 primeiros) segue gravando normalmente.
drop function if exists criar_pedido(text, text, jsonb, date, text);

create or replace function criar_pedido(
  p_codigo text, p_nome text, p_itens jsonb, p_data_festa date, p_observacoes text,
  p_telefone text default null, p_entrega text default null, p_endereco text default null, p_horario text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_total int := 0;
  v_item jsonb;
  v_itens jsonb := '[]';
  v_q int;
  s sabores%rowtype;
  c config%rowtype;
  v_alertas text[] := '{}';
  v_ocupado int;
  v_nome text := left(nullif(trim(p_nome), ''), 80);
  v_tel text := nullif(left(regexp_replace(coalesce(p_telefone, ''), '[^0-9+() -]', '', 'g'), 20), '');
  v_entrega text := case when p_entrega in ('retirada', 'entrega') then p_entrega else 'a_combinar' end;
  v_endereco text := left(nullif(trim(p_endereco), ''), 200);
  v_horario text := left(nullif(trim(p_horario), ''), 20);
begin
  if p_codigo !~ '^[A-Z0-9]{4,8}$' then raise exception 'codigo invalido'; end if;
  -- Freio: mais de 20 pedidos do site em 10 minutos não é cliente de verdade.
  if (select count(*) from pedidos where origem = 'site' and criado_em > now() - interval '10 minutes') >= 20 then
    raise exception 'muitos pedidos agora, tente em alguns minutos';
  end if;
  if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) > 30 then raise exception 'itens invalidos'; end if;
  for v_item in select * from jsonb_array_elements(p_itens) loop
    v_q := (v_item ->> 'qtd')::int;
    select * into s from sabores where id = v_item ->> 'id';
    if s.id is null or v_q is null or v_q <= 0 or v_q > 5000 then raise exception 'item invalido'; end if;
    if not s.disponivel or not s.ativo then v_alertas := v_alertas || (s.nome || ' estava esgotado'); end if;
    if v_q < 25 then v_alertas := v_alertas || (s.nome || ' com menos de 25'); end if;
    v_total := v_total + v_q;
    v_itens := v_itens || jsonb_build_object('id', s.id, 'nome', s.nome, 'qtd', v_q);
  end loop;
  if v_total < 10 then raise exception 'pedido minimo'; end if;
  if v_total < 25 then v_alertas := v_alertas || 'abaixo do pedido mínimo de 25'::text; end if;
  select * into c from config where id = 1;
  if exists (select 1 from dias_bloqueados where data = p_data_festa) then
    v_alertas := v_alertas || 'o dia estava bloqueado'::text;
  end if;
  if c.limite_dia is not null and p_data_festa is not null then
    select coalesce(sum(total_docinhos), 0) into v_ocupado from pedidos where data_festa = p_data_festa and status <> 'cancelado';
    if v_ocupado + v_total > c.limite_dia then v_alertas := v_alertas || ('passa do limite do dia (' || v_ocupado + v_total || ' de ' || c.limite_dia || ')'); end if;
  end if;
  insert into pedidos (codigo, origem, cliente_nome, cliente_telefone, itens, total_docinhos, valor, data_festa, horario,
                       entrega, endereco, observacoes, anotacoes)
  values (
    p_codigo, 'site', v_nome, v_tel, v_itens, v_total,
    (v_total / 100) * c.preco_cento + (v_total % 100) * c.preco_unidade,
    p_data_festa, v_horario, v_entrega, case when v_entrega = 'entrega' then v_endereco end,
    left(nullif(trim(p_observacoes), ''), 1000),
    case when array_length(v_alertas, 1) > 0 then 'Atenção: ' || array_to_string(v_alertas, '; ') end
  )
  on conflict (codigo) do nothing;
  if found then
    perform avisar_celular('Pedido novo #' || p_codigo,
      coalesce(v_nome, 'Cliente') || ': ' || v_total || ' docinhos' ||
      coalesce(' para ' || to_char(p_data_festa, 'DD/MM'), '') ||
      case v_entrega when 'entrega' then ' · entrega' when 'retirada' then ' · retirada' else '' end);
  end if;
end;
$$;

revoke all on function criar_pedido(text, text, jsonb, date, text, text, text, text, text) from public;
grant execute on function criar_pedido(text, text, jsonb, date, text, text, text, text, text) to anon, authenticated;

-- Avisa o PostgREST da função nova na hora.
notify pgrst, 'reload schema';
