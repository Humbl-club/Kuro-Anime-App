# Kuro v1.1 Master Design Specification & Phased Execution Plan

**Date:** 2026-12-01  
**Baseline:** `e0792d64` (`kuro/tracker-gaps` / `main`; Build 36 `release/testflight-36` stripped widgets/App Group in `29afdcdf`)  
**Status:** Approved Scope — Staged Autonomous Execution (Wave 0 + Waves 1–6 with `[plan review]` gates)

---

## 1. Locked Product Scope (4 Tracks)

All product decisions below were locked during the v1.1 UX, branding, import, and platform architecture review. Scope boundaries are strict.

### Track 1 — AniList & MyAnimeList Import Overhaul (Strict Provider Boundary)
- **Providers:** **AniList and MyAnimeList ONLY.** Explicitly excluded: Kitsu, Simkl, generic JSON/CSV/plaintext paste importers.
- **AniList Account Import (`concierge-import-anilist` + `ConciergeView+AniListImport`):**
  - Upgrade structured extraction (`structured.ts`) to emit `title`, `title_romaji`, `title_native`, `release_year`, and `media_format`.
  - Optimize paging (`paging.ts`, `run.ts`): request `User.mediaListOptions` only on page 1 and reuse across pages; preserve deterministic streaming order (`MEDIA_ID`); map HTTP 404/403/429/502 and GraphQL user errors into structured error codes (`not_found`, `private_user`, `rate_limited`, `upstream`) with bounded retry/backoff on HTTP 429; return `fetchedPages` in streaming responses.
  - Default all 6 AniList statuses (`CURRENT`, `COMPLETED`, `PLANNING`, `PAUSED`, `DROPPED`, `REPEATING`) to checked in the import UI.
- **MyAnimeList Account & Export Import (`Config/Shared.xcconfig`, `MALExportParser`):**
  - Enable native MAL PKCE OAuth (`MAL_CLIENT_ID = 6b83875bb9f77761deeae158f5d3431a`, `MAL_REGISTRATION_APPROVED = YES`).
  - Support transparent `.xml.gz` gzip decompression (`RFC 1952` + `Compression`, capped at `32 MiB` inflated byte guard) alongside `.xml` in `MALExportParser` and SwiftUI `.fileImporter`.
  - Parse MAL `<my_tags>` into `tags: [String]` and `<my_rewatching>` / `<my_rereading>` safely.
- **SQL Matching, Tags, Custom Lists & Account Deletion (`20261201110000`):**
  - Persist user-confirmed manual matches in `public.user_import_match_overrides` (`UNIQUE (user_id, provider, medium, external_id)`, RLS scoped to owner, `ON DELETE CASCADE` on `auth.users(id)` and account deletion compatibility).
  - Resolve chunks in `prepare_import_chunk_v2` in strict precedence:
    1. `user_import_match_overrides`
    2. `provider_entry_refs`
    3. Unique external ID match (`anime.anilist_id` / `mal_id`, `manga.anilist_id` / `mal_id`)
    4. Normalized `(title_english / title_romaji / title_native) + release_year` fallback excluding adult entries (`_import_item_adult_guard_v1` compatibility preserved; column-accurate for `public.anime` [`season_year`, `start_date_year`] and `public.manga` [`start_date_year`]).
  - Extend `apply_import_chunk_v2` field approvals with `'tags'` (`ImportField.tags = "tags"`), performing additive union merge up to the 10-tag cap per title in `public.library_tags`.
  - Merge imported AniList custom list memberships into existing matching custom lists on re-import in `CustomListsStore` / `seed_custom_lists_v1`.
