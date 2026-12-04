-- =====================================================================
-- PokiRoom - 12: Güvenlik, Storage RLS, Constraint & Pet RPC Sertleştirme
-- İdempotent & tablo-varlık kontrollüdür; Supabase SQL Editor'da tek seferde
-- hatasız çalışır.
-- =====================================================================

-- 1) UUID güvenli ayrıştırıcı + güvenli is_room_member garantisi
CREATE OR REPLACE FUNCTION public.try_parse_uuid(p_text text)
RETURNS uuid
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = public
AS $$
  SELECT CASE
    WHEN p_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    THEN p_text::uuid
    ELSE NULL
  END;
$$;

DO $do$
BEGIN
  IF to_regprocedure('public.is_room_member(uuid)') IS NULL THEN
    EXECUTE $sql$
      CREATE FUNCTION public.is_room_member(p_room_id uuid)
      RETURNS boolean
      LANGUAGE sql
      STABLE
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
        SELECT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id
            AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
        );
      $fn$;
    $sql$;
  END IF;
END;
$do$;

-- 2) messages.message_type CHECK kısıtlaması
DO $do$
BEGIN
  IF to_regclass('public.messages') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE public.messages DROP CONSTRAINT IF EXISTS messages_type_check';
    EXECUTE $sql$
      ALTER TABLE public.messages
        ADD CONSTRAINT messages_type_check
        CHECK (message_type IN ('text', 'foggy', 'doodle', 'time_capsule', 'sticker', 'voice', 'call'))
    $sql$;
  END IF;
END;
$do$;

-- 3) call_sessions (tablo mevcutsa): aktif oda & gerçek partner doğrulaması
DO $do$
BEGIN
  IF to_regclass('public.call_sessions') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "call_sessions_insert" ON public.call_sessions';
    EXECUTE $sql$
      CREATE POLICY "call_sessions_insert" ON public.call_sessions
        FOR INSERT WITH CHECK (
          auth.uid() = caller_id
          AND EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id
              AND r.is_active
              AND (
                (r.user1_id = auth.uid() AND r.user2_id = callee_id)
                OR (r.user2_id = auth.uid() AND r.user1_id = callee_id)
              )
          )
        )
    $sql$;
  END IF;
END;
$do$;

-- 4) room_canvases & room_canvas_strokes: kapalı odalarda yazmayı engelle + RPC güvenliği
DO $do$
BEGIN
  IF to_regclass('public.room_canvases') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri tuval meta verisini güncelleyebilir" ON public.room_canvases';
    EXECUTE 'DROP POLICY IF EXISTS "canvases_insert" ON public.room_canvases';
    EXECUTE $sql$
      CREATE POLICY "canvases_insert" ON public.room_canvases
        FOR INSERT WITH CHECK (
          EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          )
        )
    $sql$;

    EXECUTE 'DROP POLICY IF EXISTS "canvases_update" ON public.room_canvases';
    EXECUTE $sql$
      CREATE POLICY "canvases_update" ON public.room_canvases
        FOR UPDATE USING (
          EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          )
        )
    $sql$;

    EXECUTE 'DROP FUNCTION IF EXISTS public.canvas_clear(uuid)';
    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.canvas_clear(p_room_id uuid)
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_now timestamptz := now();
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id AND r.is_active
            AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
        ) THEN
          RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
        END IF;

        DELETE FROM public.room_canvas_strokes WHERE room_id = p_room_id;

        INSERT INTO public.room_canvases (room_id, cleared_at, updated_at)
        VALUES (p_room_id, v_now, v_now)
        ON CONFLICT (room_id) DO UPDATE
          SET cleared_at = v_now,
              updated_at = v_now;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.canvas_set_paper(p_room_id uuid, p_style text)
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id AND r.is_active
            AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
        ) THEN
          RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
        END IF;

        IF p_style NOT IN ('dots', 'grid', 'plain', 'night') THEN
          RAISE EXCEPTION 'Geçersiz kağıt stili: %', p_style;
        END IF;

        INSERT INTO public.room_canvases (room_id, paper_style, updated_at)
        VALUES (p_room_id, p_style, now())
        ON CONFLICT (room_id) DO UPDATE
          SET paper_style = p_style,
              updated_at = now();
      END;
      $fn$;
    $sql$;

    IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'room_canvases'
        AND column_name = 'paper_preset'
    ) THEN
      EXECUTE $sql$
        CREATE OR REPLACE FUNCTION public.canvas_set_preset(p_room_id uuid, p_preset text)
        RETURNS void
        LANGUAGE plpgsql
        SECURITY DEFINER
        SET search_path = public
        AS $fn$
        BEGIN
          IF NOT EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = p_room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          ) THEN
            RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
          END IF;

          IF p_preset NOT IN ('portrait', 'landscape', 'square', 'wide') THEN
            RAISE EXCEPTION 'Geçersiz kağıt boyutu: %', p_preset;
          END IF;

          INSERT INTO public.room_canvases (room_id, paper_preset, updated_at)
          VALUES (p_room_id, p_preset, now())
          ON CONFLICT (room_id) DO UPDATE
            SET paper_preset = p_preset,
                updated_at = now();
        END;
        $fn$;
      $sql$;
    END IF;
  END IF;

  IF to_regclass('public.room_canvas_strokes') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri tuvale çizgi ekleyebilir" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri tuval çizgilerini güncelleyebilir" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri tuval çizgilerini silebilir" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "strokes_upsert" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "strokes_insert_active" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "strokes_update_active" ON public.room_canvas_strokes';
    EXECUTE 'DROP POLICY IF EXISTS "strokes_delete_active" ON public.room_canvas_strokes';
    EXECUTE $sql$
      CREATE POLICY "strokes_insert_active" ON public.room_canvas_strokes
        FOR INSERT WITH CHECK (
          auth.uid() = author_id
          AND EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          )
        )
    $sql$;
    EXECUTE $sql$
      CREATE POLICY "strokes_update_active" ON public.room_canvas_strokes
        FOR UPDATE USING (
          EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          )
        )
    $sql$;
    EXECUTE $sql$
      CREATE POLICY "strokes_delete_active" ON public.room_canvas_strokes
        FOR DELETE USING (
          EXISTS (
            SELECT 1 FROM public.rooms r
            WHERE r.id = room_id AND r.is_active
              AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
          )
        )
    $sql$;
  END IF;
