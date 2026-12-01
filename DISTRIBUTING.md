# Giving Composer to other people

`make dist` builds a self-contained **Composer.app** (its own Python, the packages and the backend inside) in `dist/`, with a
`Composer.dmg` (drag to Applications) and a `Composer.pkg` (installs into /Applications). About 1.1 GB installed, 0.3–0.5 GB to
send. It needs nothing from this checkout once built, and no Python, Homebrew or Terminal on the other Mac.

```bash
make dist                                   # ad-hoc signed
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
PKG_IDENTITY="Developer ID Installer: Your Name (TEAMID)" make dist    # signed for distribution
```

## What is inside, and what is not

| Inside | Not inside |
|---|---|
| Python 3.11 and every package (torch, MLX, music21…) | Language-model weights: Setup downloads one, or uses a hosted model or Claude |
| the backend and the Logic Pro plugin | The music model (0.5 GB): Setup, or the first time it is needed |
| | Singing (SoulX): needs its own environments, see `soulx/README.md` |
| | Anything personal: sessions, added voices, your host's key |

The Mac must be Apple silicon with macOS 14 or newer.

## First run

The first launch opens **Setup**, which walks through three optional ways to get melodies written (skip any, come back with the
**Setup** button):

1. **This Mac:** the music model (small, used by Extend and the accompaniment) and, if wanted, a language model (1.8–10 GB).
2. **Hosted models:** the address of the shared model host and a key you give each person. They need to be on the host's
   Tailscale network. Nothing is downloaded. The key is kept in the Keychain.
3. **Claude:** through the `claude` command-line tool (Claude Code) signed in with their own subscription. No key to enter.

## Where things are kept on the other Mac

| What | Where |
|---|---|
| Sessions (MIDI, sheet music, history) | `~/Music/Composer/` |
| Downloaded models | `~/Library/Application Support/Composer/huggingface/` |
| Added voices, singing models | `~/Library/Application Support/Composer/voices/`, `…/models/` |
| Hosted-model key | the login Keychain ("Composer") |
| Settings | the app's defaults (`local.musicai.texttomusic`) |
| Backend log | `~/Library/Logs/Composer/backend.log` |

## Uninstalling

Three ways, all doing the same thing:

- **In the app:** Composer → **Uninstall Composer…** shows what will be removed and asks whether to delete the sessions too. It then
  removes the downloaded models, settings, saved key and log, unregisters the Logic plugin and moves the app to the Trash. (Not
  shown in a development build run from a checkout.)
- **From the disk image:** **Uninstall Composer.command** sits next to the app in `Composer.dmg`. Double-click it (it may need
  right-click → Open the first time), answer the two questions, done. It works even if the app will not open, and `--yes` /
  `--delete-sessions` skip the questions. The `.pkg` has no room for it: use the app's menu, or the commands below.
- **By hand**, if neither is at hand. Quit Composer first. The first step is all you need to stop using it; the rest gives the space back and removes every trace.

```bash
# 1. the app (also removes the Logic Pro plugin that lives inside it)
rm -rf /Applications/Composer.app

# 2. downloaded models, added voices, singing models (can be several GB)
rm -rf ~/Library/Application\ Support/Composer

# 3. settings, the saved hosted-model key, and the log
defaults delete local.musicai.texttomusic
security delete-generic-password -s Composer       # the hosted-model key; "item not found" means none was saved
rm -rf ~/Library/Logs/Composer

# 4. the installer's receipt, only if it was installed from the .pkg
sudo pkgutil --forget local.musicai.texttomusic
```

Your sessions are **not** deleted by any of this: they are your music, in `~/Music/Composer/`. Delete that folder as well only if
you are sure you will not want them (a session is a folder of MIDI files, so anything you dragged into Logic is safe either way).

In Logic Pro, a track that used the Composer MIDI plugin shows it as missing afterwards; remove it from the channel strip. The
plugin list refreshes by itself, or choose Settings → Plug-in Manager → Reset & Rescan Selection.

Dragging `Composer.app` to the Trash does steps 1 only: Composer's other files stay until you remove them as above.

## Signing: what the other person sees

- **Ad-hoc signed (the default).** Fine on the Mac that built it. On others, Gatekeeper blocks a downloaded app or package
  ("cannot be opened because the developer cannot be verified"). They can open it anyway: right-click → Open, or System Settings →
  Privacy & Security → "Open Anyway", or `xattr -cr /Applications/Composer.app` in Terminal. Fine for friends you can talk
  through it; not for strangers. The Logic plugin may also be refused by Logic on those Macs.
- **Developer ID signed and notarized.** Opens with no warnings. Needs an Apple Developer account (US$99 a year):
  1. Create a *Developer ID Application* and a *Developer ID Installer* certificate (Xcode → Settings → Accounts, or
     developer.apple.com) and put them in the login Keychain.
  2. `make dist` with `SIGN_IDENTITY` and `PKG_IDENTITY` as above. Python and every library inside are signed with the hardened
     runtime, with the entitlements in `MusicAI/Plugin/Composer.entitlements` (torch and MLX need JIT and unsigned memory).
  3. Notarize and staple:
     ```bash
     xcrun notarytool submit dist/Composer.pkg --keychain-profile "composer-notary" --wait
     xcrun stapler staple dist/Composer.pkg
     ```
     (`notarytool store-credentials composer-notary` once, with an app-specific password.) The `.dmg` is notarized the same way.
- The Mac App Store is not possible: its sandbox does not allow starting Python or downloading models like this.

Signing with a Developer ID has not been tried yet (no certificate on the build Mac): the script is written for it, and the first
notarization may report files that need signing.
