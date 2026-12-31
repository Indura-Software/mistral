//! Labels come from disks and firmware variables, so whoever wrote those chose
//! the text. It must not be able to imitate the menu's own messages.

/// Reduces a label to plain ASCII. An allowlist, because Unicode has too many
/// ways to reorder or hide text to name them all.
pub fn label(untrusted: &str) -> String {
    let plain: String = untrusted
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || " ()-_.".contains(c) { c } else { ' ' })
        .take(48)
        .collect();
    plain.trim().into()
}

#[test]
fn labels() {
    assert_eq!(label("Windows Boot Manager"), "Windows Boot Manager");
    assert_eq!(label("a<b>\u{202e}\n"), "a b");
    assert_eq!(label(&"x".repeat(500)).len(), 48);
}
