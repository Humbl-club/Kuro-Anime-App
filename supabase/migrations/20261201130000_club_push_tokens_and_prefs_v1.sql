-- 20261201130000_club_push_tokens_and_prefs_v1.sql
-- PREPARED ONLY — NOT DEPLOYED. Owner approval required before moving to supabase/migrations/.
-- Wave 5: APNs remote push token registry + per-club mute preferences + service dispatch helpers.
-- Privacy/security invariants:
--   * All user rows reference auth.users(id) ON DELETE CASCADE.
--   * Strict owner RLS on user_push_tokens and club_push_preferences; zero anon access.
--   * Same-device account takeover cleanup inside register_push_token_v1 (token transferred exclusively to caller).
--   * fetch_club_push_targets_v1 and prune_invalid_push_tokens_v1 are executable ONLY by service_role.

CREATE TABLE IF NOT EXISTS public.user_push_tokens (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    token text NOT NULL,
    platform text NOT NULL DEFAULT 'ios' CHECK (platform IN ('ios')),
    environment text NOT NULL DEFAULT 'production' CHECK (environment IN ('sandbox', 'production')),
    bundle_id text NOT NULL DEFAULT 'com.Kuro.app' CHECK (bundle_id IN ('com.Kuro.app')),
    clubs_push_enabled boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT user_push_tokens_user_token_key UNIQUE (user_id, token),
    CONSTRAINT user_push_tokens_token_hex_chk CHECK (token ~ '^[0-9a-f]{32,255}$')
);

CREATE INDEX IF NOT EXISTS idx_user_push_tokens_user_enabled
    ON public.user_push_tokens (user_id)
    WHERE clubs_push_enabled = true;

CREATE INDEX IF NOT EXISTS idx_user_push_tokens_token
    ON public.user_push_tokens (token);

CREATE TABLE IF NOT EXISTS public.club_push_preferences (
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    club_id uuid NOT NULL REFERENCES public.clubs(id) ON DELETE CASCADE,
    muted boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, club_id)
);

ALTER TABLE public.user_push_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.club_push_preferences ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.user_push_tokens FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_push_tokens TO authenticated;
GRANT ALL ON public.user_push_tokens TO service_role;

REVOKE ALL ON public.club_push_preferences FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.club_push_preferences TO authenticated;
GRANT ALL ON public.club_push_preferences TO service_role;

DROP POLICY IF EXISTS user_push_tokens_owner_select ON public.user_push_tokens;
CREATE POLICY user_push_tokens_owner_select
    ON public.user_push_tokens FOR SELECT TO authenticated
    USING (auth.uid() = user_id);

DROP POLICY IF EXISTS user_push_tokens_owner_insert ON public.user_push_tokens;
CREATE POLICY user_push_tokens_owner_insert
    ON public.user_push_tokens FOR INSERT TO authenticated
    WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS user_push_tokens_owner_update ON public.user_push_tokens;
CREATE POLICY user_push_tokens_owner_update
    ON public.user_push_tokens FOR UPDATE TO authenticated
    USING (auth.uid() = user_id)
    WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS user_push_tokens_owner_delete ON public.user_push_tokens;
CREATE POLICY user_push_tokens_owner_delete
    ON public.user_push_tokens FOR DELETE TO authenticated
    USING (auth.uid() = user_id);

DROP POLICY IF EXISTS club_push_preferences_owner_select ON public.club_push_preferences;
CREATE POLICY club_push_preferences_owner_select
    ON public.club_push_preferences FOR SELECT TO authenticated
    USING (auth.uid() = user_id);

DROP POLICY IF EXISTS club_push_preferences_owner_insert ON public.club_push_preferences;
CREATE POLICY club_push_preferences_owner_insert
    ON public.club_push_preferences FOR INSERT TO authenticated
    WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS club_push_preferences_owner_update ON public.club_push_preferences;
CREATE POLICY club_push_preferences_owner_update
    ON public.club_push_preferences FOR UPDATE TO authenticated
    USING (auth.uid() = user_id)
    WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS club_push_preferences_owner_delete ON public.club_push_preferences;
CREATE POLICY club_push_preferences_owner_delete
    ON public.club_push_preferences FOR DELETE TO authenticated
    USING (auth.uid() = user_id);

