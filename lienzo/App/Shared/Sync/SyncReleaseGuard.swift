#if !DEBUG
/// Compile-time guard: the e2e hooks (SyncE2EHooks.swift) exist only in Debug. If they ever compiled into Release,
/// this second declaration would fail the Release build with «invalid redeclaration».
enum SyncE2EHooks {}
#endif
