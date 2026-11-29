-- =====================================================================
-- PokiRoom - İki Pati Bir Tuval: Kağıt Boyutu / Yönü Desteği
-- 10_coop_canvas.sql'i zaten çalıştırdıysanız Supabase SQL Editor'de çalıştırın.
-- =====================================================================

alter table public.room_canvases
  add column if not exists paper_preset text not null default 'portrait';

do $$
begin
  alter table public.room_canvases
    drop constraint if exists room_canvases_paper_preset_check;
  alter table public.room_canvases
    add constraint room_canvases_paper_preset_check
    check (paper_preset in ('portrait', 'landscape', 'square', 'wide'));
exception
  when others then null;
end;
$$;

create or replace function public.canvas_set_preset(p_room_id uuid, p_preset text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_preset not in ('portrait', 'landscape', 'square', 'wide') then
    raise exception 'Geçersiz kağıt boyutu: %', p_preset;
  end if;

  if not exists (
    select 1 from public.rooms r
    where r.id = p_room_id
      and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
  ) then
    raise exception 'Bu tuvali güncelleme yetkiniz yok.';
  end if;

  insert into public.room_canvases (room_id, paper_preset, updated_at)
  values (p_room_id, p_preset, now())
  on conflict (room_id) do update
    set paper_preset = excluded.paper_preset,
        updated_at = now();
end;
$$;
