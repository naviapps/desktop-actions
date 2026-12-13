use std::ffi::c_void;

#[cfg(target_os = "macos")]
mod layout;

/// A synchronous, same-thread check after both events are ready and the posting
/// lock is held. When recheck_layout is 1, check cancellation and any selected
/// keyboard layout. When it is 0, only check cancellation. Return 1 to proceed.
/// The callback must not enter either posting function.
pub type DesktopActionsKeyPairCheck =
    Option<unsafe extern "C" fn(context: *const c_void, recheck_layout: u8) -> u8>;

/// Post a macOS keyboard down/up pair, restoring the current HID modifier flags
/// on key up. Returns 1 if both events were sent, 0 otherwise.
///
/// # Safety
/// A non-null callback must accept context for this call. No callback or context
/// is retained. The caller owns permission checks. A null check or a platform
/// other than macOS returns 0 without posting.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_post_key_stroke(
    virtual_key: u16,
    flags: u64,
    context: *const c_void,
    check: DesktopActionsKeyPairCheck,
) -> u8 {
    #[cfg(target_os = "macos")]
    if let Some(check) = check {
        return u8::from(native::post_keyboard(
            virtual_key,
            flags,
            |recheck_layout| unsafe { check(context, u8::from(recheck_layout)) == 1 },
        ));
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (virtual_key, flags, context, check);
    0
}

/// Post a logical macOS Command shortcut for a lowercase ASCII letter, optionally
/// with Shift. Returns 1 if both events were sent, 2 if the current keyboard layout
/// is unavailable, ambiguous, or changed before posting, and 0 otherwise.
///
/// # Safety
/// The caller owns permission and focus checks. The callback must accept `context`
/// synchronously and must not enter another posting function. It only needs to check
/// cancellation (`recheck_layout` is always 0). Nothing is posted off the macOS main
/// thread, with a null callback, or when `shift` is outside 0 and 1.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_post_editing_shortcut(
    letter: u16,
    shift: u8,
    context: *const c_void,
    check: DesktopActionsKeyPairCheck,
) -> u8 {
    #[cfg(target_os = "macos")]
    if let (Some(check), Ok(letter), 0..=1) = (check, u8::try_from(letter), shift)
        && letter.is_ascii_lowercase()
    {
        return native::post_editing_shortcut(letter, shift == 1, || unsafe {
            check(context, 0) == 1
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (letter, shift, context, check);
    0
}

/// Post a macOS consumer key down/up pair under the same lock as keyboard
/// events. Returns 1 if both events were sent, 0 otherwise.
///
/// # Safety
/// A non-null callback must accept context for this call. No callback or context
/// is retained. The caller owns permission checks. A null check or a platform
/// other than macOS returns 0 without posting.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_post_system_key(
    code: u16,
    context: *const c_void,
    check: DesktopActionsKeyPairCheck,
) -> u8 {
    #[cfg(target_os = "macos")]
    if let Some(check) = check {
        return u8::from(native::post_system(code, || unsafe {
            check(context, 0) == 1
        }));
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (code, context, check);
    0
}

#[cfg(target_os = "macos")]
mod native {
    use super::layout::KeyboardLayout;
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

    pub(super) fn post_keyboard(
        virtual_key: u16,
        flags: u64,
        check: impl FnMut(bool) -> bool,
    ) -> bool {
        keyboard_pair(
            virtual_key,
            CGEventFlags(flags),
            hid_modifier_flags,
            check,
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
        let flags = if shift {
            CGEventFlags::MaskCommand | CGEventFlags::MaskShift
        } else {
            CGEventFlags::MaskCommand
        };
        let mut stale = false;
        let sent = keyboard_pair(
            key,
            flags,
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
