-- Cursor reciente independiente. Los checkpoints históricos y prioritarios existentes
-- se preservan sin cambios y pueden continuarse como trabajo de backfill separado.
create table if not exists public.compra_agil_sync_recent_state (
 region_id smallint primary key check (region_id in (9,14)), lock_token uuid,
 cursor_success timestamptz, window_from timestamptz, window_to timestamptz,
 next_page integer not null default 1 check (next_page > 0), total_pages integer check (total_pages is null or total_pages > 0),
 last_success_at timestamptz, last_attempt_at timestamptz, last_error text,
 date_mode text not null default 'strict_utc' check (date_mode in ('strict_utc','chile_wall_z')),
 updated_at timestamptz not null default now(), check ((window_from is null) = (window_to is null))
);
insert into public.compra_agil_sync_recent_state (region_id) values (9),(14) on conflict (region_id) do nothing;
alter table public.compra_agil_sync_recent_state enable row level security;
revoke all on public.compra_agil_sync_recent_state from public, anon, authenticated;
grant select, insert, update on public.compra_agil_sync_recent_state to service_role;
comment on table public.compra_agil_sync_recent_state is 'Independent cursor for recent Compra Agil monitoring; existing priority and historical checkpoints are preserved as backfill.';
alter table public.compra_agil_sync_observations drop constraint if exists compra_agil_sync_observations_flow_check;
alter table public.compra_agil_sync_observations add constraint compra_agil_sync_observations_flow_check check (flow in ('historical','priority','recent'));

