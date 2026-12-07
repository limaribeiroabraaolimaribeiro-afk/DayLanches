-- Horário oficial do servidor, independente do relógio do cliente.
create or replace function public.daylanches_accepts_site_orders(at_time timestamptz default now())
returns boolean
language plpgsql stable security invoker set search_path = ''
as $$
declare
  cfg public.store_settings%rowtype;
  local_time timestamp := at_time at time zone 'America/Sao_Paulo';
  weekday integer := extract(dow from local_time)::integer;
  schedule_text text;
  seg text;
  days_part text;
  tokens text[];
  times text[];
  names text[] := array['domingo','segunda','terca','quarta','quinta','sexta','sabado'];
  short_names text[] := array['dom','seg','ter','qua','qui','sex','sab'];
  first_day integer;
  last_day integer;
  day_index integer;
  token text;
  matches_day boolean;
  open_now boolean := false;
begin
  select * into cfg from public.store_settings where id = 'store';
  if not found then return false; end if;
  if cfg.manual_closed_date = local_time::date then return false; end if;
  if cfg.manual_open_date = local_time::date
    and cfg.manual_open_from is not null and cfg.manual_open_to > cfg.manual_open_from then
    return local_time::time >= cfg.manual_open_from and local_time::time < cfg.manual_open_to;
  end if;
  schedule_text := case when jsonb_typeof(cfg.schedule) = 'string' then cfg.schedule #>> '{}' else cfg.schedule->>'text' end;
  schedule_text := translate(lower(coalesce(schedule_text,'')), 'áàãâéêíóôõúüç', 'aaaaeeiooouuc');
  for seg in select btrim(v) from regexp_split_to_table(schedule_text, '[;\n]+') v loop
    if seg = '' then continue; end if;
    times := array(select m[1] from regexp_matches(seg, '([0-9]{1,2}:[0-9]{2})', 'g') m);
    days_part := regexp_replace(seg,'[0-9]{1,2}:[0-9]{2}', '', 'g');
    days_part := replace(days_part,'-feira','');
    days_part := btrim(regexp_replace(days_part,'\m(as|ate|das|de|h|horas|fechad[ao]|aberto)\M',' ','g'));
    matches_day := false;
    if days_part ~ '\mtodos?\M' then
      matches_day := true;
    elsif days_part ~ '\s+a\s+|-' then
      tokens := regexp_split_to_array(days_part, '\s+a\s+|\s*-\s*');
      if cardinality(tokens) = 2 then
        token := split_part(btrim(tokens[1]),' ',1);
        first_day := coalesce(array_position(names,token),array_position(short_names,token)) - 1;
        token := split_part(btrim(tokens[2]),' ',1);
        last_day := coalesce(array_position(names,token),array_position(short_names,token)) - 1;
        if first_day is not null and last_day is not null then
          matches_day := case when first_day <= last_day then weekday between first_day and last_day else weekday >= first_day or weekday <= last_day end;
        end if;
      end if;
    else
      foreach token in array regexp_split_to_array(days_part,'\s+e\s+') loop
        token := split_part(btrim(token),' ',1);
        day_index := coalesce(array_position(names,token),array_position(short_names,token)) - 1;
        if day_index = weekday then matches_day := true; end if;
      end loop;
    end if;
    if matches_day then
      open_now := false;
      if seg !~ '\mfechad[ao]\M' and cardinality(times) >= 2 then
        begin
          open_now := local_time::time >= times[1]::time and local_time::time < times[2]::time;
        exception when invalid_datetime_format or datetime_field_overflow then open_now := false;
        end;
      end if;
    end if;
  end loop;
  return open_now;
end;
$$;
revoke all on function public.daylanches_accepts_site_orders(timestamptz) from public;
grant execute on function public.daylanches_accepts_site_orders(timestamptz) to anon, authenticated, service_role;

-- Política restritiva combina com a política de INSERT existente (AND).
-- Somente equipe autenticada e autorizada pode registrar vendas internas de balcão fora do horário.
create policy "orders require store open for public checkout"
on public.orders as restrictive for insert to anon, authenticated
with check (
  case when current_user = 'authenticated' and order_source = 'balcao'
    then (select public.cash_can_operate()) or (select public.daylanches_accepts_site_orders())
    else (select public.daylanches_accepts_site_orders())
  end
);