- **Import UX & Trustworthy Review (`ImportWorkflowSheet`, `ImportCopy`, `ProfileView`, `EditorialCollectionView`):**
  - Keep Kuro-safe conflict defaults (never overwrite Kuro edits without review) plus 1-tap bulk approval presets (`sourceAhead`, `allChanged`, `keepAll`), review search filter, and preserved review approvals after single-item manual matching.
  - Determinate import progress model (`ImportProgress` on `ImportsService`) rendered with branded Kuro primitives (`KuroScrubLine` / `KuroBusyMark`), explicit provider tracking (`ProfileImportCoordinator`), clean 0-item empty state, and `"Import list"` entry point directly in `EditorialCollectionView` controls/menu + `ProfileView` (guarded by `flags.seriesFoundationV1Enabled`).
  - Strip raw UUIDs, chunk hashes, internal field tokens, and raw JSON from user-visible strings (`ImportCopy`, `ImportWorkflowSheet`, `ProfileImportCoordinator`).

### Track 2 — Branding & Visual Identity
- **Preserved Foundation:** Keep existing `KuroDesignSystem` light-mode palette (`#FAF9F7` / ink / monochrome statuses) and serif editorial + sans-serif body typography unchanged.
- **App Icon & Welcome Flow:**
  - Refine App Icon asset (`AppIcon.appiconset`): pure brushed `"KURO"` mark (drop `"ANIME"` subtitle) with Light, Dark, and Tinted variants.
  - Update `OnboardingView` / Welcome headline to represent both Anime & Manga, add returning user `"Sign in"` action + `.kuroReadableWidth()`, eliminate double launch flash between splash/auth/home, and add Sign in with Apple (`ASAuthorizationAppleIDButton` / flow) to `GuestSignUpSheet`.
- **Profile, Identity & Club Crests (`20261201120000`):**
  - Editable Display Name (`update_my_profile_v1` SECURITY DEFINER RPC with normalized length/profanity-safe validation + RLS preservation).
  - DB-synced Club Crests (emblem/tint columns + update RPC so clubs display consistent heraldic crests across devices).
  - Finish-date accurate `ProfileYearCard` (`finished_at` attribution rather than entry update timestamp).
- **Sharing & Universal Links:**
  - `ImageRenderer`-backed Kuro Share Cards (editorial poster/collection/year cards).
  - Universal Links on `kuro.app`: Apple App Site Association (`/.well-known/apple-app-site-association`), `DeepLinkRouter` handling `https://kuro.app/...`, and EN/DE web legal + fallback pages under `web/`.

### Track 3 — Screen UX, Clubs Completion & Orphan Cleanup
- **Media Detail & List Organization:**
  - Surface a visible persistent action strip on Anime/Manga Detail pages (status, progress `+1`, rating, lists/tags trigger).
  - Unify `AddToListSheet` with collection tracking, tags, and custom lists.
- **Clubs Owner/Admin Completion (`20261201120000`):**
  - `ClubSettingsSheet` for owner/admin settings (name, description, visibility/join policy, crest, member role management, leave/transfer/delete flows).
  - `"From your Library"` quick picker inside `AddItemToRailSheet`.
  - Support multi-club home notes (`HomeStore` + `ClubsStore` aggregation).
- **Taste Deck & Dead View Retirement:**
  - Restore `TasteLeaningsSheet` onto Taste Deck (`TastePicksView`), complete German localization copy, and add non-intrusive swipe affordability hints on first visit.
  - Formally retire dead unmounted prototypes (`ConciergeView.swift` if superseded once Track 1/3 migration completes, `TasteDeckView.swift`, unused prototype remnants) without breaking active deep links or tests.
- **Cross-Screen Consistency Sweep:** Audit and fix timezone/date bugs, localization mismatches (`en`/`de`), and keyboard/safe-area spacing issues across Discover, Search, Collection, Releases, Clubs, and Profile.

### Track 4 — iOS Ecosystem & Platform Depth (`20261201130000`)
- **Localization Registry:** Declare `CFBundleLocalizations` (`en`, `de`) in `Info.plist`.
- **Widgets & App Group Restoration (`KuroWidgets`):**
  - Restore/verify `KuroWidgets.appex` + `group.com.Kuro.app` shared snapshot reader/writer so Home Screen / Lock Screen widgets reflect live tracking progress securely (respecting active account isolation & sign-out wipe).