CREATE OR REPLACE FUNCTION public.register_push_token_v1(
    p_token text,
    p_environment text DEFAULT 'production',
    p_bundle_id text DEFAULT 'com.Kuro.app',
    p_clubs_push_enabled boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_token text := lower(btrim(coalesce(p_token, '')));
    v_env text := lower(btrim(coalesce(p_environment, 'production')));
    v_bundle text := btrim(coalesce(p_bundle_id, 'com.Kuro.app'));
    v_enabled boolean := coalesce(p_clubs_push_enabled, true);
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'UNAUTHENTICATED';
    END IF;
    IF v_token !~ '^[0-9a-f]{32,255}$' THEN
        RAISE EXCEPTION 'INVALID_TOKEN';
    END IF;
    IF v_env NOT IN ('sandbox', 'production') THEN
        RAISE EXCEPTION 'INVALID_ENVIRONMENT';
    END IF;
    IF v_bundle NOT IN ('com.Kuro.app') THEN
        RAISE EXCEPTION 'INVALID_BUNDLE';
    END IF;

    -- Same physical device signed into a different Kuro account: evict prior owner immediately.
    DELETE FROM public.user_push_tokens
    WHERE token = v_token AND user_id <> v_user_id;

    INSERT INTO public.user_push_tokens (
        user_id, token, platform, environment, bundle_id, clubs_push_enabled, created_at, updated_at
    ) VALUES (
        v_user_id, v_token, 'ios', v_env, v_bundle, v_enabled, now(), now()
    )
    ON CONFLICT (user_id, token) DO UPDATE
    SET environment = EXCLUDED.environment,
        bundle_id = EXCLUDED.bundle_id,
        clubs_push_enabled = EXCLUDED.clubs_push_enabled,
        updated_at = now();

    -- Keep at most the 10 most recent tokens per user.
    DELETE FROM public.user_push_tokens upt
    WHERE upt.user_id = v_user_id
      AND upt.id IN (
          SELECT id
          FROM public.user_push_tokens
          WHERE user_id = v_user_id
          ORDER BY updated_at DESC, id DESC
          OFFSET 10
      );

    RETURN jsonb_build_object(
        'registered', true,
        'environment', v_env,
        'clubs_push_enabled', v_enabled
    );
END;
$$;

REVOKE ALL ON FUNCTION public.register_push_token_v1(text, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_push_token_v1(text, text, text, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.unregister_push_token_v1(
    p_token text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_token text := nullif(lower(btrim(coalesce(p_token, ''))), '');
    v_removed integer := 0;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'UNAUTHENTICATED';
    END IF;

    IF v_token IS NULL THEN
        DELETE FROM public.user_push_tokens
        WHERE user_id = v_user_id;
    ELSE
        DELETE FROM public.user_push_tokens
        WHERE user_id = v_user_id AND token = v_token;
    END IF;

    GET DIAGNOSTICS v_removed = ROW_COUNT;
    RETURN jsonb_build_object('removed', v_removed);
END;
$$;

REVOKE ALL ON FUNCTION public.unregister_push_token_v1(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unregister_push_token_v1(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_club_push_pref_v1(
    p_club_id uuid,
    p_muted boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_muted boolean := coalesce(p_muted, false);
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'UNAUTHENTICATED';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.club_members cm
        WHERE cm.club_id = p_club_id AND cm.user_id = v_user_id
    ) THEN
        RAISE EXCEPTION 'NOT_A_MEMBER';
    END IF;

    INSERT INTO public.club_push_preferences (user_id, club_id, muted, updated_at)
    VALUES (v_user_id, p_club_id, v_muted, now())
    ON CONFLICT (user_id, club_id) DO UPDATE
    SET muted = EXCLUDED.muted,
        updated_at = now();

    RETURN jsonb_build_object(
        'club_id', p_club_id,
        'muted', v_muted
    );
END;
$$;

REVOKE ALL ON FUNCTION public.set_club_push_pref_v1(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_club_push_pref_v1(uuid, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.fetch_club_push_targets_v1(
    p_club_id uuid,
    p_actor_user_id uuid
)
RETURNS TABLE (
    user_id uuid,
    token text,
    environment text,
    bundle_id text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    IF p_club_id IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT upt.user_id, upt.token, upt.environment, upt.bundle_id
    FROM public.clubs c
    JOIN public.club_members cm ON cm.club_id = c.id
    JOIN public.user_push_tokens upt ON upt.user_id = cm.user_id
    LEFT JOIN public.club_push_preferences cpp
        ON cpp.user_id = cm.user_id AND cpp.club_id = c.id
    WHERE c.id = p_club_id
      AND c.is_archived = false
      AND cm.user_id IS DISTINCT FROM p_actor_user_id
      AND upt.clubs_push_enabled = true
      AND coalesce(cpp.muted, false) = false
    ORDER BY upt.updated_at DESC;
END;
$$;

REVOKE ALL ON FUNCTION public.fetch_club_push_targets_v1(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fetch_club_push_targets_v1(uuid, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.prune_invalid_push_tokens_v1(
    p_tokens text[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_removed integer := 0;
BEGIN
    DELETE FROM public.user_push_tokens
    WHERE token = ANY(
        SELECT lower(btrim(t))
        FROM unnest(coalesce(p_tokens, ARRAY[]::text[])) AS t
        WHERE nullif(btrim(t), '') IS NOT NULL
    );

    GET DIAGNOSTICS v_removed = ROW_COUNT;
    RETURN v_removed;
END;
$$;

REVOKE ALL ON FUNCTION public.prune_invalid_push_tokens_v1(text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.prune_invalid_push_tokens_v1(text[]) TO service_role;
