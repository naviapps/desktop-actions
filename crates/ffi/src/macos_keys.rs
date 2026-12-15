use std::ffi::c_void;

#[cfg(target_os = "macos")]
mod layout;

/// The key is a macOS virtual key code. Modifiers are the portable plan bits.
pub const DESKTOP_ACTIONS_MACOS_KEY_PHYSICAL: u32 = 0;
/// The key is a lowercase ASCII letter. The only optional modifier is Shift.
pub const DESKTOP_ACTIONS_MACOS_KEY_EDITING: u32 = 1;
/// The key is a macOS system key code. Modifiers must be zero.
pub const DESKTOP_ACTIONS_MACOS_KEY_SYSTEM: u32 = 2;

/// A synchronous, same-thread cancellation check. Return 1 to proceed.
/// The callback must not enter the key posting function.
pub type DesktopActionsKeyPairCheck = Option<unsafe extern "C" fn(context: *const c_void) -> u8>;

/// Post a prepared macOS key pair under the shared posting lock. Returns 1 if
/// sent, 2 if an editing layout is unavailable, ambiguous, or changed, or 0 on
/// cancellation, invalid input or failed posting. Editing requires the main
/// thread. Rust resolves and rechecks the layout for an editing key, and restores
/// the prior HID modifier flags on keyboard release.
///
/// # Safety
/// A non-null callback must accept context for this call. No callback or context
/// is retained. The caller owns permission and focus checks. A null check or
/// another platform returns 0 without posting.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_post_key_pair(
    kind: u32,
    key: u16,
    modifiers: u16,
    context: *const c_void,
    check: DesktopActionsKeyPairCheck,
) -> u8 {
    #[cfg(target_os = "macos")]
    if let Some(check) = check {
        use desktop_actions::ModifierFlags;

        let check = || unsafe { check(context) == 1 };
        return match kind {
            DESKTOP_ACTIONS_MACOS_KEY_PHYSICAL => {
                u8::from(native::post_keyboard(key, modifiers, check))
            }
            DESKTOP_ACTIONS_MACOS_KEY_EDITING if modifiers & !ModifierFlags::SHIFT == 0 => {
                let Some(letter) = u8::try_from(key).ok().filter(u8::is_ascii_lowercase) else {
                    return 0;
                };
                native::post_editing_shortcut(letter, modifiers != 0, check)
            }
            DESKTOP_ACTIONS_MACOS_KEY_SYSTEM if modifiers == 0 => {
                u8::from(native::post_system(key, check))
            }
            _ => 0,
        };
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (kind, key, modifiers, context, check);
    0
}

#[cfg(target_os = "macos")]
mod native {
    use super::layout::KeyboardLayout;
    use desktop_actions::ModifierFlags;
    use objc2::{MainThreadMarker, rc::Retained, rc::autoreleasepool};
    use objc2_app_kit::{NSEvent, NSEventModifierFlags, NSEventType};
    use objc2_core_graphics::{
        CGEvent, CGEventFlags, CGEventSource, CGEventSourceStateID, CGEventTapLocation,
    };
    use std::sync::Mutex;

    static POSTING: Mutex<()> = Mutex::new(());
    const MODIFIER_FLAGS: CGEventFlags = CGEventFlags::MaskAlphaShift
        .union(CGEventFlags::MaskShift)
        .union(CGEventFlags::MaskControl)
        .union(CGEventFlags::MaskAlternate)
        .union(CGEventFlags::MaskCommand)
        .union(CGEventFlags::MaskHelp)
        .union(CGEventFlags::MaskSecondaryFn);
    const LAYOUT_UNAVAILABLE: u8 = 2;

    fn hid_modifier_flags() -> CGEventFlags {
        CGEventSource::flags_state(CGEventSourceStateID::HIDSystemState) & MODIFIER_FLAGS
    }

    fn keyboard_flags(modifiers: u16) -> CGEventFlags {
        let mut flags = CGEventFlags::empty();
        for (bit, flag) in [
            (ModifierFlags::META, CGEventFlags::MaskCommand),
            (ModifierFlags::SHIFT, CGEventFlags::MaskShift),
            (ModifierFlags::ALT, CGEventFlags::MaskAlternate),
            (ModifierFlags::CONTROL, CGEventFlags::MaskControl),
            (ModifierFlags::FUNCTION, CGEventFlags::MaskSecondaryFn),
        ] {
            if modifiers & bit != 0 {
                flags.insert(flag);
            }
        }
        flags
    }

    pub(super) fn post_keyboard(
        virtual_key: u16,
        modifiers: u16,
        mut check: impl FnMut() -> bool,
    ) -> bool {
        keyboard_pair(
            virtual_key,
            keyboard_flags(modifiers),
            hid_modifier_flags,
            |_| check(),
            post_to_hid,
        )
    }

    pub(super) fn post_editing_shortcut(
        letter: u8,
        shift: bool,
        mut check: impl FnMut() -> bool,
    ) -> u8 {
        let Some(main) = MainThreadMarker::new() else {
            return 0;
        };
        if !check() {
            return 0;
        }
        let Some(layout) = KeyboardLayout::capture(main) else {
            return LAYOUT_UNAVAILABLE;
        };
        let Some(key) = layout.resolve(letter, shift) else {
            return LAYOUT_UNAVAILABLE;
        };
        editing_pair(
            key,
            shift,
            check,
            || layout.is_current(main, key, letter, shift),
            post_to_hid,
        )
    }

    fn editing_pair(
        key: u16,
        shift: bool,
        mut check: impl FnMut() -> bool,
        is_current: impl Fn() -> bool,
        post: impl FnMut(&CGEvent),
    ) -> u8 {
        let modifiers = ModifierFlags::META | if shift { ModifierFlags::SHIFT } else { 0 };
        let mut stale = false;
        let sent = keyboard_pair(
            key,
            keyboard_flags(modifiers),
            hid_modifier_flags,
            |verify_layout| {
                if !check() {
                    return false;
                }
                if verify_layout {
                    stale = !is_current();
                }
                !stale
            },
            post,
        );
        if stale {
            LAYOUT_UNAVAILABLE
        } else {
            u8::from(sent)
        }
    }

    pub(super) fn post_system(code: u16, mut check: impl FnMut() -> bool) -> bool {
        autoreleasepool(|_| {
            post_pair(
                |down| system_event(code, down),
                |_| {},
                |_| check(),
                |event| post_to_hid(event),
            )
        })
    }

    fn keyboard_pair(
        virtual_key: u16,
        flags: CGEventFlags,
        current_flags: impl FnOnce() -> CGEventFlags,
        check: impl FnMut(bool) -> bool,
        mut post: impl FnMut(&CGEvent),
    ) -> bool {
        post_pair(
            |down| {
                let event = CGEvent::new_keyboard_event(None, virtual_key, down)?;
                CGEvent::set_flags(
                    Some(&event),
                    if down { flags } else { CGEventFlags::empty() },
                );
                Some(event)
            },
            |up| CGEvent::set_flags(Some(up), current_flags()),
            check,
            |event| post(event),
        )
    }

    fn system_event(code: u16, down: bool) -> Option<Retained<CGEvent>> {
        // NX_SUBTYPE_AUX_CONTROL_BUTTONS with NX_KEYDOWN / NX_KEYUP state.
        let state = (if down { 10 } else { 11 }) << 8;
        NSEvent::otherEventWithType_location_modifierFlags_timestamp_windowNumber_context_subtype_data1_data2(
            NSEventType::SystemDefined,
            Default::default(),
            NSEventModifierFlags(state),
            0.0,
            0,
            None,
            8,
            ((usize::from(code) << 16) | state) as isize,
            -1,
        )?
        .CGEvent()
    }

    fn post_to_hid(event: &CGEvent) {
        CGEvent::post(CGEventTapLocation::HIDEventTap, Some(event));
    }

    fn post_pair<Event>(
        mut make_event: impl FnMut(bool) -> Option<Event>,
        prepare_release: impl FnOnce(&Event),
        mut check: impl FnMut(bool) -> bool,
        mut post: impl FnMut(&Event),
    ) -> bool {
        let Some(down) = make_event(true) else {
            return false;
        };
        let Some(up) = make_event(false) else {
            return false;
        };
        let Ok(_pair) = POSTING.lock() else {
            return false;
        };
        if !check(true) {
            return false;
        }
        // Quartz may reflect our synthetic flags after the down event. Sample
        // the prior flags under the lock and then give cancellation a last check.
        prepare_release(&up);
        if !check(false) {
            return false;
        }
        post(&down);
        post(&up);
        true
    }

    #[cfg(test)]
    mod tests;
}