- **APNs Remote Push for Clubs (`20261201130000` + `club-push-dispatch`):**
  - Prepared SQL table for device push tokens + club notification preferences with strict owner RLS, FK `ON DELETE CASCADE`, and RPC registration/revocation on sign-out.
  - Deno Edge Function `club-push-dispatch` (signed JWT APNs HTTP/2 dispatch + opt-in offline verification tests).
- **iPad Adaptive Shell:** `KuroIPadShell.swift` using `NavigationSplitView` for regular horizontal size class while preserving phone shell untouched.
- **System Discoverability:**
  - `KuroSpotlightIndexer`: index tracked library items in `CSSearchableIndex` with clean index wipe on sign-out / account switch.
  - `KuroAppIntents`: Siri / Shortcuts discoverable intents (`ShortcutsProvider`, log next episode/chapter, open collection).

---

## 2. File Ownership Map (Wave by Wave)

### Wave 1 — Track 1: AniList & MyAnimeList Import Overhaul *(Current Execution Stage)*
- **Edge Function:** `supabase/functions/concierge-import-anilist/{lines.ts, structured.ts, paging.ts, run.ts, run_test.ts}`
- **Prepared SQL & RLS Tests:**
  - `supabase/prepared-migrations/20261201110000_import_v2_matching_and_tags_v1.sql`
  - `supabase/tests/pending_migrations.txt`
  - `supabase/tests/rls/50_account_deletion_fk_and_rpc.sql`
  - `supabase/tests/rls/135_import_v2_matching_and_tags.sql`
- **Swift Package (`KuroLibrary`):**
  - `Packages/KuroModules/Sources/KuroLibrary/{MALExportParser.swift, LibraryImportBatch.swift, LibraryImportWorkflow.swift}`
  - `Packages/KuroModules/Tests/KuroLibraryTests/{MALExportParserTests.swift, ImportBulkPresetTests.swift (or ImportWorkflowJournalTests.swift)}`
- **App Config, Services & Views:**
  - `Config/Shared.xcconfig`
  - `Kuro/Imports/{ImportModels.swift, ImportsService.swift, ImportsService+WorkflowRPC.swift, ImportsService+WorkflowSources.swift, ImportsService+Workflow.swift, ImportWorkflowPresentation.swift, ProfileImportCoordinator.swift}`
  - `Kuro/Library/CustomListsStore.swift`
  - `Kuro/Views/{ConciergeView+AniListImport.swift, ConciergeAniListImportCoordinator.swift, ImportSourceChooser.swift, ImportWorkflowSheet.swift, ImportCopy.swift, ProfileView.swift, EditorialCollectionView.swift}`
  - `KuroTests/{ImportRestyleTests.swift, ImportReconcilerTests.swift, ImportWorkflowIntegrationTests.swift, CustomListsStoreTests.swift}`

### Wave 2 — Track 2: Branding, Welcome, Profile & Club Crests Foundation
- `Kuro/Assets.xcassets/AppIcon.appiconset/*`
- `Kuro/KuroApp.swift`, `Kuro/ContentView.swift`, `Kuro/Views/AuthView.swift`, `Kuro/Views/OnboardingView.swift`, `Kuro/Views/Guest/GuestInvitationPage.swift`
- `supabase/prepared-migrations/20261201120000_branding_profile_clubs_v1.sql`, `supabase/tests/pending_migrations.txt`, `supabase/tests/rls/136_branding_profile_clubs.sql`
- `Kuro/Identity/IdentityStore.swift`, `Kuro/Views/ProfileView.swift`, `Kuro/Views/Profile/ProfileYearCard.swift`

