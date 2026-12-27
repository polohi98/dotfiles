use std::collections::HashMap;

const NUMBERS: [(&str, u16, u16); 2] = [("dpi", 200, 8000), ("auto_disengage", 8, 255)];
const CHOICES: [(&str, [(&str, &str); 2]); 2] = [
    ("scroll_resolution", [("low", "0b00"), ("high", "0b10")]),
    ("wheel_mode", [("free", "1"), ("ratchet", "2")]),
];
const ACTIONS: [&str; 6] = [
    "mode_shift",
    "gesture_click",
    "gesture_up",
    "gesture_down",
    "gesture_left",
    "gesture_right",
];

pub fn to_rust(text: &str) -> Result<String, String> {
    let mut entries = HashMap::new();
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or_default().trim();
        if line.is_empty() {
            continue;
        }
        let (key, value) = line
            .split_once(':')
            .ok_or(format!("`{line}` is not `key: value`"))?;
        if entries.insert(key.trim(), value.trim()).is_some() {
            return Err(format!("`{key}` appears twice"));
        }
    }
    let mut take = |key: &str| entries.remove(key).ok_or(format!("`{key}` is missing"));

    let mut fields = Vec::new();
    for (key, min, max) in NUMBERS {
        fields.push((key, number(take(key)?, min, max)?.to_string()));
    }
    for (key, choices) in CHOICES {
        fields.push((key, choice(take(key)?, choices)?.to_string()));
    }
    for key in ACTIONS {
        fields.push((key, action(take(key)?)?));
    }
    if let Some(key) = entries.keys().next() {
        return Err(format!("`{key}` is not a setting"));
    }

    let fields: String = fields
        .iter()
        .map(|(key, value)| format!("    {key}: {value},\n"))
        .collect();
    Ok(format!(
        "pub const CONFIG: Config = Config {{\n{fields}}};\n"
    ))
}

fn number(value: &str, min: u16, max: u16) -> Result<u16, String> {
    value
        .parse()
        .ok()
        .filter(|number| (min..=max).contains(number))
        .ok_or(format!("`{value}` is not a number from {min} to {max}"))
}

fn choice(value: &str, choices: [(&str, &'static str); 2]) -> Result<&'static str, String> {
    let [(first, _), (second, _)] = choices;
    choices
        .into_iter()
        .find_map(|(name, variant)| (name == value).then_some(variant))
        .ok_or(format!("`{value}` is not `{first}` or `{second}`"))
}

fn action(text: &str) -> Result<String, String> {
    match text {
        "mission_control" => return Ok(dock("com.apple.expose.awake")),
        "app_expose" => return Ok(dock("com.apple.expose.front.awake")),
        "show_desktop" => return Ok(dock("com.apple.showdesktop.awake")),
        _ => {}
    }
    let mut names = text.split('+').rev();
    let name = names.next().unwrap_or_default();
    let key = key_code(name).ok_or(format!(
        "`{name}` is not mission_control, app_expose, show_desktop, or a key such as cmd+shift+4"
    ))?;
    let modifiers: Vec<_> = names
        .map(|name| match name {
            "cmd" => Ok("COMMAND"),
            "ctrl" => Ok("CONTROL"),
            "shift" => Ok("SHIFT"),
            "alt" => Ok("OPTION"),
            _ => Err(format!("`{name}` is not cmd, ctrl, shift, or alt")),
        })
        .collect::<Result<_, _>>()?;
    let modifiers = match modifiers.is_empty() {
        true => "0".into(),
        false => modifiers.join(" | "),
    };
    Ok(format!(
        "Action::Keys {{ key: {key:#04x}, modifiers: {modifiers} }}"
    ))
}

fn dock(notification: &str) -> String {
    format!("Action::Dock(c{notification:?})")
}

fn key_code(name: &str) -> Option<usize> {
    const NAMES_BY_KEY_CODE: &str = r"asdfhgzxcv bqweryt123465=97-80]ou[ip lj'k;\,/nm.";
    match name {
        "tab" => Some(0x30),
        "space" => Some(0x31),
        " " => None,
        _ if name.len() == 1 => NAMES_BY_KEY_CODE.find(name),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SHIPPED: &str = include_str!("../config.yaml");

    #[test]
    fn mistakes_are_named() {
        let error = |from, to| to_rust(&SHIPPED.replace(from, to)).unwrap_err();
        assert_eq!(error("dpi: 2500", ""), "`dpi` is missing");
        assert_eq!(error("dpi:", "dip: 1\ndpi:"), "`dip` is not a setting");
        assert_eq!(
            error("2500", "90000"),
            "`90000` is not a number from 200 to 8000"
        );
        assert_eq!(
            error("mode: free", "mode: fast"),
            "`fast` is not `free` or `ratchet`"
        );
        assert_eq!(
            error("shift+x", "shift+nope"),
            "`nope` is not mission_control, app_expose, show_desktop, or a key such as cmd+shift+4"
        );
    }

    #[test]
    fn key_names_map_to_macos_key_codes() {
        for (name, code) in [
            ("a", 0x00),
            ("g", 0x05),
            ("x", 0x07),
            ("b", 0x0b),
            ("t", 0x11),
            ("1", 0x12),
            ("5", 0x17),
            ("0", 0x1d),
            ("o", 0x1f),
            ("p", 0x23),
            ("l", 0x25),
            ("k", 0x28),
            ("n", 0x2d),
            ("m", 0x2e),
            (".", 0x2f),
        ] {
            assert_eq!(key_code(name), Some(code), "{name}");
        }
        assert_eq!(key_code(" "), None);
    }
}
