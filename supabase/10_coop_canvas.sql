-- =====================================================================
-- PokiRoom - İki Pati Bir Tuval (Co-op Canvas Persistence & Sync)
-- 09_coop_pet.sql'den SONRA Supabase SQL Editor'de çalıştırın.
-- =====================================================================

-- 1) Oda Tuval Meta Verisi (Kağıt stili, temizlenme zamanı)
create table if not exists public.room_canvases (
  room_id       uuid primary key references public.rooms (id) on delete cascade,
  paper_style   text not null default 'dots'
                check (paper_style in ('dots', 'grid', 'plain', 'night')),
  paper_preset  text not null default 'portrait'
                check (paper_preset in ('portrait', 'landscape', 'square', 'wide')),
  cleared_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- 2) Çakışmasız Satır Bazlı Çizim Geçmişi (Soft-delete ile Undo/Redo uyumlu)
create table if not exists public.room_canvas_strokes (
  id               text primary key,
  room_id          uuid not null references public.rooms (id) on delete cascade,
  author_id        uuid not null references public.users (id) on delete cascade,
  author_nickname  text not null default 'Poki',
  tool             text not null,
  color            bigint not null,
  stroke_width     double precision not null,
  opacity          double precision not null default 1.0,
  points           jsonb not null,
  client_ts        bigint not null,
  is_deleted       boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create index if not exists room_canvas_strokes_room_idx
  on public.room_canvas_strokes (room_id, is_deleted, client_ts, id);

create index if not exists room_canvas_strokes_updated_idx
  on public.room_canvas_strokes (room_id, updated_at desc);

-- 3) RLS (Row Level Security)
alter table public.room_canvases enable row level security;
alter table public.room_canvas_strokes enable row level security;

drop policy if exists "Oda üyeleri tuval meta verisini görebilir" on public.room_canvases;
create policy "Oda üyeleri tuval meta verisini görebilir"
  on public.room_canvases for select
  using (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvases.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

drop policy if exists "Oda üyeleri tuval meta verisini güncelleyebilir" on public.room_canvases;
create policy "Oda üyeleri tuval meta verisini güncelleyebilir"
  on public.room_canvases for all
  using (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvases.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvases.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

drop policy if exists "Oda üyeleri tuval çizgilerini görebilir" on public.room_canvas_strokes;
create policy "Oda üyeleri tuval çizgilerini görebilir"
  on public.room_canvas_strokes for select
  using (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvas_strokes.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

drop policy if exists "Oda üyeleri tuvale çizgi ekleyebilir" on public.room_canvas_strokes;
create policy "Oda üyeleri tuvale çizgi ekleyebilir"
  on public.room_canvas_strokes for insert
  with check (
    author_id = auth.uid()
    and exists (
      select 1 from public.rooms r
      where r.id = room_canvas_strokes.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

drop policy if exists "Oda üyeleri tuval çizgilerini güncelleyebilir" on public.room_canvas_strokes;
create policy "Oda üyeleri tuval çizgilerini güncelleyebilir"
  on public.room_canvas_strokes for update
  using (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvas_strokes.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

drop policy if exists "Oda üyeleri tuval çizgilerini silebilir" on public.room_canvas_strokes;
create policy "Oda üyeleri tuval çizgilerini silebilir"
  on public.room_canvas_strokes for delete
  using (
    exists (
      select 1 from public.rooms r
      where r.id = room_canvas_strokes.room_id
        and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
    )
  );

-- 4) Atomik Tuval Temizleme RPC
create or replace function public.canvas_clear(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (
    select 1 from public.rooms r
    where r.id = p_room_id
      and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
  ) then
    raise exception 'Bu tuvali temizleme yetkiniz yok.';
  end if;

  delete from public.room_canvas_strokes where room_id = p_room_id;

  insert into public.room_canvases (room_id, cleared_at, updated_at)
  values (p_room_id, now(), now())
  on conflict (room_id) do update
    set cleared_at = now(),
        updated_at = now();
end;
$$;

-- 5) Kağıt Stili Güncelleme RPC
create or replace function public.canvas_set_paper(p_room_id uuid, p_style text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_style not in ('dots', 'grid', 'plain', 'night') then
    raise exception 'Geçersiz kağıt stili: %', p_style;
  end if;

  if not exists (
    select 1 from public.rooms r
    where r.id = p_room_id
      and (r.user1_id = auth.uid() or r.user2_id = auth.uid())
  ) then
    raise exception 'Bu tuvali güncelleme yetkiniz yok.';
  end if;

  insert into public.room_canvases (room_id, paper_style, updated_at)
  values (p_room_id, p_style, now())
  on conflict (room_id) do update
    set paper_style = excluded.paper_style,
        updated_at = now();
end;
$$;

-- 5b) Kağıt Boyutu / Yönü Güncelleme RPC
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

-- 6) Realtime Publication (İsteğe bağlı meta takibi)
do $$
begin
  alter publication supabase_realtime add table public.room_canvases;
exception
  when duplicate_object then null;
end;
$$;