### Wave 3 — Track 2 Completion: Share Cards & `kuro.app` Universal Links
- `Kuro/Views/Share/*` (Share Card views + `ImageRenderer` exporter)
- `Kuro/Kuro.entitlements` (associated domains `applinks:kuro.app`, `applinks:www.kuro.app`)
- `Kuro/Services/DeepLinkRouter.swift`
- `web/legal/*` & `web/.well-known/apple-app-site-association` (EN/DE legal pages + fallback landing routes + `vercel.json`)
- `Kuro/Views/About/KuroLegalLinks.swift`

### Wave 4 — Track 3: Screen UX, Clubs Settings, Taste Deck & Orphan Retirement
- `Kuro/Views/DetailPages/AnimeDetailView.swift`, `Kuro/Views/MangaDetailView.swift`, `Kuro/Views/AddToListSheet.swift`
- `Kuro/Clubs/{ClubsStore.swift, ClubRPCParams.swift}`
- `Kuro/Views/{ClubsView.swift, ClubDetailView.swift}` + `Kuro/Views/Clubs/{ClubSettingsSheet.swift, AddItemToRailSheet.swift}`
- `Kuro/Views/Home/{HomeView.swift, HomeNewAccount.swift}`
- `Kuro/Views/TastePicksView.swift`, `Kuro/Views/Taste/*`, retirement cleanup of `ConciergeView.swift` / `TasteDeckView.swift` / `Prototype/DetailPage.swift` (subject to reference check)
- Cross-screen localization, timezone, and layout fixes (`EditorialDiscoverView.swift`, `EditorialSearchView.swift`, `EditorialCollectionView.swift`)

### Wave 5 — Track 4: Localization, Widgets, APNs Push & Club Dispatch
- `Info.plist` (`CFBundleLocalizations`)
- `Kuro/Kuro.entitlements`, `KuroWidgets/*`, widget snapshot writer in `Kuro/Composition/` & `Kuro/Library/`
- `supabase/prepared-migrations/20261201130000_club_push_tokens_and_prefs_v1.sql`, `supabase/tests/rls/137_club_push_tokens.sql`
- `supabase/functions/club-push-dispatch/*` (APNs HTTP/2 JWT dispatch + offline Deno test suite)
- `Kuro/Services/` (APNs token registration + push routing cleanup on sign-out)

### Wave 6 — Track 4 Completion, iPad Shell, Spotlight, AppIntents & Documentation Sign-off
- `Kuro/Views/iPad/KuroIPadShell.swift`, `Kuro/ContentView.swift`
- `Kuro/Services/KuroSpotlightIndexer.swift`, `Kuro/Intents/KuroAppIntents.swift`
- Full documentation & policy sync: `CURRENT_APP_STATE.md`, `CURRENT_APP_STATE_PLAIN.md`, `IMPLEMENTATION_PLAN_Variation1.md`, `agents/routes.yaml` (if new directories/routes introduced), full verification sweep.

---

## 3. Data & SQL Contracts (Prepared Migrations Only)

> Applied migrations under `supabase/migrations/` are immutable. All new SQL lives in `supabase/prepared-migrations/` and is registered in `supabase/tests/pending_migrations.txt` until explicit deployment authorization.

### 3.1 `20261201110000_import_v2_matching_and_tags_v1.sql` (Wave 1)
- **Table `public.user_import_match_overrides`:**
  - Columns: `id uuid primary key default gen_random_uuid()`, `user_id uuid not null references auth.users(id) on delete cascade`, `provider text not null check (provider in ('anilist','myanimelist'))`, `medium text not null check (medium in ('anime','manga'))`, `external_id text not null`, `media_id integer not null check (media_id > 0)`, `created_at timestamptz not null default now()`, `updated_at timestamptz not null default now()`.
  - Constraint: `unique (user_id, provider, medium, external_id)`.
  - Indexes: `(user_id, updated_at desc)` for bounded inspection.
  - RLS: enabled; policy restricts `SELECT/INSERT/UPDATE/DELETE` to `user_id = (select auth.uid())`.
  - Grants: `SELECT, INSERT, UPDATE, DELETE` to `authenticated` (revoked from `anon`); `ALL` to `service_role`.