END;
$do$;

-- 5) Ortak Sanal Kedi (room_pets & pet_events): IDOR kapatma, search_path, ON CONFLICT
DO $do$
BEGIN
  IF to_regclass('public.room_pets') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri evcil hayvanı güncelleyebilir" ON public.room_pets';

    IF to_regclass('public.pet_events') IS NOT NULL THEN
      EXECUTE 'DROP POLICY IF EXISTS "Oda üyeleri pet olayları ekleyebilir" ON public.pet_events';
      EXECUTE $sql$
        CREATE POLICY "Oda üyeleri pet olayları ekleyebilir"
          ON public.pet_events FOR INSERT
          WITH CHECK (
            actor_id = auth.uid()
            AND EXISTS (
              SELECT 1 FROM public.rooms r
              WHERE r.id = pet_events.room_id AND r.is_active
                AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
            )
          )
      $sql$;
    END IF;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_compute_decay(
        p_pet public.room_pets,
        p_now timestamptz DEFAULT now()
      )
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_delta_mins double precision;
        v_res public.room_pets;
      BEGIN
        v_res := p_pet;
        v_delta_mins := extract(epoch FROM (p_now - p_pet.stats_updated_at)) / 60.0;
        IF v_delta_mins <= 0 THEN
          RETURN v_res;
        END IF;

        IF p_pet.is_sleeping THEN
          v_res.energy := least(100, greatest(0, p_pet.energy + floor(v_delta_mins / 1.5)::int));
          v_res.hunger := least(100, greatest(0, p_pet.hunger - floor(v_delta_mins / 20.0)::int));
        ELSE
          v_res.hunger := least(100, greatest(0, p_pet.hunger - floor(v_delta_mins / 6.0)::int));
          v_res.affection := least(100, greatest(0, p_pet.affection - floor(v_delta_mins / 8.0)::int));
          v_res.energy := least(100, greatest(0, p_pet.energy - floor(v_delta_mins / 10.0)::int));
        END IF;

        v_res.stats_updated_at := p_now;
        RETURN v_res;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_get_or_create(p_room_id uuid)
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_pet public.room_pets;
        v_decayed public.room_pets;
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id
            AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
        ) THEN
          RAISE EXCEPTION 'Bu odanın üyesi değilsiniz';
        END IF;

        SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
        IF NOT FOUND THEN
          INSERT INTO public.room_pets (room_id, pet_name, hunger, affection, energy, stats_updated_at)
          VALUES (p_room_id, 'Mırnav', 70, 70, 80, now())
          ON CONFLICT (room_id) DO NOTHING;
          SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
          RETURN v_pet;
        END IF;

        v_decayed := public.pet_compute_decay(v_pet, now());
        IF v_decayed.hunger <> v_pet.hunger OR v_decayed.affection <> v_pet.affection OR v_decayed.energy <> v_pet.energy THEN
          UPDATE public.room_pets
          SET hunger = v_decayed.hunger,
              affection = v_decayed.affection,
              energy = v_decayed.energy,
              stats_updated_at = v_decayed.stats_updated_at
          WHERE room_id = p_room_id
          RETURNING * INTO v_pet;
        END IF;

        RETURN v_pet;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_start_action(p_room_id uuid, p_kind text)
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_pet public.room_pets;
        v_caller uuid := auth.uid();
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id AND r.is_active
            AND (r.user1_id = v_caller OR r.user2_id = v_caller)
        ) THEN
          RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
        END IF;

        IF p_kind NOT IN ('eating', 'petting') THEN
          RAISE EXCEPTION 'Geçersiz eylem: %', p_kind;
        END IF;

        SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
        IF NOT FOUND THEN
          v_pet := public.pet_get_or_create(p_room_id);
        END IF;

        IF v_pet.is_sleeping THEN
          RAISE EXCEPTION 'Kedi uyurken beslenemez veya sevilemez!';
        END IF;

        IF v_pet.current_action <> 'idle' AND v_pet.action_ends_at IS NOT NULL AND v_pet.action_ends_at > now() THEN
          RAISE EXCEPTION 'Zaten devam eden bir işlem var!';
        END IF;

        v_pet := public.pet_compute_decay(v_pet, now());

        UPDATE public.room_pets
        SET current_action = p_kind,
            action_ends_at = now() + interval '3 seconds',
            last_action_by = v_caller,
            last_action_type = p_kind,
            last_action_at = now(),
            hunger = v_pet.hunger,
            affection = v_pet.affection,
            energy = v_pet.energy,
            stats_updated_at = v_pet.stats_updated_at
        WHERE room_id = p_room_id
        RETURNING * INTO v_pet;

        RETURN v_pet;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_finish_action(p_room_id uuid)
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_pet public.room_pets;
        v_event_type text;
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id
            AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
        ) THEN
          RAISE EXCEPTION 'Bu odanın üyesi değilsiniz';
        END IF;

        SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
        IF NOT FOUND THEN
          RETURN NULL;
        END IF;

        IF v_pet.current_action = 'idle' THEN
          RETURN v_pet;
        END IF;

        IF v_pet.action_ends_at IS NULL OR v_pet.action_ends_at <= (now() + interval '1 second') THEN
          IF v_pet.current_action = 'eating' THEN
            v_pet.hunger := least(100, v_pet.hunger + 25);
            v_event_type := 'feed';
          ELSIF v_pet.current_action = 'petting' THEN
            v_pet.affection := least(100, v_pet.affection + 20);
            v_event_type := 'pet';
          END IF;

          IF v_event_type IS NOT NULL AND to_regclass('public.pet_events') IS NOT NULL THEN
            INSERT INTO public.pet_events (room_id, actor_id, type)
            VALUES (p_room_id, v_pet.last_action_by, v_event_type);
          END IF;

          UPDATE public.room_pets
          SET hunger = v_pet.hunger,
              affection = v_pet.affection,
              current_action = 'idle',
              action_ends_at = NULL,
              stats_updated_at = now()
          WHERE room_id = p_room_id
          RETURNING * INTO v_pet;
        END IF;

        RETURN v_pet;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_sleep(p_room_id uuid, p_note text DEFAULT NULL)
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_pet public.room_pets;
        v_caller uuid := auth.uid();
        v_sanitized_note text;
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id AND r.is_active
            AND (r.user1_id = v_caller OR r.user2_id = v_caller)
        ) THEN
          RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
        END IF;

        SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
        IF NOT FOUND THEN
          v_pet := public.pet_get_or_create(p_room_id);
        END IF;

        IF v_pet.is_sleeping THEN
          RETURN v_pet;
        END IF;

        v_pet := public.pet_compute_decay(v_pet, now());
        v_sanitized_note := NULLIF(substring(trim(coalesce(p_note, '')) FROM 1 FOR 120), '');

        UPDATE public.room_pets
        SET is_sleeping = true,
            sleep_note = v_sanitized_note,
            sleep_started_at = now(),
            current_action = 'idle',
            action_ends_at = NULL,
            last_action_by = v_caller,
            last_action_type = 'sleep',
            last_action_at = now(),
            hunger = v_pet.hunger,
            affection = v_pet.affection,
            energy = v_pet.energy,
            stats_updated_at = now()
        WHERE room_id = p_room_id
        RETURNING * INTO v_pet;

        IF to_regclass('public.pet_events') IS NOT NULL THEN
          INSERT INTO public.pet_events (room_id, actor_id, type, note)
          VALUES (p_room_id, v_caller, 'sleep', v_sanitized_note);
        END IF;

        RETURN v_pet;
      END;
      $fn$;
    $sql$;

    EXECUTE $sql$
      CREATE OR REPLACE FUNCTION public.pet_wake(p_room_id uuid)
      RETURNS public.room_pets
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = public
      AS $fn$
      DECLARE
        v_pet public.room_pets;
        v_caller uuid := auth.uid();
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.rooms r
          WHERE r.id = p_room_id AND r.is_active
            AND (r.user1_id = v_caller OR r.user2_id = v_caller)
        ) THEN
          RAISE EXCEPTION 'Bu aktif odanın üyesi değilsiniz';
        END IF;

        SELECT * INTO v_pet FROM public.room_pets WHERE room_id = p_room_id FOR UPDATE;
        IF NOT FOUND THEN
          RETURN NULL;
        END IF;

        IF NOT v_pet.is_sleeping THEN
          RETURN v_pet;
        END IF;

        v_pet := public.pet_compute_decay(v_pet, now());

        UPDATE public.room_pets
        SET is_sleeping = false,
            sleep_note = NULL,
            sleep_started_at = NULL,
            current_action = 'idle',
            action_ends_at = NULL,
            last_action_by = v_caller,
            last_action_type = 'wake',
            last_action_at = now(),
            hunger = v_pet.hunger,
            affection = v_pet.affection,
            energy = v_pet.energy,
            stats_updated_at = now()
        WHERE room_id = p_room_id
        RETURNING * INTO v_pet;

        IF to_regclass('public.pet_events') IS NOT NULL THEN
          INSERT INTO public.pet_events (room_id, actor_id, type)
          VALUES (p_room_id, v_caller, 'wake');
        END IF;

        RETURN v_pet;
      END;
      $fn$;
    $sql$;
  END IF;
