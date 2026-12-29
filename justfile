dotfiles := justfile_directory()
rex_domain := "com.superlogical.rex"
rex_settings := dotfiles / "rex/settings.json"

default:
    @just --list

# Install and link everything that needs no sign-in. Safe to run again.
setup:
    cp dot_zshenv ~/.zshenv
    brew bundle install
    stow .
    {{ just_executable() }} helium-launcher
    mise install
    mise x -- {{ just_executable() }} zkit
    mise x -- {{ just_executable() }} mxd
    mise x -- npm ci --prefix .pi/agent/npm
    mise x -- uv tool install git+https://github.com/browser-use/jev-ultrafast.git
    touch ~/.hushlogin
    echo "$USER ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1" > "$TMPDIR/pi-caffeinate"
    sudo visudo -cf "$TMPDIR/pi-caffeinate"
    sudo install -m 440 -o root -g wheel "$TMPDIR/pi-caffeinate" /etc/sudoers.d/pi-caffeinate

# Sign in, and apply the Zen and Rex settings. Run it in a Rex terminal after `just setup`. Safe to run again.
login:
    gh auth status >/dev/null 2>&1 || gh auth login --git-protocol ssh
    git remote set-url origin git@github.com:polohi98/dotfiles.git
    {{ just_executable() }} restore-skill
    security find-generic-password -s typesafe-api-key >/dev/null 2>&1 || security add-generic-password -a "$USER" -s typesafe-api-key -w
    atuin setup
    ./zen-browser/install.sh
    rex terminfo setup
    {{ just_executable() }} rex-settings-load

# Build ~/Applications/Helium Pi.app, which opens Helium so that pi connects without a prompt
helium-launcher:
    #!/usr/bin/env bash
    set -euo pipefail
    app="$HOME/Applications/Helium Pi.app"
    mkdir -p ~/Applications
    rm -rf "$app"
    osacompile -o "$app" <<'APPLESCRIPT'
    on shellSucceeds(command)
      try
        do shell script command
        return true
      end try
      return false
    end shellSucceeds

    set heliumBinary to "Helium[.]app/Contents/MacOS/Helium"
    if shellSucceeds("pgrep -f '" & heliumBinary & "$'") then
      display alert "Helium is open without the debug port" message "Quit Helium, then open Helium Pi again."
    else
      do shell script "open -a /Applications/Helium.app --args --remote-debugging-port=0 --user-data-dir=\"$HOME/Library/Application Support/net.imput.helium\""
    end if
    APPLESCRIPT
    rm -f "$app/Contents/Resources/Assets.car"
    cp /Applications/Helium.app/Contents/Resources/app.icns "$app/Contents/Resources/applet.icns"
    xattr -cr "$app"
    codesign --force --sign - "$app"

# Install third-party skills into .agents/skills at the versions in skills-lock.json
restore-skill:
    DISABLE_TELEMETRY=1 GITHUB_TOKEN="$(gh auth token)" npx -y skills@latest experimental_install -a pi -y --frozen-lockfile

# Update third-party skills in .agents/skills from skills-lock.json
update-skill:
    DISABLE_TELEMETRY=1 GITHUB_TOKEN="$(gh auth token)" npx -y skills@latest update -p -y

# Update the Rex app settings listed in rex/settings.json, plus the KEYS given, from the running Rex
rex-settings-save *KEYS:
    #!/usr/bin/env python3
    import json, plistlib, re, subprocess
    with open("{{ rex_settings }}") as file:
        saved = json.load(file)
    keys = set(saved["values"]) | set(saved["json_data"]) | set("{{ KEYS }}".split())
    prefs = plistlib.loads(subprocess.run(["defaults", "export", "{{ rex_domain }}", "-"], check=True, capture_output=True).stdout)
    values, json_data = {}, {}
    for key in sorted(keys & prefs.keys()):
        if isinstance(prefs[key], bytes):
            json_data[key] = json.loads(prefs[key])
        else:
            values[key] = prefs[key]
    with open("{{ rex_settings }}", "w") as file:
        json.dump({"values": values, "json_data": json_data}, file, indent=2, sort_keys=True, ensure_ascii=False)
        file.write("\n")
    machine_state = re.compile(
        r"NSWindow Frame |NSSplitView |SU|Onboarding\.|InsertPath\.|Shortcuts\..*Prompt$|RexSync\.|rex\.sync\."
        r"|rex\.local-server\.|rex\.server\.tailnet-hostname$|rex-extensions\.pending\.collapsed$|ClaudeUsageFolded$"
        r"|Workspace\.(lastFocusedSession|programActivitySeen|launchKeyboardLayoutID)$"
    )
    unsaved = sorted(key for key in prefs.keys() - keys if not machine_state.match(key))
    if unsaved:
        print("Not saved. Check each value, then run `just rex-settings-save KEY` to add it:", *unsaved, sep="\n  ")