- **`_import_v2_norm_title(text)` helper (`IMMUTABLE`):**
  - Normalizes case (`lower`), strips punctuation/whitespace, compares normalized `title_english`, `title_romaji`, `title_native` against client-supplied `title`, `title_romaji`, `title_native`.
- **`prepare_import_chunk_v2` (SECURITY DEFINER, `search_path = public, extensions`):**
  - Preserves W4 `_import_item_adult_guard_v1` compatibility and adult exclusion (`is_adult` / adult format filters consistent with `20261118100000_search_hidden_adult_v1.sql`).
  - Match resolution priority:
    1. `public.user_import_match_overrides` for acting user
    2. `public.provider_entry_refs`
    3. Unique external ID in `public.anime` (matching `anilist_id` / `mal_id`) or `public.manga` (`anilist_id` / `mal_id`)
    4. Normalized `(title / title_romaji / title_native)` + `release_year` (`anime`: `coalesce(season_year, start_date_year)`; `manga`: `start_date_year`) when strictly unambiguous (exactly 1 non-adult candidate matches). Ambiguous (>=2) candidates remain `unmatched` for explicit user review.
- **Manual match saving:** When the user resolves an unmatched item (`match_import_item_v2` or dedicated RPC `save_import_match_override_v1` / inside existing match RPC), upsert `(user_id, provider, medium, external_id) -> media_id` into `public.user_import_match_overrides` without touching shared `provider_entry_refs` (`97_import_review_recovery_v2.sql` invariant preserved).
- **`apply_import_chunk_v2` (`tags` approval):**
  - Accepts `'tags'` alongside existing field keys (`'status'`, `'progress'`, `'score'`, `'notes'`, `'privacy'`, `'volumes_progress'`, `'repeat_count'`, `'dates'`, `'custom_lists'`, `'source_options'`).
  - Merges source `tags` additively into `public.library_tags` using existing normalization rules (NFC trim, 1..24 chars, case-insensitive `tag_key`, max 10 tags per `(user_id, medium, media_id)`), never deleting existing user tags.

### 3.2 `20261201120000_branding_profile_clubs_v1.sql` (Wave 2)
- `update_my_profile_v1(p_display_name text)`: validates length/characters (`1..40` trimmed non-empty), updates `public.profiles` for `auth.uid()`, returns updated profile payload.
- Club crest columns (`crest_emblem text`, `crest_tint text` or JSON preset validation) + owner/admin `update_club_settings_v1(...)`, role management, and RLS policies enforcing owner/admin boundaries.

### 3.3 `20261201130000_club_push_tokens_and_prefs_v1.sql` (Wave 5)
- `public.user_push_tokens`: `id`, `user_id uuid not null references auth.users(id) on delete cascade`, `device_token text not null`, `environment text not null check (environment in ('sandbox','production'))`, `platform text not null default 'ios'`, timestamps, `unique (user_id, device_token)`. Strict owner RLS + RPC `register_push_token_v1` / `unregister_push_token_v1`.
- Club push opt-in column(s) per membership/user preference + `50_account_deletion_fk_and_rpc.sql` CASCADE list updates for every wave's user-scoped FK.

---

## 4. Edge Function Contracts

### 4.1 `supabase/functions/concierge-import-anilist` (Wave 1)
- **Request:** `{ username, types?, statuses?, page?, perPage?, stream?, dryRun? }`
- **Item Shape (`LibraryImportItem`):**
  - Existing fields preserved + `title: string | null`, `title_romaji: string | null`, `title_native: string | null`, `release_year: number | null`, `media_format: string | null`, `tags: string[] | null` (when applicable).
