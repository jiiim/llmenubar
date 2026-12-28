<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/banner-white-text.png">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/banner-black-text.png">
    <img src="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/banner-black-text.png" width="640" alt="LLMenuBar - jiiim/llmenubar">
  </picture>
</p>

# LLMenuBar

## Overview

LLMenuBar is a lightweight, native macOS menu bar app that starts, stops, and configures a local inference engine that you install separately. It currently supports the [Splash](https://github.com/incoai/splash) inference engine.

<p align="center">
  <img src="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/menu-bar-menu-00C.png" width="469" alt="LLMenuBar menu">
</p>

## Contents

- [Why LLMenuBar](#why-llmenubar)
- [Requirements](#requirements)
- [Install](#install)
  - [Homebrew](#homebrew-recommended)
  - [DMG](#dmg)
- [Initial Setup](#initial-setup)
- [Settings](#settings)
- [GPU Memory](#gpu-memory)
- [Privacy and Network Access](#privacy-and-network-access)
- [Loop Adapters](#loop-adapters)
- [Scripting](#scripting)
  - [Signals](#signals)
- [Uninstall](#uninstall)
  - [Removing Settings, Secrets, and the Log](#removing-settings-secrets-and-the-log)
- [Bug Reports and Feature Requests](#bug-reports-and-feature-requests)
- [Build from Source](#build-from-source)
- [License and Trademarks](#license-and-trademarks)

## Why LLMenuBar

Splash has its own desktop app. LLMenuBar is a menu bar app that runs `splash serve` instead.

- **Ultralight.**
  - **Memory efficient:** After opening and closing its windows and serving a model, LLMenuBar's memory usage peaked at 65 MB, while Splash.app 1.6.1 peaked at 358 MB.
  - **No baked-in chat window:** Use a web chat in your browser, where you can control font sizes and other preferences.
  - **No baked-in terminal window:** Run a full-featured terminal app, your own agent, or both.
  - **No baked-in log viewer:** One click opens the log in macOS's Console.app.
- **Out of the way.** LLMenuBar has no Dock icon and does not appear in the Command-Tab switcher unless one of its windows is open.
- **A real Mac menu.** LLMenuBar's menu works as Mac menus have worked since 1984: click the menu bar icon, drag to an item, and release. One click opens the chat page in your browser, and the menu provides many other features.
- **Speed at a glance.** LLMenuBar can keep the generation speed visible at a glance — with zero clicks — while you remain focused in your agent, editor, or application of choice. The menu also gives the latest prefill and generation speeds.
- **Every Splash option.** All `splash serve` options are available — including draft model, vision projector, local model name, revision, and offline mode. The General pane shows the exact command it runs.
- **Your own Splash.** Use Homebrew's `splash`, a source checkout, or Splash.app's runtime. The desktop app does not need to be installed.
- **Logs and environment.** Configure the log folder and log size, enable crash traces, or add extra environment variables for the engine.
- **Copy settings with ease.** One click copies the OpenAI or Anthropic endpoint, your API key, or any of your model names.
- **Settings applied in one step.** Edit settings, press **Apply**, and the engine restarts with the updated command.
- **A considered, Mac-native design.** Every configuration option is logically grouped into coherent Settings panes.
- **Secrets secured in Keychain.** If you set a Hugging Face access token for private or gated models or a server API key, those secrets are stored in the macOS Keychain.

## Requirements

- macOS 26 or later on an Apple silicon Mac.
- Splash, installed or built separately: the Splash desktop app, the `splash` command installed with `brew install incoai/tap/splash`, or the `splash` executable from a source checkout. See the [Splash project](https://github.com/incoai/splash) for its requirements.

LLMenuBar 0.0.22 is known to work with Splash 1.6.1 through 1.9.3 and may work with newer releases.

## Install

Both methods install the same signed and notarized build. Homebrew is recommended because it also handles updates.

### Homebrew (Recommended)

```sh
brew install --cask jiiim/tap/llmenubar
```

The cask requires an Apple silicon Mac running macOS 26 or later and refuses to install elsewhere.

#### Updating

Refresh Homebrew's copy of the tap, then upgrade to install the newest release:

```sh
brew update
brew upgrade --cask llmenubar
```

The upgrade does not quit LLMenuBar or stop the `splash` process it manages. The running app keeps serving until you quit and reopen it; the new version starts on relaunch. Your settings, including the selected executable and model, are stored outside the app bundle and survive the upgrade.

### DMG

1. Download the DMG and its `.sha256` file from the [latest release](https://github.com/jiiim/llmenubar/releases/latest).
2. Optional: verify the download from the directory containing both files, in Terminal:

   ```sh
   shasum -a 256 -c LLMenuBar-vX.Y.Z-arm64.dmg.sha256
   ```

3. Open the DMG and drag **LLMenuBar** onto the **Applications** shortcut.
4. Open **LLMenuBar** from `/Applications`.

## Initial Setup

The first time LLMenuBar opens, it asks for two things before starting anything: the inference engine to run and the model to serve. Everything here can be changed later in Settings.

- **Inference Engine.** Homebrew's `splash` and `Splash.app` are listed when they are installed, each with its version and a **Use** button. If an engine is not installed, its item shows how to get it: a copyable `brew install` command or a link to Splash's releases. **Another location** accepts any `splash` executable, such as the one from a source checkout, or a `Splash.app` located elsewhere.
- **Large Language Model.** Enter a Hugging Face model as `owner/repo`, optionally followed by `:VARIANT`, or pick one from **Suggestions**, which lists each suggested model's quantizations with the Mac memory each needs. Those that are tight or too big for the memory your Mac's GPU may use are listed under a heading and can still be picked. Under the model field, LLMenuBar shows whether the model is already downloaded or how much more it needs and whether it fits. For a private or gated model, optionally add an access token. Or choose **On this Mac** and select a GGUF file or a local model folder.
- **Download location.** For a Hugging Face model, this shows the download folder and the free space there. If your shell profile sets a Hugging Face location, it is detected once here and saved with your choices.

**Continue** becomes available once both choices work, and it tells you what is missing until then.

<p align="center">
  <img src="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/set-up-llmenubar-00A.png" width="574" alt="Set Up LLMenuBar Window">
</p>

## Settings

The Settings window keeps a draft until you press **Apply**; closing it or pressing **Revert** drops the draft. Applying while Splash is running restarts it so the new command takes effect.

- **General**: the `splash` executable or `Splash.app` and its version, general app behavior, whether the Mac may sleep while the engine answers, extra environment variables for the engine, the command preview, and a way to reset all Splash options.
- **Model**: Hugging Face or local files; a vision projector and draft folder for local files; for a Qwen4 model, a loop adapter, as a folder (Splash 1.7.7 and later) or a Hugging Face repository's folder (1.7.8 and later); a revision, an access token, and a draft folder or a draft repository with an optional revision for Hugging Face, with download status shown under the model, draft repository, and loop adapter fields; the Hugging Face download location and its free space; a LoRA adapter folder (Splash 1.8.1 and later, not for Inkling 2 or Mistral 5 Nano); text-only mode; a chat template of your own; and offline mode.
- **Server**: whether Splash listens on this Mac only, on every network, or on a UNIX socket, the port, extra hostnames and web origins, and the browser chat page.
- **Memory**: memory and context limits, how long an idle model stays loaded, streaming from the SSD, the file caches for streamed PLE tables (Splash 1.8.0 and later, and the token table of Mistral 5 Nano with 1.9.3) and experts (1.9.1 and later), how 16-bit weights load, KV-cache (4-bit for Qwen4-35B-A3B with Splash 1.8.0 and later, and for Muse Glimmer with 1.9.1 and later), recurrent-state, cached-state, and activation precision, and Neural Engine use and recalibration.
- **SSD Cache**: the cache size, its daily write budget, how far apart it keeps the points of earlier turns, and whether it is kept across restarts, encrypted from Splash 1.9.3.
- **API**: the OpenAI and Anthropic endpoints to copy, including this Mac's network names when Splash listens on every network, an optional API key (requested in the browser chat sidebar), and the model names clients may request, including local file names.
- **Requests**: the thinking effort, for requests that set none or for every request, a thinking token limit and the text that ends it (`</think>`, or the model's own close, such as `[/THINK]` for Mistral 5 Nano), **Strict thinking** for Qwen models whose replies sometimes stop mid-thought, for every request (Splash 1.7.8 and later) or for requests that offer tools (1.8.1 and later), request limits, how long running requests get when the engine stops, which can be none (Splash 1.8.2 and later), how many requests wait (up to 3,000 with Splash 1.9.3 and later) and run at once (up to 64 with Splash 1.9.0 and later), how the engine schedules them, including how long a prompt is read at once beside other requests (Splash 1.9.0 and later), the share of GPU time it uses (Splash 1.8.1 and later), and sampling defaults for requests that set none.
- **Diagnostics**: where the log is kept and how large it may grow, and a switch to make the engine record a crash trace.

<p align="center">
  <img src="https://raw.githubusercontent.com/jiiim/llmenubar-arr/main/images/settings-general-00B.png" width="670" alt="Settings | General Pane">
</p>

## GPU Memory

macOS lets the GPU use only part of a Mac's memory. Splash uses at most that GPU limit less a small margin (2%, at least 1 GB), and on its own it also stays under 90% of the Mac's memory. A **Memory limit** set in **Settings → Memory** replaces the 90% cap but still stays under the GPU limit less its margin. The **Suggestions** menu beside the model field, in setup and in **Settings → Model**, uses whichever limit applies to decide which quantizations of a suggested model fit, and its tooltip shows your Mac's GPU limit.

The share grows with the Mac's memory. These are the defaults typically seen on macOS 26 and later:

| Mac memory | Share for the GPU | Example |
| --- | --- | --- |
| 16–24 GB | about 74% | 17.8 GB of 24 GB |
| 32–48 GB | about 78% | 37.4 GB of 48 GB |
| 64–96 GB | about 81% | 51.8 GB of 64 GB |
| 128 GB | about 84% | 107.5 GB |
| 256 GB | about 87% | 222.7 GB |
| 512 GB | about 91% | 464 GB |

The above figures come from user reports rather than from Apple. The Mac memory that menu shows for each quantization is the smallest Mac that holds it at these shares.

To change the GPU limit, run this in Terminal with a value in MB (1 GB is 1024 MB, so 112 GB is 114688), then stop and start the server, since Splash reads the limit when it starts. The change applies to every app on the Mac, not only Splash:

```sh
sudo sysctl iogpu.wired_limit_mb=<MB>
```

`0` returns to the default, and restarting the Mac does too. Memory the GPU holds stays out of reach of macOS and other apps. Leave at least 10 GB for them on a 64 GB Mac and 16 GB on 128 GB; with less, the Mac can slow down, swap heavily, or stop responding. On a 16, 24, or 32 GB Mac the default already leaves only 4 to 7 GB, so there is little to gain.

## Privacy and Network Access

LLMenuBar has no telemetry, analytics, or update checks, and never touches your prompts or responses. Aside from health checks to the local Splash server it manages (and Splash's own model downloads), the only host LLMenuBar contacts is `huggingface.co` — and only when configuring a Hugging Face model or token:

- **Download size and status:** Fetches the file list for the Hugging Face model, draft repository, or loop adapter you entered (`huggingface.co/api/models/...`) so it can show whether the files are already downloaded and whether they fit on disk.
- **Token verification:** If you enter a Hugging Face access token, checks it against `huggingface.co/api/whoami-v2`. Your token is only sent to `huggingface.co` and is never forwarded on redirects.

Turning on **Work offline** in **Settings → Model** stops both requests to `huggingface.co` (and passes `--offline` to Splash).

## Loop Adapters

A looped Qwen4 adapter makes Qwen4-35B-A3B run its middle layers two or three times for each token. The adapter is a folder of about 24 MB that Splash loads over the model's own weights, so no second model is downloaded. It needs Splash 1.7.7 or later, and it works with every quantization of Qwen4-35B-A3B. Splash refuses it on any other model.

The [Looped-Qwen4-35B-A3B](https://huggingface.co/sliderforthewin/Looped-Qwen4-35B-A3B) repository has `mlx/default_t3`, which makes three passes, and `mlx/default_t2`, which makes two and generates faster. The other folders belong to other engines.

**With Splash 1.7.8 or later**, name the adapter and Splash downloads it:

1. In **Settings → Model**, choose a Qwen4-35B-A3B model, such as `unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M` from **Suggestions**. The **Loop adapter** section appears once you have.
2. Under **Loop adapter**, open **Suggestions** and pick **Three passes** (or **Two passes**). That fills in `sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t3`, which you can also type.
3. Press **Apply** (or **Apply & Restart**). Splash starts with `--loop-adapter`, which the command preview in **General** shows.

With **Work offline** on, the adapter must already be in your Hugging Face cache.

**With Splash 1.7.7**, download the adapter yourself and choose its folder. Download one folder of the repository with the Hugging Face command-line tool:

```sh
hf download sliderforthewin/Looped-Qwen4-35B-A3B --include "mlx/default_t3/*"
```

It saves into your Hugging Face cache, `~/.cache/huggingface/hub` unless you have moved it, and prints the folder it used.

You can also download each folder's two files, `loop_adapter_mlx.json` and `loop_adapter_mlx.safetensors`, from the repository's Files page. Then:

1. In **Settings → Model**, choose a Qwen4-35B-A3B model, such as `unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M` from **Suggestions**. The **Loop adapter** section appears once you have.
2. Under **Loop adapter**, press **Choose Folder…**. The chooser opens in your Hugging Face cache. Open `models--sliderforthewin--Looped-Qwen4-35B-A3B`, then `snapshots`, the one folder inside it, `mlx`, and `default_t3`, and press **Open**.
3. Press **Apply** (or **Apply & Restart**). Splash starts with `--loop-adapter`, which the command preview in **General** shows.

**Use None** removes the adapter. Each pass costs speed: on one M4 Max with `UD-Q4_K_M`, a 300-token reply decoded at roughly 240 tokens per second without an adapter, 175 with `default_t2`, and 150 with `default_t3`. The adapter's author reports better scores on coding and math benchmarks; see the [model card](https://huggingface.co/sliderforthewin/Looped-Qwen4-35B-A3B).

Switching to another model clears the adapter, and switching back restores it. Settings refuses a folder that lacks either file. An engine older than 1.7.7 is told to update, and so is a 1.7.7 engine given a repository.

## Scripting

AppleScript can start, stop and restart the server and read its status, so a script can free the GPU for another job and bring the server back afterwards. The commands act on the settings already applied and take no parameters.

| Command or property | What it does |
| --- | --- |
| `start server` | Starts a stopped or errored server. Returns once the start is accepted, and at once when the server is already starting, restarting or running. |
| `stop server` | Stops the server, including a start or restart in progress. Returns once it has stopped, or when the status is `error` or `stopped`, because no engine is running then. |
| `restart server` | Restarts a running server, or starts a stopped or errored one. Returns once the restart is accepted, and at once when the server is already starting or restarting. |
| `server status` | One of `stopped`, `starting`, `restarting`, `running`, `stopping` or `error`. |
| `server detail` | The error message while the status is `error`, else empty. |

`start server` and `restart server` return before the model is loaded, because loading can take longer than an Apple event waits. Poll `server status` until it is `running`.

To wait until a started server has loaded its model, poll the status, give up on `error` or `stopped`, and give up after a time:

```sh
llmenubar() { osascript -e "tell application \"LLMenuBar\" to $1"; }

llmenubar "start server" || exit 1
for _ in $(seq 150); do
  server_status=$(llmenubar "get server status") || exit 1
  case $server_status in
    running) break ;;
    error) llmenubar "get server detail" >&2; exit 1 ;;
    stopped) exit 1 ;;
  esac
  sleep 2
done
[ "$server_status" = running ] || exit 1
```

Single commands:

```sh
osascript -e 'tell application "LLMenuBar" to start server'
osascript -e 'tell application "LLMenuBar" to stop server'
osascript -e 'tell application "LLMenuBar" to restart server'
osascript -e 'tell application "LLMenuBar" to get server status'
osascript -e 'tell application "LLMenuBar" to get server detail'
```

In Shortcuts, a **Run AppleScript** action runs the same commands:

```applescript
on run {input, parameters}
	tell application "LLMenuBar"
		stop server
		return server status
	end tell
end run
```

Add **Show Alert** after it with the **AppleScript Result** variable to see the status. A **Run Shell Script** action with an `osascript -e` line, as above, works too. Both actions need **Allow Running Scripts** in **Shortcuts → Settings → Advanced**.

A command that cannot be carried out ends with an error and a message: `start server` or `restart server` before setup is finished, any command while the app is quitting, `start server` or `restart server` while the server is stopping, and `stop server` when the server has not stopped after 40 seconds.

A command opens LLMenuBar if it is not running. A script's command takes the place of **Start the server when LLMenuBar opens**, so a `stop server` that opens the app leaves the server stopped.

The first time a program such as Terminal or Shortcuts controls LLMenuBar, macOS asks you to allow it. You can review or revoke that in **System Settings → Privacy & Security → Automation**.

### Signals

Quitting LLMenuBar stops the server first, and the app exits once it has stopped. This holds for **Quit** in the menu, Cmd-Q, a quit from the Dock, an Apple-event quit, and SIGTERM, which is what `kill` and `pkill` send:

```sh
osascript -e 'tell application "LLMenuBar" to quit'
pkill -x llmenubar
```

**Quit** in the menu and Cmd-Q ask for confirmation when **Confirm before quitting while the server is active** is on, and so does a quit from the Dock. An Apple-event quit and SIGTERM never ask, so a script is never blocked by a dialog.

SIGKILL (`kill -9`) ends the app at once and cannot be handled, so the server keeps running. LLMenuBar then reports the port as in use at the next start until the server is stopped.

## Uninstall

Disable **Launch at login** in Settings and quit LLMenuBar first, then remove the app. An uninstalled app that is still running keeps its server alive.

For a Homebrew installation:

```sh
brew uninstall --cask llmenubar
```

For a DMG installation, move `/Applications/LLMenuBar.app` to the Trash.

Neither method touches your `splash` executable or your models, and neither removes LLMenuBar's settings, log, or keychain items.

### Removing Settings, Secrets, and the Log

To remove LLMenuBar's settings, secrets, and log, quit LLMenuBar from its menu and wait until its icon leaves the menu bar (it stops the engine first). Then run the commands below. If you changed the log folder in Settings → Diagnostics, use that path in the last command.

```sh
defaults delete com.jiiim.llmenubar
security delete-generic-password -s com.jiiim.llmenubar -a api-key
security delete-generic-password -s com.jiiim.llmenubar -a huggingface-token
rm -ri ~/Library/Logs/llmenubar
```

That preferences domain holds the settings, the recent paths, and the saved menu bar position. The API key and the Hugging Face token are items in your login keychain, and the two `security` commands remove them; either one reports that the item could not be found if you never set it. The log folder holds the captured engine log. If you reinstall afterwards, LLMenuBar starts with the setup window, as for a new user. The same commands, run without uninstalling, reset the app to that state.

A copy of LLMenuBar run directly from a source build keeps its settings in a second domain, which `defaults delete llmenubar` removes.

macOS keeps its Login Items and Notifications permission records separately; these commands do not change them. Turn **Launch at login** off in Settings first, or remove LLMenuBar under System Settings → General → Login Items.

## Bug Reports and Feature Requests

LLMenuBar accepts bug reports and feature requests as [GitHub Issues](https://github.com/jiiim/llmenubar/issues). See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

## Build from Source

Build your own copy to audit, modify, or fork the source. Building requires macOS 26, an Apple silicon Mac, and the Xcode Command Line Tools.

```sh
make test
make bundle
```

`make test` runs the test suite. `make bundle` writes the debug app to `.build/debug/LLMenuBar.app`, and `make run` builds it and opens it.

To build a release app and install it in `/Applications`:

```sh
make install
```

If LLMenuBar is running, `make install` asks it to quit and waits until it has exited before replacing it. Quitting stops the engine first, so the wait can take a while. Press Control-C to cancel the install.

Source builds use an ad hoc signature and are intended for local use.

## License and Trademarks

The LLMenuBar source code and original bundled assets are available under the MIT License. Copyright James Martin.

"LLMenuBar" and the LLMenuBar logo are trademarks not covered by that license; see [TRADEMARKS.md](TRADEMARKS.md).

Splash, GGUF models, macOS, and Xcode are separate works and are not distributed under this project's license. Refer to their respective terms and licenses.
