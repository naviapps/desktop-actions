use std::collections::BTreeSet;

use desktop_actions::{
    ActionInput, ActionKind, ActionRequest, ActionResult, ENVELOPE_VERSION, ErrorCode, Method,
    Permission, PermissionHint, PermissionReason, Plan, Platform, Step,
};
use desktop_actions_macos::{ActionRun, AdvanceOutcome, Dispatch};
use window_management::{DisplayArea, DisplayTarget, Placement, PlacementRequest};

fn main() {
    let request = PlacementRequest {
        placement: Placement::Fill {},
        display: DisplayTarget::Main {},
        area: DisplayArea::Visible,
        inset: 12.5,
    };
    let action = ActionRequest::new(
        ActionKind::WindowPlacement,
        Some(ActionInput::WindowPlacement(request)),
    )
    .expect("the WindowManagement placement request is valid");

    assert_eq!(ENVELOPE_VERSION, 1);
    let saved = br#"{
        "version": 1,
        "action": {
            "kind": "action.window.placement",
            "input": {
                "placement": {"kind": "fill"},
                "screen": {"kind": "main"},
                "area": "visible",
                "inset": 12.5
            }
        }
    }"#;
    assert_eq!(
        ActionRequest::decode_envelope(saved).expect("decode a saved v1 placement"),
        action
    );
    let restored = ActionRequest::decode_envelope(&action.encode_envelope())
        .expect("roundtrip the v1 placement");
    assert_eq!(restored, action);

    let step = Step {
        method: Method::WindowPlacement { request },
        is_fallback: false,
    };
    let macos = Plan::for_action(&restored, Platform::Macos);
    assert_eq!(macos.steps.as_slice(), std::slice::from_ref(&step));
    assert!(macos.metadata.is_executable);
    assert_eq!(
        macos.metadata.permissions.primary,
        BTreeSet::from([Permission::Accessibility])
    );
    assert!(macos.metadata.permissions.fallback.is_empty());
    assert_eq!(
        macos.metadata.hints,
        [PermissionHint {
            permission: Permission::Accessibility,
            reason: PermissionReason::AccessibilityWindowing,
        }]
    );

    let windows = Plan::for_action(&restored, Platform::Windows);
    assert_eq!(windows.steps.as_slice(), std::slice::from_ref(&step));
    assert!(windows.metadata.is_executable);
    assert!(windows.metadata.permissions.primary.is_empty());
    assert!(windows.metadata.permissions.fallback.is_empty());
    assert!(windows.metadata.hints.is_empty());

    let run = ActionRun::from_draft(
        br#"{"kind":"action.workspace.open-url","input":"invalid URL"}"#,
        Platform::Macos,
    );
    let rejected = run.advance(0, AdvanceOutcome::Begin).unwrap().unwrap();
    assert_eq!(rejected.dispatch, Dispatch::Host);
    assert_eq!(rejected.prerequisites, [None; 3]);
    assert!(
        run.advance(rejected.id, AdvanceOutcome::Commit)
            .unwrap()
            .is_none()
    );
    let report = run.report().unwrap();
    assert!(matches!(
        report.outcome.final_result(),
        ActionResult::Failure { error } if error.spec().code == ErrorCode::InvalidInput
    ));

    #[cfg(target_os = "macos")]
    check_guarded_editing_dispatch();

    println!(
        "Standalone Rust Git DesktopActions consumer passed planning and typed run reporting."
    );
}

#[cfg(target_os = "macos")]
fn check_guarded_editing_dispatch() {
    use desktop_actions::MacosPrerequisite;
    use desktop_actions_macos::DispatchError;
    use std::cell::Cell;

    let run = ActionRun::from_draft(br#"{"kind":"action.editing.copy"}"#, Platform::Macos);
    let step = run.advance(0, AdvanceOutcome::Begin).unwrap().unwrap();
    assert_eq!(step.dispatch, Dispatch::Editing);
    assert_eq!(
        step.prerequisites,
        [Some(MacosPrerequisite::SyntheticKeyEvents), None, None]
    );
    assert_eq!(
        run.perform_step(step.id, None, |_, _| {}),
        Err(DispatchError::InvalidStep)
    );

    let checked = Cell::new(false);
    let cancel = || {
        checked.set(true);
        false
    };
    run.perform_step(step.id, Some(&cancel), |_, _| {}).unwrap();
    assert!(checked.get());
    assert!(
        run.advance(step.id, AdvanceOutcome::Commit)
            .unwrap()
            .is_none()
    );
    let report = run.report().unwrap();
    assert!(matches!(
        report.outcome.final_result(),
        ActionResult::Failure { error } if error.spec().code == ErrorCode::InternalError
    ));
}