END;
$do$;

-- 6) Storage RLS: avatars (sadece kendi dosyası), stickers (22P02 güvenli), voice_messages (özel + oda üyeliği)
DROP POLICY IF EXISTS "Users can upload their own avatar" ON storage.objects;
CREATE POLICY "Users can upload their own avatar"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'avatars'
    AND auth.uid() IS NOT NULL
    AND (name = auth.uid()::text || '.jpg' OR name = 'avatars/' || auth.uid()::text || '.jpg')
  );

DROP POLICY IF EXISTS "Users can update their own avatar" ON storage.objects;
CREATE POLICY "Users can update their own avatar"
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'avatars'
    AND auth.uid() IS NOT NULL
    AND (name = auth.uid()::text || '.jpg' OR name = 'avatars/' || auth.uid()::text || '.jpg')
  );

DROP POLICY IF EXISTS "stickers_storage_read" ON storage.objects;
CREATE POLICY "stickers_storage_read" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'stickers'
    AND public.is_room_member(public.try_parse_uuid((storage.foldername(name))[1]))
  );

DROP POLICY IF EXISTS "stickers_storage_insert" ON storage.objects;
CREATE POLICY "stickers_storage_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'stickers'
    AND EXISTS (
      SELECT 1 FROM public.rooms r
      WHERE r.id = public.try_parse_uuid((storage.foldername(name))[1])
        AND r.is_active
        AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
    )
  );

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'voice_messages',
  'voice_messages',
  false,
  10485760,
  array['audio/m4a', 'audio/aac', 'audio/mp4', 'audio/webm', 'audio/ogg', 'audio/mpeg']
)
ON CONFLICT (id) DO UPDATE SET public = false;

DROP POLICY IF EXISTS "Public voice notes are viewable by all" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated users can upload voice notes" ON storage.objects;
DROP POLICY IF EXISTS "voice_messages_read_members" ON storage.objects;
DROP POLICY IF EXISTS "voice_messages_insert_members" ON storage.objects;
DROP POLICY IF EXISTS "voice_messages_update_members" ON storage.objects;

CREATE POLICY "voice_messages_read_members" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'voice_messages'
    AND public.is_room_member(public.try_parse_uuid((storage.foldername(name))[1]))
  );

CREATE POLICY "voice_messages_insert_members" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'voice_messages'
    AND EXISTS (
      SELECT 1 FROM public.rooms r
      WHERE r.id = public.try_parse_uuid((storage.foldername(name))[1])
        AND r.is_active
        AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
    )
  );

CREATE POLICY "voice_messages_update_members" ON storage.objects
  FOR UPDATE TO authenticated
  USING (
    bucket_id = 'voice_messages'
    AND EXISTS (
      SELECT 1 FROM public.rooms r
      WHERE r.id = public.try_parse_uuid((storage.foldername(name))[1])
        AND r.is_active
        AND (r.user1_id = auth.uid() OR r.user2_id = auth.uid())
    )
  );