- **Paging & Options:** Request `User { mediaListOptions { ... } }` only when `page === 1` and cache/reuse `userOptions` across subsequent pages; use `MEDIA_ID` sort when `stream === true` for deterministic chunk cursoring.
- **Error Mapping (`AniListUpstreamError`):**
  - HTTP `404` or GraphQL `"User not found"` -> `{ success: false, code: "not_found", error: ... }` (`404`)
  - GraphQL private user error or HTTP `403` -> `{ success: false, code: "private_user", error: ... }` (`403`)
  - HTTP `429` -> retry bounded attempts (using `Retry-After` capped wait via injectable `sleep`), on exhaustion -> `{ success: false, code: "rate_limited", error: ... }` (`429`)
  - HTTP `5xx` / malformed upstream -> `{ success: false, code: "upstream", error: ... }` (`502` or existing contract — verified with `run_test.ts`)
- **Stream Metadata:** Include `fetchedPages` in streaming response JSON alongside existing cursor/progress fields.

### 4.2 `supabase/functions/club-push-dispatch` (Wave 5)
- Service-role / webhook-authenticated trigger dispatching APNs HTTP/2 notifications (`sandbox` / `production` host routing via JWT ES256 `.p8` secret) only to opted-in club members excluding the actor, pruning unregistered tokens (`410 Unregistered` / `BadDeviceToken`).

---

## 5. Verification & Execution Matrix

Every wave runs its focused gates before transitioning via `enter_plan_mode` (`[plan review]`):

| Gate | Command / Scope | Waves |
|---|---|---|
| Deno Edge Tests | `deno test --no-prompt supabase/functions/<fn>/run_test.ts` | Wave 1, Wave 5 |
| Local PostgreSQL 17 RLS | `bash scripts/db/run_local_db_tests.sh --only <suites>` (always check `50_account_deletion` after SQL waves) | Wave 1, Wave 2, Wave 5 |
| SwiftPM Library Tests | `swift test --package-path Packages/KuroModules` | Wave 1–6 |
| Static Architecture & UI Gates | `bash scripts/quality-gates/{check_architecture.sh,check_navigation.sh,check_branded_states.sh,check_docs_current_state.sh}` | Wave 1–6 |
| iOS Simulator Unit/Integration | `xcodebuild -project Kuro.xcodeproj -scheme Kuro -destination 'platform=iOS Simulator,id=B9BC0BAE-3BBA-49C9-9591-B24BC5612804' test -only-testing:...` | Wave 1–6 |
| Agent Policy Integrity | `python3 scripts/agents/policy.py --check` + `python3 -m unittest discover -s scripts/agents -p 'test_*.py'` | Wave 6 (and before close) |

---

## 6. External Portal & Deployment Checklist (Manual User Authorization Required)

These items cannot be completed solely inside local repository edits and require explicit user action / credentials:
1. **Apple Developer Portal:**
   - Enable App Group `group.com.Kuro.app` on both `com.Kuro.app` and `com.Kuro.app.widgets` provisioning profiles before TestFlight archive (note Build 36 stripped widgets temporarily because portal/profile registration lagged).
   - Enable **Push Notifications** capability + mint an **APNs Auth Key (`.p8`)** (`Key ID`, `Team ID`) for Supabase Edge secret `club-push-dispatch`.
   - Enable **Associated Domains** capability on App ID (`applinks:kuro.app`, `applinks:www.kuro.app`).
2. **MyAnimeList API Registration:**
   - Verify live callback `kuro://mal/callback` against registered public PKCE client `6b83875bb9f77761deeae158f5d3431a` on real device login.
3. **`kuro.app` Domain & Vercel Deployment:**
   - Deploy `web/` updates (`apple-app-site-association` JSON served with `application/json`, no redirect, plus EN/DE legal & fallback routes) and verify DNS HTTPS on `kuro.app` + `www.kuro.app`.
4. **Supabase Deployment (Prepared Migrations & Edge Functions):**
   - Explicitly inspect and approve `20261201110000`, `20261201120000`, `20261201130000` plus Edge Function deployments (`concierge-import-anilist`, `club-push-dispatch`) separately after local verification passes.
5. **App Store Connect Privacy Labels & Metadata:**
   - Review privacy declarations for optional Push device tokens and Spotlight local indexing (no off-device tracking added).
