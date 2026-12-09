# SARVEX INDIA

SARVEX INDIA is a multi-vendor marketplace web and Android (Capacitor) application built with React, TypeScript, Vite, Tailwind CSS, Capacitor, and Supabase SQL/Edge Function tooling.

> **Fail-Closed Write Freeze Notice:** Client and database marketplace write mutations remain **disabled by default** (`MARKETPLACE_WRITES_ENABLED = false` in `src/lib/marketplaceStore.ts` and `marketplace_writes_enabled = FALSE` in PostgreSQL runtime controls). Do not treat this repository as production-ready or live-transactional until staged database, authentication, storage, and payment verification succeed.

## Current Implementation & Verification Posture

### Implemented & Locally Verified (Static / Unit / Bundle Checks)
- **Web Storefront & Role Modules (`src/`):** Customer browsing, cart, COD checkout validation UI, order tracking, seller portal, admin dashboard, and strict Supabase client URL/key validation (`src/lib/supabaseConfigValidation.ts`).
- **Security Controls Preserved:** Server-side `is_sarvex_admin()` authorization (never trusting `account_role` claims or `service_role` as an admin identity), `sarvex_internal.order_rpc_context`, `security_invoker` views, Policy Harbor storage fail-closed helpers (`product-images`, `seller-kyc-documents`), Financial Option A (`total_amount`, `active_total_amount`, `cancelled_amount`), and client write freeze.
- **Local Verification Scripts:** TypeScript checking (`npm run lint`), client credential unit tests (`npm run test:security`), frontend store/AuthModal unit tests (`npm run test:frontend`), Vite bundle build (`npm run build`), shell syntax checks (`bash -n`), and static V4.1.2–V4.1.5 storage policy verification (`scripts/pg-ci/verify-v4_1_2-storage-static.sh`).

### Disabled / Externally Pending Verification
- **Live Marketplace Writes & Payments:** Intentionally locked (`MARKETPLACE_WRITES_ENABLED = false`). No live payment gateway or live marketplace transaction processing is verified.
- **PostgreSQL 15 / 16 / 17 Matrix (`.github/workflows/postgres-runtime.yml`):** Automated multi-version migration, tamper, concurrency, storage, and zero-admin bootstrap tests require GitHub-hosted PostgreSQL runners and remain **not yet executed** in CI.
- **Edge Function & Hosted Supabase:** `supabase/functions/bootstrap-first-admin/index.ts` requires Deno typechecking (`.github/workflows/security-remediation-v3.yml`) and live staged Supabase verification (`docs/SAFE_FIRST_ADMIN_DEPLOYMENT.md`, `docs/SECURITY-DEPLOYMENT-RUNBOOK.md`).
- **Android APK Build:** Debug APK packaging via Capacitor/Gradle (`.github/workflows/android-apk.yml`, `.github/workflows/launch-readiness.yml`) requires JDK 21 + Android SDK on GitHub Actions or local machine; no release signing or store distribution is configured.

## Prerequisites

- **Node.js** `22` and **npm** (locked via `package-lock.json`)
- **JDK 21** and **Android SDK** *(only required when compiling the Android Debug APK locally)*
- **PostgreSQL 15/16/17 (`psql`, `pg_isready`)** *(only required when running `scripts/pg-ci/run-postgres-tests.sh` against an isolated local test instance)*
- **Deno v2** *(only required for `deno check --no-lock supabase/functions/bootstrap-first-admin/index.ts`)*

## Installation & Local Development

1. Install locked dependencies:
   ```bash
   npm ci
   ```
2. *(Optional for connecting to your own non-production Supabase project)* Copy `.env.example` to `.env.local` and set public client values (`VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`). Never place a Supabase `service_role` key, `sb_secret_` key, or private secret in `.env*` files or frontend code.
3. Start the local Vite development server (port `3000`):
   ```bash
   npm run dev
   ```

## Available Scripts

- `npm run dev` — Start the Vite development server on port `3000`
- `npm run lint` — Run TypeScript type checking (`tsc --noEmit`)
- `npm run test:security` — Run Supabase client credential validation tests (`src/lib/supabaseConfigValidation.test.ts`)
- `npm run test:frontend` — Run frontend store, write-freeze, and `AuthModal` security tests (`src/lib/marketplaceStore.test.ts`)
- `npm run build` — Build the production web bundle into `dist/`
- `npm run preview` — Preview the built `dist/` bundle locally
- `npm run clean` — Remove build outputs (`dist/`)

## Android Debug APK Build (Capacitor)

Configured in `capacitor.config.ts` (`appId: com.sarvex.india`, `appName: SARVEX India`, `webDir: dist`). Both workflows produce **unsigned debug APKs only** (`app-debug.apk`).

### Option 1: GitHub Actions (`.github/workflows/android-apk.yml`)
1. Configure **required** non-secret public Repository Variables under **Settings → Secrets and variables → Actions → Variables**:
   - `VITE_SUPABASE_URL` (`https://<project-ref>.supabase.co`)
   - `VITE_SUPABASE_ANON_KEY` (public `sb_publishable_` or `anon` key only — never `service_role` or `sb_secret_`)
2. Trigger **Actions → Build SARVEX Android Debug APK → Run workflow** (or open a pull request to `main` touching web/Android files).
3. Download the `sarvex-india-debug-apk` artifact (`app-debug.apk`) once tests and Gradle build succeed.
   *(Note: `.github/workflows/launch-readiness.yml` builds an additional local-mode debug APK without `VITE_SUPABASE_*` variables to validate default offline-safe compilation.)*

### Option 2: Local Android Debug APK Build
1. Validate and build the web bundle, then sync Capacitor assets:
   ```bash
   npm run lint
   npm run test:security
   npm run test:frontend
   npm run build
   npx --no-install cap sync android
   ```
2. Compile the debug APK using Gradle (requires JDK 21 and Android SDK):
   ```bash
   cd android
   ./gradlew assembleDebug
   ```
3. Output path: `android/app/build/outputs/apk/debug/app-debug.apk`.

## Licensing

No open-source license has been selected or added to this repository yet (`LICENSE` pending owner decision). All rights remain reserved until an explicit license file is chosen and committed by the project owner.
