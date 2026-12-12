use crate::{ActionInput, ActionKind, ActionRequest, ModifierFlags, SystemKey, macos_key_code};
use serde::{Deserialize, Serialize};
use std::borrow::Cow;
use std::collections::BTreeSet;
use window_management::{MoveRequest, PlacementRequest};

/// Target adapter. Native key codes in a plan belong only to this platform.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Platform {
    Macos,
    Windows,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Permission {
    Accessibility,
    Automation,
    ScreenRecording,
}
/// Deterministic native instructions. Construction and inspection have no OS effects.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "kebab-case",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum Method {
    KeyEvent {
        key_code: u16,
        modifiers: u16,
    },
    SystemKey {
        code: u16,
    },
    KeyboardShortcut {
        value: String,
    },
    AppleScript {
        source: String,
        launches_system_events: bool,
        uses_accessibility: bool,
    },
    OpenUrl {
        value: String,
    },
    OpenFolder {
        value: String,
    },
    LaunchApplication {
        value: String,
    },
    RunShortcut {
        value: String,
    },
    HideFrontmostApplication {},
    TerminateFrontmostApplication {},
    LockSession {},
    ToggleDesktop {},
    ScreenCapture {
        arguments: Vec<String>,
    },
    WindowPlacement {
        request: PlacementRequest,
    },
    WindowMove {
        request: MoveRequest,
    },
    WindowMinimize {},
    WindowClose {},
    WindowToggleFullScreen {},
    InvalidInput {
        message: String,
    },
}
impl Method {
    pub fn permissions(&self, platform: Platform) -> BTreeSet<Permission> {
        self.permission_hints(platform)
            .iter()
            .map(|hint| hint.permission)
            .collect()
    }
    pub(crate) fn permission_hints(&self, platform: Platform) -> &'static [PermissionHint] {
        const ACCESSIBILITY: PermissionHint = PermissionHint {
            permission: Permission::Accessibility,
            reason: PermissionReason::Accessibility,
        };
        const AUTOMATION: PermissionHint = PermissionHint {
            permission: Permission::Automation,
            reason: PermissionReason::AutomationAppleEvents,
        };
        if platform == Platform::Windows {
            return &[];
        }
        match self {
            Self::KeyEvent { .. } | Self::SystemKey { .. } | Self::KeyboardShortcut { .. } => {
                &[PermissionHint {
                    reason: PermissionReason::AccessibilityKeyEvent,
                    ..ACCESSIBILITY
                }]
            }
            Self::WindowPlacement { .. }
            | Self::WindowMove { .. }
            | Self::WindowMinimize {}
            | Self::WindowClose {}
            | Self::WindowToggleFullScreen {} => &[PermissionHint {
                reason: PermissionReason::AccessibilityWindowing,
                ..ACCESSIBILITY
            }],
            Self::AppleScript {
                uses_accessibility: true,
                ..
            } => &[ACCESSIBILITY, AUTOMATION],
            Self::AppleScript { .. } => &[AUTOMATION],
            Self::ScreenCapture { .. } => &[PermissionHint {
                permission: Permission::ScreenRecording,
                reason: PermissionReason::ScreenRecordingCapture,
            }],
            _ => &[],
        }
    }
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Step {
    pub method: Method,
    #[serde(default)]
    pub is_fallback: bool,
}
impl Step {
    fn primary(method: Method) -> Self {
        Self {
            method,
            is_fallback: false,
        }
    }
    fn fallback(method: Method) -> Self {
        Self {
            method,
            is_fallback: true,
        }
    }
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PermissionSet {
    pub primary: BTreeSet<Permission>,
    pub fallback: BTreeSet<Permission>,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PermissionReason {
    Accessibility,
    AccessibilityKeyEvent,
    AccessibilityWindowing,
    AutomationAppleEvents,
    ScreenRecordingCapture,
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PermissionHint {
    pub permission: Permission,
    pub reason: PermissionReason,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PlanMetadata {
    pub is_executable: bool,
    pub permissions: PermissionSet,
    pub hints: Vec<PermissionHint>,
}
impl PlanMetadata {
    fn for_steps(steps: &[Step], platform: Platform) -> Self {
        let mut result = Self {
            is_executable: !steps.is_empty()
                && steps
                    .iter()
                    .all(|step| !matches!(step.method, Method::InvalidInput { .. })),
            ..Self::default()
        };
        for step in steps {
            let PermissionSet { primary, fallback } = &mut result.permissions;
            let (current, other) = if step.is_fallback {
                (fallback, primary)
            } else {
                (primary, fallback)
            };
            for hint in step.method.permission_hints(platform) {
                if current.insert(hint.permission) && !other.contains(&hint.permission) {
                    result.hints.push(hint.clone());
                }
            }
        }
        result
    }
}
/// A complete ordered plan. Empty steps mean this platform has no implementation
/// for the requested action; callers must report unsupported rather than success.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Plan {
    pub platform: Platform,
    pub steps: Vec<Step>,
    #[serde(flatten)]
    pub metadata: PlanMetadata,
}
impl Plan {
    pub fn for_action(action: &ActionRequest, platform: Platform) -> Self {
        let (steps, _) = Self::action_steps(action, platform);
        Self::with_metadata(steps, platform)
    }

    pub(crate) fn action_steps(
        action: &ActionRequest,
        platform: Platform,
    ) -> (Vec<Step>, Option<u8>) {
        let steps = match instruction(action, platform) {
            None => Vec::new(),
            Some(Instruction::Deferred(steps)) => Self::normalize_steps(steps(), platform),
            Some(Instruction::Native(method)) => vec![Step::primary(method)],
            Some(Instruction::MacosEditing(chord)) => {
                let step = Step::primary(key(chord.key_code, chord.modifiers));
                return (vec![step], Some(chord.letter));
            }
            Some(Instruction::Text(kind, value)) => match kind.normalized(value, platform) {
                Ok(value) => vec![Step::primary(kind.method(value.into_owned()))],
                Err(ActionRejection::Invalid(message)) => vec![Step::primary(invalid(message))],
                Err(ActionRejection::Unsupported) => Vec::new(),
            },
        };
        (steps, None)
    }

    /// Check the target and the request's executable inputs without building its instructions.
    pub fn is_action_executable(action: &ActionRequest, platform: Platform) -> bool {
        check_action(action, platform).is_ok()
    }
    /// Preview a kind's instructions and permissions using its catalog sample.
    /// The result describes the sample and does not validate any caller input.
    pub fn for_kind(kind: ActionKind, platform: Platform) -> Self {
        Self::for_action(&kind.sample_request(), platform)
    }
    /// Normalize executable values without changing the host's saved action input.
    pub fn from_steps(steps: Vec<Step>, platform: Platform) -> Self {
        Self::with_metadata(Self::normalize_steps(steps, platform), platform)
    }
    pub(crate) fn normalize_steps(mut steps: Vec<Step>, platform: Platform) -> Vec<Step> {
        for step in &mut steps {
            let (kind, value) = match &mut step.method {
                Method::KeyboardShortcut { value } => (TextMethod::KeyboardShortcut, value),
                Method::OpenUrl { value } => (TextMethod::OpenUrl, value),
                Method::OpenFolder { value } => (TextMethod::OpenFolder, value),
                Method::LaunchApplication { value } => (TextMethod::LaunchApplication, value),
                Method::RunShortcut { value } => (TextMethod::RunShortcut, value),
                _ => continue,
            };
            match kind.normalized(value, platform) {
                Ok(Cow::Borrowed(trimmed)) => {
                    if trimmed.len() != value.len() {
                        *value = trimmed.to_owned();
                    }
                }
                Ok(Cow::Owned(normalized)) => *value = normalized,
                Err(ActionRejection::Invalid(message)) => step.method = invalid(message),
                // A Windows Function chord rejects the whole custom plan, including earlier effects.
                Err(ActionRejection::Unsupported) => return Vec::new(),
            }
        }
        steps
    }

    fn with_metadata(steps: Vec<Step>, platform: Platform) -> Self {
        let metadata = PlanMetadata::for_steps(&steps, platform);
        Self {
            platform,
            steps,
            metadata,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum ActionRejection {
    Unsupported,
    Invalid(&'static str),
}

pub(crate) fn check_action(
    action: &ActionRequest,
    platform: Platform,
) -> Result<(), ActionRejection> {
    match instruction(action, platform) {
        None => Err(ActionRejection::Unsupported),
        Some(Instruction::Text(kind, value)) => kind.normalized(value, platform).map(|_| ()),
        Some(_) => Ok(()),
    }
}

#[derive(Clone, Copy)]
enum TextMethod {
    KeyboardShortcut,
    OpenUrl,
    OpenFolder,
    LaunchApplication,
    RunShortcut,
}

impl TextMethod {
    fn normalized(self, value: &str, platform: Platform) -> Result<Cow<'_, str>, ActionRejection> {
        use ActionRejection::{Invalid, Unsupported};
        match self {
            Self::KeyboardShortcut => match crate::parse_shortcut(value) {
                Some(stroke)
                    if platform == Platform::Windows
                        && stroke.modifiers & ModifierFlags::FUNCTION != 0 =>
                {
                    Err(Unsupported)
                }
                Some(stroke)
                    if platform == Platform::Windows || macos_key_code(stroke.usage).is_some() =>
                {
                    Ok(Cow::Borrowed(value))
                }
                _ => Err(Invalid("Invalid keyboard shortcut for the target platform")),
            },
            Self::OpenUrl => executable_url(value)
                .map(|url| Cow::Owned(url.into()))
                .ok_or(Invalid("Invalid absolute URL")),
            _ => {
                let value = value.trim();
                if value.is_empty() || value.contains('\0') {
                    Err(Invalid("Invalid workspace or shortcut input"))
                } else {
                    Ok(Cow::Borrowed(value))
                }
            }
        }
    }

    fn method(self, value: String) -> Method {
        match self {
            Self::KeyboardShortcut => Method::KeyboardShortcut { value },
            Self::OpenUrl => Method::OpenUrl { value },
            Self::OpenFolder => Method::OpenFolder { value },
            Self::LaunchApplication => Method::LaunchApplication { value },
            Self::RunShortcut => Method::RunShortcut { value },
        }
    }
}

fn invalid(message: &'static str) -> Method {
    Method::InvalidInput {
        message: message.into(),
    }
}

fn key(code: u16, modifiers: u16) -> Method {
    Method::KeyEvent {
        key_code: code,
        modifiers,
    }
}

fn editing_letter(kind: ActionKind) -> Option<u8> {
    Some(match kind {
        ActionKind::Copy => b'c',
        ActionKind::Paste => b'v',
        ActionKind::Cut => b'x',
        ActionKind::Undo | ActionKind::Redo => b'z',
        ActionKind::SelectAll => b'a',
        ActionKind::FindInApp => b'f',
        _ => return None,
    })
}

/// Logical keyboard target and canonical ANSI stroke for a dedicated macOS
/// editing action. The adapter still resolves the current keyboard layout.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MacosEditingChord {
    pub letter: u8,
    pub key_code: u16,
    pub modifiers: u16,
}

impl MacosEditingChord {
    pub fn for_kind(kind: ActionKind) -> Option<Self> {
        let letter = editing_letter(kind)?;
        Some(Self {
            letter,
            key_code: macos_key_code(u16::from(letter - b'a') + 4)?,
            modifiers: ModifierFlags::META
                | if kind == ActionKind::Redo {
                    ModifierFlags::SHIFT
                } else {
                    0
                },
        })
    }
}

fn script(source: impl Into<String>, uses_accessibility: bool) -> Method {
    Method::AppleScript {
        source: source.into(),
        launches_system_events: true,
        uses_accessibility,
    }
}
fn pair(source: String, fallback: Method) -> Vec<Step> {
    vec![
        Step::primary(script(source, true)),
        Step::fallback(fallback),
    ]
}

enum Instruction<'a> {
    Native(Method),
    MacosEditing(MacosEditingChord),
    Text(TextMethod, &'a str),
    Deferred(fn() -> Vec<Step>),
}

fn instruction(action: &ActionRequest, platform: Platform) -> Option<Instruction<'_>> {
    let kind = action.kind();
    let one = |method| Some(Instruction::Native(method));
    let deferred = |build| Some(Instruction::Deferred(build));
    let mac = platform == Platform::Macos;
    if let Some(control) = SystemKey::for_action(kind) {
        let code = if mac {
            Some(control.macos_code())
        } else {
            control.windows_virtual_key()
        };
        return code.and_then(|code| one(Method::SystemKey { code }));
    }
    if mac {
        if let Some(chord) = MacosEditingChord::for_kind(kind) {
            return Some(Instruction::MacosEditing(chord));
        }
    } else if let Some(letter) = editing_letter(kind) {
        let virtual_key = if kind == ActionKind::Redo {
            b'Y'
        } else {
            letter.to_ascii_uppercase()
        };
        return one(key(u16::from(virtual_key), ModifierFlags::CONTROL));
    }
    if let Some(input) = action.input() {
        return match input {
            ActionInput::WindowPlacement(request) => {
                one(Method::WindowPlacement { request: *request })
            }
            ActionInput::WindowMove(request) => one(Method::WindowMove { request: *request }),
            ActionInput::String(value) => {
                let kind = match kind {
                    ActionKind::KeyboardShortcut => TextMethod::KeyboardShortcut,
                    ActionKind::OpenURL => TextMethod::OpenUrl,
                    ActionKind::OpenFolder => TextMethod::OpenFolder,
                    ActionKind::LaunchApplication => TextMethod::LaunchApplication,
                    ActionKind::RunShortcut if mac => TextMethod::RunShortcut,
                    _ => return None,
                };
                Some(Instruction::Text(kind, value))
            }
        };
    }
    if kind == ActionKind::QuitFrontmostApplication {
        return if mac {
            one(Method::TerminateFrontmostApplication {})
        } else {
            None
        };
    }
    if kind == ActionKind::CloseForegroundWindow {
        return one(Method::WindowClose {});
    }
    if kind == ActionKind::MinimizeFocusedWindow {
        return one(Method::WindowMinimize {});
    }
    if !mac {
        return match kind {
            ActionKind::ShowWindowOverview => one(key(0x09, 1)),
            ActionKind::ShowDesktop => one(Method::ToggleDesktop {}),
            ActionKind::SwitchToNextVirtualDesktop => one(key(0x27, 9)),
            ActionKind::SwitchToPreviousVirtualDesktop => one(key(0x25, 9)),
            ActionKind::ShowNotificationCenter => one(key(0x4e, 1)),
            ActionKind::CaptureScreenFull => one(key(0x2c, 1)),
            ActionKind::CaptureScreenSelection => one(key(0x53, 3)),
            ActionKind::LockScreen => one(Method::LockSession {}),
            _ => None,
        };
    }
    match kind {
        ActionKind::ToggleFocusedWindowFullScreen => one(Method::WindowToggleFullScreen {}),
        ActionKind::HideFrontmostApplication => one(Method::HideFrontmostApplication {}),
        ActionKind::ShowWindowOverview => deferred(|| {
            vec![
                Step::primary(Method::LaunchApplication {
                    value: "com.apple.exposelauncher".into(),
                }),
                Step::fallback(key(126, 8)),
            ]
        }),
        ActionKind::ShowDesktop => deferred(|| {
            pair(
                "tell application \"System Events\" to key code 103".into(),
                key(103, 16),
            )
        }),
        ActionKind::LockScreen => deferred(|| {
            pair("tell application \"System Events\" to keystroke \"q\" using {control down, command down}".into(),key(12, 9))
        }),
        ActionKind::SwitchToNextVirtualDesktop => deferred(|| {
            pair(
                "tell application \"System Events\" to key code 124 using control down".into(),
                key(124, 8),
            )
        }),
        ActionKind::SwitchToPreviousVirtualDesktop => deferred(|| {
            pair(
                "tell application \"System Events\" to key code 123 using control down".into(),
                key(123, 8),
            )
        }),
        ActionKind::MissionControlAppExpose => deferred(|| {
            pair(
                "tell application \"System Events\" to key code 125 using control down".into(),
                key(125, 8),
            )
        }),
        ActionKind::SleepSystem => deferred(|| {
            vec![Step::primary(script(
                "tell application \"System Events\" to sleep",
                false,
            ))]
        }),
        ActionKind::ToggleAppearance => deferred(|| {
            vec![Step::primary(script(
                "tell application \"System Events\"\n    tell appearance preferences\n        set dark mode to not dark mode\n    end tell\nend tell",
                false,
            ))]
        }),
        // An ordinary F8 key event can trigger an unrelated shortcut in the frontmost app.
        ActionKind::ShowNotificationCenter => deferred(|| {
            vec![Step::primary(script(
                "tell application \"System Events\"\n    try\n        click menu bar item 1 of menu bar 1 of application process \"NotificationCenter\"\n    on error\n        try\n            click menu bar item 1 of menu bar 1 of application process \"ControlCenter\"\n        on error\n            key code 160\n        end try\n    end try\nend tell",
                true,
            ))]
        }),
        ActionKind::CaptureScreenFull => deferred(|| {
            vec![Step::primary(Method::ScreenCapture {
                arguments: vec!["-p".into(), "-x".into()],
            })]
        }),
        ActionKind::CaptureScreenSelection => deferred(|| {
            vec![Step::primary(Method::ScreenCapture {
                arguments: vec!["-p".into(), "-i".into()],
            })]
        }),
        ActionKind::CaptureScreenWindow => deferred(|| {
            vec![Step::primary(Method::ScreenCapture {
                arguments: vec!["-p".into(), "-i".into(), "-W".into()],
            })]
        }),
        _ => None,
    }
}

fn executable_url(value: &str) -> Option<url::Url> {
    let value = value.trim();
    if value.chars().any(char::is_control) {
        return None;
    }
    let parsed = url::Url::parse(value).ok()?;
    if matches!(parsed.scheme(), "http" | "https") {
        // Reject repaired hostless/backslash HTTP forms before OS-specific URL bridges.
        let authority = value.split_once(':')?.1.strip_prefix("//")?;
        if authority.is_empty()
            || authority.starts_with('/')
            || value.contains('\\')
            || !parsed.has_host()
        {
            return None;
        }
    }
    Some(parsed)
}
