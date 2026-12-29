# dotfiles

My macOS setup. The [Brewfile](Brewfile) and the [mise configuration](mise/config.toml) list every installed tool.

## Main tools

- Terminal: [Rex](https://www.superlogical.com/rex)
- Prompt, `ls`, `kctx`, and `kns`: [zkit](zkit/)
- Completion: [Carapace](https://carapace.sh/)
- History: [Atuin](https://docs.atuin.sh/cli/)
- Editor: [Neovim](https://neovim.io/)
- Agent: [pi](https://pi.dev/)
- Versions: [mise](https://mise.jdx.dev/)
- Browser: [Zen](https://zen-browser.app/)
- Browser for pi: [Helium](https://helium.computer/)
- Launcher: [Nanocast](https://github.com/polo871209/nanocast)
- Mouse: [mxd](mxd/)

## Set up a new Mac

1. Install and link everything that needs no sign-in. `just setup` asks once for your password, for the rule that lets pi keep the Mac awake with the lid closed. You can run it again at any time.

   ```bash
   git clone https://github.com/polohi98/dotfiles.git ~/dotfiles && cd ~/dotfiles
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   eval "$(/opt/homebrew/bin/brew shellenv)"
   brew install mise
   mise x just@latest -- just setup
   exec zsh -l
   ```

2. Open Zen once, so that it creates its profile. Then open Rex, and in a Rex terminal run:

   ```bash
   cd ~/dotfiles && just login
   ```

   It signs in to GitHub and Atuin, installs the agent skills, asks for the TypeSafe API key, and applies the Zen and Rex settings. When GitHub asks, let it generate and upload an SSH key. At the end, Rex restarts. If a step fails, fix it and run `just login` again.

3. Set up the MX Master 3S. `just setup` already installed `mxd`, which starts at every login.

   1. Pair the mouse over Bluetooth. `mxd` does not support the USB receiver.
   2. Turn on `mxd` in **System Settings > Privacy & Security > Device Control and Data Access**. If it is not in the list, click **+** and add `~/.local/bin/mxd`. It starts within 10 seconds.
   3. Click the thumb button. App Exposé opens. If it does not, read the reason in `~/Library/Logs/mxd.log`.

   macOS keeps this permission after a rebuild only if the Mac has a code signing certificate. Without one, remove `mxd` from the list and add it again after each `just mxd`.

## Secrets stay in the keychain

No secret is in this repository or in the shell environment. Each tool reads its secret when it needs it:

- mise runs `gh auth token` for the GitHub API.
- pi runs the `security` command in [models.json](.pi/agent/models.json) for the TypeSafe key.
