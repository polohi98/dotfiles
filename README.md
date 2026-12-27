# dotfiles

My macOS setup. The [Brewfile](Brewfile) and the [mise configuration](mise/config.toml) list every installed tool.

## Main tools

- Agent: [pi](https://pi.dev/), with [my extensions](.pi/agent/extensions/AGENTS.md)
- Terminal: [Rex](https://www.superlogical.com/rex)
- Editor: [Neovim](https://neovim.io/)
- Prompt: [zprompt](zprompt/)
- Completion: [Carapace](https://carapace.sh/)
- Versions and project environment: [mise](https://mise.jdx.dev/)
- History: [Atuin](https://docs.atuin.sh/cli/)
- Browser: [Zen](https://zen-browser.app/)
- Browser for pi: Helium. Open it with `Helium Pi`, so that pi connects in the background without a prompt. While it is open, any program on this Mac can control it.
- Mouse: [mxd](mxd/), a small daemon for the MX Master 3S. Its buttons and speed are in [mxd/config.yaml](mxd/config.yaml). After an edit, run `just mxd`.
- Launcher, clipboard history, and window management: [Nanocast](https://github.com/polo871209/nanocast)

## Set up a new Mac

1. Install and link everything that needs no input. `just setup` asks once for your password, for the rule that lets pi keep the Mac awake with the lid closed. You can run it again at any time.

   ```bash
   git clone https://github.com/polo871209/dotfiles.git ~/dotfiles && cd ~/dotfiles
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   eval "$(/opt/homebrew/bin/brew shellenv)"
   brew install mise
   mise x just@latest -- just setup
   exec zsh -l
   ```

2. Open Zen once, so that it creates its profile. Then run `./zen-browser/install.sh`.

3. Set up Atuin:

   ```bash
   atuin setup
   ```

4. Open Rex. In a Rex terminal, run:

   ```bash
   rex terminfo setup
   just rex-settings-load
   ```

   `just rex-settings-load` restarts Rex with the settings in [rex/settings.json](rex/settings.json), such as the font, theme, and compact layout. After you change a Rex setting, run `just rex-settings-save` and commit the file. It saves only the settings that the file already lists, and it names any other new Rex setting so that you can add it.

5. Set up GitHub over SSH. When `gh auth login` asks, upload the new key. Then install the agent skills:

   ```bash
   ssh-keygen -t ed25519
   gh auth login --git-protocol ssh
   git remote set-url origin git@github.com:polo871209/dotfiles.git
   just restore-skill
   ```

6. Add the TypeSafe API key to the login keychain:

   ```bash
   security add-generic-password -a "$USER" -s typesafe-api-key -U -w
   ```

7. Set up the MX Master 3S. `just setup` already installed `mxd`, which starts at every login.

   1. Pair the mouse over Bluetooth. `mxd` does not support the USB receiver.
   2. Turn on `mxd` in **System Settings > Privacy & Security > Device Control and Data Access**. If it is not in the list, click **+** and add `~/.local/bin/mxd`. It starts within 10 seconds.
   3. Click the thumb button. App Exposé opens. If it does not, read the reason in `~/Library/Logs/mxd.log`.

   macOS keeps this permission after a rebuild only if the Mac has a code signing certificate. Without one, remove `mxd` from the list and add it again after each `just mxd`.

## Secrets stay in the keychain

No secret is in this repository or in the shell environment. Each tool reads its secret when it needs it:

- mise runs `gh auth token` for the GitHub API.
- pi runs the `security` command in [models.json](.pi/agent/models.json) for the TypeSafe key.
