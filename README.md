# herdr-thumbwheel

**Roll your mouse's thumb wheel to switch [herdr](https://herdr.dev) tabs. Hold ⌥ Option to switch panes, ⇧ Shift to switch workspaces.**

<a href="https://buymeacoffee.com/coffeemakesmecode"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy me a coffee" height="40"></a>

If you run a fleet of coding agents in herdr and use a Logitech MX mouse, your thumb is already resting on a horizontal scroll wheel that does nothing useful in a terminal. This plugin puts it to work.

| Thumb wheel | Does |
| --- | --- |
| Roll right / left | Next / previous tab in the current workspace |
| ⌥ Option + roll right / left | Next / previous pane in the current tab |
| ⇧ Shift + roll right / left | Next / previous workspace |

herdr nests **workspaces → tabs → panes**, and the three controls map one-to-one onto those levels. The modifiers are configurable.

- **One flick, one tab.** The MX thumb wheel has no clicks: a single flick arrives as a burst of tiny scroll events. The plugin collects that burst and moves exactly one tab per flick. If you keep rolling, it keeps stepping at a steady pace.
- **Only inside herdr.** The wheel is taken only when the window under the pointer is a terminal and herdr is running. Sideways scrolling in your browser, Figma or spreadsheets is untouched.
- **Works with stock Logi Options+, whatever your thumb wheel is set to.** With *Horizontal scroll* (the default), the plugin reads the scroll. With the *Tab navigation* preset, Options+ types `Ctrl+Tab` / `Ctrl+Shift+Tab`. The terminal would normally keep those for its own tabs; over herdr, the plugin turns them into herdr tab switches instead. Only keystrokes sent by Logitech's software are taken; a `Ctrl+Tab` you type on a real keyboard is left alone. There's no driver to replace and nothing to remap.
- **Any terminal.** iTerm2, Ghostty, Terminal.app, WezTerm, kitty, Alacritty, Warp and Rio work out of the box; others can be added in the config.
- **Follows you onto SSH machines.** With saved SSH machines in herdr's sidebar, the wheel moves through their workspaces, tabs and panes too ([details](#ssh-machines)).
- **Any horizontal wheel.** Built for the MX Master, but any mouse that sends horizontal scroll works. Trackpad swipes are ignored by default (see [herdr-swipe](https://github.com/husniadil/herdr-swipe) for those).

## Why

herdr already switches tabs when you scroll **vertically over the tab bar**. That's handy, but you have to aim at the bar first. Horizontal scroll isn't used for navigation anywhere: herdr passes it through to the app in the pane. The thumb wheel is the one control that's free and always under your thumb, so this plugin uses it for tabs.

## Install

Requirements: macOS 13+ and herdr 0.8+.

Installing downloads the helper from this repo's [GitHub release](https://github.com/coffeemakesmecode/herdr-thumbwheel/releases) for that version. GitHub Actions builds each release from the tagged source. It is signed with a Developer ID and notarized by Apple, and before using it the plugin checks that it is signed by this project's team (`LZVF73878N`). If there's no release for the version, or any check fails, the plugin compiles from source instead, which needs the Swift compiler (`xcode-select --install`). To always build from source, set `THUMBWHEEL_BUILD_FROM_SOURCE=1` before installing.

Tested with herdr 0.9.5, macOS 27, iTerm2 and an MX Master 3S on Logi Options+ with the thumb wheel on *Tab navigation*. *Horizontal scroll* mode is covered by the self-tests but has not yet been tried on hardware: reports from other setups are very welcome.

```sh
herdr plugin install coffeemakesmecode/herdr-thumbwheel
```

Then restart the herdr server so the startup hook launches the helper. Alternatively, run the restart action now:

```sh
herdr plugin action invoke herdr-thumbwheel.restart
```

### Allow Accessibility (one time)

macOS asks for permission the first time the helper starts:

> **System Settings → Privacy & Security → Device Control and Data Access → turn on “HerdrThumbwheel”**
>
> On macOS 26 and earlier the list is called **Accessibility** (inside Privacy & Security, not the top-level *Accessibility* section with Vision, Hearing, Motor…). Shortcut that opens the right page on any version:
> `open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"`

The helper waits for the switch and starts working as soon as you flip it; no restart needed. It runs as its own small background app (no Dock icon) so you grant this permission to *it*, not to your whole terminal.

> The signed helper keeps its permission across updates. A helper compiled from source doesn't: macOS treats every rebuild as a new app. If the wheel stops working after an update, run this and approve the popup again:
> `herdr plugin action invoke herdr-thumbwheel.reapprove`
>
> Moving from a source build (0.2.x) to the signed helper (0.3.0+) needs this once, too.
>
> Don't run `tccutil reset` on its own while the helper is running: on versions before 0.2.1, removing the permission from a running helper freezes keyboard and mouse input until it quits. The `reapprove` action stops the helper first. From 0.2.1 the helper also lets go of input by itself within a second of losing the permission.

### Check that it works

```sh
herdr plugin action invoke herdr-thumbwheel.check
```

## Configure

Open the settings popup inside herdr:

```sh
herdr plugin action invoke herdr-thumbwheel.settings
```

```
 Herdr Thumbwheel · settings                    helper: active
 ──────────────────────────────────────────────────────────────
 CONTROLS
 › Workspaces              ‹ ⇧ shift ›
   Panes                     ⌥ option
 SPEED
   Pause between steps       220 ms
   Roll distance             20 pt
   One step per flick        off
 BEHAVIOUR
   Wrap around               on
   …
 ↑↓ select   ←→ change   r defaults   q close
```

Changes save and apply immediately. Picking a key the other level already uses swaps the two. To open it with a key instead, add this to `~/.config/herdr/config.toml`:

```toml
[[keys.command]]
key = "prefix+alt+t"
type = "plugin_action"
command = "herdr-thumbwheel.settings"
```

Prefer a text file? Everything lives in `config.toml` in the plugin's config directory. The popup edits that same file and keeps your comments:

```sh
open -e "$(herdr plugin config-dir herdr-thumbwheel)/config.toml"
herdr plugin action invoke herdr-thumbwheel.reload   # apply hand edits
```

The settings you're most likely to change:

| Key | Default | What it does |
| --- | --- | --- |
| `threshold` | `20` | How far (in points) to roll for one step. Raise it if one flick skips tabs. |
| `cooldown_ms` | `220` | Pause after each step, so one roll lands on exactly one tab, pane or workspace. Raise to slow switching down. Applies in both scroll and Tab-navigation modes. |
| `one_per_gesture` | `false` | `true`: exactly one step per flick, however far you roll. |
| `invert` | `false` | Swap directions. |
| `pane_modifier` | `"option"` | Hold to move between panes: `shift`, `option`, `control`, `command` or `none`. |
| `workspace_modifier` | `"shift"` | Hold to move between workspaces. Same choices; must differ from `pane_modifier`. |
| `title_contains` | `""` | Only act when the window title contains this, e.g. `"herdr"` together with herdr's `ui.window_title`. Useful if you also use the same terminal without herdr. |
| `extra_hosts` | `[]` | Bundle IDs of extra terminal apps. |
| `keystrokes` | `"logitech"` | Ctrl+Tab handling for the Options+ *Tab navigation* preset: `"logitech"` (only Logitech-sent keystrokes), `"any"` (also typed ones), or `"off"`. |
| `include_trackpad` | `false` | Also react to two-finger horizontal swipes. |
| `navigation` | `"auto"` | `"api"`, `"keys"` or `"auto"`. See [SSH machines](#ssh-machines). |

All options are documented in [`config.example.toml`](config.example.toml).

### SSH machines

herdr can show workspaces from other computers in its sidebar (`herdr machine add`). Those workspaces live on another herdr server, and which machine the sidebar is showing is known only to the herdr window in your terminal. herdr's socket API can't see either.

So once you have a saved machine, the plugin switches by **pressing herdr's own shortcuts** for you, which herdr already applies across machines:

| Wheel | Presses (herdr defaults) |
| --- | --- |
| roll | `next_tab` / `previous_tab`: `prefix+n` / `prefix+p` |
| ⌥ + roll | `cycle_pane_next` / `cycle_pane_previous`: `prefix+tab` / `prefix+shift+tab` |
| ⇧ + roll | `next_workspace` / `previous_workspace`: **unbound by default** |

The plugin reads your bindings from herdr's `config.toml`, so custom keys work. Two things work better with a few extra shortcuts there:

- **⇧ + roll across machines** needs `next_workspace` / `previous_workspace`, which herdr leaves unbound. Until they're bound, ⇧ + roll uses the API and stays on your own machine.
- **No prefix-bar flicker.** A prefix shortcut is two key presses, and herdr briefly shows its prefix bar between them. When an action also has a single-press shortcut, the plugin uses that instead.

One action adds both:

```sh
herdr plugin action invoke herdr-thumbwheel.setup-shortcuts
```

It opens a popup listing what it will add, and changes nothing until you press `y`. Your existing shortcuts stay; new ones are added next to them. It skips any key that's already in use, backs up the config, has herdr validate the result before saving, and reloads herdr. Running it again adds nothing.

<details>
<summary>What it adds, if you'd rather edit by hand</summary>

```toml
[keys]
next_tab            = ["prefix+n", "ctrl+f2"]
previous_tab        = ["prefix+p", "ctrl+f1"]
cycle_pane_next     = ["prefix+tab", "ctrl+f4"]
cycle_pane_previous = ["prefix+shift+tab", "ctrl+f3"]
next_workspace      = ["prefix+]", "ctrl+f6"]
previous_workspace  = ["prefix+[", "ctrl+f5"]
```

Ctrl + F-keys suit this well: nobody types them in a terminal, and each one was tested end to end in iTerm2 (the helper pressed it and herdr switched). Shortcuts with ⌥, or with ⇧ on an F-key, did not reach herdr there; with iTerm2's Option keys on *Normal* (the default) the plugin skips ⌥ shortcuts. herdr reads ctrl+F1–F4 in every terminal; ctrl+F5/F6 rely on the kitty keyboard protocol (iTerm2, Ghostty, kitty, Alacritty).
</details>

The `check` action lists the shortcut used for each step.

Two differences in this mode: keystrokes go to the focused window, so the herdr window you're rolling over must be the one in focus (click it once). The **Wrap around** setting has no effect, because herdr's shortcuts always wrap. To force a mode, set `navigation = "api"` or `"keys"`.

## Actions

| Action | |
| --- | --- |
| `herdr-thumbwheel.settings` | Open the settings popup |
| `herdr-thumbwheel.restart` | Start or restart the helper |
| `herdr-thumbwheel.reload` | Re-read `config.toml` |
| `herdr-thumbwheel.stop` | Stop the helper (herdr has no shutdown hook, so disabling the plugin alone leaves it running until the next restart) |
| `herdr-thumbwheel.setup-shortcuts` | Add recommended shortcuts to herdr's config, for [SSH machines](#ssh-machines) (asks first) |
| `herdr-thumbwheel.reapprove` | Stop the helper, reset its permission, start it again (after an update) |
| `herdr-thumbwheel.check` | Show permission, config and herdr status |

Any of them can be bound to a key the same way as the settings popup above.

## How it works

```
thumb wheel ─▶ Logi Options+ ─┬─ "Horizontal scroll" ─▶ sideways scroll events ─┐
                              └─ "Tab navigation"   ─▶ Ctrl+Tab keystrokes ────┤
                                                                                ▼
                                                    Herdr Thumbwheel (event tap)
                                       is it aimed at a terminal running herdr?
                                         no  → passes through untouched
                                         yes → swallowed, becomes one "step"
                                                                                │
                     which modifier is physically held?  none → tab             │
                                                         ⌥    → pane            │
                                                         ⇧    → workspace       ▼
                                                    herdr's local socket API
                                       tab.list → tab.focus · pane.layout → pane.focus
                                       workspace.list → workspace.focus
```

The helper is about 2,000 lines of Swift with no dependencies (see [`Sources/`](Sources)):

- [`Stepper.swift`](Sources/Stepper.swift) turns a burst of scroll deltas into discrete steps, with a threshold, a cooldown and direction-reversal handling.
- [`Gate.swift`](Sources/Gate.swift) decides whether a scroll is aimed at herdr. macOS sends scroll events to the window *under the pointer*, not the focused one, so the gate looks there too.
- [`Herdr.swift`](Sources/Herdr.swift) is a tiny client for herdr's local socket API. Tabs cycle in tab-bar order within the focused workspace. Panes cycle in the same order as herdr's own `cycle_pane_next`.
- [`main.swift`](Sources/main.swift) contains the event tap and the CLI (`run`, `check`, `probe`, `self-test`).
- [`Keys.swift`](Sources/Keys.swift) reads herdr's key bindings and presses them, for [SSH machines](#ssh-machines).
- [`Setup.swift`](Sources/Setup.swift) is the `setup-shortcuts` action: it edits herdr's config safely.
- [`Settings.swift`](Sources/Settings.swift) is the settings popup: a dependency-free terminal UI that edits `config.toml` in place.

### Privacy

The helper never touches the network. Its only connection is herdr's local socket.

It needs the macOS permission that lets an app watch input, and it uses it narrowly:

- **Scroll events:** it acts only on sideways scrolling over a terminal running herdr; everything else passes straight through.
- **Shortcuts it presses:** with [SSH machines](#ssh-machines), it presses herdr's own navigation shortcuts in the focused herdr window, and nothing else.
- **Keystrokes:** to recognise the `Ctrl+Tab` that Logi Options+ types, it looks at each key as it goes by. It acts only on `Ctrl+Tab` / `Ctrl+Shift+Tab`, and only when Logitech's software sent it (unless you set `keystrokes = "any"`). Every other key passes through untouched and is never stored or logged.
- **Modifier keys:** it notes which of ⇧ ⌥ ⌃ ⌘ are physically held, to tell panes from workspaces.

With `keystrokes = "off"` (and the thumb wheel on *Horizontal scroll*), it ignores the keyboard completely. All of this is in about 2,000 lines you can read in [`Sources/`](Sources).

## Troubleshooting

**Nothing happens.** Run the `check` action. If the helper state is `waiting-for-accessibility`, flip the switch in System Settings. If it says `active` but tabs don't move, set `debug = true`, reload, roll the wheel and read the log shown by `check`.

**Thumb wheel set to *Tab navigation* in Logi Options+?** That works too (see `keystrokes`). With *Horizontal scroll* you get the plugin's own one-flick-one-tab tuning; with *Tab navigation*, Options+ decides how far a roll goes, using the sensitivity slider under that preset.

**One flick skips two tabs.** Raise `threshold` (try 40), or set `one_per_gesture = true`.

**Can't reach workspaces on an SSH machine.** Run the `check` action. `switching via` should say `herdr shortcuts`, and `workspace` should list keys rather than `unbound`. If it says `unbound`, run the `setup-shortcuts` action. If nothing moves at all, click the herdr window first so it has focus.

**⇧ + roll sometimes does nothing (Options+ *Tab navigation*).** The first keystroke Options+ types after you press ⇧ has your ⇧ mixed in, so a right roll looks exactly like a left one. The plugin then goes by the roll's next keystroke, and if there isn't one, it doesn't move rather than guess. So a ⇧ roll needs a little more travel than a plain one. Raising the *Tab navigation* sensitivity in Options+ helps (more keystrokes per roll). To avoid it entirely, set iTerm2's thumb wheel to *Horizontal scroll* in Options+, or pick ⌃ for workspaces.

**Directions feel backwards.** Set `invert = true`. Tools like Scroll Reverser can flip horizontal scrolling system-wide.

**See exactly what your mouse sends:** with `debug = true`, every horizontal scroll event is written to the log (`h=` is the horizontal travel in points), together with the decision taken for each gesture.

## Uninstall

```sh
herdr plugin action invoke herdr-thumbwheel.stop
herdr plugin uninstall herdr-thumbwheel
```

Then remove its permission: `tccutil reset Accessibility dev.herdr-thumbwheel`. Run this only after the helper has stopped.

## Develop

```sh
git clone https://github.com/coffeemakesmecode/herdr-thumbwheel && cd herdr-thumbwheel
THUMBWHEEL_BUILD_FROM_SOURCE=1 sh scripts/build.sh   # without it, build.sh fetches the signed release
./bin/herdr-thumbwheel self-test
herdr plugin link "$PWD"
herdr plugin action invoke herdr-thumbwheel.restart
```

To keep the Accessibility permission across your own rebuilds, sign them with your certificate: `THUMBWHEEL_SIGN_IDENTITY="Apple Development: …" sh scripts/build.sh` (this also builds from source).

Releases: bump `version` in `herdr-plugin.toml` and `Sources/main.swift`, then push a matching tag (`git tag v0.3.0 && git push origin v0.3.0`). [`release.yml`](.github/workflows/release.yml) builds, signs, notarizes and publishes it.

## Related

- [herdr](https://github.com/herdrdev/herdr): the terminal workspace manager this extends.
- [herdr-swipe](https://github.com/husniadil/herdr-swipe): trackpad gestures for herdr panes, tabs and spaces.
- [herdr-openlogi](https://github.com/giacolees/herdr-openlogi): Logitech buttons → herdr via the OpenLogi driver.

Not affiliated with herdr or Logitech.

## Support

herdr-thumbwheel is free and MIT-licensed. If it saves your thumb a few keystrokes a day and you'd like to say thanks, you can [buy me a coffee](https://buymeacoffee.com/coffeemakesmecode) ☕. Bug reports, setup reports and stars help just as much.

<a href="https://buymeacoffee.com/coffeemakesmecode"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy me a coffee" height="40"></a>

## License

MIT