# Apply rex/settings.json to the Rex app, and reopen Rex if it was open
rex-settings-load:
    #!/usr/bin/env python3
    import json, plistlib, subprocess, time
    def rex_running():
        return subprocess.run(["pgrep", "-xq", "Rex"]).returncode == 0
    was_running = rex_running()
    # Rex writes its settings back when it quits, so it must be closed before the import.
    if was_running:
        subprocess.run(["osascript", "-e", 'tell application id "{{ rex_domain }}" to quit'], check=True)
        for _ in range(50):
            if not rex_running():
                break
            time.sleep(0.2)
        else:
            raise SystemExit("Rex did not quit. Quit it (⌘Q) and run this again.")
    exported = subprocess.run(["defaults", "export", "{{ rex_domain }}", "-"], capture_output=True)
    prefs = plistlib.loads(exported.stdout) if exported.returncode == 0 else {}
    with open("{{ rex_settings }}") as file:
        saved = json.load(file)
    prefs.update(saved["values"])
    prefs.update({key: json.dumps(value).encode() for key, value in saved["json_data"].items()})
    subprocess.run(["defaults", "import", "{{ rex_domain }}", "-"], input=plistlib.dumps(prefs), check=True)
    # open passes this shell's environment to the app, so Rex would keep this pane's REX_BLOCK after the pane closes.
    if was_running:
        subprocess.run(["/usr/bin/open", "-b", "{{ rex_domain }}"], env={}, check=True)

# Rex app extensions, such as the ⇧⌘S pending PRs card: `just rex` patches Rex, `just rex unpatch`
mod rex "rex/extensions"

# Build zkit, the zsh prompt, `ls`, `kctx`, and `kns`, and install it to ~/.local/bin, where zsh finds it
[working-directory: "zkit"]
zkit:
    cargo build --release --locked
    mkdir -p ~/.local/bin
    install -m 755 target/release/zkit ~/.local/bin/zkit

[working-directory: "zkit"]
zkit-test:
    cargo clippy --all-targets -- -D warnings
    cargo test

# Build and restart mxd, which controls the MX Master 3S as mxd/config.yaml says
[working-directory: "mxd"]
mxd:
    #!/usr/bin/env bash
    set -euo pipefail
    cargo build --release --locked
    # macOS keeps the permissions of a new build only when a certificate signs it.
    identity="$(security find-identity -v -p codesigning | awk '$1 == "1)" { print $2 }')"
    [[ -n "$identity" ]] || echo "No signing certificate. After each build, remove mxd from Privacy & Security > Device Control and Data Access, then add ~/.local/bin/mxd again."
    codesign --force --identifier mxd --signature-size 6144 --sign "${identity:--}" target/release/mxd
    mkdir -p ~/.local/bin ~/Library/LaunchAgents
    install -m 755 target/release/mxd ~/.local/bin/mxd
    agent=~/Library/LaunchAgents/mxd.plist
    plutil -convert xml1 -o "$agent" - <<JSON
    {
      "Label": "mxd",
      "ProgramArguments": ["$HOME/.local/bin/mxd"],
      "EnvironmentVariables": { "MallocSpaceEfficient": "1" },
      "KeepAlive": true,
      "ProcessType": "Interactive",
      "StandardErrorPath": "$HOME/Library/Logs/mxd.log"
    }
    JSON
    launchctl bootout "gui/$UID/mxd" 2>/dev/null || true
    # launchd can still be removing the old agent, and refuses the new one until then.
    for _ in {1..25}; do
        launchctl bootstrap "gui/$UID" "$agent" 2>/dev/null && break
        sleep 0.2
    done
    sleep 1
    pgrep -qx mxd || tail -n 1 ~/Library/Logs/mxd.log
