# SDK development

Keep shared values, validation, deterministic planning and state in Rust. Keep native resources and language scheduling in their adapters. Hosts own product policy, permission prompts, persistence and UI.

Use Git on main. Preserve published commits and pinned dependencies; keep unfinished edits in the working tree and publish coherent main units without PRs.

Swift consumers resolve released XCFrameworks through Package.swift. Use `make prepare-native` and `SDK_TOOLING_LOCAL_FRAMEWORKS=1` for source development. Keep generated frameworks untracked and maintain their provenance and runtime notices. Keep C ownership explicit and copy foreign views before invoking host callbacks. Test OS effects only in owned isolated fixtures and report actual runtime coverage separately from compilation.

Rust source checks use the pinned Rust toolchain directly. Binding and distribution checks use pinned public SDK Tooling and SDK-owned fixtures. Strict Swift tests use source-built frameworks. Keep the published Swift versions of DesktopApplications and WindowManagement aligned with the commits in Cargo.lock. Run native desktop acceptance on an owned worker.

Use English documentation/comments. Use GitHub-hosted CI without private dependency credentials. Human QA/data and existing VM/security/sharing settings are protected. Read README.md and its linked Swift guides before changing a public contract. Contributor commands and validation live in README.md#development-and-validation.
