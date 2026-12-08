-- Calendário temporário de Natal e Ano Novo; horário semanal permanece intacto.
alter table public.store_settings add column if not exists special_hours jsonb not null default '[]'::jsonb;
update public.store_settings set special_hours = '[{"start":"2026-12-07","end":"2026-12-07","open":true,"from":"18:00","to":"23:00","label":"07/12 — Atendimento especial"},{"start":"2026-12-08","end":"2026-12-08","open":false,"label":"08/12 — Fechado","message":"Voltamos dia 9 de dezembro, às 18h."},{"start":"2026-12-09","end":"2026-12-30","open":true,"from":"18:00","to":"23:00","label":"09 a 30/12 — Todos os dias"},{"start":"2026-12-31","end":"2027-01-05","open":false,"label":"31/12 a 05/01 — Recesso","message":"Estamos em recesso de fim de ano. Retornamos dia 6 de janeiro."}]'::jsonb where id = 'store';

-- Horário oficial do servidor, independente do relógio do cliente.
create or replace function public.daylanches_accepts_site_orders(at_time timestamptz default now())
returns boolean
language plpgsql stable security invoker set search_path = ''
as $$
declare
  cfg public.store_settings%rowtype;
  special jsonb;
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
  -- Exceções por período: fechamento manual tem prioridade, depois calendário especial.
  select e into special from jsonb_array_elements(coalesce(cfg.special_hours,'[]'::jsonb)) e
    where local_time::date::text between e->>'start' and e->>'end'
    order by e->>'start' desc limit 1;
  if found then
    if special->>'open' is distinct from 'true' then return false; end if;
    return coalesce(local_time::time >= (special->>'from')::time
      and local_time::time < (special->>'to')::time, false);
  end if;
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