create or replace function public.compra_agil_sync_commit_page(
  p_flow text,
  p_region_id smallint,
  p_run_token uuid,
  p_page integer,
  p_total_pages integer,
  p_complete boolean,
  p_window_to timestamptz,
  p_items jsonb,
  p_last_change_z_is_chile_local boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_lock public.compra_agil_sync_state%rowtype;
  v_priority public.compra_agil_sync_priority_state%rowtype;
  v_recent public.compra_agil_sync_recent_state%rowtype;
  v_item jsonb;
  v_code text;
  v_inserted_code text;
  v_region text;
  v_source_at timestamptz;
  v_existing_source_at timestamptz;
  v_existing jsonb;
  v_hash text;
  v_reason text;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_observed integer := 0;
  v_now timestamptz;
  v_lease_until timestamptz;
begin
  if p_flow is null or p_flow not in ('historical', 'priority', 'recent') or p_run_token is null
     or p_region_id is null or p_region_id not between 1 and 16 or p_page is null or p_page < 1
     or (p_total_pages is not null and p_total_pages < 1) or p_complete is null
     or p_items is null or jsonb_typeof(p_items) <> 'array' or p_last_change_z_is_chile_local is null
     or jsonb_array_length(p_items) > 50 or p_window_to is null then
    raise exception 'Parámetros inválidos para commit de sincronización' using errcode = '22023';
  end if;
  if p_flow in ('priority', 'recent') and p_region_id not in (9, 14) then
    raise exception 'El flujo prioritario admite únicamente las regiones 9 y 14' using errcode = '22023';
  end if;
  if p_complete and p_total_pages is not null and p_page < p_total_pages then
    raise exception 'No se puede cerrar una ventana con páginas informadas pendientes' using errcode = '22023';
  end if;
  if p_complete and p_total_pages is null and jsonb_array_length(p_items) >= 50 then
    raise exception 'Una página completa sin total informado debe ser menor al tamaño máximo' using errcode = '22023';
  end if;
  if not p_complete and ((p_total_pages is not null and p_page >= p_total_pages)
     or (p_total_pages is null and jsonb_array_length(p_items) < 50)) then
    raise exception 'La página indica fin de resultados; no puede guardarse como parcial' using errcode = '22023';
  end if;

  v_now := clock_timestamp();
  select * into v_lock from public.compra_agil_sync_state
    where region_id = p_region_id for update;
  if not found or v_lock.lock_token is distinct from p_run_token or v_lock.lock_until <= v_now then
    raise exception 'Lease histórico/regional vencido o perteneciente a otro proceso' using errcode = '55000';
  end if;
  -- compra_agil_sync_state always owns the shared regional lease. Its page/window
  -- belong only to the historical flow; priority paging is checked below against
  -- the independent priority checkpoint after the same shared lease is locked.
  if p_flow = 'historical'
     and (v_lock.window_to is distinct from p_window_to or v_lock.next_page <> p_page) then
    raise exception 'La página no coincide con el checkpoint histórico vigente' using errcode = '40001';
  end if;
  v_lease_until := v_now + interval '5 minutes';
  update public.compra_agil_sync_state
    set lock_until = v_lease_until, updated_at = v_now
    where region_id = p_region_id and lock_token = p_run_token;

  if p_flow = 'priority' then
    select * into v_priority from public.compra_agil_sync_priority_state where region_id = p_region_id for update;
    if not found or v_priority.lock_token is distinct from p_run_token or v_priority.window_to is distinct from p_window_to or v_priority.next_page <> p_page then
      raise exception 'Priority checkpoint expired or owned by another process' using errcode = '40001';
    end if;
  elsif p_flow = 'recent' then
    select * into v_recent from public.compra_agil_sync_recent_state where region_id = p_region_id for update;
    if not found or v_recent.lock_token is distinct from p_run_token or v_recent.window_to is distinct from p_window_to or v_recent.next_page <> p_page then
      raise exception 'Recent checkpoint expired or owned by another process' using errcode = '40001';
    end if;
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_code := nullif(btrim(v_item ->> 'codigo'), '');
    if v_code is null or v_code !~ '^[0-9]+-[0-9]+-COT[0-9]{2}$' then
      raise exception 'La página incluye un código de Compra Ágil inválido' using errcode = '22023';
    end if;
    if nullif(v_item #>> '{institucion,region}', '') is not null
       and (v_item #>> '{institucion,region}')::smallint <> p_region_id then
      raise exception 'La región del registro no coincide con la consulta' using errcode = '22023';
    end if;

    v_source_at := public.compra_agil_sync_source_modified_at(v_item, p_last_change_z_is_chile_local);
    v_region := coalesce(nullif(v_item #>> '{institucion,nombre_region}', ''),
      case p_region_id
        when 1 then 'Región de Tarapacá' when 2 then 'Región de Antofagasta'
        when 3 then 'Región de Atacama' when 4 then 'Región de Coquimbo'
        when 5 then 'Región de Valparaíso' when 6 then 'Región del Libertador General Bernardo O’Higgins'
        when 7 then 'Región del Maule' when 8 then 'Región del Biobío'
        when 9 then 'Región de La Araucanía' when 10 then 'Región de Los Lagos'
        when 11 then 'Región de Aysén del General Carlos Ibáñez del Campo'
        when 12 then 'Región de Magallanes y de la Antártica Chilena'
        when 13 then 'Región Metropolitana de Santiago' when 14 then 'Región de Los Ríos'
        when 15 then 'Región de Arica y Parinacota' when 16 then 'Región de Ñuble'
      end);

    insert into public.compra_agil_oportunidades (
      codigo, nombre, descripcion, estado, organismo, region, monto_estimado,
      fecha_publicacion, fecha_cierre, datos_originales, primera_deteccion, ultima_revision
    ) values (
      v_code, nullif(v_item ->> 'nombre', ''), v_item ->> 'descripcion',
      v_item #>> '{estado,codigo}', v_item #>> '{institucion,organismo_comprador}',
      v_region, nullif(v_item #>> '{montos,monto_disponible_clp}', '')::numeric,
      public.compra_agil_sync_parse_source_date(v_item #>> '{fechas,fecha_publicacion}'),
      public.compra_agil_sync_parse_source_date(v_item #>> '{fechas,fecha_cierre}'),
      v_item, v_now, v_now
    ) on conflict (codigo) do nothing
    returning codigo into v_inserted_code;
    if found then
      v_inserted := v_inserted + 1;
      continue;
    end if;

    select o.datos_originales into v_existing
    from public.compra_agil_oportunidades o where o.codigo = v_code for update;
    if not found then
      -- Otra región pudo insertar el código concurrentemente; releer tras el conflicto.
      select o.datos_originales into v_existing
      from public.compra_agil_oportunidades o where o.codigo = v_code for update;
    end if;
    v_existing_source_at := public.compra_agil_sync_source_modified_at(v_existing, p_last_change_z_is_chile_local);
    if v_source_at is null or v_existing_source_at is null then
      v_reason := 'source_timestamp_unverifiable';
    elsif v_source_at < v_existing_source_at then
      v_reason := 'source_version_older';
    else
      update public.compra_agil_oportunidades o set
        nombre = coalesce(nullif(v_item ->> 'nombre', ''), o.nombre),
        descripcion = coalesce(o.descripcion, v_item ->> 'descripcion'),
        estado = coalesce(v_item #>> '{estado,codigo}', o.estado),
        organismo = coalesce(v_item #>> '{institucion,organismo_comprador}', o.organismo),
        region = coalesce(v_region, o.region),
        monto_estimado = coalesce(nullif(v_item #>> '{montos,monto_disponible_clp}', '')::numeric, o.monto_estimado),
        fecha_publicacion = coalesce(public.compra_agil_sync_parse_source_date(v_item #>> '{fechas,fecha_publicacion}'), o.fecha_publicacion),
        fecha_cierre = coalesce(public.compra_agil_sync_parse_source_date(v_item #>> '{fechas,fecha_cierre}'), o.fecha_cierre),
        datos_originales = public.compra_agil_sync_merge_jsonb(o.datos_originales, v_item),
        ultima_revision = v_now
      where o.codigo = v_code;
      v_updated := v_updated + 1;
      continue;
    end if;

    v_hash := md5(v_item::text);
    insert into public.compra_agil_sync_observations (
      flow, region_id, codigo, source_modified_at, observed_at, reason, snapshot_hash, snapshot
    ) values (p_flow, p_region_id, v_code, v_source_at, v_now, v_reason, v_hash, v_item)
    on conflict (flow, region_id, codigo, snapshot_hash) do nothing;
    if found then v_observed := v_observed + 1; end if;
  end loop;

  -- Cursor advancement and opportunity/observation writes commit or roll back together.
  if p_flow = 'priority' then
    update public.compra_agil_sync_priority_state set cursor_success = case when p_complete then p_window_to else cursor_success end,
      window_from = case when p_complete then null else window_from end, window_to = case when p_complete then null else window_to end,
      next_page = case when p_complete then 1 else p_page + 1 end, total_pages = case when p_complete then null else p_total_pages end,
      last_success_at = case when p_complete then v_now else last_success_at end, last_attempt_at = v_now, last_error = null, updated_at = v_now
      where region_id = p_region_id and lock_token = p_run_token;
    if not found then raise exception 'Priority owner changed before commit' using errcode = '40001'; end if;
  elsif p_flow = 'recent' then
    update public.compra_agil_sync_recent_state set cursor_success = case when p_complete then p_window_to else cursor_success end,
      window_from = case when p_complete then null else window_from end, window_to = case when p_complete then null else window_to end,
      next_page = case when p_complete then 1 else p_page + 1 end, total_pages = case when p_complete then null else p_total_pages end,
      last_success_at = case when p_complete then v_now else last_success_at end, last_attempt_at = v_now, last_error = null, updated_at = v_now
      where region_id = p_region_id and lock_token = p_run_token;
    if not found then raise exception 'Recent owner changed before commit' using errcode = '40001'; end if;
  else
    update public.compra_agil_sync_state set cursor_success = case when p_complete then p_window_to else cursor_success end,
      window_from = case when p_complete then null else window_from end, window_to = case when p_complete then null else window_to end,
      next_page = case when p_complete then 1 else p_page + 1 end, total_pages = case when p_complete then null else p_total_pages end,
      last_success_at = case when p_complete then v_now else last_success_at end, last_attempt_at = v_now, last_error = null, updated_at = v_now
      where region_id = p_region_id and lock_token = p_run_token;
    if not found then raise exception 'Historical owner changed before commit' using errcode = '40001'; end if;
  end if;

  if clock_timestamp() >= v_lease_until then
    raise exception 'El lease expiró durante el commit; toda la página fue revertida' using errcode = '55P03';
  end if;
  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'observed', v_observed,
    'page', p_page, 'next_page', case when p_complete then 1 else p_page + 1 end,
    'complete', p_complete);
end $$;

create or replace function public.compra_agil_sync_commit_page_with_mode(
  p_flow text,
  p_region_id smallint,
  p_run_token uuid,
  p_page integer,
  p_total_pages integer,
  p_complete boolean,
  p_window_to timestamptz,
  p_items jsonb,
  p_date_mode text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_lock public.compra_agil_sync_state%rowtype;
  v_window_to timestamptz;
  v_next_page integer;
  v_mode text;
begin
  if p_date_mode is null or p_date_mode not in ('strict_utc','chile_wall_z') then
    raise exception 'Modo horario inválido' using errcode = '22023';
  end if;

  -- Same lock order as the atomic RPC: shared regional lease, then flow checkpoint.
  -- Checks and delegated writes belong to the same transaction.
  select * into v_lock from public.compra_agil_sync_state
    where region_id = p_region_id for update;
  if not found or v_lock.lock_token is distinct from p_run_token
     or v_lock.lock_until is null
     or v_lock.lock_until <= clock_timestamp() then
    raise exception 'Lease regional vencido o perteneciente a otro proceso' using errcode = '55000';
  end if;

  if p_flow = 'historical' then
    select window_to, next_page, date_mode into v_window_to, v_next_page, v_mode
      from public.compra_agil_sync_state where region_id = p_region_id;
  elsif p_flow = 'priority' then
    select window_to, next_page, date_mode into v_window_to, v_next_page, v_mode from public.compra_agil_sync_priority_state where region_id = p_region_id for update;
  elsif p_flow = 'recent' then
    select window_to, next_page, date_mode into v_window_to, v_next_page, v_mode from public.compra_agil_sync_recent_state where region_id = p_region_id for update;
  else
    raise exception 'Flujo de sincronización inválido' using errcode = '22023';
  end if;

  if v_window_to is distinct from p_window_to or v_next_page <> p_page then
    raise exception 'Página no coincide con el checkpoint vigente' using errcode = '40001';
  end if;
  if v_mode is distinct from p_date_mode then
    raise exception 'El modo horario del checkpoint no coincide; termina la ventana o aplica el procedimiento de recuperación antes de cambiarlo' using errcode = '40001';
  end if;

  return public.compra_agil_sync_commit_page(
    p_flow, p_region_id, p_run_token, p_page, p_total_pages, p_complete,
    p_window_to, p_items, p_date_mode = 'chile_wall_z'
  );
end $$;
revoke all on function public.compra_agil_sync_commit_page(text, smallint, uuid, integer, integer, boolean, timestamptz, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.compra_agil_sync_commit_page(text, smallint, uuid, integer, integer, boolean, timestamptz, jsonb, boolean) to service_role;
revoke all on function public.compra_agil_sync_commit_page_with_mode(text, smallint, uuid, integer, integer, boolean, timestamptz, jsonb, text) from public, anon, authenticated;
grant execute on function public.compra_agil_sync_commit_page_with_mode(text, smallint, uuid, integer, integer, boolean, timestamptz, jsonb, text) to service_role;
