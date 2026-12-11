// The production Supabase project URL (R-328).
//
// Kept in its own file, with no imports at all, so every layer that
// needs the URL — the service, the share links, the settings
// diagnostics and the connectivity probe in sync/online_check.dart —
// can reference it without pulling the Supabase client or any other
// dependency into that layer. The value is the public project
// endpoint; the anon key never lives in code (it comes from
// --dart-define, see supabase_service.dart).
library;

/// The production Supabase project endpoint.
const String paradiseSupabaseUrl = 'https://rswkfachflzbpzzhhesg.supabase.co';
