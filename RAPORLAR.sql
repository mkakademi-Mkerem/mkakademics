-- ============================================================
-- mkakademics — RAPORLAR: Oyun sonuçlarını kalıcı olarak saklama
-- Supabase → SQL Editor → tamamını yapıştır → Run
--
-- Gerekli: GUVENLIK_1_FONKSIYONLAR.sql daha önce çalıştırılmış olmalı
-- (_mk_user / _mk_admin fonksiyonlarını kullanır).
-- Bu dosya mevcut sistemi BOZMAZ; yeni teacher.html'den önce ya da
-- sonra çalıştırılabilir. Rapor kaydı için yeni teacher.html gerekir.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.game_reports (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id    UUID NOT NULL,
  room_code   TEXT NOT NULL,
  title       TEXT NOT NULL DEFAULT 'Quiz',
  played_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  questions   JSONB NOT NULL,           -- oyunda sorulan sorular (kopya)
  results     JSONB NOT NULL,           -- öğrenci başına cevaplar
  summary     JSONB NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS game_reports_owner_idx ON public.game_reports(owner_id, played_at DESC);
-- Aynı oyun ikinci kez kaydedilirse (ör. "Tekrar dene") yeni satır açılmaz, güncellenir
CREATE UNIQUE INDEX IF NOT EXISTS game_reports_owner_room_uidx ON public.game_reports(owner_id, room_code);

ALTER TABLE public.game_reports ENABLE ROW LEVEL SECURITY;   -- politika yok = dışarıdan doğrudan erişim yok
REVOKE ALL ON public.game_reports FROM anon, authenticated;

-- ---------- Kaydet (oyun bitince öğretmen ekranı çağırır) ----------
CREATE OR REPLACE FUNCTION public.mk_save_report(p_token text, p_room_code text, p_title text,
                                                 p_questions jsonb, p_results jsonb, p_summary jsonb DEFAULT '{}'::jsonb)
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE u public.users; rid uuid;
BEGIN
  u := public._mk_user(p_token);
  IF p_room_code IS NULL OR length(trim(p_room_code)) = 0 OR length(p_room_code) > 20 THEN
    RAISE EXCEPTION 'GECERSIZ_OYUN';
  END IF;
  IF p_questions IS NULL OR jsonb_typeof(p_questions) <> 'array'
     OR p_results IS NULL OR jsonb_typeof(p_results) <> 'array' THEN
    RAISE EXCEPTION 'GECERSIZ_RAPOR';
  END IF;
  IF length(p_questions::text) + length(p_results::text) > 6000000 THEN
    RAISE EXCEPTION 'RAPOR_COK_BUYUK';
  END IF;
  INSERT INTO public.game_reports(owner_id, room_code, title, questions, results, summary)
  VALUES (u.id, p_room_code, coalesce(nullif(trim(p_title), ''), 'Quiz'), p_questions, p_results,
          CASE WHEN jsonb_typeof(p_summary) = 'object' THEN p_summary ELSE '{}'::jsonb END)
  ON CONFLICT (owner_id, room_code) DO UPDATE
    SET title = EXCLUDED.title, questions = EXCLUDED.questions,
        results = EXCLUDED.results, summary = EXCLUDED.summary
  RETURNING id INTO rid;
  RETURN json_build_object('id', rid);
END $$;

-- ---------- Listele (sadece kendi raporları; ağır veriler gelmez) ----------
CREATE OR REPLACE FUNCTION public.mk_list_reports(p_token text)
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE u public.users; r json;
BEGIN
  u := public._mk_user(p_token);
  SELECT coalesce(json_agg(json_build_object('id', g.id, 'title', g.title, 'roomCode', g.room_code,
           'playedAt', g.played_at, 'summary', g.summary) ORDER BY g.played_at DESC), '[]'::json)
    INTO r
    FROM public.game_reports g
   WHERE g.owner_id = u.id;
  RETURN r;
END $$;

-- ---------- Tek raporu aç (sahibi veya yönetici) ----------
CREATE OR REPLACE FUNCTION public.mk_get_report(p_token text, p_id uuid)
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE u public.users; r json;
BEGIN
  u := public._mk_user(p_token);
  SELECT json_build_object('id', g.id, 'title', g.title, 'roomCode', g.room_code, 'playedAt', g.played_at,
                           'questions', g.questions, 'results', g.results, 'summary', g.summary)
    INTO r
    FROM public.game_reports g
   WHERE g.id = p_id AND (g.owner_id = u.id OR u.role = 'admin');
  IF r IS NULL THEN RAISE EXCEPTION 'BULUNAMADI_VEYA_YETKI_YOK'; END IF;
  RETURN r;
END $$;

-- ---------- Sil (sahibi veya yönetici) ----------
CREATE OR REPLACE FUNCTION public.mk_delete_report(p_token text, p_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE u public.users;
BEGIN
  u := public._mk_user(p_token);
  DELETE FROM public.game_reports WHERE id = p_id AND (owner_id = u.id OR u.role = 'admin');
  IF NOT FOUND THEN RAISE EXCEPTION 'BULUNAMADI_VEYA_YETKI_YOK'; END IF;
END $$;

-- ---------- Yönetici: tüm raporlar (ileride yönetici paneli için) ----------
CREATE OR REPLACE FUNCTION public.mk_admin_reports(p_token text)
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE r json;
BEGIN
  PERFORM public._mk_admin(p_token);
  SELECT coalesce(json_agg(json_build_object('id', g.id, 'title', g.title, 'roomCode', g.room_code,
           'playedAt', g.played_at, 'summary', g.summary, 'ownerId', g.owner_id,
           'ownerName', coalesce(us.full_name, us.username)) ORDER BY g.played_at DESC), '[]'::json)
    INTO r
    FROM public.game_reports g LEFT JOIN public.users us ON us.id = g.owner_id;
  RETURN r;
END $$;

GRANT EXECUTE ON FUNCTION
  public.mk_save_report(text, text, text, jsonb, jsonb, jsonb),
  public.mk_list_reports(text),
  public.mk_get_report(text, uuid),
  public.mk_delete_report(text, uuid),
  public.mk_admin_reports(text)
TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
